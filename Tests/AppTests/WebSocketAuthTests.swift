import Fluent
import Foundation
import NIOCore
import Testing
import Vapor
import VaporTesting

@testable import App

@Suite("WebSocketAuth")
struct WebSocketAuthTests {
  /// `shouldUpgrade` in the controller delegates its decision to
  /// `authorizeUpgrade`. Testing the authorizer directly exercises the
  /// exact same code path the handshake takes, without depending on
  /// whether the inMemory test client fully emulates the HTTP upgrade
  /// handshake. When `authorizeUpgrade` returns nil, Vapor responds to
  /// the upgrade attempt with a non-101 status, so the connection never
  /// gets to send or receive an app frame (AC-56).
  private static func makeRequest(_ app: Application, query: String) -> Request {
    let uri: URI = URI(string: "/ws/realtime" + query)
    return Request(
      application: app,
      method: .GET,
      url: uri,
      on: app.eventLoopGroup.next()
    )
  }

  @Test("Missing token is rejected at handshake (AC-56)")
  func missingTokenRejected() async throws {
    try await TestSupport.withApp { app in
      let req = Self.makeRequest(app, query: "")
      let ctx = try await WebSocketController.authorizeUpgrade(on: req)
      #expect(ctx == nil)
    }
  }

  @Test("Bogus token is rejected at handshake (AC-56, AUTH-4)")
  func bogusTokenRejected() async throws {
    try await TestSupport.withApp { app in
      let req = Self.makeRequest(app, query: "?token=not-a-jwt")
      let ctx = try await WebSocketController.authorizeUpgrade(on: req)
      #expect(ctx == nil)
    }
  }

  @Test("Empty token value is rejected at handshake (AC-56)")
  func emptyTokenRejected() async throws {
    try await TestSupport.withApp { app in
      let req = Self.makeRequest(app, query: "?token=")
      let ctx = try await WebSocketController.authorizeUpgrade(on: req)
      #expect(ctx == nil)
    }
  }

  @Test("Valid access token is accepted at handshake")
  func validTokenAccepted() async throws {
    try await TestSupport.withApp { app in
      let signed = try await FriendshipTests.ensureUser(
        app, email: "wsauth-ok@example.com", username: "wsauth-ok")
      let req = Self.makeRequest(app, query: "?token=\(signed.accessToken)")
      let ctx = try await WebSocketController.authorizeUpgrade(on: req)
      #expect(ctx != nil)
      #expect(ctx?.user.email == "wsauth-ok@example.com")
    }
  }

  @Test("Revoked-session token is rejected (AUTH-4)")
  func revokedSessionRejected() async throws {
    try await TestSupport.withApp { app in
      let signed = try await FriendshipTests.ensureUser(
        app, email: "wsauth-revoked@example.com", username: "wsauth-revoked")
      // Revoke the session; the access token itself is still valid by
      // signature, but the handshake check requires an active session.
      if let sid = UUID(uuidString: signed.sessionId),
        let session = try await Session.find(sid, on: app.db)
      {
        session.revokedAt = Date()
        try await session.save(on: app.db)
      }
      let req = Self.makeRequest(app, query: "?token=\(signed.accessToken)")
      let ctx = try await WebSocketController.authorizeUpgrade(on: req)
      #expect(ctx == nil)
    }
  }
}
