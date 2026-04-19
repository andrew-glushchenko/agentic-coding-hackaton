import Fluent
import Foundation
import Vapor

struct RoomInvitationController {
  struct InvitePayload: Content {
    let inviteeUsername: String
  }

  struct InviteResponse: Content {
    let invitationId: String
    let status: String
  }

  func invite(_ req: Request) async throws -> Response {
    let me = try req.requireUser()
    let roomID = try RoomAccess.requireRoomID(req)
    let payload = try req.content.decode(InvitePayload.self)

    let (room, _) = try await RoomAccess.requireMember(
      roomID: roomID, userID: me.id!, on: req.db)
    guard room.visibility == .private else {
      throw ApiError.validation(field: "visibility", reason: "room_not_private")
    }

    let usernameKey = NormalizedIdentity.usernameKey(payload.inviteeUsername)
    guard !usernameKey.isEmpty else {
      throw ApiError.validation(field: "inviteeUsername", reason: "invalid")
    }
    guard
      let invitee = try await User.query(on: req.db)
        .filter(\.$usernameKey == usernameKey)
        .filter(\.$deletedAt == nil)
        .first()
    else {
      throw ApiError.notFound(reason: "user_not_found")
    }
    if invitee.id! == me.id! {
      throw ApiError.validation(field: "inviteeUsername", reason: "self_invite")
    }

    let alreadyMember = try await RoomMembership.query(on: req.db)
      .filter(\.$roomID == roomID)
      .filter(\.$userID == invitee.id!)
      .first() != nil
    if alreadyMember {
      throw ApiError.conflict(field: "inviteeUsername", reason: "already_member")
    }

    let banned = try await RoomAccess.isBanned(
      roomID: roomID, userID: invitee.id!, on: req.db)
    if banned {
      throw ApiError.forbidden(reason: "invitee_banned")
    }

    if let existing = try await RoomInvitation.query(on: req.db)
      .filter(\.$roomID == roomID)
      .filter(\.$inviteeUserID == invitee.id!)
      .filter(\.$status == .pending)
      .first()
    {
      let res = Response(status: .created)
      try res.content.encode(
        InviteResponse(invitationId: existing.id!.uuidString, status: existing.status.rawValue))
      return res
    }

    let invitation = RoomInvitation(
      roomID: roomID, inviterUserID: me.id!, inviteeUserID: invitee.id!)
    try await invitation.save(on: req.db)
    await ConversationDispatch.publishMembershipEvent(
      event: "invitation-received", roomID: roomID,
      affectedUserID: invitee.id!, actingUserID: me.id!,
      to: [invitee.id!], on: req.application)
    let res = Response(status: .created)
    try res.content.encode(
      InviteResponse(invitationId: invitation.id!.uuidString, status: invitation.status.rawValue))
    return res
  }

  struct RoomInvitationView: Content {
    let invitationId: String
    let inviteeUserId: String
    let inviterUserId: String
    let status: String
    let createdAt: Date
  }

  struct RoomInvitationsResponse: Content {
    let invitations: [RoomInvitationView]
  }

  func listRoomInvitations(_ req: Request) async throws -> RoomInvitationsResponse {
    let me = try req.requireUser()
    let roomID = try RoomAccess.requireRoomID(req)
    _ = try await RoomAccess.requireAdmin(roomID: roomID, userID: me.id!, on: req.db)

    let rows = try await RoomInvitation.query(on: req.db)
      .filter(\.$roomID == roomID)
      .filter(\.$status == .pending)
      .sort(\.$createdAt, .descending)
      .all()
    let views = rows.map {
      RoomInvitationView(
        invitationId: $0.id!.uuidString,
        inviteeUserId: $0.inviteeUserID.uuidString,
        inviterUserId: $0.inviterUserID.uuidString,
        status: $0.status.rawValue,
        createdAt: $0.createdAt
      )
    }
    return RoomInvitationsResponse(invitations: views)
  }
}
