import Logging
import Vapor

@main
struct Entrypoint {
  static func main() async throws {
    var env = try Environment.detect()
    try LoggingSystem.bootstrap(from: &env)
    let app = try await Application.make(env)
    do {
      try await configure(app)
    } catch {
      try? await app.asyncShutdown()
      throw error
    }
    // Drain WebSocket connections gracefully on SIGTERM / SIGINT before
    // the HTTP server teardown closes the loops out from under them.
    app.lifecycle.use(WebSocketDrainLifecycle())
    try await app.execute()
    try await app.asyncShutdown()
  }
}

struct WebSocketDrainLifecycle: LifecycleHandler {
  func shutdown(_ app: Application) {
    let hub = app.webSocketHub
    let group = DispatchGroup()
    group.enter()
    Task {
      await hub.closeAll()
      group.leave()
    }
    _ = group.wait(timeout: .now() + .seconds(5))
  }
}
