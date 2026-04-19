import Fluent
import Foundation
import SQLKit
import Vapor

final class User: Model, @unchecked Sendable {
  static let schema = "users"

  @ID(key: .id)
  var id: UUID?

  @Field(key: "email")
  var email: String

  @Field(key: "email_key")
  var emailKey: String

  @Field(key: "username")
  var username: String

  @Field(key: "username_key")
  var usernameKey: String

  @Field(key: "password_digest")
  var passwordDigest: String

  @Field(key: "created_at")
  var createdAt: Date

  @OptionalField(key: "deleted_at")
  var deletedAt: Date?

  init() {}

  init(
    id: UUID? = nil,
    email: String,
    username: String,
    passwordDigest: String,
    createdAt: Date = Date(),
    deletedAt: Date? = nil
  ) {
    self.id = id
    self.email = email
    self.emailKey = NormalizedIdentity.email(email)
    self.username = username
    self.usernameKey = NormalizedIdentity.usernameKey(username)
    self.passwordDigest = passwordDigest
    self.createdAt = createdAt
    self.deletedAt = deletedAt
  }

  struct CreateUser: AsyncMigration {
    func prepare(on database: Database) async throws {
      try await database.schema(User.schema)
        .id()
        .field("email", .string, .required)
        .field("email_key", .string, .required)
        .field("username", .string, .required)
        .field("username_key", .string, .required)
        .field("password_digest", .string, .required)
        .field("created_at", .datetime, .required)
        .field("deleted_at", .datetime)
        .unique(on: "email_key")
        .unique(on: "username_key")
        .ignoreExisting()
        .create()
    }

    func revert(on database: Database) async throws {
      try await database.schema(User.schema).delete()
    }
  }
}

extension User {
  var isActive: Bool { deletedAt == nil }
}
