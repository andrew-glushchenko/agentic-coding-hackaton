import Fluent
import Foundation
import Testing
import Vapor
import VaporTesting

@testable import App

@Suite("RoomInvitation")
struct RoomInvitationTests {
  struct InvitePayload: Content {
    let inviteeUsername: String
  }

  struct InviteResponse: Content {
    let invitationId: String
    let status: String
  }

  struct MyInvitationView: Content {
    let invitationId: String
    let roomId: String
    let roomName: String
    let inviterUserId: String
    let createdAt: Date
  }

  struct MyInvitationsResponse: Content {
    let invitations: [MyInvitationView]
  }

  struct PublicCatalogResponse: Content {
    let items: [RoomTests.PublicCatalogItem]
    let nextCursor: String?
  }

  @Test("Private room hidden from catalog; EP-27 returns 404; invitation grants access (AC-23)")
  func privateRoomViaInvitation() async throws {
    try await TestSupport.withApp { app in
      let owner = try await FriendshipTests.ensureUser(
        app, email: "inv1-owner@example.com", username: "inv1-owner")
      let guest = try await FriendshipTests.ensureUser(
        app, email: "inv1-guest@example.com", username: "inv1-guest")

      let room = try await RoomTests.createRoom(
        app, token: owner.accessToken, name: "Private Club", visibility: "private")

      try await app.testing().test(
        .GET, "/api/rooms/public",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: guest.accessToken)
        },
        afterResponse: { res async throws in
          #expect(res.status == .ok)
          let catalog = try res.content.decode(PublicCatalogResponse.self)
          #expect(!catalog.items.contains { $0.name == "Private Club" })
        }
      )

      try await app.testing().test(
        .POST, "/api/rooms/\(room.roomId)/join",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: guest.accessToken)
        },
        afterResponse: { res async in
          #expect(res.status == .notFound)
        }
      )

      var invitationId: String?
      try await app.testing().test(
        .POST, "/api/rooms/\(room.roomId)/invitations",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: owner.accessToken)
          try req.content.encode(InvitePayload(inviteeUsername: "inv1-guest"))
        },
        afterResponse: { res async throws in
          #expect(res.status == .created)
          let payload = try res.content.decode(InviteResponse.self)
          #expect(payload.status == "pending")
          invitationId = payload.invitationId
        }
      )
      let invId = try #require(invitationId)

      try await app.testing().test(
        .POST, "/api/me/invitations/\(invId)/accept",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: guest.accessToken)
        },
        afterResponse: { res async in
          #expect(res.status == .noContent)
        }
      )

      try await app.testing().test(
        .GET, "/api/rooms/\(room.roomId)",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: guest.accessToken)
        },
        afterResponse: { res async in
          #expect(res.status == .ok)
        }
      )
    }
  }

  @Test("Invitation accept joins; decline does not (AC-34)")
  func invitationAcceptAndDecline() async throws {
    try await TestSupport.withApp { app in
      let owner = try await FriendshipTests.ensureUser(
        app, email: "inv2-owner@example.com", username: "inv2-owner")
      let y = try await FriendshipTests.ensureUser(
        app, email: "inv2-y@example.com", username: "inv2-y")
      let z = try await FriendshipTests.ensureUser(
        app, email: "inv2-z@example.com", username: "inv2-z")

      let room = try await RoomTests.createRoom(
        app, token: owner.accessToken, name: "Listening Room", visibility: "private")

      var invY: String?
      try await app.testing().test(
        .POST, "/api/rooms/\(room.roomId)/invitations",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: owner.accessToken)
          try req.content.encode(InvitePayload(inviteeUsername: "inv2-y"))
        },
        afterResponse: { res async throws in
          invY = try res.content.decode(InviteResponse.self).invitationId
        }
      )
      var invZ: String?
      try await app.testing().test(
        .POST, "/api/rooms/\(room.roomId)/invitations",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: owner.accessToken)
          try req.content.encode(InvitePayload(inviteeUsername: "inv2-z"))
        },
        afterResponse: { res async throws in
          invZ = try res.content.decode(InviteResponse.self).invitationId
        }
      )
      let yId = try #require(invY)
      let zId = try #require(invZ)

      try await app.testing().test(
        .GET, "/api/me/invitations",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: y.accessToken)
        },
        afterResponse: { res async throws in
          let list = try res.content.decode(MyInvitationsResponse.self)
          #expect(list.invitations.contains { $0.invitationId == yId })
        }
      )

      try await app.testing().test(
        .POST, "/api/me/invitations/\(yId)/accept",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: y.accessToken)
        },
        afterResponse: { res async in
          #expect(res.status == .noContent)
        }
      )
      try await app.testing().test(
        .GET, "/api/rooms/\(room.roomId)",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: y.accessToken)
        },
        afterResponse: { res async in
          #expect(res.status == .ok)
        }
      )

      try await app.testing().test(
        .POST, "/api/me/invitations/\(zId)/decline",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: z.accessToken)
        },
        afterResponse: { res async in
          #expect(res.status == .noContent)
        }
      )
      try await app.testing().test(
        .GET, "/api/rooms/\(room.roomId)",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: z.accessToken)
        },
        afterResponse: { res async in
          #expect(res.status == .notFound)
        }
      )
    }
  }
}
