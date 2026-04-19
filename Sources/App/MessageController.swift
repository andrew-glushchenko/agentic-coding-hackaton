import Fluent
import Foundation
import Vapor

struct MessageController {
  struct AttachmentView: Content {
    let attachmentId: String
    let originalFilename: String
    let contentType: String
    let byteSize: Int
    let comment: String?
  }

  struct MessageView: Content {
    let messageId: String
    let authorUserId: String
    let authorUsername: String
    let body: String
    let createdAt: Date
    let editedAt: Date?
    let deletedAt: Date?
    let replyToMessageId: String?
    let attachments: [AttachmentView]
  }

  struct MessagesResponse: Content {
    let messages: [MessageView]
    let nextCursor: String?
  }

  struct PostMessagePayload: Content {
    let body: String
    let replyToMessageId: String?
    let attachmentIds: [String]?
  }

  struct PostMessageResponse: Content {
    let messageId: String
    let createdAt: Date
  }

  struct EditPayload: Content {
    let body: String
  }

  struct EditResponse: Content {
    let messageId: String
    let editedAt: Date
  }

  // MARK: - Room messages

  func listRoomMessages(_ req: Request) async throws -> MessagesResponse {
    let me = try req.requireUser()
    let roomID = try RoomAccess.requireRoomID(req)
    _ = try await RoomAccess.requireMember(roomID: roomID, userID: me.id!, on: req.db)
    return try await listMessages(req, kind: .room, conversationID: roomID)
  }

  func postRoomMessage(_ req: Request) async throws -> Response {
    let me = try req.requireUser()
    let roomID = try RoomAccess.requireRoomID(req)
    _ = try await RoomAccess.requireMember(roomID: roomID, userID: me.id!, on: req.db)
    return try await postMessage(
      req, kind: .room, conversationID: roomID, authorID: me.id!)
  }

  // MARK: - Dialog messages

  func listDialogMessages(_ req: Request) async throws -> MessagesResponse {
    let me = try req.requireUser()
    let dialog = try await requireDialog(req, me: me.id!)
    return try await listMessages(req, kind: .dialog, conversationID: dialog.id!)
  }

  func postDialogMessage(_ req: Request) async throws -> Response {
    let me = try req.requireUser()
    let dialog = try await requireDialog(req, me: me.id!)
    if dialog.frozen {
      throw ApiError.forbidden(reason: "dialog_frozen")
    }
    let peerID = dialog.peerID(for: me.id!)
    let areFriends = try await FriendshipEdge.areMutualFriends(me.id!, peerID, on: req.db)
    let banned = try await UserBan.eitherDirectionExists(me.id!, peerID, on: req.db)
    guard areFriends, !banned else {
      throw ApiError.forbidden(reason: "not_mutual_friends")
    }
    return try await postMessage(
      req, kind: .dialog, conversationID: dialog.id!, authorID: me.id!)
  }

  private func requireDialog(_ req: Request, me: UUID) async throws -> PersonalDialog {
    guard let raw = req.parameters.get("dialogId"),
      let id = UUID(uuidString: raw)
    else {
      throw ApiError.validation(field: "dialogId", reason: "invalid")
    }
    guard let dialog = try await PersonalDialog.find(id, on: req.db) else {
      throw ApiError.notFound()
    }
    guard dialog.userAID == me || dialog.userBID == me else {
      throw ApiError.notFound()
    }
    return dialog
  }

  // MARK: - Shared post / list

  private func postMessage(
    _ req: Request, kind: ConversationKind, conversationID: UUID, authorID: UUID
  ) async throws -> Response {
    let payload = try req.content.decode(PostMessagePayload.self)
    let body = payload.body
    let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
    let bytes = body.utf8.count
    let attachmentCount = payload.attachmentIds?.count ?? 0
    if trimmed.isEmpty && attachmentCount == 0 {
      throw ApiError.validation(field: "body", reason: "empty")
    }
    if bytes > 3072 {
      throw ApiError.unprocessable(reason: "body_too_long")
    }

    var replyID: UUID? = nil
    if let rawReply = payload.replyToMessageId, !rawReply.isEmpty {
      guard let parsed = UUID(uuidString: rawReply) else {
        throw ApiError.validation(field: "replyToMessageId", reason: "invalid")
      }
      guard let target = try await Message.find(parsed, on: req.db) else {
        throw ApiError.validation(field: "replyToMessageId", reason: "not_found")
      }
      guard
        target.conversationKind == kind,
        target.conversationID == conversationID
      else {
        throw ApiError.validation(field: "replyToMessageId", reason: "wrong_conversation")
      }
      replyID = parsed
    }

    let attachmentUUIDs: [UUID]
    if let ids = payload.attachmentIds, !ids.isEmpty {
      var parsedIDs: [UUID] = []
      for raw in ids {
        guard let parsed = UUID(uuidString: raw) else {
          throw ApiError.validation(field: "attachmentIds", reason: "invalid")
        }
        parsedIDs.append(parsed)
      }
      attachmentUUIDs = parsedIDs
    } else {
      attachmentUUIDs = []
    }

    let message = Message(
      conversationKind: kind,
      conversationID: conversationID,
      authorUserID: authorID,
      bodyText: body,
      replyToMessageID: replyID
    )

    try await req.db.transaction { db in
      try await message.save(on: db)
      if !attachmentUUIDs.isEmpty {
        let attachments = try await Attachment.query(on: db)
          .filter(\.$id ~~ attachmentUUIDs)
          .all()
        for a in attachments where a.uploaderUserID == authorID && a.messageID == nil {
          a.messageID = message.id!
          try await a.save(on: db)
        }
      }
    }
    try await emitMessageEvent("created", message: message, on: req)
    try await UnreadService.broadcastNewMessage(
      kind: kind, conversationID: conversationID, exceptUserID: authorID, on: req)
    let res = Response(status: .created)
    try res.content.encode(
      PostMessageResponse(messageId: message.id!.uuidString, createdAt: message.createdAt))
    return res
  }

  private func emitMessageEvent(
    _ event: String, message: Message, on req: Request
  ) async throws {
    let views = try await buildViews([message], on: req.db)
    guard let view = views.first else { return }
    try await ConversationDispatch.publishMessageEvent(
      event, kind: message.conversationKind,
      conversationID: message.conversationID,
      messagePayload: view, on: req)
  }

  private func listMessages(
    _ req: Request, kind: ConversationKind, conversationID: UUID
  ) async throws -> MessagesResponse {
    let limit = min(max(req.query[Int.self, at: "limit"] ?? 50, 1), 100)
    let beforeRaw = req.query[String.self, at: "before"]

    var query = Message.query(on: req.db)
      .filter(\.$conversationKind == kind)
      .filter(\.$conversationID == conversationID)
      .sort(\.$createdAt, .descending)
      .sort(\.$id, .descending)
      .limit(limit + 1)

    if let raw = beforeRaw, !raw.isEmpty, let cursor = CursorCodec.decode(raw) {
      query = query.group(.or) { or in
        or.filter(\.$createdAt < cursor.createdAt)
        or.group(.and) { and in
          and.filter(\.$createdAt == cursor.createdAt)
          and.filter(\.$id < cursor.id)
        }
      }
    }

    let rows = try await query.all()
    let hasMore = rows.count > limit
    let page = Array(rows.prefix(limit))
    let views = try await buildViews(page, on: req.db)
    var nextCursor: String? = nil
    if hasMore, let last = page.last, let id = last.id {
      nextCursor = CursorCodec.encode(.init(createdAt: last.createdAt, id: id))
    }
    return MessagesResponse(
      messages: views.sorted { $0.createdAt < $1.createdAt },
      nextCursor: nextCursor)
  }

  private func buildViews(
    _ messages: [Message], on db: any Database
  ) async throws -> [MessageView] {
    if messages.isEmpty { return [] }
    let messageIDs = messages.compactMap { $0.id }
    let authorIDs = Set(messages.map { $0.authorUserID })
    let authors = try await User.query(on: db).filter(\.$id ~~ authorIDs).all()
    let authorByID = Dictionary(uniqueKeysWithValues: authors.map { ($0.id!, $0) })

    let atts = try await Attachment.query(on: db)
      .filter(\.$messageID ~~ messageIDs)
      .all()
    var attsByMessage: [UUID: [AttachmentView]] = [:]
    for att in atts {
      guard let mid = att.messageID else { continue }
      let view = AttachmentView(
        attachmentId: att.id!.uuidString,
        originalFilename: att.originalFilename,
        contentType: att.contentType,
        byteSize: att.byteSize,
        comment: att.comment
      )
      attsByMessage[mid, default: []].append(view)
    }

    return messages.map { m in
      MessageView(
        messageId: m.id!.uuidString,
        authorUserId: m.authorUserID.uuidString,
        authorUsername: authorByID[m.authorUserID]?.username ?? "",
        body: m.bodyText,
        createdAt: m.createdAt,
        editedAt: m.editedAt,
        deletedAt: m.deletedAt,
        replyToMessageId: m.replyToMessageID?.uuidString,
        attachments: attsByMessage[m.id!] ?? []
      )
    }
  }

  // MARK: - Read markers

  struct MarkReadPayload: Content {
    let upToMessageId: String
  }

  func markRoomRead(_ req: Request) async throws -> HTTPStatus {
    let me = try req.requireUser()
    let roomID = try RoomAccess.requireRoomID(req)
    _ = try await RoomAccess.requireMember(roomID: roomID, userID: me.id!, on: req.db)
    let payload = try req.content.decode(MarkReadPayload.self)
    guard let messageID = UUID(uuidString: payload.upToMessageId) else {
      throw ApiError.validation(field: "upToMessageId", reason: "invalid")
    }
    _ = try await UnreadService.markRead(
      userID: me.id!, kind: .room, conversationID: roomID,
      upToMessageID: messageID, on: req.db)
    await UnreadService.broadcastRead(
      userID: me.id!, kind: .room, conversationID: roomID, on: req)
    return .noContent
  }

  func markDialogRead(_ req: Request) async throws -> HTTPStatus {
    let me = try req.requireUser()
    let dialog = try await requireDialog(req, me: me.id!)
    let payload = try req.content.decode(MarkReadPayload.self)
    guard let messageID = UUID(uuidString: payload.upToMessageId) else {
      throw ApiError.validation(field: "upToMessageId", reason: "invalid")
    }
    _ = try await UnreadService.markRead(
      userID: me.id!, kind: .dialog, conversationID: dialog.id!,
      upToMessageID: messageID, on: req.db)
    await UnreadService.broadcastRead(
      userID: me.id!, kind: .dialog, conversationID: dialog.id!, on: req)
    return .noContent
  }

  // MARK: - Edit / Delete

  func editMessage(_ req: Request) async throws -> EditResponse {
    let me = try req.requireUser()
    let message = try await requireMessage(req)
    guard message.authorUserID == me.id! else {
      throw ApiError.forbidden(reason: "not_author")
    }
    guard message.deletedAt == nil else {
      throw ApiError.forbidden(reason: "deleted")
    }
    let payload = try req.content.decode(EditPayload.self)
    let body = payload.body
    let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      throw ApiError.validation(field: "body", reason: "empty")
    }
    guard body.utf8.count <= 3072 else {
      throw ApiError.unprocessable(reason: "body_too_long")
    }
    message.bodyText = body
    message.editedAt = Date()
    try await message.save(on: req.db)
    try await emitMessageEvent("edited", message: message, on: req)
    return EditResponse(messageId: message.id!.uuidString, editedAt: message.editedAt!)
  }

  func deleteMessage(_ req: Request) async throws -> HTTPStatus {
    let me = try req.requireUser()
    let message = try await requireMessage(req)
    let isAuthor = message.authorUserID == me.id!
    var canDelete = isAuthor
    if !canDelete, message.conversationKind == .room {
      let roomID = message.conversationID
      if let membership = try await RoomMembership.query(on: req.db)
        .filter(\.$roomID == roomID)
        .filter(\.$userID == me.id!)
        .first(),
        membership.role == .admin || membership.role == .owner
      {
        canDelete = true
      }
    }
    guard canDelete else {
      throw ApiError.forbidden(reason: "not_allowed")
    }
    if message.deletedAt == nil {
      message.deletedAt = Date()
      try await message.save(on: req.db)
      try await emitMessageEvent("deleted", message: message, on: req)
    }
    return .noContent
  }

  private func requireMessage(_ req: Request) async throws -> Message {
    guard let raw = req.parameters.get("messageId"),
      let id = UUID(uuidString: raw)
    else {
      throw ApiError.validation(field: "messageId", reason: "invalid")
    }
    guard let message = try await Message.find(id, on: req.db) else {
      throw ApiError.notFound()
    }
    let me = try req.requireUser()
    switch message.conversationKind {
    case .room:
      _ = try await RoomAccess.requireMember(
        roomID: message.conversationID, userID: me.id!, on: req.db)
    case .dialog:
      guard let dialog = try await PersonalDialog.find(message.conversationID, on: req.db),
        dialog.userAID == me.id! || dialog.userBID == me.id!
      else {
        throw ApiError.notFound()
      }
    }
    return message
  }
}
