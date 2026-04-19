import Fluent
import Foundation
import Testing
import Vapor
import VaporTesting

@testable import App

@Suite("Room")
struct RoomTests {
  struct CreateRoomPayload: Content {
    let name: String
    let description: String?
    let visibility: String
  }

  struct CreateRoomResponse: Content {
    let roomId: String
    let name: String
    let description: String
    let visibility: String
    let ownerUserId: String
  }

  struct PublicCatalogItem: Content {
    let roomId: String
    let name: String
    let description: String
    let memberCount: Int
  }

  struct PublicCatalogResponse: Content {
    let items: [PublicCatalogItem]
    let nextCursor: String?
  }

  struct MemberView: Content {
    let userId: String
    let username: String
    let role: String
    let presence: String
  }

  struct MembersResponse: Content {
    let members: [MemberView]
  }

  static func createRoom(
    _ app: Application, token: String, name: String,
    description: String? = nil, visibility: String = "public"
  ) async throws -> CreateRoomResponse {
    var out: CreateRoomResponse?
    try await app.testing().test(
      .POST, "/api/rooms",
      beforeRequest: { req async throws in
        req.headers.bearerAuthorization = BearerAuthorization(token: token)
        try req.content.encode(
          CreateRoomPayload(name: name, description: description, visibility: visibility))
      },
      afterResponse: { res async throws in
        #expect(res.status == .created)
        out = try res.content.decode(CreateRoomResponse.self)
      }
    )
    return try #require(out)
  }

  @Test("Creating a room conflicts on case-insensitive name (AC-21)")
  func createRoomAndNameConflict() async throws {
    try await TestSupport.withApp { app in
      let owner = try await FriendshipTests.ensureUser(
        app, email: "r-owner@example.com", username: "r-owner")
      let first = try await Self.createRoom(app, token: owner.accessToken, name: "Swift Team")
      #expect(first.name == "Swift Team")
      #expect(first.visibility == "public")

      let other = try await FriendshipTests.ensureUser(
        app, email: "r-other@example.com", username: "r-other")
      try await app.testing().test(
        .POST, "/api/rooms",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: other.accessToken)
          try req.content.encode(
            CreateRoomPayload(name: "swift team", description: nil, visibility: "public"))
        },
        afterResponse: { res async in
          #expect(res.status == .conflict)
        }
      )
    }
  }

  @Test("Public catalog search + join blocked when banned (AC-22)")
  func publicCatalogSearchAndJoinWithBan() async throws {
    try await TestSupport.withApp { app in
      let owner = try await FriendshipTests.ensureUser(
        app, email: "c-owner@example.com", username: "c-owner")
      let joiner = try await FriendshipTests.ensureUser(
        app, email: "c-joiner@example.com", username: "c-joiner")
      let banned = try await FriendshipTests.ensureUser(
        app, email: "c-banned@example.com", username: "c-banned")

      let ownedRoom = try await Self.createRoom(
        app, token: owner.accessToken, name: "Hackers Lounge",
        description: "A place for hackers", visibility: "public")
      _ = try await Self.createRoom(
        app, token: owner.accessToken, name: "Other Room", visibility: "public")
      _ = try await Self.createRoom(
        app, token: owner.accessToken, name: "Secret Room", visibility: "private")

      var catalog: PublicCatalogResponse?
      try await app.testing().test(
        .GET, "/api/rooms/public?search=hackers",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: joiner.accessToken)
        },
        afterResponse: { res async throws in
          #expect(res.status == .ok)
          catalog = try res.content.decode(PublicCatalogResponse.self)
        }
      )
      let items = try #require(catalog).items
      #expect(items.contains { $0.name == "Hackers Lounge" })
      #expect(!items.contains { $0.name == "Other Room" })
      #expect(!items.contains { $0.name == "Secret Room" })

      try await app.testing().test(
        .POST, "/api/rooms/\(ownedRoom.roomId)/join",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: joiner.accessToken)
        },
        afterResponse: { res async in
          #expect(res.status == .noContent)
        }
      )

      try await app.db.transaction { db in
        try await RoomBan(
          roomID: UUID(uuidString: ownedRoom.roomId)!,
          bannedUserID: UUID(uuidString: banned.userId)!,
          bannedByUserID: UUID(uuidString: owner.userId)!
        ).save(on: db)
      }

      try await app.testing().test(
        .POST, "/api/rooms/\(ownedRoom.roomId)/join",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: banned.accessToken)
        },
        afterResponse: { res async in
          #expect(res.status == .forbidden)
        }
      )
    }
  }

  struct UpdateRoomPayload: Content {
    let name: String?
    let description: String?
    let visibility: String?
  }

  struct UpdateRoomResponse: Content {
    let roomId: String
    let name: String
    let description: String
    let visibility: String
  }

  struct RoomDetailsResponse: Content {
    let roomId: String
    let name: String
    let description: String
    let visibility: String
    let ownerUserId: String
    let memberCount: Int
  }

  @Test("Owner edits room settings; catalog reflects new name/visibility (AC-32, AC-59)")
  func ownerEditsRoomSettings() async throws {
    try await TestSupport.withApp { app in
      let owner = try await FriendshipTests.ensureUser(
        app, email: "e1-owner@example.com", username: "e1-owner")
      let room = try await Self.createRoom(
        app, token: owner.accessToken, name: "Old Name",
        description: "old desc", visibility: "public")

      try await app.testing().test(
        .PATCH, "/api/rooms/\(room.roomId)",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: owner.accessToken)
          try req.content.encode(
            UpdateRoomPayload(
              name: "New Name", description: "new desc", visibility: "private"))
        },
        afterResponse: { res async throws in
          #expect(res.status == .ok)
          let body = try res.content.decode(UpdateRoomResponse.self)
          #expect(body.name == "New Name")
          #expect(body.description == "new desc")
          #expect(body.visibility == "private")
        }
      )

      try await app.testing().test(
        .GET, "/api/rooms/\(room.roomId)",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: owner.accessToken)
        },
        afterResponse: { res async throws in
          #expect(res.status == .ok)
          let body = try res.content.decode(RoomDetailsResponse.self)
          #expect(body.name == "New Name")
          #expect(body.visibility == "private")
        }
      )
    }
  }

  @Test("Renaming to a taken name returns 409; previous name retained (AC-60)")
  func renameConflictKeepsOldName() async throws {
    try await TestSupport.withApp { app in
      let owner = try await FriendshipTests.ensureUser(
        app, email: "e2-owner@example.com", username: "e2-owner")
      let other = try await FriendshipTests.ensureUser(
        app, email: "e2-other@example.com", username: "e2-other")

      let a = try await Self.createRoom(
        app, token: owner.accessToken, name: "Alpha Room")
      _ = try await Self.createRoom(
        app, token: other.accessToken, name: "Beta Room")

      try await app.testing().test(
        .PATCH, "/api/rooms/\(a.roomId)",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: owner.accessToken)
          try req.content.encode(
            UpdateRoomPayload(name: "beta room", description: nil, visibility: nil))
        },
        afterResponse: { res async in
          #expect(res.status == .conflict)
        }
      )

      try await app.testing().test(
        .GET, "/api/rooms/\(a.roomId)",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: owner.accessToken)
        },
        afterResponse: { res async throws in
          let body = try res.content.decode(RoomDetailsResponse.self)
          #expect(body.name == "Alpha Room")
        }
      )
    }
  }

  @Test("Owner deletes room (AC-32 delete path)")
  func ownerDeletesRoom() async throws {
    try await TestSupport.withApp { app in
      let owner = try await FriendshipTests.ensureUser(
        app, email: "e3-owner@example.com", username: "e3-owner")
      let room = try await Self.createRoom(
        app, token: owner.accessToken, name: "Condemned")

      try await app.testing().test(
        .DELETE, "/api/rooms/\(room.roomId)",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: owner.accessToken)
        },
        afterResponse: { res async in
          #expect(res.status == .noContent)
        }
      )

      try await app.testing().test(
        .GET, "/api/rooms/\(room.roomId)",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: owner.accessToken)
        },
        afterResponse: { res async in
          #expect(res.status == .notFound)
        }
      )
    }
  }

  @Test("Deleting room cascades messages + attachments (AC-25)")
  func deleteRoomCascades() async throws {
    try await TestSupport.withApp { app in
      let owner = try await FriendshipTests.ensureUser(
        app, email: "e4-owner@example.com", username: "e4-owner")
      let room = try await Self.createRoom(
        app, token: owner.accessToken, name: "Doomed")

      let bytes = Data(repeating: 0x7B, count: 512)
      let uploaded = try #require(
        try await AttachmentTests.upload(
          app, token: owner.accessToken, filename: "note.txt",
          contentType: "text/plain", bytes: bytes))
      let msg = try #require(
        try await MessageTests.postRoomMessage(
          app, token: owner.accessToken, roomId: room.roomId,
          body: "stored", attachmentIds: [uploaded.attachmentId]))

      let roomUUID = UUID(uuidString: room.roomId)!
      let msgUUID = UUID(uuidString: msg.messageId)!
      let attUUID = UUID(uuidString: uploaded.attachmentId)!
      let beforeMsg = try await Message.find(msgUUID, on: app.db)
      let beforeAtt = try await Attachment.find(attUUID, on: app.db)
      #expect(beforeMsg != nil)
      #expect(beforeAtt != nil)

      try await app.testing().test(
        .DELETE, "/api/rooms/\(room.roomId)",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: owner.accessToken)
        },
        afterResponse: { res async in
          #expect(res.status == .noContent)
        }
      )

      let afterRoom = try await Room.find(roomUUID, on: app.db)
      let afterMsg = try await Message.find(msgUUID, on: app.db)
      let afterAtt = try await Attachment.find(attUUID, on: app.db)
      #expect(afterRoom == nil)
      #expect(afterMsg == nil)
      #expect(afterAtt == nil)
    }
  }

  @Test("Owner cannot leave their own room (AC-24)")
  func ownerCannotLeave() async throws {
    try await TestSupport.withApp { app in
      let owner = try await FriendshipTests.ensureUser(
        app, email: "l-owner@example.com", username: "l-owner")
      let room = try await Self.createRoom(
        app, token: owner.accessToken, name: "Owners Only")

      try await app.testing().test(
        .POST, "/api/rooms/\(room.roomId)/leave",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: owner.accessToken)
        },
        afterResponse: { res async in
          #expect(res.status == .forbidden)
        }
      )

      let member = try await FriendshipTests.ensureUser(
        app, email: "l-member@example.com", username: "l-member")
      try await app.testing().test(
        .POST, "/api/rooms/\(room.roomId)/join",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: member.accessToken)
        }
      )
      try await app.testing().test(
        .POST, "/api/rooms/\(room.roomId)/leave",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: member.accessToken)
        },
        afterResponse: { res async in
          #expect(res.status == .noContent)
        }
      )
    }
  }
}
