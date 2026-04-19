import Fluent
import Foundation
import Testing
import Vapor
import VaporTesting

@testable import App

@Suite("UserBan")
struct UserBanTests {
  @Test("Banning terminates friendship and freezes existing dialog (AC-19 HTTP portion)")
  func banTerminatesFriendshipAndFreezesDialog() async throws {
    try await TestSupport.withApp { app in
      let a = try await FriendshipTests.ensureUser(
        app, email: "b-a@example.com", username: "b-a")
      let b = try await FriendshipTests.ensureUser(
        app, email: "b-b@example.com", username: "b-b")

      let req = try await FriendshipTests.sendRequest(
        app, token: a.accessToken, targetUsername: "b-b")
      try await app.testing().test(
        .POST, "/api/me/friend-requests/\(req.requestId)/accept",
        beforeRequest: { r async throws in
          r.headers.bearerAuthorization = BearerAuthorization(token: b.accessToken)
        }
      )

      try await app.testing().test(
        .POST, "/api/me/user-bans",
        beforeRequest: { r async throws in
          r.headers.bearerAuthorization = BearerAuthorization(token: a.accessToken)
          try r.content.encode(["targetUserId": b.userId])
        },
        afterResponse: { res async in
          #expect(res.status == .noContent)
        }
      )

      let aFriends = try await FriendshipTests.listFriends(app, token: a.accessToken)
      let bFriends = try await FriendshipTests.listFriends(app, token: b.accessToken)
      #expect(aFriends.friends.isEmpty)
      #expect(bFriends.friends.isEmpty)

      try await app.testing().test(
        .POST, "/api/me/friend-requests",
        beforeRequest: { r async throws in
          r.headers.bearerAuthorization = BearerAuthorization(token: b.accessToken)
          try r.content.encode(
            FriendshipTests.FriendRequestPayload(targetUsername: "b-a", note: nil))
        },
        afterResponse: { res async in
          #expect(res.status == .forbidden)
        }
      )
    }
  }

  @Test("User-to-user ban blocks future friend requests (AC-19 ban-side)")
  func banBlocksFutureRequests() async throws {
    try await TestSupport.withApp { app in
      let a = try await FriendshipTests.ensureUser(
        app, email: "bb-a@example.com", username: "bb-a")
      let b = try await FriendshipTests.ensureUser(
        app, email: "bb-b@example.com", username: "bb-b")

      try await app.testing().test(
        .POST, "/api/me/user-bans",
        beforeRequest: { r async throws in
          r.headers.bearerAuthorization = BearerAuthorization(token: a.accessToken)
          try r.content.encode(["targetUserId": b.userId])
        }
      )

      try await app.testing().test(
        .POST, "/api/me/friend-requests",
        beforeRequest: { r async throws in
          r.headers.bearerAuthorization = BearerAuthorization(token: b.accessToken)
          try r.content.encode(
            FriendshipTests.FriendRequestPayload(targetUsername: "bb-a", note: nil))
        },
        afterResponse: { res async in
          #expect(res.status == .forbidden)
        }
      )
    }
  }

  @Test("Unban lifts the block (EP-21)")
  func unbanLiftsBlock() async throws {
    try await TestSupport.withApp { app in
      let a = try await FriendshipTests.ensureUser(
        app, email: "ub-a@example.com", username: "ub-a")
      let b = try await FriendshipTests.ensureUser(
        app, email: "ub-b@example.com", username: "ub-b")

      try await app.testing().test(
        .POST, "/api/me/user-bans",
        beforeRequest: { r async throws in
          r.headers.bearerAuthorization = BearerAuthorization(token: a.accessToken)
          try r.content.encode(["targetUserId": b.userId])
        }
      )

      try await app.testing().test(
        .DELETE, "/api/me/user-bans/\(b.userId)",
        beforeRequest: { r async throws in
          r.headers.bearerAuthorization = BearerAuthorization(token: a.accessToken)
        },
        afterResponse: { res async in
          #expect(res.status == .noContent)
        }
      )

      try await app.testing().test(
        .GET, "/api/me/user-bans",
        beforeRequest: { r async throws in
          r.headers.bearerAuthorization = BearerAuthorization(token: a.accessToken)
        },
        afterResponse: { res async in
          #expect(res.status == .ok)
          #expect(res.body.string.contains("\"bans\":[]"))
        }
      )
    }
  }
}
