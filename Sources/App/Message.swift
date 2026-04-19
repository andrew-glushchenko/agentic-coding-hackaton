import Fluent
import Foundation
import SQLKit
import Vapor

final class Message: Model, @unchecked Sendable {
  static let schema = "messages"

  @ID(key: .id)
  var id: UUID?

  @Enum(key: "conversation_kind")
  var conversationKind: ConversationKind

  @Field(key: "conversation_id")
  var conversationID: UUID

  @Field(key: "author_user_id")
  var authorUserID: UUID

  @Field(key: "body_text")
  var bodyText: String

  @OptionalField(key: "reply_to_message_id")
  var replyToMessageID: UUID?

  @Field(key: "created_at")
  var createdAt: Date

  @OptionalField(key: "edited_at")
  var editedAt: Date?

  @OptionalField(key: "deleted_at")
  var deletedAt: Date?

  init() {}

  init(
    id: UUID? = nil,
    conversationKind: ConversationKind,
    conversationID: UUID,
    authorUserID: UUID,
    bodyText: String,
    replyToMessageID: UUID? = nil,
    createdAt: Date = Date(),
    editedAt: Date? = nil,
    deletedAt: Date? = nil
  ) {
    self.id = id
    self.conversationKind = conversationKind
    self.conversationID = conversationID
    self.authorUserID = authorUserID
    self.bodyText = bodyText
    self.replyToMessageID = replyToMessageID
    self.createdAt = createdAt
    self.editedAt = editedAt
    self.deletedAt = deletedAt
  }

  struct CreateMessage: AsyncMigration {
    func prepare(on database: Database) async throws {
      let kindEnum = try await database.enum("conversation_kind_enum")
        .case("room").case("dialog").create()
      try await database.schema(Message.schema)
        .id()
        .field("conversation_kind", kindEnum, .required)
        .field("conversation_id", .uuid, .required)
        .field(
          "author_user_id", .uuid, .required,
          .references(User.schema, "id", onDelete: .cascade))
        .field("body_text", .string, .required)
        .field("reply_to_message_id", .uuid)
        .field("created_at", .datetime, .required)
        .field("edited_at", .datetime)
        .field("deleted_at", .datetime)
        .ignoreExisting()
        .create()
      if let sql = database as? any SQLDatabase {
        try await sql.raw(
          """
          CREATE INDEX IF NOT EXISTS messages_conversation_created_idx
          ON messages (conversation_kind, conversation_id, created_at DESC, id DESC)
          """
        ).run()
      }
    }

    func revert(on database: Database) async throws {
      if let sql = database as? any SQLDatabase {
        try await sql.raw("DROP INDEX IF EXISTS messages_conversation_created_idx").run()
      }
      try await database.schema(Message.schema).delete()
      try await database.enum("conversation_kind_enum").delete()
    }
  }
}
