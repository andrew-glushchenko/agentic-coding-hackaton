import Fluent
import Foundation
import Testing
import Vapor
import VaporTesting

@testable import App

@Suite("PasswordReset")
struct PasswordResetTests {
  struct ResetRequestPayload: Content {
    let email: String
  }

  struct ResetConfirmPayload: Content {
    let credential: String
    let newPassword: String
  }

  struct ChangePayload: Content {
    let currentPassword: String
    let newPassword: String
  }

  private func extractCredential(from body: String) -> String? {
    guard let range = body.range(of: "credential to reset your password: ") else { return nil }
    let tail = body[range.upperBound...]
    return tail.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  @Test("Password reset happy path is single-use (AC-8)")
  func passwordResetHappyPathIsSingleUse() async throws {
    try await TestSupport.withApp { app in
      let mailer = CapturingMailer()
      app.mail = mailer

      try await AuthTests.register(app, email: "pat@example.com", username: "pat", password: "oldsecretpwd")

      let test = try app.testing()
      try await test.test(
        .POST, "/api/auth/password-reset/request",
        beforeRequest: { req async throws in
          try req.content.encode(ResetRequestPayload(email: "pat@example.com"))
        },
        afterResponse: { res async in
          #expect(res.status == .noContent)
        }
      )

      let mails = await mailer.captured()
      let sent = try #require(mails.first)
      let credential = try #require(extractCredential(from: sent.body))

      try await test.test(
        .POST, "/api/auth/password-reset/confirm",
        beforeRequest: { req async throws in
          try req.content.encode(
            ResetConfirmPayload(credential: credential, newPassword: "newsecretpwd"))
        },
        afterResponse: { res async in
          #expect(res.status == .noContent)
        }
      )

      try await test.test(
        .POST, "/api/auth/sign-in",
        beforeRequest: { req async throws in
          try req.content.encode(
            AuthTests.SignInPayload(
              email: "pat@example.com", password: "newsecretpwd", persistent: false))
        },
        afterResponse: { res async in
          #expect(res.status == .ok)
        }
      )

      try await test.test(
        .POST, "/api/auth/sign-in",
        beforeRequest: { req async throws in
          try req.content.encode(
            AuthTests.SignInPayload(
              email: "pat@example.com", password: "oldsecretpwd", persistent: false))
        },
        afterResponse: { res async in
          #expect(res.status == .unauthorized)
        }
      )

      try await test.test(
        .POST, "/api/auth/password-reset/confirm",
        beforeRequest: { req async throws in
          try req.content.encode(
            ResetConfirmPayload(credential: credential, newPassword: "anothersecret"))
        },
        afterResponse: { res async in
          #expect(res.status == .unauthorized)
        }
      )
    }
  }

  @Test("Password reset request is 204 regardless of email existence (AC-8 privacy)")
  func resetRequestNeverLeaksExistence() async throws {
    try await TestSupport.withApp { app in
      app.mail = CapturingMailer()
      let test = try app.testing()
      try await test.test(
        .POST, "/api/auth/password-reset/request",
        beforeRequest: { req async throws in
          try req.content.encode(ResetRequestPayload(email: "ghost@example.com"))
        },
        afterResponse: { res async in
          #expect(res.status == .noContent)
        }
      )
    }
  }

  @Test("Password change requires correct current password (AC-9)")
  func passwordChangeRequiresCurrent() async throws {
    try await TestSupport.withApp { app in
      try await AuthTests.register(app, email: "quinn@example.com", username: "quinn", password: "oldsecretpwd")
      let sign = try await AuthTests.signIn(app, email: "quinn@example.com", password: "oldsecretpwd")
      let test = try app.testing()

      try await test.test(
        .POST, "/api/auth/password-change",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: sign.accessToken)
          try req.content.encode(
            ChangePayload(currentPassword: "wrongpassword", newPassword: "newsecretpwd"))
        },
        afterResponse: { res async in
          #expect(res.status == .unauthorized)
        }
      )

      try await test.test(
        .POST, "/api/auth/sign-in",
        beforeRequest: { req async throws in
          try req.content.encode(
            AuthTests.SignInPayload(
              email: "quinn@example.com", password: "oldsecretpwd", persistent: false))
        },
        afterResponse: { res async in
          #expect(res.status == .ok)
        }
      )

      try await test.test(
        .POST, "/api/auth/password-change",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: sign.accessToken)
          try req.content.encode(
            ChangePayload(currentPassword: "oldsecretpwd", newPassword: "newsecretpwd"))
        },
        afterResponse: { res async in
          #expect(res.status == .noContent)
        }
      )

      try await test.test(
        .POST, "/api/auth/sign-in",
        beforeRequest: { req async throws in
          try req.content.encode(
            AuthTests.SignInPayload(
              email: "quinn@example.com", password: "oldsecretpwd", persistent: false))
        },
        afterResponse: { res async in
          #expect(res.status == .unauthorized)
        }
      )

      try await test.test(
        .POST, "/api/auth/sign-in",
        beforeRequest: { req async throws in
          try req.content.encode(
            AuthTests.SignInPayload(
              email: "quinn@example.com", password: "newsecretpwd", persistent: false))
        },
        afterResponse: { res async in
          #expect(res.status == .ok)
        }
      )
    }
  }

  @Test("Password change revokes other sessions but keeps caller's session")
  func passwordChangeRevokesOtherSessions() async throws {
    try await TestSupport.withApp { app in
      try await AuthTests.register(app, email: "ray@example.com", username: "ray", password: "oldsecretpwd")
      let a = try await AuthTests.signIn(app, email: "ray@example.com", password: "oldsecretpwd")
      let b = try await AuthTests.signIn(app, email: "ray@example.com", password: "oldsecretpwd")

      let test = try app.testing()
      try await test.test(
        .POST, "/api/auth/password-change",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: a.accessToken)
          try req.content.encode(
            ChangePayload(currentPassword: "oldsecretpwd", newPassword: "newsecretpwd"))
        },
        afterResponse: { res async in
          #expect(res.status == .noContent)
        }
      )

      try await test.test(
        .GET, "/api/me",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: a.accessToken)
        },
        afterResponse: { res async in
          #expect(res.status == .ok)
        }
      )

      try await test.test(
        .GET, "/api/me",
        beforeRequest: { req async throws in
          req.headers.bearerAuthorization = BearerAuthorization(token: b.accessToken)
        },
        afterResponse: { res async in
          #expect(res.status == .unauthorized)
        }
      )
    }
  }
}
