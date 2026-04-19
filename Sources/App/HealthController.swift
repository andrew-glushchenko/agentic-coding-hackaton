import Fluent
import Redis
import SQLKit
import Vapor

struct HealthController {
  struct HealthResponse: Content {
    let status: String
  }

  func check(_ req: Request) async throws -> HealthResponse {
    var ok = true

    if let sql = req.db as? SQLDatabase {
      do { try await sql.raw("SELECT 1").run() } catch { ok = false }
    } else {
      ok = false
    }

    do {
      _ = try await req.application.redis.ping().get()
    } catch {
      ok = false
    }

    return HealthResponse(status: ok ? "ok" : "degraded")
  }
}
