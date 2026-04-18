import Fluent
import JWT
import Vapor

// MARK: - DTO

struct UserResponse: Content {
    var id: UUID
    var name: String
    var email: String
}

// MARK: - Controller

struct UserController: RouteCollection {
    func boot(routes: RoutesBuilder) throws {
        let users = routes.grouped("api", "users")
        users.get("me", use: me)
    }

    @Sendable
    func me(req: Request) async throws -> UserResponse {
        let payload = try await req.jwt.verify(as: UserJWTPayload.self)

        guard let userId = UUID(payload.subject.value),
              let user = try await User.find(userId, on: req.db) else {
            throw Abort(.notFound, reason: "User not found")
        }

        return UserResponse(id: user.id!, name: user.name, email: user.email)
    }
}
