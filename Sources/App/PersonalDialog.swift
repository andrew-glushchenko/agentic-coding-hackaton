import Fluent
import Foundation
import SQLKit
import Vapor

final class PersonalDialog: Model, @unchecked Sendable {
  static let schema = "personal_dialogs"

  @ID(key: .id)
  var id: UUID?

  @Field(key: "user_a_id")
  var userAID: UUID

  @Field(key: "user_b_id")
  var userBID: UUID

  @Field(key: "created_at")
  var createdAt: Date

  @Field(key: "frozen")
  var frozen: Bool

  init() {}

  init(
    id: UUID? = nil,
    userAID: UUID,
    userBID: UUID,
    createdAt: Date = Date(),
    frozen: Bool = false
  ) {
    self.id = id
    let ordered = PersonalDialog.orderedPair(userAID, userBID)
    self.userAID = ordered.0
    self.userBID = ordered.1
    self.createdAt = createdAt
    self.frozen = frozen
  }

  struct CreatePersonalDialog: AsyncMigration {
    func prepare(on database: Database) async throws {
      try await database.schema(PersonalDialog.schema)
        .id()
        .field("user_a_id", .uuid, .required, .references(User.schema, "id", onDelete: .cascade))
        .field("user_b_id", .uuid, .required, .references(User.schema, "id", onDelete: .cascade))
        .field("created_at", .datetime, .required)
        .field("frozen", .bool, .required)
        .unique(on: "user_a_id", "user_b_id")
        .ignoreExisting()
        .create()
    }

    func revert(on database: Database) async throws {
      try await database.schema(PersonalDialog.schema).delete()
    }
  }

  static func orderedPair(_ a: UUID, _ b: UUID) -> (UUID, UUID) {
    if a.uuidString < b.uuidString { return (a, b) }
    return (b, a)
  }
}
