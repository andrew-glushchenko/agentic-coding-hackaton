import Fluent
import Foundation
import SQLKit
import Vapor

final class PasswordResetCredential: Model, @unchecked Sendable {
  static let schema = "password_reset_credentials"

  @ID(key: .id)
  var id: UUID?

  @Field(key: "user_id")
  var userID: UUID

  @Field(key: "credential_digest")
  var credentialDigest: String

  @Field(key: "created_at")
  var createdAt: Date

  @Field(key: "expires_at")
  var expiresAt: Date

  @OptionalField(key: "used_at")
  var usedAt: Date?

  init() {}

  init(
    id: UUID? = nil,
    userID: UUID,
    credentialDigest: String,
    createdAt: Date = Date(),
    expiresAt: Date,
    usedAt: Date? = nil
  ) {
    self.id = id
    self.userID = userID
    self.credentialDigest = credentialDigest
    self.createdAt = createdAt
    self.expiresAt = expiresAt
    self.usedAt = usedAt
  }

  var isUsable: Bool {
    guard usedAt == nil else { return false }
    return Date() < expiresAt
  }

  struct CreatePasswordResetCredential: AsyncMigration {
    func prepare(on database: Database) async throws {
      try await database.schema(PasswordResetCredential.schema)
        .id()
        .field("user_id", .uuid, .required, .references(User.schema, "id", onDelete: .cascade))
        .field("credential_digest", .string, .required)
        .field("created_at", .datetime, .required)
        .field("expires_at", .datetime, .required)
        .field("used_at", .datetime)
        .unique(on: "credential_digest")
        .ignoreExisting()
        .create()
      if let sql = database as? any SQLDatabase {
        try await sql.raw(
          """
          CREATE INDEX IF NOT EXISTS password_reset_credentials_expires_at_idx
            ON password_reset_credentials (expires_at)
          """
        ).run()
      }
    }

    func revert(on database: Database) async throws {
      try await database.schema(PasswordResetCredential.schema).delete()
    }
  }
}
