import Fluent
import Foundation
import Vapor

struct RoomMembershipController {
  private func targetUserID(_ req: Request) throws -> UUID {
    guard let raw = req.parameters.get("userId"),
      let id = UUID(uuidString: raw)
    else {
      throw ApiError.validation(field: "userId", reason: "invalid")
    }
    return id
  }

  func grantAdmin(_ req: Request) async throws -> HTTPStatus {
    let me = try req.requireUser()
    let roomID = try RoomAccess.requireRoomID(req)
    let targetID = try targetUserID(req)
    _ = try await RoomAccess.requireAdmin(roomID: roomID, userID: me.id!, on: req.db)

    guard
      let targetMembership = try await RoomMembership.query(on: req.db)
        .filter(\.$roomID == roomID)
        .filter(\.$userID == targetID)
        .first()
    else {
      throw ApiError.notFound()
    }
    if targetMembership.role == .owner || targetMembership.role == .admin {
      return .noContent
    }
    targetMembership.role = .admin
    try await targetMembership.save(on: req.db)
    let scope = try await ConversationDispatch.roomMembershipScope(
      roomID: roomID, on: req.db)
    await ConversationDispatch.publishMembershipEvent(
      event: "admin-granted", roomID: roomID, affectedUserID: targetID,
      actingUserID: me.id!, to: scope, on: req.application)
    return .noContent
  }

  func revokeAdmin(_ req: Request) async throws -> HTTPStatus {
    let me = try req.requireUser()
    let roomID = try RoomAccess.requireRoomID(req)
    let targetID = try targetUserID(req)
    _ = try await RoomAccess.requireAdmin(roomID: roomID, userID: me.id!, on: req.db)

    guard
      let targetMembership = try await RoomMembership.query(on: req.db)
        .filter(\.$roomID == roomID)
        .filter(\.$userID == targetID)
        .first()
    else {
      throw ApiError.notFound()
    }
    if targetMembership.role == .owner {
      throw ApiError.forbidden(reason: "cannot_demote_owner")
    }
    if targetMembership.role != .admin {
      return .noContent
    }
    targetMembership.role = .member
    try await targetMembership.save(on: req.db)
    let scope = try await ConversationDispatch.roomMembershipScope(
      roomID: roomID, on: req.db)
    await ConversationDispatch.publishMembershipEvent(
      event: "admin-revoked", roomID: roomID, affectedUserID: targetID,
      actingUserID: me.id!, to: scope, on: req.application)
    return .noContent
  }

  func removeAndBan(_ req: Request) async throws -> HTTPStatus {
    let me = try req.requireUser()
    let roomID = try RoomAccess.requireRoomID(req)
    let targetID = try targetUserID(req)
    let (_, callerMembership) = try await RoomAccess.requireAdmin(
      roomID: roomID, userID: me.id!, on: req.db)

    if targetID == me.id! {
      throw ApiError.forbidden(reason: "cannot_target_self")
    }

    let targetMembership = try await RoomMembership.query(on: req.db)
      .filter(\.$roomID == roomID)
      .filter(\.$userID == targetID)
      .first()

    if let target = targetMembership {
      if target.role == .owner {
        throw ApiError.forbidden(reason: "cannot_remove_owner")
      }
      if target.role == .admin && callerMembership.role != .owner {
        throw ApiError.forbidden(reason: "only_owner_can_remove_admin")
      }
    }

    try await req.db.transaction { db in
      if let target = targetMembership {
        try await target.delete(on: db)
      }
      let existingBan = try await RoomBan.query(on: db)
        .filter(\.$roomID == roomID)
        .filter(\.$bannedUserID == targetID)
        .first()
      if existingBan == nil {
        let ban = RoomBan(roomID: roomID, bannedUserID: targetID, bannedByUserID: me.id!)
        try await ban.save(on: db)
      }
    }
    let scope = try await ConversationDispatch.roomMembershipScope(
      roomID: roomID, includeUser: targetID, on: req.db)
    await ConversationDispatch.publishMembershipEvent(
      event: "banned", roomID: roomID, affectedUserID: targetID,
      actingUserID: me.id!, to: scope, on: req.application)
    return .noContent
  }

  struct BanView: Content {
    let userId: String
    let username: String
    let bannedByUserId: String
    let createdAt: Date
  }

  struct BansResponse: Content {
    let bans: [BanView]
  }

  func listBans(_ req: Request) async throws -> BansResponse {
    let me = try req.requireUser()
    let roomID = try RoomAccess.requireRoomID(req)
    _ = try await RoomAccess.requireAdmin(roomID: roomID, userID: me.id!, on: req.db)

    let bans = try await RoomBan.query(on: req.db)
      .filter(\.$roomID == roomID)
      .sort(\.$createdAt, .descending)
      .all()
    let userIDs = Set(bans.map { $0.bannedUserID })
    let users = try await User.query(on: req.db).filter(\.$id ~~ userIDs).all()
    let byID = Dictionary(uniqueKeysWithValues: users.map { ($0.id!, $0) })
    let views = bans.map { ban in
      BanView(
        userId: ban.bannedUserID.uuidString,
        username: byID[ban.bannedUserID]?.username ?? "",
        bannedByUserId: ban.bannedByUserID.uuidString,
        createdAt: ban.createdAt
      )
    }
    return BansResponse(bans: views)
  }

  func liftBan(_ req: Request) async throws -> HTTPStatus {
    let me = try req.requireUser()
    let roomID = try RoomAccess.requireRoomID(req)
    let targetID = try targetUserID(req)
    _ = try await RoomAccess.requireAdmin(roomID: roomID, userID: me.id!, on: req.db)

    try await RoomBan.query(on: req.db)
      .filter(\.$roomID == roomID)
      .filter(\.$bannedUserID == targetID)
      .delete()
    let scope = try await ConversationDispatch.roomMembershipScope(
      roomID: roomID, includeUser: targetID, on: req.db)
    await ConversationDispatch.publishMembershipEvent(
      event: "unbanned", roomID: roomID, affectedUserID: targetID,
      actingUserID: me.id!, to: scope, on: req.application)
    return .noContent
  }
}
