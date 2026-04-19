import Fluent
import Foundation
import Testing
import Vapor
import VaporTesting

@testable import App

@Suite("Session")
struct SessionTests {
  typealias RegisterPayload = AuthTests.RegisterPayload
  typealias SignInPayload = AuthTests.SignInPayload
  typealias SignInResponseDTO = AuthTests.SignInResponseDTO
  typealias RefreshPayload = AuthTests.RefreshPayload
  typealias RefreshResponseDTO = AuthTests.RefreshResponseDTO

  struct SessionView: Content {
    let sessionId: String
    let userAgentSummary: String
    let networkAddress: String
    let createdAt: Date
    let lastActiveAt: Date
    let current: Bool
  }

  struct SessionsResponseDTO: Content {
    let sessions: [SessionView]
  }

  @Test("Sign-out invalidates only the calling session (AC-6)")
  func signOutAffectsOnlyCaller() async throws {
    try await TestSupport.withApp { app in
      try await AuthTests.register(app, email: "hal@example.com", username: "hal", password: "supersecret")
      let signA = try await AuthTests.signIn(app, email: "hal@example.com", password: "supersecret")
      let signB = try await AuthTests.signIn(app, email: "hal@example.com", password: "supersecret")
      #expect(signA.sessionId != signB.sessionId)

      try await app.testing().test(
        .POST, "/api/auth/sign-out",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: signA.accessToken)
        },
        afterResponse: { res async in
          #expect(res.status == .noContent)
        }
      )

      try await app.testing().test(
        .GET, "/api/me",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: signA.accessToken)
        },
        afterResponse: { res async in
          #expect(res.status == .unauthorized)
        }
      )

      try await app.testing().test(
        .GET, "/api/me",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: signB.accessToken)
        },
        afterResponse: { res async in
          #expect(res.status == .ok)
        }
      )
    }
  }

  @Test("Persistent session refresh survives 24h inactivity (AC-7, AC-48)")
  func persistentSessionSurvivesIdle() async throws {
    try await TestSupport.withApp { app in
      try await AuthTests.register(app, email: "ivy@example.com", username: "ivy", password: "supersecret")
      let sign = try await AuthTests.signIn(app, email: "ivy@example.com", password: "supersecret", persistent: true)

      let sessionID = try #require(UUID(uuidString: sign.sessionId))
      let session = try #require(try await Session.find(sessionID, on: app.db))
      session.createdAt = Date().addingTimeInterval(-25 * 3600)
      session.lastActiveAt = session.createdAt
      try await session.save(on: app.db)

      try await app.testing().test(
        .POST, "/api/auth/refresh",
        beforeRequest: { req async throws in
          try req.content.encode(RefreshPayload(sessionSecret: sign.sessionSecret))
        },
        afterResponse: { res async throws in
          #expect(res.status == .ok)
          let refreshed = try res.content.decode(RefreshResponseDTO.self)
          #expect(!refreshed.accessToken.isEmpty)
        }
      )
    }
  }

  @Test("Non-persistent session expires after TTL window (AC-7)")
  func nonPersistentSessionExpires() async throws {
    try await TestSupport.withApp { app in
      try await AuthTests.register(app, email: "jack@example.com", username: "jack", password: "supersecret")
      let sign = try await AuthTests.signIn(app, email: "jack@example.com", password: "supersecret", persistent: false)
      let sessionID = try #require(UUID(uuidString: sign.sessionId))
      let session = try #require(try await Session.find(sessionID, on: app.db))
      session.createdAt = Date().addingTimeInterval(-25 * 3600)
      session.lastActiveAt = session.createdAt
      try await session.save(on: app.db)

      try await app.testing().test(
        .POST, "/api/auth/refresh",
        beforeRequest: { req async throws in
          try req.content.encode(RefreshPayload(sessionSecret: sign.sessionSecret))
        },
        afterResponse: { res async in
          #expect(res.status == .unauthorized)
        }
      )
    }
  }

  @Test("Sessions list includes user-agent and network-address for each active session (AC-15)")
  func listSessionsIncludesMetadata() async throws {
    try await TestSupport.withApp { app in
      try await AuthTests.register(app, email: "kay@example.com", username: "kay", password: "supersecret")
      let _ = try await AuthTests.signIn(app, email: "kay@example.com", password: "supersecret")
      let second = try await AuthTests.signIn(app, email: "kay@example.com", password: "supersecret")

      try await app.testing().test(
        .GET, "/api/me/sessions",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: second.accessToken)
        },
        afterResponse: { res async throws in
          #expect(res.status == .ok)
          let dto = try res.content.decode(SessionsResponseDTO.self)
          #expect(dto.sessions.count >= 2)
          for s in dto.sessions {
            #expect(!s.userAgentSummary.isEmpty)
            #expect(!s.networkAddress.isEmpty)
          }
          #expect(dto.sessions.contains(where: { $0.current }))
        }
      )
    }
  }

  @Test("Revoking a session invalidates its access token on next request (AC-16)")
  func revokedSessionRejectsSubsequentRequest() async throws {
    try await TestSupport.withApp { app in
      try await AuthTests.register(app, email: "lee@example.com", username: "lee", password: "supersecret")
      let signA = try await AuthTests.signIn(app, email: "lee@example.com", password: "supersecret")
      let signB = try await AuthTests.signIn(app, email: "lee@example.com", password: "supersecret")

      try await app.testing().test(
        .DELETE, "/api/me/sessions/\(signA.sessionId)",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: signB.accessToken)
        },
        afterResponse: { res async in
          #expect(res.status == .noContent)
        }
      )

      try await app.testing().test(
        .GET, "/api/me",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: signA.accessToken)
        },
        afterResponse: { res async in
          #expect(res.status == .unauthorized)
        }
      )

      try await app.testing().test(
        .GET, "/api/me",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: signB.accessToken)
        },
        afterResponse: { res async in
          #expect(res.status == .ok)
        }
      )
    }
  }

  @Test("Cross-user session revoke is forbidden (AC-16 isolation)")
  func crossUserSessionRevokeForbidden() async throws {
    try await TestSupport.withApp { app in
      try await AuthTests.register(app, email: "mia@example.com", username: "mia", password: "supersecret")
      try await AuthTests.register(app, email: "ned@example.com", username: "ned", password: "supersecret")
      let mia = try await AuthTests.signIn(app, email: "mia@example.com", password: "supersecret")
      let ned = try await AuthTests.signIn(app, email: "ned@example.com", password: "supersecret")

      try await app.testing().test(
        .DELETE, "/api/me/sessions/\(ned.sessionId)",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: mia.accessToken)
        },
        afterResponse: { res async in
          #expect(res.status == .forbidden)
        }
      )
    }
  }
}
