import Fluent
import Foundation
import Vapor

enum Presence: String, Sendable {
  case online
  case afk = "AFK"
  case offline
}

/// Tab-backed presence state machine (FR-16..FR-19).
///
/// `online` — at least one open `PresenceTab` with `last_activity_at`
///            within the activity window (60 s).
/// `AFK`    — at least one open tab, but all open tabs are idle ≥60 s.
/// `offline`— no open tabs.
///
/// The service also keeps a per-user cache of the last *computed* state
/// so transition edges can be detected cheaply for WS-3 fan-out.
actor PresenceService {
  static let activityWindow: TimeInterval = 60

  private var cached: [UUID: Presence] = [:]

  /// Legacy in-memory hint used by dialog presence snapshots when the DB
  /// lookup would be expensive. DB-backed `compute(…)` always wins.
  func record(userID: UUID, presence: Presence, at date: Date = Date()) {
    cached[userID] = presence
  }

  func presence(for userID: UUID) -> Presence {
    cached[userID] ?? .offline
  }

  func cache(_ presence: Presence, for userID: UUID) {
    cached[userID] = presence
  }

  func previous(for userID: UUID) -> Presence? { cached[userID] }

  func clear() {
    cached.removeAll()
  }

  /// Evaluate presence from the DB-backed tab rows and return the result.
  static func compute(
    userID: UUID, now: Date = Date(), on db: any Database
  ) async throws -> Presence {
    let tabs = try await PresenceTab.query(on: db)
      .filter(\.$userID == userID)
      .filter(\.$closedAt == nil)
      .all()
    if tabs.isEmpty { return .offline }
    for tab in tabs where now.timeIntervalSince(tab.lastActivityAt) <= activityWindow {
      return .online
    }
    return .afk
  }

  /// Compute presence, update cache, and return the (new, previous) pair.
  /// Callers use the tuple to decide whether to emit WS-3.
  func recompute(
    userID: UUID, now: Date = Date(), on db: any Database
  ) async throws -> (new: Presence, previous: Presence?) {
    let newPresence = try await Self.compute(userID: userID, now: now, on: db)
    let previous = cached[userID]
    cached[userID] = newPresence
    return (newPresence, previous)
  }
}

extension Application {
  private struct PresenceServiceKey: StorageKey {
    typealias Value = PresenceService
  }

  var presenceService: PresenceService {
    if let existing = storage[PresenceServiceKey.self] {
      return existing
    }
    let svc = PresenceService()
    storage[PresenceServiceKey.self] = svc
    return svc
  }
}
