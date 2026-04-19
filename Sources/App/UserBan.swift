import Fluent
import Foundation
import Vapor

final class UserBan: Model, @unchecked Sendable {
  static let schema = "user_bans"

  @ID(key: .id)
  var id: UUID?

  @Field(key: "banner_user_id")
  var bannerUserID: UUID

  @Field(key: "banned_user_id")
  var bannedUserID: UUID

  @Field(key: "created_at")
  var createdAt: Date

  init() {}

  init(
    id: UUID? = nil,
    bannerUserID: UUID,
    bannedUserID: UUID,
    createdAt: Date = Date()
  ) {
    self.id = id
    self.bannerUserID = bannerUserID
    self.bannedUserID = bannedUserID
    self.createdAt = createdAt
  }

  struct CreateUserBan: AsyncMigration {
    func prepare(on database: Database) async throws {
      try await database.schema(UserBan.schema)
        .id()
        .field("banner_user_id", .uuid, .required, .references(User.schema, "id", onDelete: .cascade))
        .field("banned_user_id", .uuid, .required, .references(User.schema, "id", onDelete: .cascade))
        .field("created_at", .datetime, .required)
        .unique(on: "banner_user_id", "banned_user_id")
        .ignoreExisting()
        .create()
    }

    func revert(on database: Database) async throws {
      try await database.schema(UserBan.schema).delete()
    }
  }
}
