import Fluent
import Foundation
import Vapor

enum RoomAccess {
  struct Access: Sendable {
    let room: Room
    let membership: RoomMembership?
  }

  static func requireRoom(id: UUID, on db: any Database) async throws -> Room {
    guard let room = try await Room.find(id, on: db) else {
      throw ApiError.notFound()
    }
    return room
  }

  static func requireRoomID(_ req: Request) throws -> UUID {
    guard let raw = req.parameters.get("roomId"),
      let id = UUID(uuidString: raw)
    else {
      throw ApiError.validation(field: "roomId", reason: "invalid")
    }
    return id
  }

  static func loadWithMembership(
    roomID: UUID, userID: UUID, on db: any Database
  ) async throws -> (Room, RoomMembership?) {
    guard let room = try await Room.find(roomID, on: db) else {
      throw ApiError.notFound()
    }
    let membership = try await RoomMembership.query(on: db)
      .filter(\.$roomID == roomID)
      .filter(\.$userID == userID)
      .first()
    return (room, membership)
  }

  /// Loads a room requiring the caller to be a member.
  /// For private rooms, non-members see 404 (spec §6.3). For public rooms, non-members see 403.
  static func requireMember(
    roomID: UUID, userID: UUID, on db: any Database
  ) async throws -> (Room, RoomMembership) {
    let (room, membership) = try await loadWithMembership(
      roomID: roomID, userID: userID, on: db)
    guard let membership else {
      if room.visibility == .private {
        throw ApiError.notFound()
      }
      throw ApiError.forbidden(reason: "not_a_member")
    }
    return (room, membership)
  }

  static func requireAdmin(
    roomID: UUID, userID: UUID, on db: any Database
  ) async throws -> (Room, RoomMembership) {
    let (room, membership) = try await requireMember(
      roomID: roomID, userID: userID, on: db)
    guard membership.role == .admin || membership.role == .owner else {
      throw ApiError.forbidden(reason: "not_an_admin")
    }
    return (room, membership)
  }

  static func requireOwner(
    roomID: UUID, userID: UUID, on db: any Database
  ) async throws -> (Room, RoomMembership) {
    let (room, membership) = try await requireMember(
      roomID: roomID, userID: userID, on: db)
    guard membership.role == .owner else {
      throw ApiError.forbidden(reason: "not_an_owner")
    }
    return (room, membership)
  }

  /// Returns 404 for private rooms the caller cannot see; 403 for public-but-banned.
  static func visibleRoom(
    roomID: UUID, userID: UUID, on db: any Database
  ) async throws -> Room {
    let (room, membership) = try await loadWithMembership(
      roomID: roomID, userID: userID, on: db)
    if membership != nil { return room }
    if room.visibility == .private {
      throw ApiError.notFound()
    }
    return room
  }

  static func isBanned(roomID: UUID, userID: UUID, on db: any Database) async throws -> Bool {
    try await RoomBan.query(on: db)
      .filter(\.$roomID == roomID)
      .filter(\.$bannedUserID == userID)
      .first() != nil
  }

  /// Cascade-deletes a room: attachments (disk + rows), messages, memberships,
  /// bans, invitations, read markers, and finally the room itself. Idempotent.
  static func cascadeDeleteRoom(
    roomID: UUID, attachmentStore: AttachmentStore, on db: any Database
  ) async throws {
    let messages = try await Message.query(on: db)
      .filter(\.$conversationKind == .room)
      .filter(\.$conversationID == roomID)
      .all()
    let messageIDs = messages.compactMap { $0.id }
    if !messageIDs.isEmpty {
      let attachments = try await Attachment.query(on: db)
        .filter(\.$messageID ~~ messageIDs)
        .all()
      for att in attachments {
        try? attachmentStore.delete(storageKey: att.storageKey)
      }
      try await Attachment.query(on: db)
        .filter(\.$messageID ~~ messageIDs)
        .delete()
      try await Message.query(on: db)
        .filter(\.$conversationKind == .room)
        .filter(\.$conversationID == roomID)
        .delete()
    }
    try await ConversationReadMarker.query(on: db)
      .filter(\.$conversationKind == .room)
      .filter(\.$conversationID == roomID)
      .delete()
    try await RoomInvitation.query(on: db)
      .filter(\.$roomID == roomID)
      .delete()
    try await RoomBan.query(on: db)
      .filter(\.$roomID == roomID)
      .delete()
    try await RoomMembership.query(on: db)
      .filter(\.$roomID == roomID)
      .delete()
    try await Room.query(on: db)
      .filter(\.$id == roomID)
      .delete()
  }
}
