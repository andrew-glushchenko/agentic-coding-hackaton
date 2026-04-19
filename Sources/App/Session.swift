import Fluent
import Foundation
import Vapor

final class Session: Model, @unchecked Sendable {
  static let schema = "sessions"

  @ID(key: .id)
  var id: UUID?

  @Field(key: "user_id")
  var userID: UUID

  @Field(key: "user_agent_summary")
  var userAgentSummary: String

  @Field(key: "network_address")
  var networkAddress: String

  @Field(key: "persistent")
  var persistent: Bool

  @Field(key: "created_at")
  var createdAt: Date

  @Field(key: "last_active_at")
  var lastActiveAt: Date

  @OptionalField(key: "revoked_at")
  var revokedAt: Date?

  @Field(key: "session_secret_digest")
  var sessionSecretDigest: String

  init() {}

  init(
    id: UUID? = nil,
    userID: UUID,
    userAgentSummary: String,
    networkAddress: String,
    persistent: Bool,
    createdAt: Date = Date(),
    lastActiveAt: Date? = nil,
    sessionSecretDigest: String
  ) {
    self.id = id
    self.userID = userID
    self.userAgentSummary = userAgentSummary
    self.networkAddress = networkAddress
    self.persistent = persistent
    self.createdAt = createdAt
    self.lastActiveAt = lastActiveAt ?? createdAt
    self.sessionSecretDigest = sessionSecretDigest
  }

  struct CreateSession: AsyncMigration {
    func prepare(on database: Database) async throws {
      try await database.schema(Session.schema)
        .id()
        .field("user_id", .uuid, .required, .references(User.schema, "id", onDelete: .cascade))
        .field("user_agent_summary", .string, .required)
        .field("network_address", .string, .required)
        .field("persistent", .bool, .required)
        .field("created_at", .datetime, .required)
        .field("last_active_at", .datetime, .required)
        .field("revoked_at", .datetime)
        .field("session_secret_digest", .string, .required)
        .unique(on: "session_secret_digest")
        .ignoreExisting()
        .create()
    }

    func revert(on database: Database) async throws {
      try await database.schema(Session.schema).delete()
    }
  }
}

extension Session {
  static let nonPersistentTTLHours: Double = 24
  static let accessTokenTTLMinutes: Double = 15

  var isActive: Bool {
    guard revokedAt == nil else { return false }
    if persistent { return true }
    let cutoff = createdAt.addingTimeInterval(Self.nonPersistentTTLHours * 3600)
    return Date() < cutoff
  }
}
