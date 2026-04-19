import Foundation
import Vapor

struct RateLimitMiddleware: AsyncMiddleware {
  let scope: String
  let keyExtractor: @Sendable (Request) -> String
  let limiter: @Sendable (Request) -> RateLimiter

  init(
    scope: String,
    keyExtractor: @escaping @Sendable (Request) -> String = { req in
      req.remoteAddress?.ipAddress ?? "unknown"
    },
    limiter: @escaping @Sendable (Request) -> RateLimiter = { req in
      req.application.authRateLimiter
    }
  ) {
    self.scope = scope
    self.keyExtractor = keyExtractor
    self.limiter = limiter
  }

  func respond(to request: Request, chainingTo next: AsyncResponder) async throws -> Response {
    let key = "\(scope):\(keyExtractor(request))"
    let rl = limiter(request)
    let outcome = await rl.consume(key)
    if !outcome.allowed {
      var headers = HTTPHeaders()
      headers.add(name: .retryAfter, value: String(outcome.retryAfterSeconds))
      throw ApiError.rateLimited(retryAfterSeconds: outcome.retryAfterSeconds)
    }

    let response = try await next.respond(to: request)
    if response.status.code >= 400 && response.status.code != 429 {
      await rl.recordFailure(key)
    } else {
      await rl.recordSuccess(key)
    }
    return response
  }
}
