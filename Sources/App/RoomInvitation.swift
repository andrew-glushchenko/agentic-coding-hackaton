import Fluent
import Foundation
import SQLKit
import Vapor

enum RoomInvitationStatus: String, Codable, Sendable {
  case pending
  case accepted
  case declined
  case revoked
}

final class RoomInvitation: Model, @unchecked Sendable {
  static let schema = "room_invitations"

  @ID(key: .id)
  var id: UUID?

  @Field(key: "room_id")
  var roomID: UUID

  @Field(key: "inviter_user_id")
  var inviterUserID: UUID

  @Field(key: "invitee_user_id")
  var inviteeUserID: UUID

  @Enum(key: "status")
  var status: RoomInvitationStatus

  @Field(key: "created_at")
  var createdAt: Date

  @OptionalField(key: "resolved_at")
  var resolvedAt: Date?

  init() {}

  init(
    id: UUID? = nil,
    roomID: UUID,
    inviterUserID: UUID,
    inviteeUserID: UUID,
    status: RoomInvitationStatus = .pending,
    createdAt: Date = Date(),
    resolvedAt: Date? = nil
  ) {
    self.id = id
    self.roomID = roomID
    self.inviterUserID = inviterUserID
    self.inviteeUserID = inviteeUserID
    self.status = status
    self.createdAt = createdAt
    self.resolvedAt = resolvedAt
  }

  struct CreateRoomInvitation: AsyncMigration {
    func prepare(on database: Database) async throws {
      let statusEnum = try await database.enum("room_invitation_status")
        .case("pending").case("accepted").case("declined").case("revoked")
        .create()
      try await database.schema(RoomInvitation.schema)
        .id()
        .field("room_id", .uuid, .required, .references(Room.schema, "id", onDelete: .cascade))
        .field(
          "inviter_user_id", .uuid, .required,
          .references(User.schema, "id", onDelete: .cascade))
        .field(
          "invitee_user_id", .uuid, .required,
          .references(User.schema, "id", onDelete: .cascade))
        .field("status", statusEnum, .required)
        .field("created_at", .datetime, .required)
        .field("resolved_at", .datetime)
        .ignoreExisting()
        .create()
      if let sql = database as? any SQLDatabase {
        try await sql.raw(
          """
          CREATE UNIQUE INDEX IF NOT EXISTS room_invitations_pending_unique
          ON room_invitations (room_id, invitee_user_id)
          WHERE status = 'pending'
          """
        ).run()
      }
    }

    func revert(on database: Database) async throws {
      if let sql = database as? any SQLDatabase {
        try await sql.raw("DROP INDEX IF EXISTS room_invitations_pending_unique").run()
      }
      try await database.schema(RoomInvitation.schema).delete()
      try await database.enum("room_invitation_status").delete()
    }
  }
}
