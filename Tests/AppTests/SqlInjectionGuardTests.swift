import Fluent
import Foundation
import Testing
import Vapor
import VaporTesting

@testable import App

@Suite("SqlInjectionGuard")
struct SqlInjectionGuardTests {
  struct UserDirectoryView: Content {
    let userId: String
    let username: String
  }

  @Test("SQL metacharacters in user-supplied text are parametrized, not executed (AC-55)")
  func testSqlMetacharactersParametrized() async throws {
    try await TestSupport.withApp { app in
      let alice = try await FriendshipTests.ensureUser(
        app, email: "sqli-alice@example.com", username: "sqli-alice")
      _ = try await FriendshipTests.ensureUser(
        app, email: "sqli-bob@example.com", username: "sqli-bob")

      // Classic injection payload: if concatenated into SQL, would either
      // drop the users table or bypass the WHERE clause and match every row.
      let payload = "'; DROP TABLE users; --"

      // 1) Registration field echoes reject (validation, not SQL failure)
      try await app.testing().test(
        .POST, "/api/auth/register",
        beforeRequest: { req async throws in
          try req.content.encode(
            AuthTests.RegisterPayload(
              email: "evil+\(payload)@example.com",
              username: payload,
              password: "supersecret"))
        },
        afterResponse: { res async in
          #expect(res.status == .badRequest || res.status == .unprocessableEntity)
        }
      )

      // Verify the users table still exists and alice is still there
      let existsAlice = try await User.query(on: app.db)
        .filter(\.$usernameKey == "sqli-alice")
        .first()
      #expect(existsAlice != nil)

      // 2) User directory lookup with payload returns 404, not SQL error / all users
      try await app.testing().test(
        .GET,
        "/api/users/by-username/\(payload.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "")",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(
            token: alice.accessToken)
        },
        afterResponse: { res async in
          #expect(res.status == .notFound || res.status == .badRequest)
        }
      )

      // 3) Public rooms search with SQL metacharacters returns a valid JSON body
      try await app.testing().test(
        .GET,
        "/api/rooms/public?search=\(payload.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(
            token: alice.accessToken)
        },
        afterResponse: { res async in
          #expect(res.status == .ok)
        }
      )

      // 4) Room creation with SQL payload as name is saved verbatim (parametrized),
      //    and readable back exactly as stored.
      let roomName = "room \(payload)"
      let room = try await RoomTests.createRoom(
        app, token: alice.accessToken, name: roomName)
      #expect(room.name == NormalizedIdentity.roomName(roomName))

      // 5) Post a message containing SQL metacharacters; it must round-trip
      //    byte-for-byte and not break subsequent queries.
      let posted = try #require(
        try await MessageTests.postRoomMessage(
          app, token: alice.accessToken, roomId: room.roomId,
          body: payload))
      let list = try await MessageTests.listRoomMessages(
        app, token: alice.accessToken, roomId: room.roomId)
      let found = list.messages.first { $0.messageId == posted.messageId }
      #expect(found?.body == payload)

      // 6) Final invariant: table still exists, users still enumerable.
      let userCount = try await User.query(on: app.db).count()
      #expect(userCount >= 2)
    }
  }
}
