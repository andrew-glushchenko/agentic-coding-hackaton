import Foundation
import Vapor

/// Tracks locally-connected WebSocket clients keyed by user ID. The broker
/// routes published events through this hub to deliver to every tab.
actor WebSocketHub {
  struct Connection: Sendable {
    let id: UUID
    let userID: UUID
    let sessionID: UUID
    let tabID: UUID
    let ws: WebSocket
  }

  private var byUser: [UUID: [UUID: Connection]] = [:]
  private var bySession: [UUID: UUID] = [:]  // sessionID → connectionID

  func register(_ conn: Connection) {
    var forUser = byUser[conn.userID] ?? [:]
    forUser[conn.id] = conn
    byUser[conn.userID] = forUser
    bySession[conn.sessionID] = conn.id
  }

  func unregister(connectionID: UUID, userID: UUID, sessionID: UUID) {
    if var forUser = byUser[userID] {
      forUser.removeValue(forKey: connectionID)
      if forUser.isEmpty {
        byUser.removeValue(forKey: userID)
      } else {
        byUser[userID] = forUser
      }
    }
    bySession.removeValue(forKey: sessionID)
  }

  func deliverText(_ text: String, toUsers users: Set<UUID>) async {
    Self.hubLog("deliverText begin users=\(users.count)")
    for uid in users {
      guard let conns = byUser[uid] else {
        Self.hubLog("deliverText no-conn uid=\(uid.uuidString)")
        continue
      }
      Self.hubLog("deliverText uid=\(uid.uuidString) conns=\(conns.count)")
      for (_, conn) in conns {
        do {
          try await conn.ws.send(text)
          Self.hubLog("deliverText send-ok uid=\(uid.uuidString)")
        } catch {
          Self.hubLog("deliverText send-err uid=\(uid.uuidString) err=\(String(reflecting: error))")
        }
      }
    }
    Self.hubLog("deliverText end")
  }

  private static func hubLog(_ message: String) {
    FileHandle.standardError.write(Data("[hub] \(message)\n".utf8))
  }

  func closeSession(_ sessionID: UUID) async {
    guard let connectionID = bySession[sessionID] else { return }
    for (_, conns) in byUser {
      if let conn = conns[connectionID] {
        try? await conn.ws.close(code: .policyViolation)
        return
      }
    }
  }

  func connectedUserIDs() -> Set<UUID> { Set(byUser.keys) }

  func closeAll() async {
    let all = byUser.values.flatMap { Array($0.values) }
    byUser.removeAll()
    bySession.removeAll()
    for conn in all {
      try? await conn.ws.close(code: .goingAway)
    }
  }
}

private struct WebSocketHubKey: StorageKey {
  typealias Value = WebSocketHub
}

extension Application {
  var webSocketHub: WebSocketHub {
    if let existing = storage[WebSocketHubKey.self] { return existing }
    let hub = WebSocketHub()
    storage[WebSocketHubKey.self] = hub
    return hub
  }
}
