import Fluent
import Foundation
import Testing
import Vapor
import VaporTesting

@testable import App

@Suite("UserDirectory")
struct UserDirectoryTests {
  struct LookupDTO: Content {
    let userId: String
    let username: String
    let presence: String
  }

  @Test("EP-11 returns target's public identity (AC-47)")
  func lookupExistingUser() async throws {
    try await TestSupport.withApp { app in
      try await AuthTests.register(app, email: "u1@example.com", username: "userone", password: "supersecret")
      try await AuthTests.register(app, email: "u2@example.com", username: "usertwo", password: "supersecret")
      let sign = try await AuthTests.signIn(app, email: "u1@example.com", password: "supersecret")

      try await app.testing().test(
        .GET, "/api/users/by-username/usertwo",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: sign.accessToken)
        },
        afterResponse: { res async throws in
          #expect(res.status == .ok)
          let dto = try res.content.decode(LookupDTO.self)
          #expect(dto.username == "usertwo")
          #expect(!dto.userId.isEmpty)
          let valid = ["online", "AFK", "offline"]
          #expect(valid.contains(dto.presence))
        }
      )
    }
  }

  @Test("EP-11 is case-insensitive (matches normalized username)")
  func lookupCaseInsensitive() async throws {
    try await TestSupport.withApp { app in
      try await AuthTests.register(app, email: "u3@example.com", username: "Alpha", password: "supersecret")
      try await AuthTests.register(app, email: "u4@example.com", username: "viewer", password: "supersecret")
      let sign = try await AuthTests.signIn(app, email: "u4@example.com", password: "supersecret")

      try await app.testing().test(
        .GET, "/api/users/by-username/ALPHA",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: sign.accessToken)
        },
        afterResponse: { res async throws in
          #expect(res.status == .ok)
          let dto = try res.content.decode(LookupDTO.self)
          #expect(dto.username == "Alpha")
        }
      )
    }
  }

  @Test("EP-11 returns 404 for nonexistent username (AC-47)")
  func lookupNonexistentUser() async throws {
    try await TestSupport.withApp { app in
      try await AuthTests.register(app, email: "u5@example.com", username: "viewer2", password: "supersecret")
      let sign = try await AuthTests.signIn(app, email: "u5@example.com", password: "supersecret")

      try await app.testing().test(
        .GET, "/api/users/by-username/ghostuser",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: sign.accessToken)
        },
        afterResponse: { res async in
          #expect(res.status == .notFound)
        }
      )
    }
  }

  @Test("EP-11 requires authentication")
  func lookupRequiresAuth() async throws {
    try await TestSupport.withApp { app in
      try await app.testing().test(
        .GET, "/api/users/by-username/anyone",
        afterResponse: { res async in
          #expect(res.status == .unauthorized)
        }
      )
    }
  }
}
