import Fluent
import Testing
import Vapor
import VaporTesting

@testable import App

actor TestSerializer {
  static let shared = TestSerializer()
  private var isBusy = false
  private var waiters: [CheckedContinuation<Void, Never>] = []

  func acquire() async {
    if !isBusy {
      isBusy = true
      return
    }
    await withCheckedContinuation { cont in
      waiters.append(cont)
    }
  }

  func release() {
    if !waiters.isEmpty {
      let next = waiters.removeFirst()
      next.resume()
    } else {
      isBusy = false
    }
  }
}

enum TestSupport {
  static func withApp(
    environment: Environment = .testing,
    _ test: (Application) async throws -> Void
  ) async throws {
    await TestSerializer.shared.acquire()

    let app: Application
    do {
      app = try await Application.make(environment)
    } catch {
      await TestSerializer.shared.release()
      throw error
    }

    do {
      try await configure(app)
      try await app.autoRevert()
      try await app.autoMigrate()
      try await test(app)
      try await app.autoRevert()
    } catch {
      try? await app.autoRevert()
      try? await app.asyncShutdown()
      await TestSerializer.shared.release()
      throw error
    }

    try await app.asyncShutdown()
    await TestSerializer.shared.release()
  }
}
