import Fluent
import Foundation
import Vapor

struct UserDirectoryController {
  struct UserLookupResponse: Content {
    let userId: String
    let username: String
    let presence: String
  }

  func byUsername(_ req: Request) async throws -> UserLookupResponse {
    _ = try req.requireUser()
    guard let raw = req.parameters.get("username") else {
      throw ApiError.validation(field: "username", reason: "missing")
    }
    let key = NormalizedIdentity.usernameKey(raw)
    guard
      let user = try await User.query(on: req.db)
        .filter(\.$usernameKey == key)
        .first(),
      user.isActive
    else {
      throw ApiError.notFound()
    }
    let presence = await req.application.presenceService.presence(for: user.id!)
    return UserLookupResponse(
      userId: user.id!.uuidString,
      username: user.username,
      presence: presence.rawValue
    )
  }
}
