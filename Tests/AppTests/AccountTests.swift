import Fluent
import Foundation
import Testing
import Vapor
import VaporTesting

@testable import App

@Suite("Account")
struct AccountTests {
  struct DeletePayload: Content {
    let currentPassword: String
  }

  @Test("DELETE /me with wrong password returns 401 and keeps account")
  func deleteMeWrongPassword() async throws {
    try await TestSupport.withApp { app in
      try await AuthTests.register(app, email: "sam@example.com", username: "sam", password: "supersecret")
      let sign = try await AuthTests.signIn(app, email: "sam@example.com", password: "supersecret")
      let test = try app.testing()
      try await test.test(
        .DELETE, "/api/me",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: sign.accessToken)
          try req.content.encode(DeletePayload(currentPassword: "wrong-pass"))
        },
        afterResponse: { res async in
          #expect(res.status == .unauthorized)
        }
      )
      try await test.test(
        .GET, "/api/me",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: sign.accessToken)
        },
        afterResponse: { res async in
          #expect(res.status == .ok)
        }
      )
    }
  }

  @Test("DELETE /me with correct password deletes, revokes sessions, prevents sign-in")
  func deleteMeHappyPath() async throws {
    try await TestSupport.withApp { app in
      try await AuthTests.register(app, email: "tim@example.com", username: "tim", password: "supersecret")
      let sign = try await AuthTests.signIn(app, email: "tim@example.com", password: "supersecret")
      let test = try app.testing()

      try await test.test(
        .DELETE, "/api/me",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: sign.accessToken)
          try req.content.encode(DeletePayload(currentPassword: "supersecret"))
        },
        afterResponse: { res async in
          #expect(res.status == .noContent)
        }
      )

      try await test.test(
        .GET, "/api/me",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: sign.accessToken)
        },
        afterResponse: { res async in
          #expect(res.status == .unauthorized)
        }
      )

      try await test.test(
        .POST, "/api/auth/sign-in",
        beforeRequest: { req async throws in
          try req.content.encode(
            AuthTests.SignInPayload(
              email: "tim@example.com", password: "supersecret", persistent: false))
        },
        afterResponse: { res async in
          #expect(res.status == .unauthorized)
        }
      )
    }
  }

  @Test("Deleting account cascades owned rooms and removes memberships (AC-12)")
  func deleteAccountCascadesOwnedRoomsAndRemovesMemberships() async throws {
    try await TestSupport.withApp { app in
      let owner = try await FriendshipTests.ensureUser(
        app, email: "dc-owner@example.com", username: "dc-owner")
      let otherOwner = try await FriendshipTests.ensureUser(
        app, email: "dc-other@example.com", username: "dc-other")

      let ownedRoom = try await RoomTests.createRoom(
        app, token: owner.accessToken, name: "Owned By Deleter")
      let foreignRoom = try await RoomTests.createRoom(
        app, token: otherOwner.accessToken, name: "Foreign Room")

      try await app.testing().test(
        .POST, "/api/rooms/\(foreignRoom.roomId)/join",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: owner.accessToken)
        }
      )

      let postedInForeign = try #require(
        try await MessageTests.postRoomMessage(
          app, token: owner.accessToken, roomId: foreignRoom.roomId, body: "hi"))

      try await app.testing().test(
        .DELETE, "/api/me",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: owner.accessToken)
          try req.content.encode(DeletePayload(currentPassword: "supersecret"))
        },
        afterResponse: { res async in
          #expect(res.status == .noContent)
        }
      )

      let ownedUUID = UUID(uuidString: ownedRoom.roomId)!
      let foreignUUID = UUID(uuidString: foreignRoom.roomId)!
      let ownerUUID = UUID(uuidString: owner.userId)!

      let afterOwned = try await Room.find(ownedUUID, on: app.db)
      #expect(afterOwned == nil)

      let afterForeign = try await Room.find(foreignUUID, on: app.db)
      #expect(afterForeign != nil)

      let ghostMembership = try await RoomMembership.query(on: app.db)
        .filter(\.$userID == ownerUUID)
        .first()
      #expect(ghostMembership == nil)

      let postedMsg = try await Message.find(
        UUID(uuidString: postedInForeign.messageId)!, on: app.db)
      #expect(postedMsg != nil)
    }
  }
}
