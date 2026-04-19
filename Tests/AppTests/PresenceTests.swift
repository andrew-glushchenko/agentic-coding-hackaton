import Fluent
import Foundation
import Testing
import Vapor
import VaporTesting

@testable import App

@Suite("Presence")
struct PresenceTests {
  /// Insert a PresenceTab row bypassing the WS layer so we can drive the
  /// FR-16..FR-19 state machine deterministically under synthetic clocks.
  private static func openTab(
    _ app: Application, sessionID: UUID, userID: UUID,
    lastActivityAt: Date = Date(), closedAt: Date? = nil
  ) async throws -> PresenceTab {
    let tab = PresenceTab(
      sessionID: sessionID, userID: userID,
      openedAt: lastActivityAt, lastActivityAt: lastActivityAt,
      closedAt: closedAt)
    try await tab.save(on: app.db)
    return tab
  }

  @Test("Activity on any of two tabs keeps user online; both-idle turns AFK; all-closed turns offline (AC-14, AC-57)")
  func multiTabAggregation() async throws {
    try await TestSupport.withApp { app in
      let signed = try await FriendshipTests.ensureUser(
        app, email: "pres-multi@example.com", username: "pres-multi")
      let userID = UUID(uuidString: signed.userId)!
      let sessionID = UUID(uuidString: signed.sessionId)!

      let now = Date()
      let longAgo = now.addingTimeInterval(-120)

      // Tab A has recent activity; Tab B is stale.
      let tabA = try await Self.openTab(
        app, sessionID: sessionID, userID: userID, lastActivityAt: now)
      let tabB = try await Self.openTab(
        app, sessionID: sessionID, userID: userID, lastActivityAt: longAgo)

      let p1 = try await PresenceService.compute(userID: userID, now: now, on: app.db)
      #expect(p1 == .online, "AC-14/AC-57: one recent tab → online")

      // Make tabA stale as well → both tabs idle >60 s → AFK.
      tabA.lastActivityAt = longAgo
      try await tabA.save(on: app.db)
      let p2 = try await PresenceService.compute(userID: userID, now: now, on: app.db)
      #expect(p2 == .afk, "AC-14: all tabs idle >60 s → AFK")

      // Close both tabs → offline.
      tabA.closedAt = now
      tabB.closedAt = now
      try await tabA.save(on: app.db)
      try await tabB.save(on: app.db)
      let p3 = try await PresenceService.compute(userID: userID, now: now, on: app.db)
      #expect(p3 == .offline, "AC-14/AC-50: no open tabs → offline")
    }
  }

  @Test("EP-52 tab-activity records a tab and reports the user online (FR-17)")
  func tabActivityEndpoint() async throws {
    try await TestSupport.withApp { app in
      let signed = try await FriendshipTests.ensureUser(
        app, email: "pres-ep52@example.com", username: "pres-ep52")
      try await app.testing().test(
        .POST, "/api/me/activity",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: signed.accessToken)
          try req.content.encode(["tabId": "tab-one"])
        },
        afterResponse: { res async in
          #expect(res.status == .noContent)
        }
      )
      let userID = UUID(uuidString: signed.userId)!
      let presence = try await PresenceService.compute(userID: userID, on: app.db)
      #expect(presence == .online)
    }
  }

  @Test("Presence scope includes confirmed friends and room co-members (WS-3)")
  func presenceScopeExpands() async throws {
    try await TestSupport.withApp { app in
      let subject = try await FriendshipTests.ensureUser(
        app, email: "pres-sub@example.com", username: "pres-sub")
      let friend = try await FriendshipTests.ensureUser(
        app, email: "pres-fr@example.com", username: "pres-fr")
      let stranger = try await FriendshipTests.ensureUser(
        app, email: "pres-str@example.com", username: "pres-str")

      // Establish friendship subject<->friend.
      let req = try await FriendshipTests.sendRequest(
        app, token: subject.accessToken, targetUsername: "pres-fr")
      try await app.testing().test(
        .POST, "/api/me/friend-requests/\(req.requestId)/accept",
        beforeRequest: { r async throws in
          r.headers.bearerAuthorization = BearerAuthorization(token: friend.accessToken)
        }
      )

      // stranger co-shares a room with subject.
      let room = try await RoomTests.createRoom(
        app, token: subject.accessToken, name: "PresScope")
      try await app.testing().test(
        .POST, "/api/rooms/\(room.roomId)/join",
        beforeRequest: { r async throws in
          r.headers.bearerAuthorization = BearerAuthorization(token: stranger.accessToken)
        }
      )

      let subjectID = UUID(uuidString: subject.userId)!
      let friendID = UUID(uuidString: friend.userId)!
      let strangerID = UUID(uuidString: stranger.userId)!
      let scope = try await ConversationDispatch.presenceScope(
        subjectUserID: subjectID, on: app.db)

      #expect(scope.contains(subjectID))
      #expect(scope.contains(friendID))
      #expect(scope.contains(strangerID))
    }
  }

  @Test("Online→offline transition is detected when all tabs close (AC-50)")
  func offlineTransitionDetected() async throws {
    try await TestSupport.withApp { app in
      let signed = try await FriendshipTests.ensureUser(
        app, email: "pres-off@example.com", username: "pres-off")
      let userID = UUID(uuidString: signed.userId)!
      let sessionID = UUID(uuidString: signed.sessionId)!

      let now = Date()
      let tab = try await Self.openTab(
        app, sessionID: sessionID, userID: userID, lastActivityAt: now)

      // First recompute should return (.online, previous=nil).
      let first = try await app.presenceService.recompute(
        userID: userID, now: now, on: app.db)
      #expect(first.new == .online)

      tab.closedAt = now
      try await tab.save(on: app.db)

      // Second recompute should transition to offline.
      let second = try await app.presenceService.recompute(
        userID: userID, now: now, on: app.db)
      #expect(second.previous == .online)
      #expect(second.new == .offline)
    }
  }
}
