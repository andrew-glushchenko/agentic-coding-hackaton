import Fluent
import Foundation
import Vapor

struct UserBanController {
  struct BanView: Content {
    let userId: String
    let username: String
    let createdAt: Date
  }

  struct BansResponse: Content {
    let bans: [BanView]
  }

  func listBans(_ req: Request) async throws -> BansResponse {
    let me = try req.requireUser()
    let rows = try await UserBan.query(on: req.db)
      .filter(\.$bannerUserID == me.id!)
      .sort(\.$createdAt, .descending)
      .all()
    let userIDs = rows.map { $0.bannedUserID }
    let users = try await User.query(on: req.db).filter(\.$id ~~ userIDs).all()
    let byID = Dictionary(uniqueKeysWithValues: users.map { ($0.id!, $0) })
    let views = rows.compactMap { row -> BanView? in
      guard let u = byID[row.bannedUserID] else { return nil }
      return BanView(userId: u.id!.uuidString, username: u.username, createdAt: row.createdAt)
    }
    return BansResponse(bans: views)
  }

  struct BanPayload: Content {
    let targetUserId: String
  }

  func banUser(_ req: Request) async throws -> HTTPStatus {
    let me = try req.requireUser()
    let payload = try req.content.decode(BanPayload.self)
    guard let targetID = UUID(uuidString: payload.targetUserId) else {
      throw ApiError.validation(field: "targetUserId", reason: "invalid")
    }
    guard targetID != me.id else {
      throw ApiError.validation(field: "targetUserId", reason: "self")
    }
    guard let _ = try await User.find(targetID, on: req.db) else {
      throw ApiError.notFound()
    }

    try await req.db.transaction { db in
      if try await UserBan.query(on: db)
        .filter(\.$bannerUserID == me.id!)
        .filter(\.$bannedUserID == targetID)
        .first() == nil
      {
        let ban = UserBan(bannerUserID: me.id!, bannedUserID: targetID)
        try await ban.save(on: db)
      }
      try await FriendshipEdge.query(on: db)
        .filter(\.$status ~~ [.pending, .accepted])
        .filter(\.$requesterUserID ~~ [me.id!, targetID])
        .filter(\.$addresseeUserID ~~ [me.id!, targetID])
        .delete()

      if let dialog = try await PersonalDialog.find(between: me.id!, and: targetID, on: db) {
        dialog.frozen = true
        try await dialog.save(on: db)
      }
    }
    await ConversationDispatch.publishFriendshipEvent(
      "user-banned", between: me.id!, and: targetID, on: req)
    return .noContent
  }

  func unbanUser(_ req: Request) async throws -> HTTPStatus {
    let me = try req.requireUser()
    guard let raw = req.parameters.get("userId"),
      let targetID = UUID(uuidString: raw)
    else {
      throw ApiError.validation(field: "userId", reason: "invalid")
    }
    try await req.db.transaction { db in
      if let ban = try await UserBan.query(on: db)
        .filter(\.$bannerUserID == me.id!)
        .filter(\.$bannedUserID == targetID)
        .first()
      {
        try await ban.delete(on: db)
      }
      let reverseBan =
        try await UserBan.query(on: db)
        .filter(\.$bannerUserID == targetID)
        .filter(\.$bannedUserID == me.id!)
        .first()
      if reverseBan == nil,
        let dialog = try await PersonalDialog.find(between: me.id!, and: targetID, on: db)
      {
        dialog.frozen = false
        try await dialog.save(on: db)
      }
    }
    await ConversationDispatch.publishFriendshipEvent(
      "user-unbanned", between: me.id!, and: targetID, on: req)
    return .noContent
  }
}

extension UserBan {
  static func exists(banner: UUID, banned: UUID, on db: any Database) async throws -> Bool {
    try await UserBan.query(on: db)
      .filter(\.$bannerUserID == banner)
      .filter(\.$bannedUserID == banned)
      .first() != nil
  }

  static func eitherDirectionExists(
    _ a: UUID, _ b: UUID, on db: any Database
  ) async throws -> Bool {
    if try await exists(banner: a, banned: b, on: db) { return true }
    return try await exists(banner: b, banned: a, on: db)
  }
}
