import Fluent
import Foundation
import Testing
import Vapor
import VaporTesting

@testable import App

@Suite("Friendship")
struct FriendshipTests {
  struct FriendRequestPayload: Content {
    let targetUsername: String
    let note: String?
  }

  struct FriendRequestResponse: Content {
    let requestId: String
    let status: String
  }

  struct FriendView: Content {
    let userId: String
    let username: String
    let presence: String
  }

  struct FriendsResponse: Content {
    let friends: [FriendView]
  }

  struct IncomingRequestDTO: Content {
    let requestId: String
    let fromUserId: String
    let note: String?
    let createdAt: Date
  }

  struct OutgoingRequestDTO: Content {
    let requestId: String
    let toUserId: String
    let status: String
    let createdAt: Date
  }

  struct FriendRequestsResponse: Content {
    let incoming: [IncomingRequestDTO]
    let outgoing: [OutgoingRequestDTO]
  }

  static func ensureUser(
    _ app: Application, email: String, username: String
  ) async throws -> AuthTests.SignInResponseDTO {
    try await AuthTests.register(app, email: email, username: username, password: "supersecret")
    return try await AuthTests.signIn(app, email: email, password: "supersecret")
  }

  static func sendRequest(
    _ app: Application, token: String, targetUsername: String, note: String? = nil
  ) async throws -> FriendRequestResponse {
    var out: FriendRequestResponse?
    try await app.testing().test(
      .POST, "/api/me/friend-requests",
      beforeRequest: { req async throws in
        req.headers.bearerAuthorization = BearerAuthorization(token: token)
        try req.content.encode(FriendRequestPayload(targetUsername: targetUsername, note: note))
      },
      afterResponse: { res async throws in
        #expect(res.status == .created)
        out = try res.content.decode(FriendRequestResponse.self)
      }
    )
    return try #require(out)
  }

  static func listFriends(_ app: Application, token: String) async throws -> FriendsResponse {
    var out: FriendsResponse?
    try await app.testing().test(
      .GET, "/api/me/friends",
      beforeRequest: { req async throws in
        req.headers.bearerAuthorization = BearerAuthorization(token: token)
      },
      afterResponse: { res async throws in
        #expect(res.status == .ok)
        out = try res.content.decode(FriendsResponse.self)
      }
    )
    return try #require(out)
  }

  @Test("Friend request accepted makes users mutual friends; decline does not (AC-17)")
  func acceptAndDecline() async throws {
    try await TestSupport.withApp { app in
      let alice = try await Self.ensureUser(app, email: "f-alice@example.com", username: "f-alice")
      let bob = try await Self.ensureUser(app, email: "f-bob@example.com", username: "f-bob")

      let request = try await Self.sendRequest(app, token: alice.accessToken, targetUsername: "f-bob")
      try await app.testing().test(
        .POST, "/api/me/friend-requests/\(request.requestId)/accept",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: bob.accessToken)
        },
        afterResponse: { res async in
          #expect(res.status == .noContent)
        }
      )

      let aliceFriends = try await Self.listFriends(app, token: alice.accessToken)
      let bobFriends = try await Self.listFriends(app, token: bob.accessToken)
      #expect(aliceFriends.friends.contains(where: { $0.username == "f-bob" }))
      #expect(bobFriends.friends.contains(where: { $0.username == "f-alice" }))

      let carol = try await Self.ensureUser(app, email: "f-carol@example.com", username: "f-carol")
      let req2 = try await Self.sendRequest(app, token: alice.accessToken, targetUsername: "f-carol")
      try await app.testing().test(
        .POST, "/api/me/friend-requests/\(req2.requestId)/decline",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: carol.accessToken)
        },
        afterResponse: { res async in
          #expect(res.status == .noContent)
        }
      )

      let carolFriends = try await Self.listFriends(app, token: carol.accessToken)
      #expect(carolFriends.friends.isEmpty)
    }
  }

  @Test("Removing a friend terminates friendship on both sides (AC-18)")
  func removeFriend() async throws {
    try await TestSupport.withApp { app in
      let a = try await Self.ensureUser(app, email: "r-a@example.com", username: "r-a")
      let b = try await Self.ensureUser(app, email: "r-b@example.com", username: "r-b")
      let req = try await Self.sendRequest(app, token: a.accessToken, targetUsername: "r-b")
      try await app.testing().test(
        .POST, "/api/me/friend-requests/\(req.requestId)/accept",
        beforeRequest: { r async throws in
          r.headers.bearerAuthorization = BearerAuthorization(token: b.accessToken)
        }
      )

      try await app.testing().test(
        .DELETE, "/api/me/friends/\(b.userId)",
        beforeRequest: { r async throws in
          r.headers.bearerAuthorization = BearerAuthorization(token: a.accessToken)
        },
        afterResponse: { res async in
          #expect(res.status == .noContent)
        }
      )

      let af = try await Self.listFriends(app, token: a.accessToken)
      let bf = try await Self.listFriends(app, token: b.accessToken)
      #expect(af.friends.isEmpty)
      #expect(bf.friends.isEmpty)
    }
  }

  @Test("Cannot DM a non-friend (AC-20)")
  func cannotDmNonFriend() async throws {
    try await TestSupport.withApp { app in
      let a = try await Self.ensureUser(app, email: "dm-a@example.com", username: "dm-a")
      let b = try await Self.ensureUser(app, email: "dm-b@example.com", username: "dm-b")
      try await app.testing().test(
        .POST, "/api/me/dialogs",
        beforeRequest: { r async throws in
          r.headers.bearerAuthorization = BearerAuthorization(token: a.accessToken)
          try r.content.encode(["peerUserId": b.userId])
        },
        afterResponse: { res async in
          #expect(res.status == .forbidden)
        }
      )
    }
  }
}
