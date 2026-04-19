import Fluent
import Foundation
import Vapor

final class Attachment: Model, @unchecked Sendable {
  static let schema = "attachments"

  @ID(key: .id)
  var id: UUID?

  @OptionalField(key: "message_id")
  var messageID: UUID?

  @Field(key: "uploader_user_id")
  var uploaderUserID: UUID

  @Field(key: "original_filename")
  var originalFilename: String

  @Field(key: "content_type")
  var contentType: String

  @Field(key: "byte_size")
  var byteSize: Int

  @OptionalField(key: "comment")
  var comment: String?

  @Field(key: "storage_key")
  var storageKey: String

  @Field(key: "uploaded_at")
  var uploadedAt: Date

  init() {}

  init(
    id: UUID? = nil,
    messageID: UUID? = nil,
    uploaderUserID: UUID,
    originalFilename: String,
    contentType: String,
    byteSize: Int,
    comment: String?,
    storageKey: String,
    uploadedAt: Date = Date()
  ) {
    self.id = id
    self.messageID = messageID
    self.uploaderUserID = uploaderUserID
    self.originalFilename = originalFilename
    self.contentType = contentType
    self.byteSize = byteSize
    self.comment = comment
    self.storageKey = storageKey
    self.uploadedAt = uploadedAt
  }

  struct CreateAttachment: AsyncMigration {
    func prepare(on database: Database) async throws {
      try await database.schema(Attachment.schema)
        .id()
        .field("message_id", .uuid)
        .field(
          "uploader_user_id", .uuid, .required,
          .references(User.schema, "id", onDelete: .cascade))
        .field("original_filename", .string, .required)
        .field("content_type", .string, .required)
        .field("byte_size", .int, .required)
        .field("comment", .string)
        .field("storage_key", .string, .required)
        .field("uploaded_at", .datetime, .required)
        .unique(on: "storage_key")
        .ignoreExisting()
        .create()
    }

    func revert(on database: Database) async throws {
      try await database.schema(Attachment.schema).delete()
    }
  }
}
