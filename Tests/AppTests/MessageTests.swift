import Fluent
import Foundation
import Testing
import Vapor
import VaporTesting

@testable import App

@Suite("Message")
struct MessageTests {
  struct PostPayload: Content {
    let body: String
    let replyToMessageId: String?
    let attachmentIds: [String]?
  }

  struct PostResponse: Content {
    let messageId: String
    let createdAt: Date
  }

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

  static func postRoomMessage(
    _ app: Application, token: String, roomId: String, body: String,
    replyTo: String? = nil, attachmentIds: [String] = [],
    expect: HTTPResponseStatus = .created
  ) async throws -> PostResponse? {
    var out: PostResponse?
    try await app.testing().test(
      .POST, "/api/rooms/\(roomId)/messages",
      beforeRequest: { req async throws in
        req.headers.bearerAuthorization = BearerAuthorization(token: token)
        try req.content.encode(
          PostPayload(
            body: body, replyToMessageId: replyTo,
            attachmentIds: attachmentIds.isEmpty ? nil : attachmentIds))
      },
      afterResponse: { res async throws in
        #expect(res.status == expect)
        if res.status == .created {
          out = try res.content.decode(PostResponse.self)
        }
      }
    )
    return out
  }

  static func listRoomMessages(
    _ app: Application, token: String, roomId: String, limit: Int? = nil,
    before: String? = nil
  ) async throws -> MessagesResponse {
    var out: MessagesResponse?
    var path = "/api/rooms/\(roomId)/messages"
    var params: [String] = []
    if let l = limit { params.append("limit=\(l)") }
    if let b = before {
      params.append("before=\(b.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? b)")
    }
    if !params.isEmpty { path += "?" + params.joined(separator: "&") }
    try await app.testing().test(
      .GET, path,
      beforeRequest: { req async throws in
        req.headers.bearerAuthorization = BearerAuthorization(token: token)
      },
      afterResponse: { res async throws in
        #expect(res.status == .ok)
        out = try res.content.decode(MessagesResponse.self)
      }
    )
    return try #require(out)
  }

  static func openDialog(
    _ app: Application, token: String, peerUserId: String
  ) async throws -> String {
    var dialogId: String?
    try await app.testing().test(
      .POST, "/api/me/dialogs",
      beforeRequest: { req async throws in
        req.headers.bearerAuthorization = BearerAuthorization(token: token)
        try req.content.encode(["peerUserId": peerUserId])
      },
      afterResponse: { res async throws in
        let body = try res.content.decode(DialogController.OpenDialogResponse.self)
        dialogId = body.dialogId
      }
    )
    return try #require(dialogId)
  }

  @Test("Room message with reply + attachment preserves metadata (AC-36, AC-42)")
  func roomMessageWithReplyAndAttachments() async throws {
    try await TestSupport.withApp { app in
      let owner = try await FriendshipTests.ensureUser(
        app, email: "msg1-o@example.com", username: "msg1-o")
      let room = try await RoomTests.createRoom(app, token: owner.accessToken, name: "Talk")

      let first = try await Self.postRoomMessage(
        app, token: owner.accessToken, roomId: room.roomId, body: "hello 👋")
      let firstId = try #require(first).messageId

      let bytes = Data(repeating: 0x7A, count: 1024)
      let uploaded = try #require(
        try await AttachmentTests.upload(
          app, token: owner.accessToken, filename: "note.txt",
          contentType: "text/plain", bytes: bytes))

      let second = try await Self.postRoomMessage(
        app, token: owner.accessToken, roomId: room.roomId,
        body: "reply with file 🎉", replyTo: firstId,
        attachmentIds: [uploaded.attachmentId])
      _ = try #require(second)

      let list = try await Self.listRoomMessages(
        app, token: owner.accessToken, roomId: room.roomId)
      #expect(list.messages.count == 2)
      let last = list.messages.last!
      #expect(last.replyToMessageId == firstId)
      #expect(last.attachments.count == 1)
      let att = last.attachments[0]
      #expect(att.attachmentId == uploaded.attachmentId)
      #expect(att.originalFilename == "note.txt")
      #expect(att.contentType.hasPrefix("text/plain"))
      #expect(att.byteSize == 1024)
    }
  }

  @Test("Oversize message body → 422 (AC-37)")
  func oversizeMessageRejected() async throws {
    try await TestSupport.withApp { app in
      let u = try await FriendshipTests.ensureUser(
        app, email: "msg2-u@example.com", username: "msg2-u")
      let room = try await RoomTests.createRoom(app, token: u.accessToken, name: "Bounds")
      let body = String(repeating: "x", count: 3073)
      _ = try await Self.postRoomMessage(
        app, token: u.accessToken, roomId: room.roomId, body: body,
        expect: .unprocessableEntity)
    }
  }

  @Test("Author edits own message; non-author cannot (AC-38)")
  func authorEditsOnlyOwn() async throws {
    try await TestSupport.withApp { app in
      let author = try await FriendshipTests.ensureUser(
        app, email: "msg3-a@example.com", username: "msg3-a")
      let other = try await FriendshipTests.ensureUser(
        app, email: "msg3-o@example.com", username: "msg3-o")
      let room = try await RoomTests.createRoom(
        app, token: author.accessToken, name: "Edits")
      try await app.testing().test(
        .POST, "/api/rooms/\(room.roomId)/join",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: other.accessToken)
        }
      )
      let posted = try #require(
        try await Self.postRoomMessage(
          app, token: author.accessToken, roomId: room.roomId, body: "original"))

      try await app.testing().test(
        .PATCH, "/api/messages/\(posted.messageId)",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: author.accessToken)
          try req.content.encode(["body": "edited body"])
        },
        afterResponse: { res async in
          #expect(res.status == .ok)
        }
      )

      try await app.testing().test(
        .PATCH, "/api/messages/\(posted.messageId)",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: other.accessToken)
          try req.content.encode(["body": "hijack"])
        },
        afterResponse: { res async in
          #expect(res.status == .forbidden)
        }
      )

      let list = try await Self.listRoomMessages(
        app, token: author.accessToken, roomId: room.roomId)
      let fetched = try #require(list.messages.first { $0.messageId == posted.messageId })
      #expect(fetched.body == "edited body")
      #expect(fetched.editedAt != nil)
    }
  }

  @Test("Room-admin deletes a room message; dialog non-author cannot (AC-35, AC-27, AC-39)")
  func adminDeletesRoomMessageDialogBlocked() async throws {
    try await TestSupport.withApp { app in
      let owner = try await FriendshipTests.ensureUser(
        app, email: "msg4-o@example.com", username: "msg4-o")
      let member = try await FriendshipTests.ensureUser(
        app, email: "msg4-m@example.com", username: "msg4-m")
      let room = try await RoomTests.createRoom(
        app, token: owner.accessToken, name: "Mod Room")
      try await app.testing().test(
        .POST, "/api/rooms/\(room.roomId)/join",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: member.accessToken)
        }
      )
      let memberMsg = try #require(
        try await Self.postRoomMessage(
          app, token: member.accessToken, roomId: room.roomId, body: "hi from member"))

      try await app.testing().test(
        .DELETE, "/api/messages/\(memberMsg.messageId)",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: owner.accessToken)
        },
        afterResponse: { res async in
          #expect(res.status == .noContent)
        }
      )

      // Dialog: two friends
      let a = try await FriendshipTests.ensureUser(
        app, email: "msg4-a@example.com", username: "msg4-a")
      let b = try await FriendshipTests.ensureUser(
        app, email: "msg4-b@example.com", username: "msg4-b")
      let req = try await FriendshipTests.sendRequest(
        app, token: a.accessToken, targetUsername: "msg4-b")
      try await app.testing().test(
        .POST, "/api/me/friend-requests/\(req.requestId)/accept",
        beforeRequest: { r async throws in
          r.headers.bearerAuthorization = BearerAuthorization(token: b.accessToken)
        }
      )
      let dialogId = try await Self.openDialog(
        app, token: a.accessToken, peerUserId: b.userId)

      var dialogMsgId: String?
      try await app.testing().test(
        .POST, "/api/dialogs/\(dialogId)/messages",
        beforeRequest: { r async throws in
          r.headers.bearerAuthorization = BearerAuthorization(token: a.accessToken)
          try r.content.encode(PostPayload(body: "dm hi", replyToMessageId: nil, attachmentIds: nil))
        },
        afterResponse: { res async throws in
          dialogMsgId = try res.content.decode(PostResponse.self).messageId
        }
      )
      let dmId = try #require(dialogMsgId)

      try await app.testing().test(
        .DELETE, "/api/messages/\(dmId)",
        beforeRequest: { r async throws in
          r.headers.bearerAuthorization = BearerAuthorization(token: b.accessToken)
        },
        afterResponse: { res async in
          #expect(res.status == .forbidden)
        }
      )

      try await app.testing().test(
        .DELETE, "/api/messages/\(dmId)",
        beforeRequest: { r async throws in
          r.headers.bearerAuthorization = BearerAuthorization(token: a.accessToken)
        },
        afterResponse: { res async in
          #expect(res.status == .noContent)
        }
      )
    }
  }

  @Test("Infinite-scroll cursor pagination (AC-40, AC-41, AC-51)")
  func cursorPagination() async throws {
    try await TestSupport.withApp { app in
      let owner = try await FriendshipTests.ensureUser(
        app, email: "msg5-o@example.com", username: "msg5-o")
      let room = try await RoomTests.createRoom(
        app, token: owner.accessToken, name: "Firehose")

      for i in 0..<120 {
        _ = try await Self.postRoomMessage(
          app, token: owner.accessToken, roomId: room.roomId, body: "m\(i)")
      }

      let first = try await Self.listRoomMessages(
        app, token: owner.accessToken, roomId: room.roomId, limit: 50)
      #expect(first.messages.count == 50)
      #expect(first.nextCursor != nil)

      let second = try await Self.listRoomMessages(
        app, token: owner.accessToken, roomId: room.roomId, limit: 50,
        before: first.nextCursor)
      #expect(second.messages.count == 50)
      let firstIDs = Set(first.messages.map { $0.messageId })
      let secondIDs = Set(second.messages.map { $0.messageId })
      #expect(firstIDs.isDisjoint(with: secondIDs))
    }
  }
}
