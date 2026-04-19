import Fluent
import Foundation
import Vapor

struct RoomController {
  struct PublicCatalogItem: Content {
    let roomId: String
    let name: String
    let description: String
    let memberCount: Int
  }

  struct PublicCatalogResponse: Content {
    let items: [PublicCatalogItem]
    let nextCursor: String?
  }

  func publicCatalog(_ req: Request) async throws -> PublicCatalogResponse {
    _ = try req.requireUser()
    let search = (req.query[String.self, at: "search"] ?? "").lowercased()
    let limit = min(max(req.query[Int.self, at: "limit"] ?? 50, 1), 100)

    let query = Room.query(on: req.db)
      .filter(\.$visibility == .public)
      .sort(\.$createdAt, .descending)
      .limit(limit + 1)

    if !search.isEmpty {
      let needle = search
      let rooms = try await query.all()
      let filtered = rooms.filter {
        $0.name.lowercased().contains(needle)
          || ($0.roomDescription ?? "").lowercased().contains(needle)
      }
      return try await buildCatalog(filtered, limit: limit, on: req.db)
    }
    let rooms = try await query.all()
    return try await buildCatalog(rooms, limit: limit, on: req.db)
  }

  private func buildCatalog(
    _ rooms: [Room], limit: Int, on db: any Database
  ) async throws -> PublicCatalogResponse {
    let trimmed = Array(rooms.prefix(limit))
    var items: [PublicCatalogItem] = []
    for r in trimmed {
      let count = try await RoomMembership.query(on: db)
        .filter(\.$roomID == r.id!)
        .count()
      items.append(
        PublicCatalogItem(
          roomId: r.id!.uuidString,
          name: r.name,
          description: r.roomDescription ?? "",
          memberCount: count
        ))
    }
    return PublicCatalogResponse(items: items, nextCursor: nil)
  }

  struct CreateRoomPayload: Content {
    let name: String
    let description: String?
    let visibility: String
  }

  struct CreateRoomResponse: Content {
    let roomId: String
    let name: String
    let description: String
    let visibility: String
    let ownerUserId: String
  }

  func create(_ req: Request) async throws -> Response {
    let me = try req.requireUser()
    let payload = try req.content.decode(CreateRoomPayload.self)
    let name = NormalizedIdentity.roomName(payload.name)
    guard !name.isEmpty, name.count <= 80 else {
      throw ApiError.validation(field: "name", reason: "invalid")
    }
    guard let visibility = RoomVisibility(rawValue: payload.visibility) else {
      throw ApiError.validation(field: "visibility", reason: "invalid")
    }
    let nameKey = NormalizedIdentity.roomNameKey(name)
    if try await Room.query(on: req.db).filter(\.$nameKey == nameKey).first() != nil {
      throw ApiError.conflict(field: "name", reason: "already_taken")
    }
    let room = Room(
      name: name,
      description: payload.description,
      visibility: visibility,
      ownerUserID: me.id!
    )
    try await req.db.transaction { db in
      try await room.save(on: db)
      let membership = RoomMembership(roomID: room.id!, userID: me.id!, role: .owner)
      try await membership.save(on: db)
    }
    let res = Response(status: .created)
    try res.content.encode(
      CreateRoomResponse(
        roomId: room.id!.uuidString,
        name: room.name,
        description: room.roomDescription ?? "",
        visibility: room.visibility.rawValue,
        ownerUserId: room.ownerUserID.uuidString
      ))
    return res
  }

  struct RoomDetailsResponse: Content {
    let roomId: String
    let name: String
    let description: String
    let visibility: String
    let ownerUserId: String
    let memberCount: Int
  }

  func details(_ req: Request) async throws -> RoomDetailsResponse {
    let me = try req.requireUser()
    let roomID = try RoomAccess.requireRoomID(req)
    let (room, _) = try await RoomAccess.requireMember(
      roomID: roomID, userID: me.id!, on: req.db)
    let count = try await RoomMembership.query(on: req.db)
      .filter(\.$roomID == roomID)
      .count()
    return RoomDetailsResponse(
      roomId: room.id!.uuidString,
      name: room.name,
      description: room.roomDescription ?? "",
      visibility: room.visibility.rawValue,
      ownerUserId: room.ownerUserID.uuidString,
      memberCount: count
    )
  }

  func join(_ req: Request) async throws -> HTTPStatus {
    let me = try req.requireUser()
    let roomID = try RoomAccess.requireRoomID(req)
    guard let room = try await Room.find(roomID, on: req.db) else {
      throw ApiError.notFound()
    }
    if room.visibility == .private {
      throw ApiError.notFound()
    }
    let banned = try await RoomAccess.isBanned(roomID: roomID, userID: me.id!, on: req.db)
    if banned {
      throw ApiError.forbidden(reason: "room_banned")
    }
    let existing = try await RoomMembership.query(on: req.db)
      .filter(\.$roomID == roomID)
      .filter(\.$userID == me.id!)
      .first()
    if existing != nil {
      return .noContent
    }
    let membership = RoomMembership(roomID: roomID, userID: me.id!, role: .member)
    try await membership.save(on: req.db)
    let scope = try await ConversationDispatch.roomMembershipScope(
      roomID: roomID, on: req.db)
    await ConversationDispatch.publishMembershipEvent(
      event: "joined", roomID: roomID, affectedUserID: me.id!,
      actingUserID: me.id!, to: scope, on: req.application)
    return .noContent
  }

  func leave(_ req: Request) async throws -> HTTPStatus {
    let me = try req.requireUser()
    let roomID = try RoomAccess.requireRoomID(req)
    let (_, membership) = try await RoomAccess.requireMember(
      roomID: roomID, userID: me.id!, on: req.db)
    guard membership.role != .owner else {
      throw ApiError.forbidden(reason: "owner_cannot_leave")
    }
    try await membership.delete(on: req.db)
    let scope = try await ConversationDispatch.roomMembershipScope(
      roomID: roomID, includeUser: me.id!, on: req.db)
    await ConversationDispatch.publishMembershipEvent(
      event: "left", roomID: roomID, affectedUserID: me.id!,
      actingUserID: me.id!, to: scope, on: req.application)
    return .noContent
  }

  struct MemberView: Content {
    let userId: String
    let username: String
    let role: String
    let presence: String
  }

  struct MembersResponse: Content {
    let members: [MemberView]
  }

  struct UpdateRoomPayload: Content {
    let name: String?
    let description: String?
    let visibility: String?
  }

  struct UpdateRoomResponse: Content {
    let roomId: String
    let name: String
    let description: String
    let visibility: String
  }

  func update(_ req: Request) async throws -> UpdateRoomResponse {
    let me = try req.requireUser()
    let roomID = try RoomAccess.requireRoomID(req)
    let (room, _) = try await RoomAccess.requireOwner(
      roomID: roomID, userID: me.id!, on: req.db)
    let payload = try req.content.decode(UpdateRoomPayload.self)

    if let rawName = payload.name {
      let newName = NormalizedIdentity.roomName(rawName)
      guard !newName.isEmpty, newName.count <= 80 else {
        throw ApiError.validation(field: "name", reason: "invalid")
      }
      let newKey = NormalizedIdentity.roomNameKey(newName)
      if newKey != room.nameKey {
        let clash = try await Room.query(on: req.db)
          .filter(\.$nameKey == newKey)
          .filter(\.$id != room.id!)
          .first()
        if clash != nil {
          throw ApiError.conflict(field: "name", reason: "already_taken")
        }
      }
      room.name = newName
      room.nameKey = newKey
    }
    if let rawDesc = payload.description {
      room.roomDescription = rawDesc.isEmpty ? nil : rawDesc
    }
    if let rawVis = payload.visibility {
      guard let vis = RoomVisibility(rawValue: rawVis) else {
        throw ApiError.validation(field: "visibility", reason: "invalid")
      }
      room.visibility = vis
    }
    try await room.save(on: req.db)
    let scope = try await ConversationDispatch.roomMembershipScope(
      roomID: room.id!, on: req.db)
    await ConversationDispatch.publishMembershipEvent(
      event: "room-updated", roomID: room.id!, actingUserID: me.id!,
      to: scope, on: req.application)
    return UpdateRoomResponse(
      roomId: room.id!.uuidString,
      name: room.name,
      description: room.roomDescription ?? "",
      visibility: room.visibility.rawValue
    )
  }

  func delete(_ req: Request) async throws -> HTTPStatus {
    let me = try req.requireUser()
    let roomID = try RoomAccess.requireRoomID(req)
    _ = try await RoomAccess.requireOwner(roomID: roomID, userID: me.id!, on: req.db)
    let store = req.application.attachmentStore
    // Capture recipients BEFORE cascade delete wipes the membership rows.
    let scope = try await ConversationDispatch.roomMembershipScope(
      roomID: roomID, on: req.db)
    try await req.db.transaction { db in
      try await RoomAccess.cascadeDeleteRoom(
        roomID: roomID, attachmentStore: store, on: db)
    }
    await ConversationDispatch.publishMembershipEvent(
      event: "room-deleted", roomID: roomID, actingUserID: me.id!,
      to: scope, on: req.application)
    return .noContent
  }

  func listMembers(_ req: Request) async throws -> MembersResponse {
    let me = try req.requireUser()
    let roomID = try RoomAccess.requireRoomID(req)
    _ = try await RoomAccess.requireMember(roomID: roomID, userID: me.id!, on: req.db)
    let memberships = try await RoomMembership.query(on: req.db)
      .filter(\.$roomID == roomID)
      .all()
    let userIDs = memberships.map { $0.userID }
    let users = try await User.query(on: req.db).filter(\.$id ~~ userIDs).all()
    let byID = Dictionary(uniqueKeysWithValues: users.map { ($0.id!, $0) })
    let presenceService = req.application.presenceService
    var views: [MemberView] = []
    for m in memberships {
      guard let u = byID[m.userID], u.isActive else { continue }
      let presence = await presenceService.presence(for: u.id!)
      views.append(
        MemberView(
          userId: u.id!.uuidString,
          username: u.username,
          role: m.role.rawValue,
          presence: presence.rawValue
        ))
    }
    return MembersResponse(members: views)
  }
}
