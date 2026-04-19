import Fluent
import Foundation
import Vapor

/// ENT-3: one open application tab. Drives FR-16..FR-19 presence.
/// A tab is "open" while `closedAt == nil`; `lastActivityAt` is bumped
/// by WS-6 `client-activity` or EP-52 `/me/activity` (FR-17).
final class PresenceTab: Model, @unchecked Sendable {
  static let schema = "presence_tabs"

  @ID(key: .id)
  var id: UUID?

  @Field(key: "session_id")
  var sessionID: UUID

  @Field(key: "user_id")
  var userID: UUID

  @Field(key: "opened_at")
  var openedAt: Date

  @Field(key: "last_activity_at")
  var lastActivityAt: Date

  @OptionalField(key: "closed_at")
  var closedAt: Date?

  init() {}

  init(
    id: UUID? = nil,
    sessionID: UUID,
    userID: UUID,
    openedAt: Date = Date(),
    lastActivityAt: Date? = nil,
    closedAt: Date? = nil
  ) {
    self.id = id
    self.sessionID = sessionID
    self.userID = userID
    self.openedAt = openedAt
    self.lastActivityAt = lastActivityAt ?? openedAt
    self.closedAt = closedAt
  }

  struct CreatePresenceTab: AsyncMigration {
    func prepare(on database: Database) async throws {
      try await database.schema(PresenceTab.schema)
        .id()
        .field("session_id", .uuid, .required, .references(Session.schema, "id", onDelete: .cascade))
        .field("user_id", .uuid, .required, .references(User.schema, "id", onDelete: .cascade))
        .field("opened_at", .datetime, .required)
        .field("last_activity_at", .datetime, .required)
        .field("closed_at", .datetime)
        .ignoreExisting()
        .create()
    }

    func revert(on database: Database) async throws {
      try await database.schema(PresenceTab.schema).delete()
    }
  }
}
