import Foundation
import Vapor

actor RateLimiter {
  struct Outcome {
    let allowed: Bool
    let retryAfterSeconds: Int
  }

  private struct Bucket {
    var tokens: Double
    var lastRefill: Date
    var consecutiveFailures: Int
    var lockoutUntil: Date?
  }

  private let capacity: Double
  private let refillPerSecond: Double
  private let failureBackoffBase: Double
  private var buckets: [String: Bucket] = [:]
  private var clock: @Sendable () -> Date

  init(
    capacity: Double,
    refillPerSecond: Double,
    failureBackoffBaseSeconds: Double = 2.0,
    clock: @escaping @Sendable () -> Date = Date.init
  ) {
    self.capacity = capacity
    self.refillPerSecond = refillPerSecond
    self.failureBackoffBase = failureBackoffBaseSeconds
    self.clock = clock
  }

  func consume(_ key: String) -> Outcome {
    let now = clock()
    var bucket =
      buckets[key] ?? Bucket(tokens: capacity, lastRefill: now, consecutiveFailures: 0, lockoutUntil: nil)

    if let lockout = bucket.lockoutUntil, lockout > now {
      let retry = max(1, Int(lockout.timeIntervalSince(now).rounded(.up)))
      buckets[key] = bucket
      return Outcome(allowed: false, retryAfterSeconds: retry)
    }
    if bucket.lockoutUntil != nil {
      bucket.lockoutUntil = nil
    }

    let elapsed = now.timeIntervalSince(bucket.lastRefill)
    if elapsed > 0 {
      bucket.tokens = min(capacity, bucket.tokens + elapsed * refillPerSecond)
      bucket.lastRefill = now
    }

    if bucket.tokens < 1 {
      let deficit = 1 - bucket.tokens
      let retry: Int
      if refillPerSecond > 0 {
        retry = max(1, Int((deficit / refillPerSecond).rounded(.up)))
      } else {
        retry = 60
      }
      buckets[key] = bucket
      return Outcome(allowed: false, retryAfterSeconds: retry)
    }
    bucket.tokens -= 1
    buckets[key] = bucket
    return Outcome(allowed: true, retryAfterSeconds: 0)
  }

  func recordFailure(_ key: String) {
    let now = clock()
    var bucket =
      buckets[key] ?? Bucket(tokens: capacity, lastRefill: now, consecutiveFailures: 0, lockoutUntil: nil)
    bucket.consecutiveFailures += 1
    if bucket.consecutiveFailures >= 5 {
      let exponent = Double(bucket.consecutiveFailures - 4)
      let penalty = min(300, failureBackoffBase * pow(2.0, exponent - 1))
      bucket.lockoutUntil = now.addingTimeInterval(penalty)
    }
    buckets[key] = bucket
  }

  func recordSuccess(_ key: String) {
    if var bucket = buckets[key] {
      bucket.consecutiveFailures = 0
      bucket.lockoutUntil = nil
      buckets[key] = bucket
    }
  }

  func reset(_ key: String) {
    buckets.removeValue(forKey: key)
  }

  func resetAll() {
    buckets.removeAll()
  }
}

extension Application {
  private struct AuthRateLimiterKey: StorageKey {
    typealias Value = RateLimiter
  }

  var authRateLimiter: RateLimiter {
    if let existing = storage[AuthRateLimiterKey.self] {
      return existing
    }
    let perMinute =
      Double(Environment.get("AUTH_RATE_LIMIT_PER_MINUTE") ?? "") ?? 10
    let limiter = RateLimiter(
      capacity: perMinute,
      refillPerSecond: perMinute / 60
    )
    storage[AuthRateLimiterKey.self] = limiter
    return limiter
  }

  func setAuthRateLimiter(_ limiter: RateLimiter) {
    storage[AuthRateLimiterKey.self] = limiter
  }
}
