import Fluent
import Foundation
import Vapor

enum RoomRole: String, Codable, Sendable {
  case owner
  case admin
  case member
}

final class RoomMembership: Model, @unchecked Sendable {
  static let schema = "room_memberships"

  @ID(key: .id)
  var id: UUID?

  @Field(key: "room_id")
  var roomID: UUID

  @Field(key: "user_id")
  var userID: UUID

  @Enum(key: "role")
  var role: RoomRole

  @Field(key: "joined_at")
  var joinedAt: Date

  init() {}

  init(
    id: UUID? = nil,
    roomID: UUID,
    userID: UUID,
    role: RoomRole,
    joinedAt: Date = Date()
  ) {
    self.id = id
    self.roomID = roomID
    self.userID = userID
    self.role = role
    self.joinedAt = joinedAt
  }

  struct CreateRoomMembership: AsyncMigration {
    func prepare(on database: Database) async throws {
      let roleEnum = try await database.enum("room_role")
        .case("owner").case("admin").case("member").create()
      try await database.schema(RoomMembership.schema)
        .id()
        .field("room_id", .uuid, .required, .references(Room.schema, "id", onDelete: .cascade))
        .field("user_id", .uuid, .required, .references(User.schema, "id", onDelete: .cascade))
        .field("role", roleEnum, .required)
        .field("joined_at", .datetime, .required)
        .unique(on: "room_id", "user_id")
        .ignoreExisting()
        .create()
    }

    func revert(on database: Database) async throws {
      try await database.schema(RoomMembership.schema).delete()
      try await database.enum("room_role").delete()
    }
  }
}
