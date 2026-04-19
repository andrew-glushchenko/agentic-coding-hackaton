import Fluent
import Foundation
import Testing
import Vapor
import VaporTesting

@testable import App

@Suite("RateLimit")
struct RateLimitTests {
  @Test("Repeated failed sign-in attempts return 429 (AC-54)")
  func authRateLimitReturns429() async throws {
    try await TestSupport.withApp { app in
      app.setAuthRateLimiter(RateLimiter(capacity: 5, refillPerSecond: 0))
      try await AuthTests.register(app, email: "rl@example.com", username: "rl", password: "supersecret")
      let test = try app.testing()

      var observedStatuses: [HTTPResponseStatus] = []
      for _ in 0..<8 {
        try await test.test(
          .POST, "/api/auth/sign-in",
          beforeRequest: { req async throws in
            try req.content.encode(
              AuthTests.SignInPayload(
                email: "rl@example.com", password: "wrong-password", persistent: false))
          },
          afterResponse: { res async in
            observedStatuses.append(res.status)
          }
        )
      }

      #expect(observedStatuses.contains(.tooManyRequests))
      if let last = observedStatuses.last(where: { $0 == .tooManyRequests }) {
        _ = last
      }
    }
  }

  @Test("429 response includes Retry-After header")
  func retryAfterHeaderPresent() async throws {
    try await TestSupport.withApp { app in
      app.setAuthRateLimiter(RateLimiter(capacity: 1, refillPerSecond: 0))
      let test = try app.testing()
      try await test.test(
        .POST, "/api/auth/sign-in",
        beforeRequest: { req async throws in
          try req.content.encode(
            AuthTests.SignInPayload(
              email: "x@example.com", password: "nope", persistent: false))
        }
      )
      try await test.test(
        .POST, "/api/auth/sign-in",
        beforeRequest: { req async throws in
          try req.content.encode(
            AuthTests.SignInPayload(
              email: "x@example.com", password: "nope", persistent: false))
        },
        afterResponse: { res async in
          #expect(res.status == .tooManyRequests)
          #expect(res.headers.first(name: .retryAfter) != nil)
        }
      )
    }
  }

  @Test("Successful sign-ins under the limit are not throttled")
  func authLimitAllowsHappyPath() async throws {
    try await TestSupport.withApp { app in
      app.setAuthRateLimiter(RateLimiter(capacity: 50, refillPerSecond: 1))
      try await AuthTests.register(app, email: "ok@example.com", username: "okuser", password: "supersecret")
      let test = try app.testing()
      for _ in 0..<3 {
        try await test.test(
          .POST, "/api/auth/sign-in",
          beforeRequest: { req async throws in
            try req.content.encode(
              AuthTests.SignInPayload(
                email: "ok@example.com", password: "supersecret", persistent: false))
          },
          afterResponse: { res async in
            #expect(res.status == .ok)
          }
        )
      }
    }
  }
}
