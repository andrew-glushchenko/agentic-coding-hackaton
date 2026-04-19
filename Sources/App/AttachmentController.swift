import Fluent
import Foundation
import Vapor

struct AttachmentController {
  struct UploadPayload: Content {
    let file: File
    let comment: String?
  }

  struct UploadResponse: Content {
    let attachmentId: String
    let originalFilename: String
    let byteSize: Int
    let contentType: String
  }

  func upload(_ req: Request) async throws -> Response {
    let me = try req.requireUser()
    let payload = try req.content.decode(UploadPayload.self)
    let buffer = payload.file.data
    let bytes = Data(buffer: buffer)
    let byteSize = bytes.count

    guard byteSize > 0 else {
      throw ApiError.validation(field: "file", reason: "empty")
    }
    guard byteSize <= AttachmentStore.maxBytes else {
      throw ApiError.payloadTooLarge(reason: "attachment_too_large")
    }

    let declaredType = payload.file.contentType?.serialize() ?? "application/octet-stream"
    let firstBytes = bytes.prefix(16)
    let isImage = AttachmentStore.isImageContent(
      contentType: declaredType, firstBytes: Data(firstBytes))
    if isImage, byteSize > AttachmentStore.maxImageBytes {
      throw ApiError.payloadTooLarge(reason: "image_too_large")
    }

    let id = UUID()
    let storageKey = id.uuidString
    try req.application.attachmentStore.put(bytes, storageKey: storageKey)

    let filename = AttachmentStore.sanitizeFilename(payload.file.filename)
    let attachment = Attachment(
      id: id,
      messageID: nil,
      uploaderUserID: me.id!,
      originalFilename: filename,
      contentType: declaredType,
      byteSize: byteSize,
      comment: payload.comment?.isEmpty == true ? nil : payload.comment,
      storageKey: storageKey
    )
    try await attachment.save(on: req.db)

    let res = Response(status: .created)
    try res.content.encode(
      UploadResponse(
        attachmentId: id.uuidString,
        originalFilename: filename,
        byteSize: byteSize,
        contentType: declaredType
      ))
    return res
  }

  func download(_ req: Request) async throws -> Response {
    let me = try req.requireUser()
    guard let raw = req.parameters.get("attachmentId"),
      let id = UUID(uuidString: raw)
    else {
      throw ApiError.validation(field: "attachmentId", reason: "invalid")
    }
    guard let attachment = try await Attachment.find(id, on: req.db) else {
      throw ApiError.notFound()
    }

    if let messageID = attachment.messageID {
      guard let message = try await Message.find(messageID, on: req.db) else {
        throw ApiError.notFound()
      }
      switch message.conversationKind {
      case .room:
        let membership = try await RoomMembership.query(on: req.db)
          .filter(\.$roomID == message.conversationID)
          .filter(\.$userID == me.id!)
          .first()
        guard membership != nil else {
          throw ApiError.forbidden(reason: "not_a_member")
        }
      case .dialog:
        guard let dialog = try await PersonalDialog.find(message.conversationID, on: req.db),
          dialog.userAID == me.id! || dialog.userBID == me.id!
        else {
          throw ApiError.forbidden(reason: "not_a_participant")
        }
      }
    } else if attachment.uploaderUserID != me.id! {
      throw ApiError.forbidden(reason: "not_uploader")
    }

    let bytes = try req.application.attachmentStore.get(storageKey: attachment.storageKey)
    var headers = HTTPHeaders()
    headers.add(name: .contentType, value: attachment.contentType)
    let filename = attachment.originalFilename.replacingOccurrences(of: "\"", with: "_")
    headers.add(
      name: .contentDisposition, value: "attachment; filename=\"\(filename)\"")
    headers.add(name: .contentLength, value: String(bytes.count))
    return Response(status: .ok, headers: headers, body: .init(data: bytes))
  }
}
