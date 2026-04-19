import Fluent
import Foundation
import Vapor

struct AccountController {
  struct MeResponse: Content {
    let userId: String
    let username: String
    let email: String
    let createdAt: Date
  }

  func me(_ req: Request) async throws -> MeResponse {
    let user = try req.requireUser()
    return MeResponse(
      userId: user.id?.uuidString ?? "",
      username: user.username,
      email: user.email,
      createdAt: user.createdAt
    )
  }

  struct SessionView: Content {
    let sessionId: String
    let userAgentSummary: String
    let networkAddress: String
    let createdAt: Date
    let lastActiveAt: Date
    let current: Bool
  }

  struct SessionsResponse: Content {
    let sessions: [SessionView]
  }

  func listSessions(_ req: Request) async throws -> SessionsResponse {
    let ctx = try req.requireSession()
    let rows = try await Session.query(on: req.db)
      .filter(\.$userID == ctx.user.id!)
      .filter(\.$revokedAt == nil)
      .sort(\.$createdAt, .descending)
      .all()
    let views = rows.map { session in
      SessionView(
        sessionId: session.id?.uuidString ?? "",
        userAgentSummary: session.userAgentSummary,
        networkAddress: session.networkAddress,
        createdAt: session.createdAt,
        lastActiveAt: session.lastActiveAt,
        current: session.id == ctx.session.id
      )
    }
    return SessionsResponse(sessions: views)
  }

  func revokeSession(_ req: Request) async throws -> HTTPStatus {
    let ctx = try req.requireSession()
    guard let raw = req.parameters.get("sessionId"),
      let sessionID = UUID(uuidString: raw)
    else {
      throw ApiError.validation(field: "sessionId", reason: "invalid")
    }
    guard let session = try await Session.find(sessionID, on: req.db) else {
      throw ApiError.notFound()
    }
    guard session.userID == ctx.user.id else {
      throw ApiError.forbidden()
    }
    if session.revokedAt == nil {
      session.revokedAt = Date()
      try await session.save(on: req.db)
      await ConversationDispatch.publishSessionRevoked(
        userID: session.userID, sessionID: sessionID, on: req.application)
    }
    return .noContent
  }

  struct DeleteAccountPayload: Content {
    let currentPassword: String
  }

  struct MyInvitationView: Content {
    let invitationId: String
    let roomId: String
    let roomName: String
    let inviterUserId: String
    let createdAt: Date
  }

  struct MyInvitationsResponse: Content {
    let invitations: [MyInvitationView]
  }

  func listMyInvitations(_ req: Request) async throws -> MyInvitationsResponse {
    let me = try req.requireUser()
    let rows = try await RoomInvitation.query(on: req.db)
      .filter(\.$inviteeUserID == me.id!)
      .filter(\.$status == .pending)
      .sort(\.$createdAt, .descending)
      .all()
    let roomIDs = Set(rows.map { $0.roomID })
    let rooms = try await Room.query(on: req.db).filter(\.$id ~~ roomIDs).all()
    let roomByID = Dictionary(uniqueKeysWithValues: rooms.map { ($0.id!, $0) })
    let views = rows.compactMap { inv -> MyInvitationView? in
      guard let room = roomByID[inv.roomID] else { return nil }
      return MyInvitationView(
        invitationId: inv.id!.uuidString,
        roomId: room.id!.uuidString,
        roomName: room.name,
        inviterUserId: inv.inviterUserID.uuidString,
        createdAt: inv.createdAt
      )
    }
    return MyInvitationsResponse(invitations: views)
  }

  private func requireMyPendingInvitation(_ req: Request) async throws -> RoomInvitation {
    let me = try req.requireUser()
    guard let raw = req.parameters.get("invitationId"),
      let id = UUID(uuidString: raw)
    else {
      throw ApiError.validation(field: "invitationId", reason: "invalid")
    }
    guard let invitation = try await RoomInvitation.find(id, on: req.db) else {
      throw ApiError.notFound()
    }
    guard invitation.inviteeUserID == me.id! else {
      throw ApiError.notFound()
    }
    guard invitation.status == .pending else {
      throw ApiError.conflict(field: "status", reason: "already_resolved")
    }
    return invitation
  }

  func acceptInvitation(_ req: Request) async throws -> HTTPStatus {
    let me = try req.requireUser()
    let invitation = try await requireMyPendingInvitation(req)
    let banned = try await RoomAccess.isBanned(
      roomID: invitation.roomID, userID: me.id!, on: req.db)
    if banned {
      throw ApiError.forbidden(reason: "room_banned")
    }
    try await req.db.transaction { db in
      invitation.status = .accepted
      invitation.resolvedAt = Date()
      try await invitation.save(on: db)
      let existing = try await RoomMembership.query(on: db)
        .filter(\.$roomID == invitation.roomID)
        .filter(\.$userID == me.id!)
        .first()
      if existing == nil {
        let membership = RoomMembership(
          roomID: invitation.roomID, userID: me.id!, role: .member)
        try await membership.save(on: db)
      }
    }
    let scope = try await ConversationDispatch.roomMembershipScope(
      roomID: invitation.roomID, on: req.db)
    await ConversationDispatch.publishMembershipEvent(
      event: "invitation-resolved", roomID: invitation.roomID,
      affectedUserID: me.id!, actingUserID: me.id!,
      to: scope, on: req.application)
    await ConversationDispatch.publishMembershipEvent(
      event: "joined", roomID: invitation.roomID,
      affectedUserID: me.id!, actingUserID: me.id!,
      to: scope, on: req.application)
    return .noContent
  }

  func declineInvitation(_ req: Request) async throws -> HTTPStatus {
    let me = try req.requireUser()
    let invitation = try await requireMyPendingInvitation(req)
    invitation.status = .declined
    invitation.resolvedAt = Date()
    try await invitation.save(on: req.db)
    await ConversationDispatch.publishMembershipEvent(
      event: "invitation-resolved", roomID: invitation.roomID,
      affectedUserID: me.id!, actingUserID: me.id!,
      to: [me.id!, invitation.inviterUserID], on: req.application)
    return .noContent
  }

  struct UnreadRoom: Content {
    let roomId: String
    let unread: Bool
    let lastMessageAt: Date?
  }

  struct UnreadDialog: Content {
    let dialogId: String
    let unread: Bool
    let lastMessageAt: Date?
  }

  struct UnreadSummary: Content {
    let rooms: [UnreadRoom]
    let dialogs: [UnreadDialog]
  }

  func unreadSummary(_ req: Request) async throws -> UnreadSummary {
    let me = try req.requireUser()
    let memberships = try await RoomMembership.query(on: req.db)
      .filter(\.$userID == me.id!)
      .all()
    var rooms: [UnreadRoom] = []
    for m in memberships {
      let state = try await UnreadService.unreadState(
        userID: me.id!, kind: .room, conversationID: m.roomID, on: req.db)
      rooms.append(
        UnreadRoom(
          roomId: m.roomID.uuidString, unread: state.unread,
          lastMessageAt: state.lastMessageAt))
    }
    let dialogs = try await PersonalDialog.query(on: req.db)
      .group(.or) { or in
        or.filter(\.$userAID == me.id!)
        or.filter(\.$userBID == me.id!)
      }
      .all()
    var dialogViews: [UnreadDialog] = []
    for d in dialogs {
      let state = try await UnreadService.unreadState(
        userID: me.id!, kind: .dialog, conversationID: d.id!, on: req.db)
      dialogViews.append(
        UnreadDialog(
          dialogId: d.id!.uuidString, unread: state.unread,
          lastMessageAt: state.lastMessageAt))
    }
    return UnreadSummary(rooms: rooms, dialogs: dialogViews)
  }

  func tabActivity(_ req: Request) async throws -> HTTPStatus {
    struct Payload: Content { let tabId: String }
    let ctx = try req.requireSession()
    let payload = try req.content.decode(Payload.self)
    guard !payload.tabId.isEmpty else {
      throw ApiError.validation(field: "tabId", reason: "empty")
    }
    // EP-52 is usable from HTTP clients without a live WS connection;
    // bump every open tab on this session so FR-17 treats the user as
    // online even without an open WebSocket.
    let now = Date()
    let openTabs = try await PresenceTab.query(on: req.db)
      .filter(\.$sessionID == ctx.session.id!)
      .filter(\.$closedAt == nil)
      .all()
    if openTabs.isEmpty {
      let tab = PresenceTab(
        sessionID: ctx.session.id!, userID: ctx.user.id!,
        openedAt: now, lastActivityAt: now)
      try await tab.save(on: req.db)
    } else {
      for tab in openTabs {
        tab.lastActivityAt = now
        try await tab.save(on: req.db)
      }
    }
    await WebSocketController.emitPresenceIfChanged(
      userID: ctx.user.id!, on: req.application, db: req.db)
    return .noContent
  }

  func deleteMe(_ req: Request) async throws -> HTTPStatus {
    let ctx = try req.requireSession()
    let payload = try req.content.decode(DeleteAccountPayload.self)
    guard PasswordHasher.verify(payload.currentPassword, against: ctx.user.passwordDigest) else {
      throw ApiError.unauthorized(reason: "invalid_credentials")
    }
    let meID = ctx.user.id!
    let now = Date()
    let store = req.application.attachmentStore

    let ownedRooms = try await Room.query(on: req.db)
      .filter(\.$ownerUserID == meID)
      .all()
    let ownedRoomIDs = ownedRooms.compactMap { $0.id }

    for roomID in ownedRoomIDs {
      try await req.db.transaction { db in
        try await RoomAccess.cascadeDeleteRoom(
          roomID: roomID, attachmentStore: store, on: db)
      }
    }

    let activeSessionIDs = try await Session.query(on: req.db)
      .filter(\.$userID == meID)
      .filter(\.$revokedAt == nil)
      .all()
      .compactMap { $0.id }

    try await req.db.transaction { db in
      try await RoomMembership.query(on: db)
        .filter(\.$userID == meID)
        .delete()
      try await ConversationReadMarker.query(on: db)
        .filter(\.$userID == meID)
        .delete()
      ctx.user.deletedAt = now
      try await ctx.user.save(on: db)
      try await Session.query(on: db)
        .filter(\.$userID == meID)
        .filter(\.$revokedAt == nil)
        .set(\.$revokedAt, to: now)
        .update()
    }
    for sid in activeSessionIDs {
      await ConversationDispatch.publishSessionRevoked(
        userID: meID, sessionID: sid, on: req.application)
    }
    return .noContent
  }
}
