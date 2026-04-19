import Fluent
import Foundation
import Vapor

/// Computes recipient user sets for WS events and publishes via the broker.
/// One helper per channel (WS-1..WS-5) keeps controllers thin.
enum ConversationDispatch {
  static func roomMemberIDs(roomID: UUID, on db: any Database) async throws -> Set<UUID> {
    let memberships = try await RoomMembership.query(on: db)
      .filter(\.$roomID == roomID)
      .all()
    return Set(memberships.map { $0.userID })
  }

  static func dialogParticipantIDs(
    dialogID: UUID, on db: any Database
  ) async throws -> Set<UUID> {
    guard let dialog = try await PersonalDialog.find(dialogID, on: db) else {
      return []
    }
    return [dialog.userAID, dialog.userBID]
  }

  static func publishMessageEvent<M: Encodable>(
    _ event: String, kind: ConversationKind, conversationID: UUID, messagePayload: M,
    on req: Request
  ) async throws {
    let recipients: Set<UUID>
    switch kind {
    case .room:
      recipients = try await roomMemberIDs(roomID: conversationID, on: req.db)
    case .dialog:
      recipients = try await dialogParticipantIDs(dialogID: conversationID, on: req.db)
    }
    guard let messageData = try? JSONEncoder().encode(messagePayload),
      let messageJSON = String(data: messageData, encoding: .utf8)
    else { return }
    let kindString = kind == .room ? "room" : "dialog"
    let convID = conversationID.uuidString
    let json =
      #"{"event":"\#(event)","conversationKind":"\#(kindString)","conversationId":"\#(convID)","message":"#
      + messageJSON + "}"
    await req.application.realtimeBroker.publishRaw(
      channel: "message-events", recipients: recipients, payloadJSON: json)
  }

  static func publishFriendshipEvent(
    _ event: String, between userA: UUID, and userB: UUID, requestID: UUID? = nil,
    on req: Request
  ) async {
    struct Payload: Encodable, Sendable {
      let event: String
      let counterpartUserId: String
      let requestId: String?
      let at: Date
    }
    let now = Date()
    await req.application.realtimeBroker.publish(
      channel: "friendship-events", recipients: [userA],
      payload: Payload(
        event: event, counterpartUserId: userB.uuidString,
        requestId: requestID?.uuidString, at: now))
    await req.application.realtimeBroker.publish(
      channel: "friendship-events", recipients: [userB],
      payload: Payload(
        event: event, counterpartUserId: userA.uuidString,
        requestId: requestID?.uuidString, at: now))
  }

  /// Computes the WS-3 scope for `subjectUserID`: the subject's confirmed
  /// friends AND co-members of any room the subject belongs to. The
  /// subject themselves receive the event too (all their own tabs).
  static func presenceScope(
    subjectUserID: UUID, on db: any Database
  ) async throws -> Set<UUID> {
    var out: Set<UUID> = [subjectUserID]
    let friends = try await FriendshipEdge.acceptedFriendIDs(of: subjectUserID, on: db)
    out.formUnion(friends)
    let memberships = try await RoomMembership.query(on: db)
      .filter(\.$userID == subjectUserID)
      .all()
    let roomIDs = memberships.map { $0.roomID }
    if !roomIDs.isEmpty {
      let coMembers = try await RoomMembership.query(on: db)
        .filter(\.$roomID ~~ roomIDs)
        .all()
      out.formUnion(coMembers.map { $0.userID })
    }
    return out
  }

  static func publishPresence(
    subjectUserID: UUID, presence: Presence, at date: Date = Date(),
    on app: Application, db: any Database
  ) async throws {
    app.logger.info("publishPresence begin user=\(subjectUserID.uuidString)")
    let scope = try await presenceScope(subjectUserID: subjectUserID, on: db)
    app.logger.info("publishPresence scope-size=\(scope.count)")
    struct Payload: Encodable, Sendable {
      let userId: String
      let presence: String
      let at: Date
    }
    await app.realtimeBroker.publish(
      channel: "presence-events", recipients: scope,
      payload: Payload(
        userId: subjectUserID.uuidString,
        presence: presence.rawValue, at: date))
    app.logger.info("publishPresence done user=\(subjectUserID.uuidString)")
  }

  static func publishUnreadUpdated(
    toUser userID: UUID, kind: ConversationKind, conversationID: UUID,
    unread: Bool, on app: Application
  ) async {
    struct Payload: Encodable, Sendable {
      let event: String
      let data: Data
      struct Data: Encodable, Sendable {
        let conversationKind: String
        let conversationId: String
        let unread: Bool
      }
    }
    let kindString = kind == .room ? "room" : "dialog"
    await app.realtimeBroker.publish(
      channel: "notification-events", recipients: [userID],
      payload: Payload(
        event: "unread-updated",
        data: .init(
          conversationKind: kindString,
          conversationId: conversationID.uuidString,
          unread: unread)))
  }

  /// WS-2 payload. Extra fields are encoded as a JSON blob under `data`.
  struct MembershipEventData: Encodable, Sendable {
    let event: String
    let roomId: String?
    let dialogId: String?
    let userId: String?
    let actingUserId: String?
  }

  /// Emit a WS-2 membership event to the given recipients.
  static func publishMembershipEvent(
    event: String, roomID: UUID? = nil, dialogID: UUID? = nil,
    affectedUserID: UUID? = nil, actingUserID: UUID? = nil,
    to recipients: Set<UUID>, on app: Application
  ) async {
    if recipients.isEmpty { return }
    let payload = MembershipEventData(
      event: event,
      roomId: roomID?.uuidString,
      dialogId: dialogID?.uuidString,
      userId: affectedUserID?.uuidString,
      actingUserId: actingUserID?.uuidString
    )
    await app.realtimeBroker.publish(
      channel: "conversation-membership-events",
      recipients: recipients, payload: payload)
  }

  /// Helper: recipients for a room-membership-visible event = current members
  /// plus the affected user (so they still see `removed`/`banned` even after
  /// their membership row is gone).
  static func roomMembershipScope(
    roomID: UUID, includeUser affected: UUID? = nil, on db: any Database
  ) async throws -> Set<UUID> {
    var set = try await roomMemberIDs(roomID: roomID, on: db)
    if let affected { set.insert(affected) }
    return set
  }

  static func publishSessionRevoked(
    userID: UUID, sessionID: UUID, on app: Application
  ) async {
    struct Payload: Encodable, Sendable {
      let event: String
      let data: Data
      struct Data: Encodable, Sendable { let sessionId: String }
    }
    await app.realtimeBroker.publish(
      channel: "notification-events", recipients: [userID],
      payload: Payload(
        event: "session-revoked",
        data: .init(sessionId: sessionID.uuidString)))
    await app.webSocketHub.closeSession(sessionID)
  }
}
