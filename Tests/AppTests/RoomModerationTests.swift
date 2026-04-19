import Fluent
import Foundation
import Testing
import Vapor
import VaporTesting

@testable import App

@Suite("RoomModeration")
struct RoomModerationTests {
  struct BanView: Content {
    let userId: String
    let username: String
    let bannedByUserId: String
    let createdAt: Date
  }

  struct BansResponse: Content {
    let bans: [BanView]
  }

  private static func promoteToAdmin(
    _ app: Application, by: String, roomId: String, targetUserId: String,
    expect: HTTPResponseStatus = .noContent
  ) async throws {
    try await app.testing().test(
      .PUT, "/api/rooms/\(roomId)/members/\(targetUserId)/admin",
      beforeRequest: { req async throws in
        req.headers.bearerAuthorization = BearerAuthorization(token: by)
      },
      afterResponse: { res async in
        #expect(res.status == expect)
      }
    )
  }

  private static func joinRoom(
    _ app: Application, token: String, roomId: String,
    expect: HTTPResponseStatus = .noContent
  ) async throws {
    try await app.testing().test(
      .POST, "/api/rooms/\(roomId)/join",
      beforeRequest: { req async throws in
        req.headers.bearerAuthorization = BearerAuthorization(token: token)
      },
      afterResponse: { res async in
        #expect(res.status == expect)
      }
    )
  }

  @Test("Admin cannot revoke owner's admin role (AC-26)")
  func ownerAdminIsSticky() async throws {
    try await TestSupport.withApp { app in
      let owner = try await FriendshipTests.ensureUser(
        app, email: "m1-owner@example.com", username: "m1-owner")
      let admin = try await FriendshipTests.ensureUser(
        app, email: "m1-admin@example.com", username: "m1-admin")

      let room = try await RoomTests.createRoom(
        app, token: owner.accessToken, name: "Sticky")
      try await Self.joinRoom(app, token: admin.accessToken, roomId: room.roomId)
      try await Self.promoteToAdmin(
        app, by: owner.accessToken, roomId: room.roomId, targetUserId: admin.userId)

      try await app.testing().test(
        .DELETE, "/api/rooms/\(room.roomId)/members/\(owner.userId)/admin",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: admin.accessToken)
        },
        afterResponse: { res async in
          #expect(res.status == .forbidden)
        }
      )
    }
  }

  @Test("Admin removes a member → banned; rejoin blocked (AC-28, AC-58)")
  func removeMemberBansThem() async throws {
    try await TestSupport.withApp { app in
      let owner = try await FriendshipTests.ensureUser(
        app, email: "m2-owner@example.com", username: "m2-owner")
      let admin = try await FriendshipTests.ensureUser(
        app, email: "m2-admin@example.com", username: "m2-admin")
      let member = try await FriendshipTests.ensureUser(
        app, email: "m2-member@example.com", username: "m2-member")

      let room = try await RoomTests.createRoom(
        app, token: owner.accessToken, name: "Arena")
      try await Self.joinRoom(app, token: admin.accessToken, roomId: room.roomId)
      try await Self.joinRoom(app, token: member.accessToken, roomId: room.roomId)
      try await Self.promoteToAdmin(
        app, by: owner.accessToken, roomId: room.roomId, targetUserId: admin.userId)

      try await app.testing().test(
        .DELETE, "/api/rooms/\(room.roomId)/members/\(member.userId)",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: admin.accessToken)
        },
        afterResponse: { res async in
          #expect(res.status == .noContent)
        }
      )

      try await Self.joinRoom(
        app, token: member.accessToken, roomId: room.roomId, expect: .forbidden)

      var bans: BansResponse?
      try await app.testing().test(
        .GET, "/api/rooms/\(room.roomId)/bans",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: admin.accessToken)
        },
        afterResponse: { res async throws in
          #expect(res.status == .ok)
          bans = try res.content.decode(BansResponse.self)
        }
      )
      let entries = try #require(bans).bans
      #expect(entries.contains { $0.userId == member.userId })
      let entry = try #require(entries.first { $0.userId == member.userId })
      #expect(entry.bannedByUserId == admin.userId)
    }
  }

  @Test("Ban list entries disclose user, banner, createdAt (AC-29)")
  func listBansDiscloseFields() async throws {
    try await TestSupport.withApp { app in
      let owner = try await FriendshipTests.ensureUser(
        app, email: "m3-owner@example.com", username: "m3-owner")
      let member = try await FriendshipTests.ensureUser(
        app, email: "m3-member@example.com", username: "m3-member")
      let room = try await RoomTests.createRoom(
        app, token: owner.accessToken, name: "Hall")
      try await Self.joinRoom(app, token: member.accessToken, roomId: room.roomId)

      try await app.testing().test(
        .DELETE, "/api/rooms/\(room.roomId)/members/\(member.userId)",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: owner.accessToken)
        }
      )

      try await app.testing().test(
        .GET, "/api/rooms/\(room.roomId)/bans",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: owner.accessToken)
        },
        afterResponse: { res async throws in
          #expect(res.status == .ok)
          let resp = try res.content.decode(BansResponse.self)
          let entry = try #require(resp.bans.first)
          #expect(entry.userId == member.userId)
          #expect(entry.bannedByUserId == owner.userId)
          #expect(entry.username == "m3-member")
        }
      )
    }
  }

  @Test("Unbanning allows the user to rejoin (AC-30)")
  func unbanAllowsRejoin() async throws {
    try await TestSupport.withApp { app in
      let owner = try await FriendshipTests.ensureUser(
        app, email: "m4-owner@example.com", username: "m4-owner")
      let member = try await FriendshipTests.ensureUser(
        app, email: "m4-member@example.com", username: "m4-member")
      let room = try await RoomTests.createRoom(
        app, token: owner.accessToken, name: "Gate")
      try await Self.joinRoom(app, token: member.accessToken, roomId: room.roomId)
      try await app.testing().test(
        .DELETE, "/api/rooms/\(room.roomId)/members/\(member.userId)",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: owner.accessToken)
        }
      )

      try await Self.joinRoom(
        app, token: member.accessToken, roomId: room.roomId, expect: .forbidden)

      try await app.testing().test(
        .DELETE, "/api/rooms/\(room.roomId)/bans/\(member.userId)",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: owner.accessToken)
        },
        afterResponse: { res async in
          #expect(res.status == .noContent)
        }
      )

      try await Self.joinRoom(app, token: member.accessToken, roomId: room.roomId)
    }
  }

  @Test("Non-owner admin can demote another admin but not the owner (AC-31)")
  func adminCanDemotePeerButNotOwner() async throws {
    try await TestSupport.withApp { app in
      let owner = try await FriendshipTests.ensureUser(
        app, email: "m5-owner@example.com", username: "m5-owner")
      let a1 = try await FriendshipTests.ensureUser(
        app, email: "m5-a1@example.com", username: "m5-a1")
      let a2 = try await FriendshipTests.ensureUser(
        app, email: "m5-a2@example.com", username: "m5-a2")
      let room = try await RoomTests.createRoom(
        app, token: owner.accessToken, name: "Council")
      try await Self.joinRoom(app, token: a1.accessToken, roomId: room.roomId)
      try await Self.joinRoom(app, token: a2.accessToken, roomId: room.roomId)
      try await Self.promoteToAdmin(
        app, by: owner.accessToken, roomId: room.roomId, targetUserId: a1.userId)
      try await Self.promoteToAdmin(
        app, by: owner.accessToken, roomId: room.roomId, targetUserId: a2.userId)

      try await app.testing().test(
        .DELETE, "/api/rooms/\(room.roomId)/members/\(a2.userId)/admin",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: a1.accessToken)
        },
        afterResponse: { res async in
          #expect(res.status == .noContent)
        }
      )

      try await app.testing().test(
        .DELETE, "/api/rooms/\(room.roomId)/members/\(owner.userId)/admin",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: a1.accessToken)
        },
        afterResponse: { res async in
          #expect(res.status == .forbidden)
        }
      )
    }
  }
}
