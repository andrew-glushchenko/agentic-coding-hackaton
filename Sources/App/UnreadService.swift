import Fluent
import Foundation
import Vapor

enum ConversationKind: String, Codable, Sendable {
  case room
  case dialog
}

enum UnreadService {
  struct UnreadState: Sendable {
    let unread: Bool
    let lastMessageAt: Date?
  }

  /// Returns the read marker for a user in a conversation, or nil if absent.
  static func marker(
    userID: UUID, kind: ConversationKind, conversationID: UUID, on db: any Database
  ) async throws -> ConversationReadMarker? {
    try await ConversationReadMarker.query(on: db)
      .filter(\.$userID == userID)
      .filter(\.$conversationKind == kind)
      .filter(\.$conversationID == conversationID)
      .first()
  }

  /// Upserts a read marker. Advances `last_read_at` and `last_read_message_id`
  /// only when the referenced message is strictly newer (by created_at,id)
  /// than the existing marker. No-ops when the marker is already at or beyond.
  @discardableResult
  static func markRead(
    userID: UUID, kind: ConversationKind, conversationID: UUID, upToMessageID: UUID,
    on db: any Database
  ) async throws -> ConversationReadMarker {
    guard
      let msg = try await Message.query(on: db)
        .filter(\.$id == upToMessageID)
        .filter(\.$conversationKind == kind)
        .filter(\.$conversationID == conversationID)
        .first()
    else {
      throw ApiError.validation(field: "upToMessageId", reason: "not_in_conversation")
    }
    let existing = try await marker(
      userID: userID, kind: kind, conversationID: conversationID, on: db)
    if let existing {
      let tieBreaker: Bool
      if let existingID = existing.lastReadMessageID, let newID = msg.id {
        tieBreaker = existingID.uuidString < newID.uuidString
      } else {
        tieBreaker = true
      }
      let advance =
        existing.lastReadAt < msg.createdAt
        || (existing.lastReadAt == msg.createdAt && tieBreaker)
      if advance {
        existing.lastReadMessageID = msg.id
        existing.lastReadAt = msg.createdAt
        try await existing.save(on: db)
      }
      return existing
    }
    let marker = ConversationReadMarker(
      userID: userID,
      conversationKind: kind,
      conversationID: conversationID,
      lastReadMessageID: msg.id,
      lastReadAt: msg.createdAt
    )
    try await marker.save(on: db)
    return marker
  }

  /// Emit WS-5 `unread-updated` for every user whose unread status changed
  /// as a consequence of a new message in `(kind, conversationID)` posted
  /// by `exceptUserID`. The author themselves are skipped (posting counts
  /// as reading).
  static func broadcastNewMessage(
    kind: ConversationKind, conversationID: UUID, exceptUserID: UUID,
    on req: Request
  ) async throws {
    let recipients: Set<UUID>
    switch kind {
    case .room:
      recipients = try await ConversationDispatch.roomMemberIDs(
        roomID: conversationID, on: req.db)
    case .dialog:
      recipients = try await ConversationDispatch.dialogParticipantIDs(
        dialogID: conversationID, on: req.db)
    }
    for uid in recipients where uid != exceptUserID {
      await ConversationDispatch.publishUnreadUpdated(
        toUser: uid, kind: kind, conversationID: conversationID,
        unread: true, on: req.application)
    }
  }

  /// Emit WS-5 `unread-updated: false` for the user who just read the
  /// conversation. Used by mark-read flows (AC-57).
  static func broadcastRead(
    userID: UUID, kind: ConversationKind, conversationID: UUID,
    on req: Request
  ) async {
    await ConversationDispatch.publishUnreadUpdated(
      toUser: userID, kind: kind, conversationID: conversationID,
      unread: false, on: req.application)
  }

  /// Computes whether a conversation has unread messages for a user, plus the
  /// most recent message timestamp.
  static func unreadState(
    userID: UUID, kind: ConversationKind, conversationID: UUID, on db: any Database
  ) async throws -> UnreadState {
    let latest =
      try await Message.query(on: db)
      .filter(\.$conversationKind == kind)
      .filter(\.$conversationID == conversationID)
      .sort(\.$createdAt, .descending)
      .sort(\.$id, .descending)
      .first()
    guard let latest else {
      return UnreadState(unread: false, lastMessageAt: nil)
    }
    let mark = try await marker(
      userID: userID, kind: kind, conversationID: conversationID, on: db)
    let unread: Bool
    if let mark {
      unread = mark.lastReadAt < latest.createdAt
    } else {
      unread = true
    }
    return UnreadState(unread: unread, lastMessageAt: latest.createdAt)
  }
}
