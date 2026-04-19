import Fluent
import Foundation
import Vapor

final class RoomBan: Model, @unchecked Sendable {
  static let schema = "room_bans"

  @ID(key: .id)
  var id: UUID?

  @Field(key: "room_id")
  var roomID: UUID

  @Field(key: "banned_user_id")
  var bannedUserID: UUID

  @Field(key: "banned_by_user_id")
  var bannedByUserID: UUID

  @Field(key: "created_at")
  var createdAt: Date

  init() {}

  init(
    id: UUID? = nil,
    roomID: UUID,
    bannedUserID: UUID,
    bannedByUserID: UUID,
    createdAt: Date = Date()
  ) {
    self.id = id
    self.roomID = roomID
    self.bannedUserID = bannedUserID
    self.bannedByUserID = bannedByUserID
    self.createdAt = createdAt
  }

  struct CreateRoomBan: AsyncMigration {
    func prepare(on database: Database) async throws {
      try await database.schema(RoomBan.schema)
        .id()
        .field("room_id", .uuid, .required, .references(Room.schema, "id", onDelete: .cascade))
        .field(
          "banned_user_id", .uuid, .required, .references(User.schema, "id", onDelete: .cascade)
        )
        .field(
          "banned_by_user_id", .uuid, .required,
          .references(User.schema, "id", onDelete: .cascade)
        )
        .field("created_at", .datetime, .required)
        .unique(on: "room_id", "banned_user_id")
        .ignoreExisting()
        .create()
    }

    func revert(on database: Database) async throws {
      try await database.schema(RoomBan.schema).delete()
    }
  }
}
