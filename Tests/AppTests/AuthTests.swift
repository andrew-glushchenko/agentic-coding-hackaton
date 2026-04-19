import Fluent
import Foundation
import Testing
import Vapor
import VaporTesting

@testable import App

@Suite("Auth")
struct AuthTests {
  struct RegisterPayload: Content {
    let email: String
    let username: String
    let password: String
  }

  struct SignInPayload: Content {
    let email: String
    let password: String
    let persistent: Bool?
  }

  struct SignInResponseDTO: Content {
    let userId: String
    let sessionId: String
    let sessionExpiresAt: Date
    let persistent: Bool
    let accessToken: String
    let accessTokenExpiresAt: Date
    let sessionSecret: String
  }

  struct MeResponseDTO: Content {
    let userId: String
    let username: String
    let email: String
    let createdAt: Date
  }

  struct RefreshPayload: Content {
    let sessionSecret: String
  }

  struct RefreshResponseDTO: Content {
    let accessToken: String
    let accessTokenExpiresAt: Date
    let sessionExpiresAt: Date
  }

  static func register(
    _ app: Application,
    email: String,
    username: String,
    password: String
  ) async throws {
    try await app.testing().test(
      .POST, "/api/auth/register",
      beforeRequest: { req async throws in
        try req.content.encode(
          RegisterPayload(email: email, username: username, password: password))
      }
    )
  }

  static func signIn(
    _ app: Application,
    email: String,
    password: String,
    persistent: Bool = false
  ) async throws -> SignInResponseDTO {
    var result: SignInResponseDTO?
    try await app.testing().test(
      .POST, "/api/auth/sign-in",
      beforeRequest: { req async throws in
        try req.content.encode(
          SignInPayload(email: email, password: password, persistent: persistent))
      },
      afterResponse: { res async throws in
        result = try res.content.decode(SignInResponseDTO.self)
      }
    )
    return try #require(result)
  }

  @Test("EP-1 register creates account and never echoes password (AC-10)")
  func registerCreatesAccount() async throws {
    try await TestSupport.withApp { app in
      try await app.testing().test(
        .POST, "/api/auth/register",
        beforeRequest: { req async throws in
          try req.content.encode(
            RegisterPayload(
              email: "alice@example.com", username: "alice", password: "supersecret"))
        },
        afterResponse: { res async in
          #expect(res.status == .created)
          let body = res.body.string
          #expect(!body.contains("supersecret"))
          #expect(!body.lowercased().contains("password"))
          #expect(body.contains("alice"))
        }
      )
    }
  }

  @Test("EP-1 rejects duplicate email with 409 (AC-2)")
  func registerDuplicateEmail() async throws {
    try await TestSupport.withApp { app in
      let test = try app.testing()
      try await test.test(
        .POST, "/api/auth/register",
        beforeRequest: { req async throws in
          try req.content.encode(
            RegisterPayload(
              email: "bob@example.com", username: "bob", password: "supersecret"))
        }
      )
      try await test.test(
        .POST, "/api/auth/register",
        beforeRequest: { req async throws in
          try req.content.encode(
            RegisterPayload(
              email: "BOB@example.com", username: "bob2", password: "supersecret"))
        },
        afterResponse: { res async in
          #expect(res.status == .conflict)
          #expect(res.body.string.contains("email"))
        }
      )
      let count = try await User.query(on: app.db).filter(\.$emailKey == "bob@example.com")
        .count()
      #expect(count == 1)
    }
  }

  @Test("EP-1 rejects duplicate username with 409 (AC-3)")
  func registerDuplicateUsername() async throws {
    try await TestSupport.withApp { app in
      let test = try app.testing()
      try await test.test(
        .POST, "/api/auth/register",
        beforeRequest: { req async throws in
          try req.content.encode(
            RegisterPayload(
              email: "carol@example.com", username: "carol", password: "supersecret"))
        }
      )
      try await test.test(
        .POST, "/api/auth/register",
        beforeRequest: { req async throws in
          try req.content.encode(
            RegisterPayload(
              email: "carol2@example.com", username: "CAROL", password: "supersecret"))
        },
        afterResponse: { res async in
          #expect(res.status == .conflict)
          #expect(res.body.string.contains("username"))
        }
      )
    }
  }

  @Test("Register then GET /me returns the account (AC-1)")
  func registerThenGetMe() async throws {
    try await TestSupport.withApp { app in
      try await Self.register(app, email: "dan@example.com", username: "dan", password: "supersecret")
      let sign = try await Self.signIn(app, email: "dan@example.com", password: "supersecret")
      try await app.testing().test(
        .GET, "/api/me",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: sign.accessToken)
        },
        afterResponse: { res async throws in
          #expect(res.status == .ok)
          let me = try res.content.decode(MeResponseDTO.self)
          #expect(me.userId == sign.userId)
          #expect(me.username == "dan")
          #expect(me.email == "dan@example.com")
        }
      )
    }
  }

  @Test("No username-change endpoint exists (AC-4)")
  func usernameIsImmutable() async throws {
    try await TestSupport.withApp { app in
      try await Self.register(app, email: "eve@example.com", username: "eve", password: "supersecret")
      let sign = try await Self.signIn(app, email: "eve@example.com", password: "supersecret")
      for path in ["/api/me/username", "/api/me", "/api/users/me/username"] {
        for method in [HTTPMethod.PATCH, .PUT, .POST] {
          try await app.testing().test(
            method, path,
            beforeRequest: { req async throws in
              req.headers.bearerAuthorization = BearerAuthorization(token: sign.accessToken)
              try req.content.encode(["username": "evelyn"])
            },
            afterResponse: { res async in
              let ok = res.status == .notFound || res.status == .methodNotAllowed
                || res.status == .unprocessableEntity
              #expect(ok, "expected 404/405/422 for \(method) \(path), got \(res.status)")
            }
          )
        }
      }
      let user = try await User.query(on: app.db).filter(\.$emailKey == "eve@example.com").first()
      #expect(user?.username == "eve")
    }
  }

  @Test("Sign-in with correct credentials returns active session; wrong password returns 401 (AC-5)")
  func signInSuccessAndFailure() async throws {
    try await TestSupport.withApp { app in
      try await Self.register(app, email: "frank@example.com", username: "frank", password: "supersecret")
      let sign = try await Self.signIn(app, email: "frank@example.com", password: "supersecret")
      #expect(!sign.sessionId.isEmpty)
      #expect(!sign.accessToken.isEmpty)

      try await app.testing().test(
        .POST, "/api/auth/sign-in",
        beforeRequest: { req async throws in
          try req.content.encode(
            SignInPayload(email: "frank@example.com", password: "wrong-password", persistent: false))
        },
        afterResponse: { res async in
          #expect(res.status == .unauthorized)
        }
      )

      let frank = try #require(
        try await User.query(on: app.db).filter(\.$emailKey == "frank@example.com").first())
      let sessionCount = try await Session.query(on: app.db)
        .filter(\.$userID == frank.id!)
        .count()
      #expect(sessionCount == 1)
    }
  }

  @Test("Sign-in works immediately after register without email verification (AC-11)")
  func signInImmediatelyAfterRegister() async throws {
    try await TestSupport.withApp { app in
      try await Self.register(app, email: "grace@example.com", username: "grace", password: "supersecret")
      let sign = try await Self.signIn(app, email: "grace@example.com", password: "supersecret")
      #expect(!sign.accessToken.isEmpty)
    }
  }
}
