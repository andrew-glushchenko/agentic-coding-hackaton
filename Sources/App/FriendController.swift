import Fluent
import Foundation
import Vapor

struct FriendController {
  struct FriendView: Content {
    let userId: String
    let username: String
    let presence: String
  }

  struct FriendsResponse: Content {
    let friends: [FriendView]
  }

  func listFriends(_ req: Request) async throws -> FriendsResponse {
    let me = try req.requireUser()
    let meID = me.id!
    let edges = try await FriendshipEdge.query(on: req.db)
      .filter(\.$status == .accepted)
      .filter(\.$requesterUserID ~~ [meID])
      .all()
    let addrEdges = try await FriendshipEdge.query(on: req.db)
      .filter(\.$status == .accepted)
      .filter(\.$addresseeUserID ~~ [meID])
      .all()
    var otherIDs: [UUID] = []
    for e in edges { otherIDs.append(e.addresseeUserID) }
    for e in addrEdges { otherIDs.append(e.requesterUserID) }
    let users = try await User.query(on: req.db).filter(\.$id ~~ otherIDs).all()
    let presenceService = req.application.presenceService
    var views: [FriendView] = []
    for user in users where user.isActive {
      let p = await presenceService.presence(for: user.id!)
      views.append(
        FriendView(
          userId: user.id!.uuidString, username: user.username, presence: p.rawValue))
    }
    return FriendsResponse(friends: views)
  }

  struct FriendRequestPayload: Content {
    let targetUsername: String
    let note: String?
  }

  struct FriendRequestResponse: Content {
    let requestId: String
    let status: String
  }

  func sendFriendRequest(_ req: Request) async throws -> Response {
    let me = try req.requireUser()
    let payload = try req.content.decode(FriendRequestPayload.self)
    let key = NormalizedIdentity.usernameKey(payload.targetUsername)
    guard
      let target = try await User.query(on: req.db)
        .filter(\.$usernameKey == key)
        .first(),
      target.isActive
    else {
      throw ApiError.notFound()
    }
    guard target.id != me.id else {
      throw ApiError.validation(field: "targetUsername", reason: "self")
    }
    if try await UserBan.query(on: req.db)
      .filter(\.$bannerUserID == target.id!)
      .filter(\.$bannedUserID == me.id!)
      .first() != nil
    {
      throw ApiError.forbidden(reason: "banned_by_target")
    }
    if try await UserBan.query(on: req.db)
      .filter(\.$bannerUserID == me.id!)
      .filter(\.$bannedUserID == target.id!)
      .first() != nil
    {
      throw ApiError.forbidden(reason: "you_banned_target")
    }
    if try await FriendshipEdge.activeEdge(between: me.id!, and: target.id!, on: req.db) != nil {
      throw ApiError.conflict(field: "friendship", reason: "already_exists")
    }
    let edge = FriendshipEdge(
      requesterUserID: me.id!,
      addresseeUserID: target.id!,
      status: .pending,
      requestNote: payload.note
    )
    try await edge.save(on: req.db)
    await ConversationDispatch.publishFriendshipEvent(
      "request-received", between: me.id!, and: target.id!,
      requestID: edge.id, on: req)
    let res = Response(status: .created)
    try res.content.encode(
      FriendRequestResponse(requestId: edge.id!.uuidString, status: edge.status.rawValue))
    return res
  }

  struct IncomingRequest: Content {
    let requestId: String
    let fromUserId: String
    let note: String?
    let createdAt: Date
  }

  struct OutgoingRequest: Content {
    let requestId: String
    let toUserId: String
    let status: String
    let createdAt: Date
  }

  struct FriendRequestsResponse: Content {
    let incoming: [IncomingRequest]
    let outgoing: [OutgoingRequest]
  }

  func listFriendRequests(_ req: Request) async throws -> FriendRequestsResponse {
    let me = try req.requireUser()
    let incomingRows = try await FriendshipEdge.query(on: req.db)
      .filter(\.$addresseeUserID == me.id!)
      .filter(\.$status == .pending)
      .all()
    let outgoingRows = try await FriendshipEdge.query(on: req.db)
      .filter(\.$requesterUserID == me.id!)
      .filter(\.$status ~~ [.pending, .declined])
      .all()
    let incoming = incomingRows.map {
      IncomingRequest(
        requestId: $0.id!.uuidString,
        fromUserId: $0.requesterUserID.uuidString,
        note: $0.requestNote,
        createdAt: $0.createdAt
      )
    }
    let outgoing = outgoingRows.map {
      OutgoingRequest(
        requestId: $0.id!.uuidString,
        toUserId: $0.addresseeUserID.uuidString,
        status: $0.status.rawValue,
        createdAt: $0.createdAt
      )
    }
    return FriendRequestsResponse(incoming: incoming, outgoing: outgoing)
  }

  private func requireEdge(_ req: Request) async throws -> FriendshipEdge {
    guard let raw = req.parameters.get("requestId"),
      let id = UUID(uuidString: raw)
    else {
      throw ApiError.validation(field: "requestId", reason: "invalid")
    }
    guard let edge = try await FriendshipEdge.find(id, on: req.db) else {
      throw ApiError.notFound()
    }
    return edge
  }

  func acceptRequest(_ req: Request) async throws -> HTTPStatus {
    let me = try req.requireUser()
    let edge = try await requireEdge(req)
    guard edge.addresseeUserID == me.id, edge.status == .pending else {
      throw ApiError.notFound()
    }
    edge.status = .accepted
    edge.decidedAt = Date()
    try await req.db.transaction { db in
      try await edge.save(on: db)
      try await PersonalDialog.upsert(
        between: edge.requesterUserID, and: edge.addresseeUserID, on: db)
    }
    await ConversationDispatch.publishFriendshipEvent(
      "request-accepted", between: edge.requesterUserID, and: edge.addresseeUserID,
      requestID: edge.id, on: req)
    return .noContent
  }

  func declineRequest(_ req: Request) async throws -> HTTPStatus {
    let me = try req.requireUser()
    let edge = try await requireEdge(req)
    guard edge.addresseeUserID == me.id, edge.status == .pending else {
      throw ApiError.notFound()
    }
    edge.status = .declined
    edge.decidedAt = Date()
    try await edge.save(on: req.db)
    await ConversationDispatch.publishFriendshipEvent(
      "request-declined", between: edge.requesterUserID, and: edge.addresseeUserID,
      requestID: edge.id, on: req)
    return .noContent
  }

  func cancelRequest(_ req: Request) async throws -> HTTPStatus {
    let me = try req.requireUser()
    let edge = try await requireEdge(req)
    guard edge.requesterUserID == me.id, edge.status == .pending else {
      throw ApiError.notFound()
    }
    edge.status = .cancelled
    edge.decidedAt = Date()
    try await edge.save(on: req.db)
    await ConversationDispatch.publishFriendshipEvent(
      "request-cancelled", between: edge.requesterUserID, and: edge.addresseeUserID,
      requestID: edge.id, on: req)
    return .noContent
  }

  func removeFriend(_ req: Request) async throws -> HTTPStatus {
    let me = try req.requireUser()
    guard let raw = req.parameters.get("userId"),
      let otherID = UUID(uuidString: raw)
    else {
      throw ApiError.validation(field: "userId", reason: "invalid")
    }
    guard let edge = try await FriendshipEdge.activeEdge(between: me.id!, and: otherID, on: req.db),
      edge.status == .accepted
    else {
      throw ApiError.notFound()
    }
    try await edge.delete(on: req.db)
    await ConversationDispatch.publishFriendshipEvent(
      "friend-removed", between: me.id!, and: otherID, on: req)
    return .noContent
  }
}

extension FriendshipEdge {
  static func activeEdge(
    between a: UUID, and b: UUID, on db: any Database
  ) async throws -> FriendshipEdge? {
    try await FriendshipEdge.query(on: db)
      .filter(\.$requesterUserID ~~ [a, b])
      .filter(\.$addresseeUserID ~~ [a, b])
      .filter(\.$status ~~ [.pending, .accepted])
      .first()
  }

  static func acceptedFriendIDs(of userID: UUID, on db: any Database) async throws -> [UUID] {
    let asRequester = try await FriendshipEdge.query(on: db)
      .filter(\.$status == .accepted)
      .filter(\.$requesterUserID == userID)
      .all()
    let asAddressee = try await FriendshipEdge.query(on: db)
      .filter(\.$status == .accepted)
      .filter(\.$addresseeUserID == userID)
      .all()
    return asRequester.map { $0.addresseeUserID } + asAddressee.map { $0.requesterUserID }
  }

  static func areMutualFriends(_ a: UUID, _ b: UUID, on db: any Database) async throws -> Bool {
    let edge = try await FriendshipEdge.query(on: db)
      .filter(\.$status == .accepted)
      .filter(\.$requesterUserID ~~ [a, b])
      .filter(\.$addresseeUserID ~~ [a, b])
      .first()
    return edge != nil
  }
}

extension PersonalDialog {
  @discardableResult
  static func upsert(
    between a: UUID, and b: UUID, on db: any Database
  ) async throws -> PersonalDialog {
    let ordered = orderedPair(a, b)
    if let existing = try await PersonalDialog.query(on: db)
      .filter(\.$userAID == ordered.0)
      .filter(\.$userBID == ordered.1)
      .first()
    {
      return existing
    }
    let dialog = PersonalDialog(userAID: ordered.0, userBID: ordered.1, frozen: false)
    try await dialog.save(on: db)
    return dialog
  }

  static func find(
    between a: UUID, and b: UUID, on db: any Database
  ) async throws -> PersonalDialog? {
    let ordered = orderedPair(a, b)
    return try await PersonalDialog.query(on: db)
      .filter(\.$userAID == ordered.0)
      .filter(\.$userBID == ordered.1)
      .first()
  }

  func peerID(for userID: UUID) -> UUID {
    userID == userAID ? userBID : userAID
  }
}
