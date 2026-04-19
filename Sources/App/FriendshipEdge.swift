import Fluent
import Foundation
import SQLKit
import Vapor

enum FriendshipStatus: String, Codable, Sendable {
  case pending
  case accepted
  case declined
  case cancelled
}

final class FriendshipEdge: Model, @unchecked Sendable {
  static let schema = "friendship_edges"

  @ID(key: .id)
  var id: UUID?

  @Field(key: "requester_user_id")
  var requesterUserID: UUID

  @Field(key: "addressee_user_id")
  var addresseeUserID: UUID

  @Enum(key: "status")
  var status: FriendshipStatus

  @OptionalField(key: "request_note")
  var requestNote: String?

  @Field(key: "created_at")
  var createdAt: Date

  @OptionalField(key: "decided_at")
  var decidedAt: Date?

  init() {}

  init(
    id: UUID? = nil,
    requesterUserID: UUID,
    addresseeUserID: UUID,
    status: FriendshipStatus = .pending,
    requestNote: String? = nil,
    createdAt: Date = Date(),
    decidedAt: Date? = nil
  ) {
    self.id = id
    self.requesterUserID = requesterUserID
    self.addresseeUserID = addresseeUserID
    self.status = status
    self.requestNote = requestNote
    self.createdAt = createdAt
    self.decidedAt = decidedAt
  }

  struct CreateFriendshipEdge: AsyncMigration {
    func prepare(on database: Database) async throws {
      let statusEnum = try await database.enum("friendship_status")
        .case("pending").case("accepted").case("declined").case("cancelled").create()
      try await database.schema(FriendshipEdge.schema)
        .id()
        .field("requester_user_id", .uuid, .required, .references(User.schema, "id", onDelete: .cascade))
        .field("addressee_user_id", .uuid, .required, .references(User.schema, "id", onDelete: .cascade))
        .field("status", statusEnum, .required)
        .field("request_note", .string)
        .field("created_at", .datetime, .required)
        .field("decided_at", .datetime)
        .ignoreExisting()
        .create()
      if let sql = database as? any SQLDatabase {
        try await sql.raw(
          """
          CREATE UNIQUE INDEX IF NOT EXISTS friendship_edges_active_pair_idx
            ON friendship_edges (LEAST(requester_user_id, addressee_user_id),
                                 GREATEST(requester_user_id, addressee_user_id))
            WHERE status IN ('pending', 'accepted')
          """
        ).run()
      }
    }

    func revert(on database: Database) async throws {
      try await database.schema(FriendshipEdge.schema).delete()
      try await database.enum("friendship_status").delete()
    }
  }
}
