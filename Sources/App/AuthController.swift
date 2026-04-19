import Fluent
import Foundation
import Vapor

struct AuthController {
  struct RegisterRequest: Content {
    let email: String
    let username: String
    let password: String
  }

  struct RegisterResponse: Content {
    let userId: String
    let username: String
    let email: String
  }

  func register(_ req: Request) async throws -> Response {
    let payload = try req.content.decode(RegisterRequest.self)

    guard NormalizedIdentity.isValidEmail(payload.email) else {
      throw ApiError.validation(field: "email", reason: "invalid")
    }
    guard NormalizedIdentity.isValidUsername(payload.username) else {
      throw ApiError.validation(field: "username", reason: "invalid")
    }
    guard NormalizedIdentity.isValidPassword(payload.password) else {
      throw ApiError.validation(field: "password", reason: "too_short_or_too_long")
    }

    let emailKey = NormalizedIdentity.email(payload.email)
    let usernameKey = NormalizedIdentity.usernameKey(payload.username)

    if try await User.query(on: req.db).filter(\.$emailKey == emailKey).first() != nil {
      throw ApiError.conflict(field: "email", reason: "already_taken")
    }
    if try await User.query(on: req.db).filter(\.$usernameKey == usernameKey).first() != nil {
      throw ApiError.conflict(field: "username", reason: "already_taken")
    }

    let digest = try PasswordHasher.hash(payload.password)
    let user = User(
      email: NormalizedIdentity.username(payload.email),
      username: NormalizedIdentity.username(payload.username),
      passwordDigest: digest
    )
    try await user.save(on: req.db)

    let response = RegisterResponse(
      userId: user.id?.uuidString ?? "",
      username: user.username,
      email: user.email
    )
    let res = Response(status: .created)
    try res.content.encode(response)
    return res
  }

  struct SignInRequest: Content {
    let email: String
    let password: String
    let persistent: Bool?
  }

  struct SignInResponse: Content {
    let userId: String
    let sessionId: String
    let sessionExpiresAt: Date
    let persistent: Bool
    let accessToken: String
    let accessTokenExpiresAt: Date
    let sessionSecret: String
  }

  func signIn(_ req: Request) async throws -> SignInResponse {
    let payload = try req.content.decode(SignInRequest.self)
    let emailKey = NormalizedIdentity.email(payload.email)

    guard
      let user = try await User.query(on: req.db).filter(\.$emailKey == emailKey).first(),
      user.isActive,
      PasswordHasher.verify(payload.password, against: user.passwordDigest)
    else {
      throw ApiError.unauthorized(reason: "invalid_credentials")
    }

    let secret = DigestHasher.randomOpaqueToken()
    let digest = DigestHasher.sha256Hex(secret)
    let persistent = payload.persistent ?? false
    let session = Session(
      userID: user.id!,
      userAgentSummary: summarizeUserAgent(req),
      networkAddress: req.remoteAddress?.ipAddress ?? "unknown",
      persistent: persistent,
      sessionSecretDigest: digest
    )
    try await session.save(on: req.db)

    let (token, tokenExp) = try await SessionTokens.mintAccessToken(for: session, app: req.application)

    return SignInResponse(
      userId: user.id!.uuidString,
      sessionId: session.id!.uuidString,
      sessionExpiresAt: SessionTokens.sessionExpiresAt(for: session),
      persistent: session.persistent,
      accessToken: token,
      accessTokenExpiresAt: tokenExp,
      sessionSecret: secret
    )
  }

  func signOut(_ req: Request) async throws -> HTTPStatus {
    let ctx = try req.requireSession()
    if ctx.session.revokedAt == nil {
      ctx.session.revokedAt = Date()
      try await ctx.session.save(on: req.db)
    }
    return .noContent
  }

  struct RefreshRequest: Content {
    let sessionSecret: String
  }

  struct RefreshResponse: Content {
    let accessToken: String
    let accessTokenExpiresAt: Date
    let sessionExpiresAt: Date
  }

  func refresh(_ req: Request) async throws -> RefreshResponse {
    let payload = try req.content.decode(RefreshRequest.self)
    let digest = DigestHasher.sha256Hex(payload.sessionSecret)
    guard
      let session = try await Session.query(on: req.db)
        .filter(\.$sessionSecretDigest == digest)
        .first(),
      session.isActive
    else {
      throw ApiError.unauthorized(reason: "invalid_session")
    }
    session.lastActiveAt = Date()
    try await session.save(on: req.db)
    let (token, exp) = try await SessionTokens.mintAccessToken(for: session, app: req.application)
    return RefreshResponse(
      accessToken: token,
      accessTokenExpiresAt: exp,
      sessionExpiresAt: SessionTokens.sessionExpiresAt(for: session)
    )
  }

  private func summarizeUserAgent(_ req: Request) -> String {
    let raw = req.headers.first(name: .userAgent) ?? "unknown"
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    return String(trimmed.prefix(200))
  }

  struct PasswordResetRequestPayload: Content {
    let email: String
  }

  func requestPasswordReset(_ req: Request) async throws -> HTTPStatus {
    let payload = try req.content.decode(PasswordResetRequestPayload.self)
    let emailKey = NormalizedIdentity.email(payload.email)
    if let user = try await User.query(on: req.db).filter(\.$emailKey == emailKey).first(),
       user.isActive
    {
      let credential = DigestHasher.randomOpaqueToken()
      let ttlMinutes =
        Double(Environment.get("PASSWORD_RESET_TTL_MINUTES") ?? "") ?? 30
      let reset = PasswordResetCredential(
        userID: user.id!,
        credentialDigest: DigestHasher.sha256Hex(credential),
        expiresAt: Date().addingTimeInterval(ttlMinutes * 60)
      )
      try await reset.save(on: req.db)
      let mail = OutgoingMail(
        to: user.email,
        subject: "Reset your password",
        body: "Use this single-use credential to reset your password: \(credential)"
      )
      try await req.application.mail.send(mail)
    }
    return .noContent
  }

  struct PasswordResetConfirmPayload: Content {
    let credential: String
    let newPassword: String
  }

  func confirmPasswordReset(_ req: Request) async throws -> HTTPStatus {
    let payload = try req.content.decode(PasswordResetConfirmPayload.self)
    guard NormalizedIdentity.isValidPassword(payload.newPassword) else {
      throw ApiError.validation(field: "newPassword", reason: "too_short_or_too_long")
    }
    let digest = DigestHasher.sha256Hex(payload.credential)
    guard
      let reset = try await PasswordResetCredential.query(on: req.db)
        .filter(\.$credentialDigest == digest)
        .first(),
      reset.isUsable
    else {
      throw ApiError.unauthorized(reason: "invalid_credential")
    }
    guard let user = try await User.find(reset.userID, on: req.db), user.isActive else {
      throw ApiError.unauthorized(reason: "invalid_credential")
    }
    user.passwordDigest = try PasswordHasher.hash(payload.newPassword)
    reset.usedAt = Date()
    try await req.db.transaction { db in
      try await user.save(on: db)
      try await reset.save(on: db)
      try await Session.query(on: db)
        .filter(\.$userID == user.id!)
        .filter(\.$revokedAt == nil)
        .set(\.$revokedAt, to: Date())
        .update()
    }
    return .noContent
  }

  struct PasswordChangePayload: Content {
    let currentPassword: String
    let newPassword: String
  }

  func changePassword(_ req: Request) async throws -> HTTPStatus {
    let ctx = try req.requireSession()
    let payload = try req.content.decode(PasswordChangePayload.self)
    guard PasswordHasher.verify(payload.currentPassword, against: ctx.user.passwordDigest) else {
      throw ApiError.unauthorized(reason: "invalid_credentials")
    }
    guard NormalizedIdentity.isValidPassword(payload.newPassword) else {
      throw ApiError.validation(field: "newPassword", reason: "too_short_or_too_long")
    }
    ctx.user.passwordDigest = try PasswordHasher.hash(payload.newPassword)
    try await req.db.transaction { db in
      try await ctx.user.save(on: db)
      try await Session.query(on: db)
        .filter(\.$userID == ctx.user.id!)
        .filter(\.$id != ctx.session.id!)
        .filter(\.$revokedAt == nil)
        .set(\.$revokedAt, to: Date())
        .update()
    }
    return .noContent
  }
}
