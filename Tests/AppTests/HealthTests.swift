import Testing
import VaporTesting

@testable import App

@Suite("Health")
struct HealthTests {
  @Test("EP-54 health returns ok")
  func healthOk() async throws {
    try await TestSupport.withApp { app in
      try await app.testing().test(
        .GET, "/api/health",
        afterResponse: { res async in
          #expect(res.status == .ok)
          #expect(res.body.string.contains("status"))
        }
      )
    }
  }
}
