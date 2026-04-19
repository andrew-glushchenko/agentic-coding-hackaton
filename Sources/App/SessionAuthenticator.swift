import Fluent
import Foundation
import JWT
import Vapor

struct AccessTokenPayload: JWTPayload {
  var sub: SubjectClaim
  var sid: String
  var per: Bool
  var exp: ExpirationClaim

  func verify(using algorithm: some JWTAlgorithm) async throws {
    try exp.verifyNotExpired()
  }
}

struct SessionContext: Sendable {
  let user: User
  let session: Session
}

extension Request {
  private struct SessionContextKey: StorageKey {
    typealias Value = SessionContext
  }

  var sessionContext: SessionContext? {
    get { storage[SessionContextKey.self] }
    set { storage[SessionContextKey.self] = newValue }
  }

  func requireSession() throws -> SessionContext {
    guard let ctx = sessionContext else {
      throw ApiError.unauthorized()
    }
    return ctx
  }

  func requireUser() throws -> User {
    try requireSession().user
  }
}

struct SessionAuthenticator: AsyncMiddleware {
  func respond(to request: Request, chainingTo next: AsyncResponder) async throws -> Response {
    guard let header = request.headers.bearerAuthorization?.token else {
      throw ApiError.unauthorized()
    }

    let payload: AccessTokenPayload
    do {
      payload = try await request.jwt.verify(header, as: AccessTokenPayload.self)
    } catch {
      throw ApiError.unauthorized()
    }

    guard let sessionID = UUID(uuidString: payload.sid) else {
      throw ApiError.unauthorized()
    }
    guard let userID = UUID(uuidString: payload.sub.value) else {
      throw ApiError.unauthorized()
    }

    guard let session = try await Session.find(sessionID, on: request.db) else {
      throw ApiError.unauthorized()
    }
    guard session.userID == userID, session.isActive else {
      throw ApiError.unauthorized()
    }

    guard let user = try await User.find(userID, on: request.db), user.isActive else {
      throw ApiError.unauthorized()
    }

    session.lastActiveAt = Date()
    try? await session.save(on: request.db)

    request.sessionContext = SessionContext(user: user, session: session)
    return try await next.respond(to: request)
  }
}

enum SessionTokens {
  static func mintAccessToken(for session: Session, app: Application) async throws -> (
    String, Date
  ) {
    let ttlMinutes =
      Double(Environment.get("ACCESS_TOKEN_TTL_MINUTES") ?? "") ?? Session.accessTokenTTLMinutes
    let exp = Date().addingTimeInterval(ttlMinutes * 60)
    let payload = AccessTokenPayload(
      sub: SubjectClaim(value: session.userID.uuidString),
      sid: session.id?.uuidString ?? "",
      per: session.persistent,
      exp: ExpirationClaim(value: exp)
    )
    let token = try await app.jwt.keys.sign(payload)
    return (token, exp)
  }

  static func sessionExpiresAt(for session: Session) -> Date {
    if session.persistent {
      return Date().addingTimeInterval(365 * 24 * 3600)
    }
    return session.createdAt.addingTimeInterval(Session.nonPersistentTTLHours * 3600)
  }
}
