import Fluent
import Foundation
import SQLKit
import Vapor

enum RoomVisibility: String, Codable, Sendable {
  case `public`
  case `private`
}

final class Room: Model, @unchecked Sendable {
  static let schema = "rooms"

  @ID(key: .id)
  var id: UUID?

  @Field(key: "name")
  var name: String

  @Field(key: "name_key")
  var nameKey: String

  @OptionalField(key: "description")
  var roomDescription: String?

  @Enum(key: "visibility")
  var visibility: RoomVisibility

  @Field(key: "owner_user_id")
  var ownerUserID: UUID

  @Field(key: "created_at")
  var createdAt: Date

  init() {}

  init(
    id: UUID? = nil,
    name: String,
    description: String?,
    visibility: RoomVisibility,
    ownerUserID: UUID,
    createdAt: Date = Date()
  ) {
    self.id = id
    self.name = name
    self.nameKey = NormalizedIdentity.roomNameKey(name)
    self.roomDescription = description
    self.visibility = visibility
    self.ownerUserID = ownerUserID
    self.createdAt = createdAt
  }

  struct CreateRoom: AsyncMigration {
    func prepare(on database: Database) async throws {
      let visibilityEnum = try await database.enum("room_visibility")
        .case("public").case("private").create()
      try await database.schema(Room.schema)
        .id()
        .field("name", .string, .required)
        .field("name_key", .string, .required)
        .field("description", .string)
        .field("visibility", visibilityEnum, .required)
        .field("owner_user_id", .uuid, .required, .references(User.schema, "id", onDelete: .cascade))
        .field("created_at", .datetime, .required)
        .unique(on: "name_key")
        .ignoreExisting()
        .create()
    }

    func revert(on database: Database) async throws {
      try await database.schema(Room.schema).delete()
      try await database.enum("room_visibility").delete()
    }
  }
}
