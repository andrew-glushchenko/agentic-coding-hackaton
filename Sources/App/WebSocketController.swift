import Fluent
import Foundation
import JWT
import Vapor

struct WebSocketController {
  /// Handshake auth for the real-time endpoint. Returning nil rejects the
  /// upgrade BEFORE any application-level message is exchanged (AC-56).
  /// Browsers can't set an Authorization header on WebSocket handshakes,
  /// so the short-lived access token is passed as `?token=<JWT>` on the
  /// upgrade URL, with an optional `&sessionSecret=` fallback.
  static func authorizeUpgrade(on req: Request) async throws -> SessionContext? {
    guard let token = req.query[String.self, at: "token"], !token.isEmpty else {
      return nil
    }
    let payload: AccessTokenPayload
    do {
      payload = try await req.jwt.verify(token, as: AccessTokenPayload.self)
    } catch {
      return nil
    }
    guard let sessionID = UUID(uuidString: payload.sid),
      let userID = UUID(uuidString: payload.sub.value)
    else { return nil }

    guard let session = try await Session.find(sessionID, on: req.db),
      session.userID == userID, session.isActive
    else { return nil }
    guard let user = try await User.find(userID, on: req.db), user.isActive else {
      return nil
    }
    return SessionContext(user: user, session: session)
  }

  static func register(on routes: any RoutesBuilder) {
    routes.webSocket(
      "ws", "realtime",
      shouldUpgrade: { req async throws -> HTTPHeaders? in
        guard try await authorizeUpgrade(on: req) != nil else { return nil }
        return HTTPHeaders()
      },
      onUpgrade: { req, ws in
        // Capture the long-lived Application up-front so escaping callbacks
        // (ws.onClose / ws.onText) never reference `req` after the HTTP
        // upgrade context is torn down.
        let app = req.application
        let eventLoop = ws.eventLoop
        Task {
          guard let ctx = try? await authorizeUpgrade(on: req) else {
            try? await ws.close(code: .policyViolation)
            return
          }
          guard let userID = ctx.user.id, let sessionID = ctx.session.id else {
            try? await ws.close(code: .unexpectedServerError)
            return
          }

          let tab = PresenceTab(sessionID: sessionID, userID: userID)
          do {
            try await tab.save(on: app.db)
          } catch {
            try? await ws.close(code: .unexpectedServerError)
            return
          }
          guard let tabID = tab.id else {
            try? await ws.close(code: .unexpectedServerError)
            return
          }

          let conn = WebSocketHub.Connection(
            id: UUID(), userID: userID, sessionID: sessionID, tabID: tabID, ws: ws)
          let hub = app.webSocketHub
          await hub.register(conn)
          await Self.emitPresenceIfChanged(userID: userID, on: app, db: app.db)

          // ws.onText / ws.onClose mutate an NIOLoopBoundBox and
          // therefore must run on the WebSocket's event loop.
          // The surrounding Task has hopped off the EL, so re-enter it.
          eventLoop.execute {
            ws.onClose.whenComplete { _ in
              Task {
                await hub.unregister(
                  connectionID: conn.id, userID: userID, sessionID: sessionID)
                await Self.closeTab(tabID: tabID, on: app)
                await Self.emitPresenceIfChanged(
                  userID: userID, on: app, db: app.db)
              }
            }
            ws.onText { _, text in
              Task {
                await Self.handleInbound(
                  text: text, userID: userID, tabID: tabID, on: app)
              }
            }
          }
        }
      }
    )
  }

  /// Inbound from client. WS-6 `client-activity` bumps the tab's
  /// `last_activity_at` and drives FR-17/FR-18 transitions.
  static func handleInbound(
    text: String, userID: UUID, tabID: UUID, on app: Application
  ) async {
    guard let data = text.data(using: .utf8),
      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let channel = obj["channel"] as? String
    else { return }
    if channel == "client-activity" {
      await Self.tickTab(tabID: tabID, on: app)
      await Self.emitPresenceIfChanged(userID: userID, on: app, db: app.db)
    }
  }

  static func wsLog(_ message: String) {
    FileHandle.standardError.write(Data("[ws] \(message)\n".utf8))
  }

  static func tickTab(tabID: UUID, on app: Application) async {
    guard let tab = try? await PresenceTab.find(tabID, on: app.db) else { return }
    tab.lastActivityAt = Date()
    _ = try? await tab.save(on: app.db)
  }

  static func closeTab(tabID: UUID, on app: Application) async {
    guard let tab = try? await PresenceTab.find(tabID, on: app.db) else { return }
    if tab.closedAt == nil {
      tab.closedAt = Date()
      _ = try? await tab.save(on: app.db)
    }
  }

  /// Recompute presence; if the user's cached state changed, emit WS-3 to
  /// the current scope (self + confirmed friends + room co-members).
  static func emitPresenceIfChanged(
    userID: UUID, on app: Application, db: any Database
  ) async {
    app.logger.info("emitPresence begin user=\(userID.uuidString)")
    let service = app.presenceService
    guard let result = try? await service.recompute(userID: userID, on: db) else {
      app.logger.info("emitPresence recompute-failed user=\(userID.uuidString)")
      return
    }
    app.logger.info(
      "emitPresence recomputed user=\(userID.uuidString) new=\(result.new.rawValue) prev=\(result.previous?.rawValue ?? "nil")"
    )
    if result.new == result.previous {
      app.logger.info("emitPresence unchanged user=\(userID.uuidString)")
      return
    }
    do {
      try await ConversationDispatch.publishPresence(
        subjectUserID: userID, presence: result.new, on: app, db: db)
      app.logger.info("emitPresence published user=\(userID.uuidString)")
    } catch {
      app.logger.info(
        "emitPresence publish-error user=\(userID.uuidString) err=\(String(reflecting: error))")
    }
  }
}
