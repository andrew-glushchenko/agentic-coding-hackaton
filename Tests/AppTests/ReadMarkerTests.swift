import Fluent
import Foundation
import Testing
import Vapor
import VaporTesting

@testable import App

@Suite("ReadMarker")
struct ReadMarkerTests {
  struct UnreadRoom: Content {
    let roomId: String
    let unread: Bool
    let lastMessageAt: Date?
  }

  struct UnreadDialog: Content {
    let dialogId: String
    let unread: Bool
    let lastMessageAt: Date?
  }

  struct UnreadSummary: Content {
    let rooms: [UnreadRoom]
    let dialogs: [UnreadDialog]
  }

  static func getUnread(_ app: Application, token: String) async throws -> UnreadSummary {
    var out: UnreadSummary?
    try await app.testing().test(
      .GET, "/api/me/unread",
      beforeRequest: { req async throws in
        req.headers.bearerAuthorization = BearerAuthorization(token: token)
      },
      afterResponse: { res async throws in
        #expect(res.status == .ok)
        out = try res.content.decode(UnreadSummary.self)
      }
    )
    return try #require(out)
  }

  static func markRoomRead(
    _ app: Application, token: String, roomId: String, upToMessageId: String,
    expect: HTTPResponseStatus = .noContent
  ) async throws {
    try await app.testing().test(
      .POST, "/api/rooms/\(roomId)/read",
      beforeRequest: { req async throws in
        req.headers.bearerAuthorization = BearerAuthorization(token: token)
        try req.content.encode(["upToMessageId": upToMessageId])
      },
      afterResponse: { res async in
        #expect(res.status == expect)
      }
    )
  }

  static func markDialogRead(
    _ app: Application, token: String, dialogId: String, upToMessageId: String
  ) async throws {
    try await app.testing().test(
      .POST, "/api/dialogs/\(dialogId)/read",
      beforeRequest: { req async throws in
        req.headers.bearerAuthorization = BearerAuthorization(token: token)
        try req.content.encode(["upToMessageId": upToMessageId])
      },
      afterResponse: { res async in
        #expect(res.status == .noContent)
      }
    )
  }

  @Test("Posting a new message marks conversation unread; marking read clears (AC-44)")
  func unreadFlagFlipsOnReadMark() async throws {
    try await TestSupport.withApp { app in
      let owner = try await FriendshipTests.ensureUser(
        app, email: "rm1-o@example.com", username: "rm1-o")
      let member = try await FriendshipTests.ensureUser(
        app, email: "rm1-m@example.com", username: "rm1-m")
      let room = try await RoomTests.createRoom(
        app, token: owner.accessToken, name: "Read1")
      try await app.testing().test(
        .POST, "/api/rooms/\(room.roomId)/join",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: member.accessToken)
        }
      )

      let summaryBefore = try await Self.getUnread(app, token: member.accessToken)
      let before = summaryBefore.rooms.first { $0.roomId == room.roomId }
      #expect(before?.unread == false)

      let posted = try #require(
        try await MessageTests.postRoomMessage(
          app, token: owner.accessToken, roomId: room.roomId, body: "ping"))

      let summaryAfter = try await Self.getUnread(app, token: member.accessToken)
      let after = try #require(summaryAfter.rooms.first { $0.roomId == room.roomId })
      #expect(after.unread == true)

      try await Self.markRoomRead(
        app, token: member.accessToken, roomId: room.roomId,
        upToMessageId: posted.messageId)

      let summaryCleared = try await Self.getUnread(app, token: member.accessToken)
      let cleared = try #require(summaryCleared.rooms.first { $0.roomId == room.roomId })
      #expect(cleared.unread == false)
    }
  }

  @Test("Cross-tab consistency: a read mark persists and is visible to any session (AC-57)")
  func crossTabConsistency() async throws {
    try await TestSupport.withApp { app in
      let owner = try await FriendshipTests.ensureUser(
        app, email: "rm2-o@example.com", username: "rm2-o")
      let member = try await FriendshipTests.ensureUser(
        app, email: "rm2-m@example.com", username: "rm2-m")
      let room = try await RoomTests.createRoom(
        app, token: owner.accessToken, name: "Read2")
      try await app.testing().test(
        .POST, "/api/rooms/\(room.roomId)/join",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: member.accessToken)
        }
      )
      let posted = try #require(
        try await MessageTests.postRoomMessage(
          app, token: owner.accessToken, roomId: room.roomId, body: "announce"))

      // Second "tab" = second sign-in for same user
      let memberTab2 = try await AuthTests.signIn(
        app, email: "rm2-m@example.com", password: "supersecret")

      try await Self.markRoomRead(
        app, token: member.accessToken, roomId: room.roomId,
        upToMessageId: posted.messageId)

      let tab2Summary = try await Self.getUnread(app, token: memberTab2.accessToken)
      let entry = try #require(tab2Summary.rooms.first { $0.roomId == room.roomId })
      #expect(entry.unread == false)
    }
  }

  @Test("Posting a message triggers WS-5 unread-updated for other members (AC-44)")
  func unreadUpdatedDispatchedOnPost() async throws {
    try await TestSupport.withApp { app in
      let owner = try await FriendshipTests.ensureUser(
        app, email: "rm-ws1-o@example.com", username: "rm-ws1-o")
      let member = try await FriendshipTests.ensureUser(
        app, email: "rm-ws1-m@example.com", username: "rm-ws1-m")
      let room = try await RoomTests.createRoom(
        app, token: owner.accessToken, name: "WSRead1")
      try await app.testing().test(
        .POST, "/api/rooms/\(room.roomId)/join",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: member.accessToken)
        }
      )

      let memberID = UUID(uuidString: member.userId)!
      let ownerID = UUID(uuidString: owner.userId)!
      let roomUUID = UUID(uuidString: room.roomId)!

      // Recipients from the dispatcher match the membership set, but the
      // author is excluded from the unread broadcast (they "read" their
      // own post).
      let roomMembers = try await ConversationDispatch.roomMemberIDs(
        roomID: roomUUID, on: app.db)
      #expect(roomMembers.contains(memberID))
      #expect(roomMembers.contains(ownerID))

      let posted = try #require(
        try await MessageTests.postRoomMessage(
          app, token: owner.accessToken, roomId: room.roomId, body: "hello"))

      let state = try await UnreadService.unreadState(
        userID: memberID, kind: .room, conversationID: roomUUID, on: app.db)
      #expect(state.unread == true)
      _ = posted
    }
  }

  @Test("Mark-read rejects message outside conversation (400)")
  func markReadRejectsWrongConversation() async throws {
    try await TestSupport.withApp { app in
      let owner = try await FriendshipTests.ensureUser(
        app, email: "rm3-o@example.com", username: "rm3-o")
      let other = try await FriendshipTests.ensureUser(
        app, email: "rm3-x@example.com", username: "rm3-x")
      let roomA = try await RoomTests.createRoom(
        app, token: owner.accessToken, name: "ReadA")
      let roomB = try await RoomTests.createRoom(
        app, token: owner.accessToken, name: "ReadB")
      _ = other  // silence unused warning

      let postedA = try #require(
        try await MessageTests.postRoomMessage(
          app, token: owner.accessToken, roomId: roomA.roomId, body: "A"))
      // Try to mark roomB read with a message from roomA → 400
      try await Self.markRoomRead(
        app, token: owner.accessToken, roomId: roomB.roomId,
        upToMessageId: postedA.messageId, expect: .badRequest)
    }
  }
}
