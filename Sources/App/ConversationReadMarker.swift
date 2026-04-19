import Fluent
import Foundation
import Vapor

final class ConversationReadMarker: Model, @unchecked Sendable {
  static let schema = "conversation_read_markers"

  @ID(key: .id)
  var id: UUID?

  @Field(key: "user_id")
  var userID: UUID

  @Enum(key: "conversation_kind")
  var conversationKind: ConversationKind

  @Field(key: "conversation_id")
  var conversationID: UUID

  @OptionalField(key: "last_read_message_id")
  var lastReadMessageID: UUID?

  @Field(key: "last_read_at")
  var lastReadAt: Date

  init() {}

  init(
    id: UUID? = nil,
    userID: UUID,
    conversationKind: ConversationKind,
    conversationID: UUID,
    lastReadMessageID: UUID? = nil,
    lastReadAt: Date = Date()
  ) {
    self.id = id
    self.userID = userID
    self.conversationKind = conversationKind
    self.conversationID = conversationID
    self.lastReadMessageID = lastReadMessageID
    self.lastReadAt = lastReadAt
  }

  struct CreateConversationReadMarker: AsyncMigration {
    func prepare(on database: Database) async throws {
      try await database.schema(ConversationReadMarker.schema)
        .id()
        .field(
          "user_id", .uuid, .required,
          .references(User.schema, "id", onDelete: .cascade))
        .field("conversation_kind", .string, .required)
        .field("conversation_id", .uuid, .required)
        .field("last_read_message_id", .uuid)
        .field("last_read_at", .datetime, .required)
        .unique(on: "user_id", "conversation_kind", "conversation_id")
        .ignoreExisting()
        .create()
    }

    func revert(on database: Database) async throws {
      try await database.schema(ConversationReadMarker.schema).delete()
    }
  }
}
