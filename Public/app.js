// Vanilla ES-module SPA. Persistence in localStorage; real-time via
// /ws/realtime. Styled by styles.css; test contract by data-testid
// attributes declared in index.html.

const TOKEN_KEY = "chat.accessToken";
const USER_KEY = "chat.user";
const SCROLL_BOTTOM_THRESHOLD = 48;
const SCROLL_TOP_LOAD_THRESHOLD = 80;
const MESSAGE_PAGE_SIZE = 50;
const TAB_ID = `tab-${Math.random().toString(36).slice(2, 10)}`;

const state = {
  token: null,
  user: null,
  rooms: [],
  roomsSearch: "",
  unreadRooms: new Map(),
  unreadDialogs: new Map(),
  presenceSelf: "offline",
  friends: [],
  friendRequests: { incoming: [], outgoing: [] },
  userBans: [],
  dialogs: [],
  invitations: [],
  activeConversation: null, // { kind: "room"|"dialog", id, name, role?, visibility?, ownerUserId?, frozen? }
  messages: [],
  messageNextCursor: null,
  messageLoadingOlder: false,
  pendingAttachments: [], // [{attachmentId, originalFilename, byteSize, contentType}]
  replyTo: null, // {messageId, authorUsername, bodySnippet}
  ws: null,
  heartbeat: null,
  sideTab: "rooms",
  membersOpen: false,
  members: [],
  roomBans: [],
};

let appShellNode = null;
let appShellParent = null;

function detachAppShell() {
  if (appShellNode && appShellNode.parentNode) {
    appShellParent = appShellNode.parentNode;
    appShellParent.removeChild(appShellNode);
  }
}

function attachAppShell() {
  if (!appShellNode) return;
  if (!appShellNode.parentNode && appShellParent) {
    appShellParent.appendChild(appShellNode);
  }
  appShellNode.hidden = false;
}

const $ = (sel, root = document) => root.querySelector(sel);
const $$ = (sel, root = document) => Array.from(root.querySelectorAll(sel));

function escapeHtml(s) {
  return String(s).replace(/[&<>"']/g, (c) => ({
    "&": "&amp;",
    "<": "&lt;",
    ">": "&gt;",
    '"': "&quot;",
    "'": "&#39;",
  })[c]);
}

// -------- API helpers --------
async function api(method, path, body) {
  const headers = {};
  if (body !== undefined && !(body instanceof FormData)) {
    headers["Content-Type"] = "application/json";
  }
  if (state.token) headers["Authorization"] = `Bearer ${state.token}`;
  const res = await fetch(`/api${path}`, {
    method,
    headers,
    body:
      body === undefined
        ? undefined
        : body instanceof FormData
          ? body
          : JSON.stringify(body),
  });
  if (res.status === 204) return null;
  const text = await res.text();
  let parsed = null;
  if (text) {
    try {
      parsed = JSON.parse(text);
    } catch {
      parsed = { raw: text };
    }
  }
  if (!res.ok) {
    const reason = parsed?.error?.reason || parsed?.error?.message || res.statusText;
    throw new Error(reason || "request_failed");
  }
  return parsed;
}

// -------- Auth views --------
function showAuth() {
  $("#auth-view").hidden = false;
  detachAppShell();
  selectAuthTab("sign-in");
}

function selectAuthTab(which) {
  $$(".auth-tabs button").forEach((b) => {
    b.classList.toggle("active", b.dataset.view === which);
  });
  $("#sign-in-form").hidden = which !== "sign-in";
  $("#register-form").hidden = which !== "register";
  $("#forgot-form").hidden = which !== "forgot";
}

async function handleSignIn(event) {
  event.preventDefault();
  const email = $('[data-testid="sign-in-email"]').value.trim();
  const password = $('[data-testid="sign-in-password"]').value;
  const persistent = $('[data-testid="sign-in-persistent"]').checked;
  const err = $('[data-testid="sign-in-error"]');
  err.hidden = true;
  try {
    const res = await api("POST", "/auth/sign-in", { email, password, persistent });
    state.token = res.accessToken;
    localStorage.setItem(TOKEN_KEY, res.accessToken);
    await loadMe();
    showApp();
  } catch (e) {
    err.textContent = e.message || "sign_in_failed";
    err.hidden = false;
  }
}

async function handleRegister(event) {
  event.preventDefault();
  const email = $('[data-testid="register-email"]').value.trim();
  const username = $('[data-testid="register-username"]').value.trim();
  const password = $('[data-testid="register-password"]').value;
  const err = $('[data-testid="register-error"]');
  err.hidden = true;
  try {
    await api("POST", "/auth/register", { email, username, password });
    const signIn = await api("POST", "/auth/sign-in", { email, password });
    state.token = signIn.accessToken;
    localStorage.setItem(TOKEN_KEY, signIn.accessToken);
    await loadMe();
    showApp();
  } catch (e) {
    err.textContent = e.message || "register_failed";
    err.hidden = false;
  }
}

async function handleForgot(event) {
  event.preventDefault();
  const email = $('[data-testid="forgot-email"]').value.trim();
  const info = $('[data-testid="forgot-info"]');
  const err = $('[data-testid="forgot-error"]');
  info.hidden = true;
  err.hidden = true;
  try {
    await api("POST", "/auth/password-reset/request", { email });
    info.textContent =
      "If an account exists, a reset credential was sent. Check your mailbox.";
    info.hidden = false;
  } catch (e) {
    err.textContent = e.message || "request_failed";
    err.hidden = false;
  }
}

async function loadMe() {
  const me = await api("GET", "/me");
  state.user = me;
  localStorage.setItem(USER_KEY, JSON.stringify(me));
  attachAppShell();
  $('[data-testid="nav-username"]').textContent = me.username;
}

async function handleSignOut() {
  try {
    await api("POST", "/auth/sign-out");
  } catch {
    /* best effort */
  }
  closeWs();
  Object.assign(state, {
    token: null,
    user: null,
    rooms: [],
    unreadRooms: new Map(),
    unreadDialogs: new Map(),
    friends: [],
    friendRequests: { incoming: [], outgoing: [] },
    userBans: [],
    dialogs: [],
    invitations: [],
    activeConversation: null,
    messages: [],
    messageNextCursor: null,
    replyTo: null,
    pendingAttachments: [],
    members: [],
    roomBans: [],
  });
  localStorage.removeItem(TOKEN_KEY);
  localStorage.removeItem(USER_KEY);
  showAuth();
}

// -------- App shell --------
async function showApp() {
  $("#auth-view").hidden = true;
  attachAppShell();
  setSideTab("rooms");
  await Promise.all([
    refreshRooms(),
    refreshUnread(),
    refreshFriends(),
    refreshDialogs(),
    refreshInvitations(),
  ]);
  openWs();
  pingActivity();
}

// -------- Side tabs --------
function setSideTab(which) {
  state.sideTab = which;
  for (const btn of $$(".side-tabs button")) {
    btn.classList.toggle("active", btn.dataset.tab === which);
  }
  for (const pane of $$(".side-tab-pane")) {
    const id = pane.getAttribute("data-testid");
    const tabId =
      id === "rooms-tab" ? "rooms"
      : id === "dialogs-tab" ? "dialogs"
      : id === "friends-tab" ? "friends"
      : id === "invites-tab" ? "invites"
      : null;
    pane.hidden = tabId !== which;
  }
}

// -------- Rooms list --------
async function refreshRooms() {
  try {
    const query = new URLSearchParams({ limit: "100" });
    if (state.roomsSearch) query.set("search", state.roomsSearch);
    const catalog = await api("GET", `/rooms/public?${query.toString()}`);
    state.rooms = (catalog.items || []).map((r) => ({
      roomId: r.roomId,
      name: r.name,
      memberCount: r.memberCount,
    }));
    renderRoomsList();
  } catch {
    state.rooms = [];
    renderRoomsList();
  }
}

function renderRoomsList() {
  const list = $("#rooms-list");
  list.innerHTML = "";
  if (state.rooms.length === 0) {
    const li = document.createElement("li");
    li.className = "empty";
    li.textContent = "No rooms yet";
    list.appendChild(li);
    return;
  }
  for (const room of state.rooms) {
    const li = document.createElement("li");
    const btn = document.createElement("button");
    btn.type = "button";
    btn.dataset.testid = "rooms-list-item";
    btn.dataset.roomId = room.roomId;
    const unread = state.unreadRooms.get(room.roomId);
    const badge = unread
      ? ' <span class="badge" data-testid="rooms-list-item-unread">●</span>'
      : "";
    btn.innerHTML = `<span>${escapeHtml(room.name)} (${room.memberCount})</span>${badge}`;
    if (
      state.activeConversation &&
      state.activeConversation.kind === "room" &&
      state.activeConversation.id === room.roomId
    ) {
      btn.classList.add("active");
    }
    btn.addEventListener("click", () => openRoom(room.roomId));
    li.appendChild(btn);
    list.appendChild(li);
  }
}

async function handleRoomsSearch(event) {
  event.preventDefault();
  state.roomsSearch = $('[data-testid="rooms-search-input"]').value.trim();
  await refreshRooms();
}

async function handleCreateRoom(event) {
  event.preventDefault();
  const name = $('[data-testid="create-room-name"]').value.trim();
  const visibility = $('[data-testid="create-room-visibility"]').value;
  if (!name) return;
  try {
    const room = await api("POST", "/rooms", { name, visibility });
    $('[data-testid="create-room-name"]').value = "";
    state.roomsSearch = "";
    $('[data-testid="rooms-search-input"]').value = "";
    await refreshRooms();
    await openRoom(room.roomId);
  } catch (e) {
    alert(`Create room failed: ${e.message}`);
  }
}

// -------- Unread summary --------
async function refreshUnread() {
  try {
    const res = await api("GET", "/me/unread");
    state.unreadRooms = new Map(
      (res.rooms || []).filter((r) => r.unread).map((r) => [r.roomId, true]),
    );
    state.unreadDialogs = new Map(
      (res.dialogs || []).filter((d) => d.unread).map((d) => [d.dialogId, true]),
    );
    renderRoomsList();
    renderDialogsList();
  } catch {
    /* ignore */
  }
}

// -------- Friends + user bans --------
async function refreshFriends() {
  try {
    const [friendsRes, requestsRes, bansRes] = await Promise.all([
      api("GET", "/me/friends"),
      api("GET", "/me/friend-requests"),
      api("GET", "/me/user-bans"),
    ]);
    state.friends = friendsRes.friends || [];
    state.friendRequests = {
      incoming: requestsRes.incoming || [],
      outgoing: requestsRes.outgoing || [],
    };
    state.userBans = bansRes.bans || [];
    renderFriendsTab();
  } catch {
    /* ignore */
  }
}

function renderFriendsTab() {
  const incomingEl = $("#friend-incoming-list");
  const outgoingEl = $("#friend-outgoing-list");
  const friendsEl = $("#friends-list");
  const bansEl = $("#user-bans-list");

  renderList(incomingEl, state.friendRequests.incoming, "No incoming requests", (r) => {
    const li = document.createElement("li");
    li.dataset.testid = "friend-incoming-item";
    li.dataset.requestId = r.requestId;
    li.innerHTML = `<span>${escapeHtml(r.fromUserId.slice(0, 8))}${r.note ? ": " + escapeHtml(r.note) : ""}</span>`;
    const accept = document.createElement("button");
    accept.type = "button";
    accept.dataset.testid = "friend-accept";
    accept.textContent = "Accept";
    accept.addEventListener("click", () => acceptFriendRequest(r.requestId));
    const decline = document.createElement("button");
    decline.type = "button";
    decline.dataset.testid = "friend-decline";
    decline.textContent = "Decline";
    decline.addEventListener("click", () => declineFriendRequest(r.requestId));
    li.append(accept, decline);
    return li;
  });

  renderList(outgoingEl, state.friendRequests.outgoing, "No outgoing requests", (r) => {
    const li = document.createElement("li");
    li.dataset.testid = "friend-outgoing-item";
    li.dataset.requestId = r.requestId;
    li.innerHTML = `<span>${escapeHtml(r.toUserId.slice(0, 8))} — ${escapeHtml(r.status)}</span>`;
    if (r.status === "pending") {
      const cancel = document.createElement("button");
      cancel.type = "button";
      cancel.dataset.testid = "friend-cancel";
      cancel.textContent = "Cancel";
      cancel.addEventListener("click", () => cancelFriendRequest(r.requestId));
      li.appendChild(cancel);
    }
    return li;
  });

  renderList(friendsEl, state.friends, "No friends yet", (f) => {
    const li = document.createElement("li");
    li.dataset.testid = "friend-item";
    li.dataset.userId = f.userId;
    const dot = document.createElement("span");
    dot.className = `presence presence-${f.presence}`;
    dot.dataset.testid = "friend-presence";
    dot.title = f.presence;
    const name = document.createElement("span");
    name.className = "friend-name";
    name.textContent = f.username;
    li.append(dot, name);

    const dm = document.createElement("button");
    dm.type = "button";
    dm.dataset.testid = "friend-open-dm";
    dm.textContent = "DM";
    dm.addEventListener("click", () => openDialogWith(f.userId));
    li.appendChild(dm);

    const remove = document.createElement("button");
    remove.type = "button";
    remove.dataset.testid = "friend-remove";
    remove.textContent = "Remove";
    remove.addEventListener("click", () => removeFriend(f.userId));
    li.appendChild(remove);

    const ban = document.createElement("button");
    ban.type = "button";
    ban.dataset.testid = "friend-ban";
    ban.textContent = "Ban";
    ban.addEventListener("click", () => banUser(f.userId));
    li.appendChild(ban);

    return li;
  });

  renderList(bansEl, state.userBans, "No bans", (b) => {
    const li = document.createElement("li");
    li.dataset.testid = "user-ban-item";
    li.dataset.userId = b.userId;
    li.innerHTML = `<span>${escapeHtml(b.username)}</span>`;
    const unban = document.createElement("button");
    unban.type = "button";
    unban.dataset.testid = "user-unban";
    unban.textContent = "Unban";
    unban.addEventListener("click", () => unbanUser(b.userId));
    li.appendChild(unban);
    return li;
  });
}

function renderList(el, items, emptyText, render) {
  el.innerHTML = "";
  if (!items || items.length === 0) {
    const li = document.createElement("li");
    li.className = "empty";
    li.textContent = emptyText;
    el.appendChild(li);
    return;
  }
  for (const item of items) {
    el.appendChild(render(item));
  }
}

async function handleAddFriend(event) {
  event.preventDefault();
  const targetUsername = $('[data-testid="add-friend-username"]').value.trim();
  const note = $('[data-testid="add-friend-note"]').value.trim() || null;
  const err = $('[data-testid="add-friend-error"]');
  err.hidden = true;
  if (!targetUsername) return;
  try {
    await api("POST", "/me/friend-requests", { targetUsername, note });
    $('[data-testid="add-friend-username"]').value = "";
    $('[data-testid="add-friend-note"]').value = "";
    await refreshFriends();
  } catch (e) {
    err.textContent = e.message || "request_failed";
    err.hidden = false;
  }
}

async function acceptFriendRequest(requestId) {
  try {
    await api("POST", `/me/friend-requests/${requestId}/accept`);
    await Promise.all([refreshFriends(), refreshDialogs()]);
  } catch (e) {
    alert(`Accept failed: ${e.message}`);
  }
}

async function declineFriendRequest(requestId) {
  try {
    await api("POST", `/me/friend-requests/${requestId}/decline`);
    await refreshFriends();
  } catch (e) {
    alert(`Decline failed: ${e.message}`);
  }
}

async function cancelFriendRequest(requestId) {
  try {
    await api("DELETE", `/me/friend-requests/${requestId}`);
    await refreshFriends();
  } catch (e) {
    alert(`Cancel failed: ${e.message}`);
  }
}

async function removeFriend(userId) {
  try {
    await api("DELETE", `/me/friends/${userId}`);
    await Promise.all([refreshFriends(), refreshDialogs()]);
  } catch (e) {
    alert(`Remove friend failed: ${e.message}`);
  }
}

async function banUser(userId) {
  try {
    await api("POST", "/me/user-bans", { targetUserId: userId });
    await Promise.all([refreshFriends(), refreshDialogs()]);
  } catch (e) {
    alert(`Ban failed: ${e.message}`);
  }
}

async function unbanUser(userId) {
  try {
    await api("DELETE", `/me/user-bans/${userId}`);
    await refreshFriends();
  } catch (e) {
    alert(`Unban failed: ${e.message}`);
  }
}

// -------- Dialogs --------
async function refreshDialogs() {
  try {
    const res = await api("GET", "/me/dialogs");
    state.dialogs = res.dialogs || [];
    renderDialogsList();
  } catch {
    /* ignore */
  }
}

function renderDialogsList() {
  const el = $("#dialogs-list");
  renderList(el, state.dialogs, "No dialogs yet", (d) => {
    const li = document.createElement("li");
    const btn = document.createElement("button");
    btn.type = "button";
    btn.dataset.testid = "dialogs-list-item";
    btn.dataset.dialogId = d.dialogId;
    const unread = state.unreadDialogs.get(d.dialogId);
    const presence = `<span class="presence presence-${d.peerPresence}" title="${d.peerPresence}"></span>`;
    const badge = unread
      ? ' <span class="badge" data-testid="dialogs-list-item-unread">●</span>'
      : "";
    const frozen = d.frozen ? ' <span class="frozen" title="Frozen">🧊</span>' : "";
    btn.innerHTML = `${presence}<span>${escapeHtml(d.peerUsername)}</span>${frozen}${badge}`;
    if (
      state.activeConversation &&
      state.activeConversation.kind === "dialog" &&
      state.activeConversation.id === d.dialogId
    ) {
      btn.classList.add("active");
    }
    btn.addEventListener("click", () => openDialog(d.dialogId, d));
    li.appendChild(btn);
    return li;
  });
}

async function handleOpenDialog(event) {
  event.preventDefault();
  const username = $('[data-testid="open-dialog-username"]').value.trim();
  const err = $('[data-testid="open-dialog-error"]');
  err.hidden = true;
  if (!username) return;
  try {
    const user = await api("GET", `/users/by-username/${encodeURIComponent(username)}`);
    await openDialogWith(user.userId);
    $('[data-testid="open-dialog-username"]').value = "";
  } catch (e) {
    err.textContent = e.message || "not_found";
    err.hidden = false;
  }
}

async function openDialogWith(peerUserId) {
  try {
    const res = await api("POST", "/me/dialogs", { peerUserId });
    await refreshDialogs();
    const d = state.dialogs.find((x) => x.dialogId === res.dialogId);
    await openDialog(res.dialogId, d);
    setSideTab("dialogs");
  } catch (e) {
    alert(`Open dialog failed: ${e.message}`);
  }
}

// -------- Invitations --------
async function refreshInvitations() {
  try {
    const res = await api("GET", "/me/invitations");
    state.invitations = res.invitations || [];
    renderInvitationsList();
  } catch {
    /* ignore */
  }
}

function renderInvitationsList() {
  const el = $("#invitations-list");
  renderList(el, state.invitations, "No invitations", (inv) => {
    const li = document.createElement("li");
    li.dataset.testid = "invitation-item";
    li.dataset.invitationId = inv.invitationId;
    const label = document.createElement("span");
    label.textContent = inv.roomName;
    li.appendChild(label);
    const accept = document.createElement("button");
    accept.type = "button";
    accept.dataset.testid = "invitation-accept";
    accept.textContent = "Accept";
    accept.addEventListener("click", () => acceptInvitation(inv.invitationId));
    li.appendChild(accept);
    const decline = document.createElement("button");
    decline.type = "button";
    decline.dataset.testid = "invitation-decline";
    decline.textContent = "Decline";
    decline.addEventListener("click", () => declineInvitation(inv.invitationId));
    li.appendChild(decline);
    return li;
  });
}

async function acceptInvitation(id) {
  try {
    await api("POST", `/me/invitations/${id}/accept`);
    await Promise.all([refreshInvitations(), refreshRooms()]);
  } catch (e) {
    alert(`Accept failed: ${e.message}`);
  }
}

async function declineInvitation(id) {
  try {
    await api("POST", `/me/invitations/${id}/decline`);
    await refreshInvitations();
  } catch (e) {
    alert(`Decline failed: ${e.message}`);
  }
}

// -------- Active conversation --------
async function openRoom(roomId) {
  state.membersOpen = false;
  $('[data-testid="members-panel"]').hidden = true;
  // Public rooms auto-join; private members already; both idempotent.
  try {
    await api("POST", `/rooms/${roomId}/join`);
  } catch {
    /* private rooms where we're already a member or room-banned */
  }
  let details;
  try {
    details = await api("GET", `/rooms/${roomId}`);
  } catch {
    details = null;
  }
  const catalog = state.rooms.find((r) => r.roomId === roomId);
  const name = details?.name || catalog?.name || "Room";
  state.activeConversation = {
    kind: "room",
    id: roomId,
    name,
    visibility: details?.visibility,
    ownerUserId: details?.ownerUserId,
  };
  $('[data-testid="room-title"]').textContent = name;
  updateRoomActionsBar();
  renderRoomsList();
  await loadMessages();
}

async function openDialog(dialogId, dialogRow) {
  state.membersOpen = false;
  $('[data-testid="members-panel"]').hidden = true;
  state.activeConversation = {
    kind: "dialog",
    id: dialogId,
    name: dialogRow?.peerUsername || "DM",
    frozen: !!dialogRow?.frozen,
    peerUserId: dialogRow?.peerUserId,
  };
  $('[data-testid="room-title"]').textContent = state.activeConversation.name;
  updateRoomActionsBar();
  renderDialogsList();
  renderRoomsList();
  await loadMessages();
}

function updateRoomActionsBar() {
  const c = state.activeConversation;
  const membersBtn = $('[data-testid="room-action-members"]');
  const inviteBtn = $('[data-testid="room-action-invite"]');
  const editBtn = $('[data-testid="room-action-edit"]');
  const bansBtn = $('[data-testid="room-action-bans"]');
  const leaveBtn = $('[data-testid="room-action-leave"]');
  const deleteBtn = $('[data-testid="room-action-delete"]');
  const attachBtn = $('[data-testid="composer-attach-button"]');
  const composer = $('[data-testid="composer-form"]');

  if (!c) {
    membersBtn.hidden = true;
    inviteBtn.hidden = true;
    editBtn.hidden = true;
    bansBtn.hidden = true;
    leaveBtn.hidden = true;
    deleteBtn.hidden = true;
    composer.hidden = true;
    return;
  }

  composer.hidden = false;
  if (c.kind === "room") {
    membersBtn.hidden = false;
    leaveBtn.hidden = false;
    const isOwner = c.ownerUserId && state.user && c.ownerUserId === state.user.userId;
    const isPrivate = c.visibility === "private";
    inviteBtn.hidden = !isPrivate;
    editBtn.hidden = !isOwner;
    deleteBtn.hidden = !isOwner;
    bansBtn.hidden = true; // shown only when members panel is open for admins
    if (attachBtn) attachBtn.hidden = false;
  } else {
    membersBtn.hidden = true;
    inviteBtn.hidden = true;
    editBtn.hidden = true;
    bansBtn.hidden = true;
    leaveBtn.hidden = true;
    deleteBtn.hidden = true;
    if (attachBtn) attachBtn.hidden = !!c.frozen;
  }
}

// -------- Messages --------
async function loadMessages() {
  const c = state.activeConversation;
  state.messages = [];
  state.messageNextCursor = null;
  $("#message-list").innerHTML = "";
  if (!c) return;
  const basePath = c.kind === "room" ? `/rooms/${c.id}/messages` : `/dialogs/${c.id}/messages`;
  try {
    const res = await api("GET", `${basePath}?limit=${MESSAGE_PAGE_SIZE}`);
    state.messages = res.messages || [];
    state.messageNextCursor = res.nextCursor || null;
    renderMessages(/*append*/ false);
    scrollMessagesToBottom();
    markLatestRead();
  } catch (e) {
    console.warn("loadMessages failed", e);
  }
}

async function loadOlderMessages() {
  const c = state.activeConversation;
  if (!c || !state.messageNextCursor || state.messageLoadingOlder) return;
  state.messageLoadingOlder = true;
  const container = $("#message-list");
  const prevHeight = container.scrollHeight;
  const basePath = c.kind === "room" ? `/rooms/${c.id}/messages` : `/dialogs/${c.id}/messages`;
  try {
    const url = `${basePath}?limit=${MESSAGE_PAGE_SIZE}&before=${encodeURIComponent(state.messageNextCursor)}`;
    const res = await api("GET", url);
    const older = res.messages || [];
    // Older messages arrive oldest→newest; prepend before existing state.
    state.messages = [...older, ...state.messages];
    state.messageNextCursor = res.nextCursor || null;
    renderMessages(/*append*/ false);
    const newHeight = container.scrollHeight;
    container.scrollTop = newHeight - prevHeight;
  } catch (e) {
    console.warn("loadOlderMessages failed", e);
  } finally {
    state.messageLoadingOlder = false;
  }
}

function renderMessages(append) {
  const container = $("#message-list");
  if (!append) container.innerHTML = "";
  const existing = new Set(
    append ? $$("[data-message-id]", container).map((n) => n.dataset.messageId) : [],
  );
  for (const m of state.messages) {
    if (append && existing.has(m.messageId)) continue;
    container.appendChild(renderMessage(m));
  }
}

function renderMessage(m) {
  const wrap = document.createElement("article");
  wrap.className = "message";
  wrap.dataset.testid = "message-item";
  wrap.dataset.messageId = m.messageId;

  const meta = document.createElement("div");
  meta.className = "meta";
  const when = new Date(m.createdAt).toLocaleTimeString();
  const edited = m.editedAt ? " (edited)" : "";
  meta.textContent = `${m.authorUsername} • ${when}${edited}`;
  wrap.appendChild(meta);

  if (m.replyToMessageId) {
    const reply = document.createElement("div");
    reply.className = "reply-ref";
    reply.dataset.testid = "message-reply-ref";
    reply.dataset.replyTo = m.replyToMessageId;
    const refd = state.messages.find((x) => x.messageId === m.replyToMessageId);
    reply.textContent = refd
      ? `↪ ${refd.authorUsername}: ${snippet(refd.body)}`
      : "↪ replying to earlier message";
    wrap.appendChild(reply);
  }

  const body = document.createElement("div");
  body.className = "body";
  body.dataset.testid = "message-body";
  body.textContent = m.deletedAt ? "(deleted)" : m.body;
  wrap.appendChild(body);

  if (!m.deletedAt && m.attachments?.length) {
    const attWrap = document.createElement("div");
    attWrap.className = "attachments";
    attWrap.dataset.testid = "message-attachments";
    for (const a of m.attachments) {
      const link = document.createElement("a");
      link.href = `/api/attachments/${a.attachmentId}`;
      link.target = "_blank";
      link.rel = "noopener";
      link.dataset.testid = "message-attachment";
      link.dataset.attachmentId = a.attachmentId;
      link.textContent = `📎 ${a.originalFilename} (${humanBytes(a.byteSize)})`;
      attWrap.appendChild(link);
    }
    wrap.appendChild(attWrap);
  }

  if (!m.deletedAt) {
    const actions = document.createElement("div");
    actions.className = "message-actions";
    actions.dataset.testid = "message-actions";

    const replyBtn = document.createElement("button");
    replyBtn.type = "button";
    replyBtn.dataset.testid = "message-reply";
    replyBtn.textContent = "Reply";
    replyBtn.addEventListener("click", () => setReplyTo(m));
    actions.appendChild(replyBtn);

    const isAuthor =
      state.user && m.authorUserId === state.user.userId;
    if (isAuthor) {
      const editBtn = document.createElement("button");
      editBtn.type = "button";
      editBtn.dataset.testid = "message-edit";
      editBtn.textContent = "Edit";
      editBtn.addEventListener("click", () => editMessage(m));
      actions.appendChild(editBtn);
    }

    const c = state.activeConversation;
    const isRoomAdmin =
      c && c.kind === "room" &&
      state.members.some(
        (x) =>
          x.userId === state.user?.userId &&
          (x.role === "admin" || x.role === "owner"),
      );
    if (isAuthor || isRoomAdmin) {
      const del = document.createElement("button");
      del.type = "button";
      del.dataset.testid = "message-delete";
      del.textContent = "Delete";
      del.addEventListener("click", () => deleteMessage(m));
      actions.appendChild(del);
    }
    wrap.appendChild(actions);
  }

  return wrap;
}

function snippet(s) {
  const oneLine = String(s).replace(/\s+/g, " ");
  return oneLine.length > 60 ? oneLine.slice(0, 57) + "…" : oneLine;
}

function humanBytes(n) {
  if (n < 1024) return `${n} B`;
  if (n < 1024 * 1024) return `${(n / 1024).toFixed(1)} KB`;
  return `${(n / 1024 / 1024).toFixed(1)} MB`;
}

function isPinnedToBottom() {
  const el = $("#message-list");
  const distance = el.scrollHeight - el.scrollTop - el.clientHeight;
  return distance <= SCROLL_BOTTOM_THRESHOLD;
}

function scrollMessagesToBottom() {
  const el = $("#message-list");
  el.scrollTop = el.scrollHeight;
}

function onMessageListScroll() {
  const el = $("#message-list");
  if (el.scrollTop <= SCROLL_TOP_LOAD_THRESHOLD && state.messageNextCursor) {
    loadOlderMessages();
  }
}

async function markLatestRead() {
  const c = state.activeConversation;
  if (!c || state.messages.length === 0) return;
  const last = state.messages[state.messages.length - 1];
  const path = c.kind === "room" ? `/rooms/${c.id}/read` : `/dialogs/${c.id}/read`;
  try {
    await api("POST", path, { upToMessageId: last.messageId });
    if (c.kind === "room") state.unreadRooms.delete(c.id);
    else state.unreadDialogs.delete(c.id);
    renderRoomsList();
    renderDialogsList();
  } catch {
    /* ignore */
  }
}

async function editMessage(m) {
  const next = prompt("Edit message", m.body);
  if (next == null) return;
  const trimmed = next.trim();
  if (!trimmed) return;
  try {
    await api("PATCH", `/messages/${m.messageId}`, { body: next });
  } catch (e) {
    alert(`Edit failed: ${e.message}`);
  }
}

async function deleteMessage(m) {
  if (!confirm("Delete this message?")) return;
  try {
    await api("DELETE", `/messages/${m.messageId}`);
  } catch (e) {
    alert(`Delete failed: ${e.message}`);
  }
}

function setReplyTo(m) {
  state.replyTo = {
    messageId: m.messageId,
    authorUsername: m.authorUsername,
    bodySnippet: snippet(m.body),
  };
  const banner = $('[data-testid="reply-banner"]');
  const text = $('[data-testid="reply-banner-text"]');
  text.textContent = `Replying to ${m.authorUsername}: ${state.replyTo.bodySnippet}`;
  banner.hidden = false;
  $('[data-testid="composer-input"]').focus();
}

function clearReplyTo() {
  state.replyTo = null;
  $('[data-testid="reply-banner"]').hidden = true;
}

// -------- Composer --------
async function handleComposerSubmit(event) {
  event.preventDefault();
  await sendCurrentMessage();
}

async function sendCurrentMessage() {
  const c = state.activeConversation;
  if (!c) return;
  const input = $('[data-testid="composer-input"]');
  const body = input.value;
  const trimmed = body.trim();
  const hasAttachments = state.pendingAttachments.length > 0;
  if (!trimmed && !hasAttachments) return;
  const payload = {
    body: trimmed ? body : "(attachment)",
    replyToMessageId: state.replyTo?.messageId || null,
    attachmentIds: hasAttachments
      ? state.pendingAttachments.map((a) => a.attachmentId)
      : null,
  };
  const path = c.kind === "room"
    ? `/rooms/${c.id}/messages`
    : `/dialogs/${c.id}/messages`;
  try {
    await api("POST", path, payload);
    input.value = "";
    state.pendingAttachments = [];
    renderPendingAttachments();
    clearReplyTo();
  } catch (e) {
    alert(`Send failed: ${e.message}`);
  }
}

function handleComposerKeydown(event) {
  // AC-46: plain Enter submits; Shift+Enter inserts newline.
  if (event.key === "Enter" && !event.shiftKey) {
    event.preventDefault();
    sendCurrentMessage();
  }
}

async function handleAttachFiles(event) {
  const files = Array.from(event.target.files || []);
  for (const file of files) {
    const fd = new FormData();
    fd.append("file", file, file.name);
    try {
      const res = await api("POST", "/attachments", fd);
      state.pendingAttachments.push(res);
    } catch (e) {
      alert(`Upload failed for ${file.name}: ${e.message}`);
    }
  }
  event.target.value = "";
  renderPendingAttachments();
}

function renderPendingAttachments() {
  const el = $('[data-testid="composer-attachments"]');
  el.innerHTML = "";
  for (const a of state.pendingAttachments) {
    const chip = document.createElement("span");
    chip.className = "chip";
    chip.dataset.testid = "composer-attachment-chip";
    chip.dataset.attachmentId = a.attachmentId;
    chip.textContent = `📎 ${a.originalFilename}`;
    const x = document.createElement("button");
    x.type = "button";
    x.textContent = "✕";
    x.addEventListener("click", () => {
      state.pendingAttachments = state.pendingAttachments.filter(
        (p) => p.attachmentId !== a.attachmentId,
      );
      renderPendingAttachments();
    });
    chip.appendChild(x);
    el.appendChild(chip);
  }
}

// -------- Emoji picker --------
const EMOJI_SET = [
  "😀","😄","😁","😂","🤣","😊","😇","😉","😍","😘",
  "😎","🤔","😴","🙃","😭","😡","👍","👎","👏","🙏",
  "🎉","❤️","🔥","💯","✨","🚀","🐛","📎","🧊","✅",
];

function toggleEmojiPicker() {
  const picker = $('[data-testid="emoji-picker"]');
  if (picker.hidden) renderEmojiPicker();
  picker.hidden = !picker.hidden;
}

function renderEmojiPicker() {
  const picker = $('[data-testid="emoji-picker"]');
  picker.innerHTML = "";
  for (const e of EMOJI_SET) {
    const btn = document.createElement("button");
    btn.type = "button";
    btn.dataset.testid = "emoji-option";
    btn.textContent = e;
    btn.addEventListener("click", () => {
      const input = $('[data-testid="composer-input"]');
      const start = input.selectionStart ?? input.value.length;
      const end = input.selectionEnd ?? input.value.length;
      input.value = input.value.slice(0, start) + e + input.value.slice(end);
      input.selectionStart = input.selectionEnd = start + e.length;
      input.focus();
      $('[data-testid="emoji-picker"]').hidden = true;
    });
    picker.appendChild(btn);
  }
}

// -------- Room actions --------
async function toggleMembersPanel() {
  const c = state.activeConversation;
  if (!c || c.kind !== "room") return;
  state.membersOpen = !state.membersOpen;
  const panel = $('[data-testid="members-panel"]');
  panel.hidden = !state.membersOpen;
  if (state.membersOpen) {
    await loadMembers();
  }
}

async function loadMembers() {
  const c = state.activeConversation;
  if (!c || c.kind !== "room") return;
  try {
    const res = await api("GET", `/rooms/${c.id}/members`);
    state.members = res.members || [];
  } catch {
    state.members = [];
  }
  renderMembersList();
  await loadRoomBansIfAllowed();
}

function myRoomRole() {
  if (!state.user) return null;
  const self = state.members.find((m) => m.userId === state.user.userId);
  return self?.role || null;
}

function renderMembersList() {
  const el = $("#members-list");
  const role = myRoomRole();
  const isAdmin = role === "admin" || role === "owner";
  renderList(el, state.members, "No members", (m) => {
    const li = document.createElement("li");
    li.dataset.testid = "members-list-item";
    li.dataset.userId = m.userId;
    const dot = document.createElement("span");
    dot.className = `presence presence-${m.presence}`;
    dot.title = m.presence;
    const name = document.createElement("span");
    name.textContent = `${m.username} (${m.role})`;
    li.append(dot, name);

    if (isAdmin && m.userId !== state.user?.userId) {
      if (m.role === "member") {
        const promote = document.createElement("button");
        promote.type = "button";
        promote.dataset.testid = "member-promote";
        promote.textContent = "Promote";
        promote.addEventListener("click", () => promoteMember(m.userId));
        li.appendChild(promote);
      } else if (m.role === "admin") {
        const demote = document.createElement("button");
        demote.type = "button";
        demote.dataset.testid = "member-demote";
        demote.textContent = "Demote";
        demote.addEventListener("click", () => demoteMember(m.userId));
        li.appendChild(demote);
      }
      if (m.role !== "owner") {
        const remove = document.createElement("button");
        remove.type = "button";
        remove.dataset.testid = "member-remove";
        remove.textContent = "Remove & ban";
        remove.addEventListener("click", () => removeMember(m.userId));
        li.appendChild(remove);
      }
    }
    return li;
  });
}

async function promoteMember(userId) {
  const c = state.activeConversation;
  try {
    await api("PUT", `/rooms/${c.id}/members/${userId}/admin`);
    await loadMembers();
  } catch (e) {
    alert(`Promote failed: ${e.message}`);
  }
}

async function demoteMember(userId) {
  const c = state.activeConversation;
  try {
    await api("DELETE", `/rooms/${c.id}/members/${userId}/admin`);
    await loadMembers();
  } catch (e) {
    alert(`Demote failed: ${e.message}`);
  }
}

async function removeMember(userId) {
  if (!confirm("Remove and ban this member?")) return;
  const c = state.activeConversation;
  try {
    await api("DELETE", `/rooms/${c.id}/members/${userId}`);
    await loadMembers();
  } catch (e) {
    alert(`Remove failed: ${e.message}`);
  }
}

async function loadRoomBansIfAllowed() {
  const c = state.activeConversation;
  const role = myRoomRole();
  const isAdmin = role === "admin" || role === "owner";
  const bansBtn = $('[data-testid="room-action-bans"]');
  const banHeading = $('[data-testid="bans-heading"]');
  const banList = $('[data-testid="room-bans-list"]');
  if (!c || c.kind !== "room" || !isAdmin) {
    bansBtn.hidden = true;
    banHeading.hidden = true;
    banList.hidden = true;
    banList.innerHTML = "";
    return;
  }
  bansBtn.hidden = false;
  try {
    const res = await api("GET", `/rooms/${c.id}/bans`);
    state.roomBans = res.bans || [];
  } catch {
    state.roomBans = [];
  }
  renderRoomBansList();
}

function renderRoomBansList() {
  const list = $('[data-testid="room-bans-list"]');
  renderList(list, state.roomBans, "No bans", (b) => {
    const li = document.createElement("li");
    li.dataset.testid = "room-ban-item";
    li.dataset.userId = b.userId;
    const label = document.createElement("span");
    label.textContent = b.username;
    li.appendChild(label);
    const lift = document.createElement("button");
    lift.type = "button";
    lift.dataset.testid = "room-ban-lift";
    lift.textContent = "Lift";
    lift.addEventListener("click", () => liftRoomBan(b.userId));
    li.appendChild(lift);
    return li;
  });
}

async function liftRoomBan(userId) {
  const c = state.activeConversation;
  try {
    await api("DELETE", `/rooms/${c.id}/bans/${userId}`);
    await loadRoomBansIfAllowed();
  } catch (e) {
    alert(`Lift ban failed: ${e.message}`);
  }
}

function toggleRoomBansPanel() {
  const list = $('[data-testid="room-bans-list"]');
  const heading = $('[data-testid="bans-heading"]');
  const next = list.hidden;
  list.hidden = !next;
  heading.hidden = !next;
}

async function handleLeaveRoom() {
  const c = state.activeConversation;
  if (!c || c.kind !== "room") return;
  if (!confirm(`Leave "${c.name}"?`)) return;
  try {
    await api("POST", `/rooms/${c.id}/leave`);
    state.activeConversation = null;
    $('[data-testid="room-title"]').textContent = "Select a conversation";
    $("#message-list").innerHTML = "";
    updateRoomActionsBar();
    await refreshRooms();
  } catch (e) {
    alert(`Leave failed: ${e.message}`);
  }
}

async function handleDeleteRoom() {
  const c = state.activeConversation;
  if (!c || c.kind !== "room") return;
  if (!confirm(`Delete "${c.name}"? This cannot be undone.`)) return;
  try {
    await api("DELETE", `/rooms/${c.id}`);
    state.activeConversation = null;
    $('[data-testid="room-title"]').textContent = "Select a conversation";
    $("#message-list").innerHTML = "";
    updateRoomActionsBar();
    await refreshRooms();
  } catch (e) {
    alert(`Delete failed: ${e.message}`);
  }
}

// -------- Edit room modal --------
function openEditRoomModal() {
  const c = state.activeConversation;
  if (!c || c.kind !== "room") return;
  $('[data-testid="edit-room-name"]').value = c.name;
  $('[data-testid="edit-room-description"]').value = "";
  $('[data-testid="edit-room-visibility"]').value = c.visibility || "public";
  $('[data-testid="edit-room-error"]').hidden = true;
  $('[data-testid="edit-room-modal"]').hidden = false;
}

function closeEditRoomModal() {
  $('[data-testid="edit-room-modal"]').hidden = true;
}

async function handleEditRoomSubmit(event) {
  event.preventDefault();
  const c = state.activeConversation;
  if (!c || c.kind !== "room") return;
  const err = $('[data-testid="edit-room-error"]');
  err.hidden = true;
  const body = {
    name: $('[data-testid="edit-room-name"]').value.trim(),
    description: $('[data-testid="edit-room-description"]').value,
    visibility: $('[data-testid="edit-room-visibility"]').value,
  };
  try {
    const res = await api("PATCH", `/rooms/${c.id}`, body);
    c.name = res.name;
    c.visibility = res.visibility;
    $('[data-testid="room-title"]').textContent = res.name;
    updateRoomActionsBar();
    await refreshRooms();
    closeEditRoomModal();
  } catch (e) {
    err.textContent = e.message || "update_failed";
    err.hidden = false;
  }
}

// -------- Invite modal --------
function openInviteModal() {
  $('[data-testid="invite-username"]').value = "";
  $('[data-testid="invite-error"]').hidden = true;
  $('[data-testid="invite-info"]').hidden = true;
  $('[data-testid="invite-modal"]').hidden = false;
}

function closeInviteModal() {
  $('[data-testid="invite-modal"]').hidden = true;
}

async function handleInviteSubmit(event) {
  event.preventDefault();
  const c = state.activeConversation;
  if (!c || c.kind !== "room") return;
  const err = $('[data-testid="invite-error"]');
  const info = $('[data-testid="invite-info"]');
  err.hidden = true;
  info.hidden = true;
  const inviteeUsername = $('[data-testid="invite-username"]').value.trim();
  if (!inviteeUsername) return;
  try {
    await api("POST", `/rooms/${c.id}/invitations`, { inviteeUsername });
    info.textContent = "Invitation sent.";
    info.hidden = false;
  } catch (e) {
    err.textContent = e.message || "invite_failed";
    err.hidden = false;
  }
}

// -------- Account modal --------
async function openAccountModal() {
  $('[data-testid="account-modal"]').hidden = false;
  $('[data-testid="change-password-error"]').hidden = true;
  $('[data-testid="change-password-info"]').hidden = true;
  $('[data-testid="delete-account-error"]').hidden = true;
  await loadSessions();
}

function closeAccountModal() {
  $('[data-testid="account-modal"]').hidden = true;
}

async function loadSessions() {
  const list = $("#sessions-list");
  list.innerHTML = "<li class=\"empty\">Loading…</li>";
  try {
    const res = await api("GET", "/me/sessions");
    const sessions = res.sessions || [];
    renderList(list, sessions, "No active sessions", (s) => {
      const li = document.createElement("li");
      li.dataset.testid = "session-item";
      li.dataset.sessionId = s.sessionId;
      const label = document.createElement("span");
      const current = s.current ? " (current)" : "";
      label.textContent = `${s.userAgentSummary} @ ${s.networkAddress}${current}`;
      li.appendChild(label);
      const revoke = document.createElement("button");
      revoke.type = "button";
      revoke.dataset.testid = "session-revoke";
      revoke.textContent = "Revoke";
      revoke.addEventListener("click", () => revokeSession(s.sessionId));
      li.appendChild(revoke);
      return li;
    });
  } catch (e) {
    list.innerHTML = `<li class="empty">Failed to load: ${escapeHtml(e.message)}</li>`;
  }
}

async function revokeSession(sessionId) {
  try {
    await api("DELETE", `/me/sessions/${sessionId}`);
    await loadSessions();
  } catch (e) {
    alert(`Revoke failed: ${e.message}`);
  }
}

async function handleChangePassword(event) {
  event.preventDefault();
  const err = $('[data-testid="change-password-error"]');
  const info = $('[data-testid="change-password-info"]');
  err.hidden = true;
  info.hidden = true;
  const currentPassword = $('[data-testid="change-password-current"]').value;
  const newPassword = $('[data-testid="change-password-new"]').value;
  try {
    await api("POST", "/auth/password-change", { currentPassword, newPassword });
    $('[data-testid="change-password-current"]').value = "";
    $('[data-testid="change-password-new"]').value = "";
    info.textContent = "Password changed. Other sessions have been signed out.";
    info.hidden = false;
    await loadSessions();
  } catch (e) {
    err.textContent = e.message || "change_failed";
    err.hidden = false;
  }
}

async function handleDeleteAccount(event) {
  event.preventDefault();
  const err = $('[data-testid="delete-account-error"]');
  err.hidden = true;
  const currentPassword = $('[data-testid="delete-account-password"]').value;
  if (!confirm("Permanently delete your account? This cannot be undone.")) return;
  try {
    await api("DELETE", "/me", { currentPassword });
    await handleSignOut();
    closeAccountModal();
  } catch (e) {
    err.textContent = e.message || "delete_failed";
    err.hidden = false;
  }
}

// -------- Presence --------
function updateSelfPresence(p) {
  state.presenceSelf = p;
  const el = $('[data-testid="nav-presence"]');
  if (el) {
    el.className = `presence presence-${p}`;
    el.title = `Your presence: ${p}`;
  }
}

async function pingActivity() {
  try {
    await api("POST", "/me/activity", { tabId: TAB_ID });
    updateSelfPresence("online");
  } catch {
    /* ignore */
  }
}

// -------- WebSocket --------
function openWs() {
  closeWs();
  if (!state.token) return;
  const proto = location.protocol === "https:" ? "wss:" : "ws:";
  const url = `${proto}//${location.host}/ws/realtime?token=${encodeURIComponent(state.token)}`;
  const ws = new WebSocket(url);
  state.ws = ws;
  ws.addEventListener("open", () => {
    ws.send(JSON.stringify({ channel: "client-activity", tabId: TAB_ID }));
  });
  ws.addEventListener("message", handleWsFrame);
  ws.addEventListener("close", () => {
    if (state.ws === ws) state.ws = null;
  });
  state.heartbeat = setInterval(() => {
    if (ws.readyState === WebSocket.OPEN) {
      ws.send(JSON.stringify({ channel: "client-activity", tabId: TAB_ID }));
    }
  }, 30_000);
}

function closeWs() {
  if (state.heartbeat) {
    clearInterval(state.heartbeat);
    state.heartbeat = null;
  }
  if (state.ws) {
    try {
      state.ws.close();
    } catch {
      /* ignore */
    }
    state.ws = null;
  }
}

function handleWsFrame(event) {
  let env;
  try {
    env = JSON.parse(event.data);
  } catch {
    return;
  }
  const payload = env.payload || {};
  switch (env.channel) {
    case "message-events":
      handleMessageEvent(payload);
      break;
    case "conversation-membership-events":
      handleMembershipEvent(payload);
      break;
    case "presence-events":
      handlePresenceEvent(payload);
      break;
    case "friendship-events":
      refreshFriends();
      refreshDialogs();
      break;
    case "notification-events":
      refreshUnread();
      refreshInvitations();
      break;
    default:
      break;
  }
}

function handleMessageEvent(inner) {
  const c = state.activeConversation;
  const msg = inner.message;
  if (!msg || !c) {
    refreshUnread();
    return;
  }
  const kindMatch =
    (inner.conversationKind === "room" && c.kind === "room" && inner.conversationId === c.id) ||
    (inner.conversationKind === "dialog" && c.kind === "dialog" && inner.conversationId === c.id);
  if (!kindMatch) {
    refreshUnread();
    return;
  }
  const container = $("#message-list");
  const wasPinned = isPinnedToBottom();
  const idx = state.messages.findIndex((m) => m.messageId === msg.messageId);

  if (inner.event === "created") {
    if (idx === -1) {
      state.messages.push(msg);
      container.appendChild(renderMessage(msg));
      if (wasPinned) scrollMessagesToBottom();
      markLatestRead();
    }
  } else if (inner.event === "edited" || inner.event === "deleted") {
    if (idx >= 0) {
      state.messages[idx] = msg;
      const node = container.querySelector(
        `[data-message-id="${msg.messageId}"]`,
      );
      const replacement = renderMessage(msg);
      if (node) node.replaceWith(replacement);
    }
  }
}

function handleMembershipEvent(inner) {
  if (state.membersOpen) loadMembers();
  refreshRooms();
  refreshInvitations();
  if (inner?.event === "room-deleted" &&
      state.activeConversation?.kind === "room" &&
      state.activeConversation.id === inner.roomId) {
    state.activeConversation = null;
    $('[data-testid="room-title"]').textContent = "Select a conversation";
    $("#message-list").innerHTML = "";
    updateRoomActionsBar();
  }
}

function handlePresenceEvent(inner) {
  if (inner?.userId && state.user && inner.userId === state.user.userId) {
    updateSelfPresence(inner.presence || state.presenceSelf);
  }
  refreshFriends();
  refreshDialogs();
}

// -------- Boot --------
function bindEvents() {
  $$(".auth-tabs button").forEach((b) =>
    b.addEventListener("click", () => selectAuthTab(b.dataset.view)),
  );
  $("#sign-in-form").addEventListener("submit", handleSignIn);
  $("#register-form").addEventListener("submit", handleRegister);
  $("#forgot-form").addEventListener("submit", handleForgot);

  $('[data-testid="nav-sign-out"]').addEventListener("click", handleSignOut);
  $('[data-testid="nav-account"]').addEventListener("click", openAccountModal);

  $$(".side-tabs button").forEach((b) =>
    b.addEventListener("click", () => setSideTab(b.dataset.tab)),
  );
  $("#rooms-search-form").addEventListener("submit", handleRoomsSearch);
  $("#create-room-form").addEventListener("submit", handleCreateRoom);
  $("#add-friend-form").addEventListener("submit", handleAddFriend);
  $("#open-dialog-form").addEventListener("submit", handleOpenDialog);

  $('[data-testid="room-action-members"]').addEventListener("click", toggleMembersPanel);
  $('[data-testid="room-action-invite"]').addEventListener("click", openInviteModal);
  $('[data-testid="room-action-edit"]').addEventListener("click", openEditRoomModal);
  $('[data-testid="room-action-bans"]').addEventListener("click", toggleRoomBansPanel);
  $('[data-testid="room-action-leave"]').addEventListener("click", handleLeaveRoom);
  $('[data-testid="room-action-delete"]').addEventListener("click", handleDeleteRoom);

  $("#composer-form").addEventListener("submit", handleComposerSubmit);
  $('[data-testid="composer-input"]').addEventListener("keydown", handleComposerKeydown);
  $('[data-testid="composer-attach-input"]').addEventListener("change", handleAttachFiles);
  $('[data-testid="composer-attach-button"]').addEventListener("click", () =>
    $('[data-testid="composer-attach-input"]').click(),
  );
  $('[data-testid="composer-emoji-button"]').addEventListener("click", toggleEmojiPicker);
  $('[data-testid="reply-banner-cancel"]').addEventListener("click", clearReplyTo);
  $("#message-list").addEventListener("scroll", onMessageListScroll);

  // Modals
  $('[data-testid="account-close"]').addEventListener("click", closeAccountModal);
  $("#change-password-form").addEventListener("submit", handleChangePassword);
  $("#delete-account-form").addEventListener("submit", handleDeleteAccount);
  $('[data-testid="edit-room-close"]').addEventListener("click", closeEditRoomModal);
  $("#edit-room-form").addEventListener("submit", handleEditRoomSubmit);
  $('[data-testid="invite-close"]').addEventListener("click", closeInviteModal);
  $("#invite-form").addEventListener("submit", handleInviteSubmit);
}

async function boot() {
  appShellNode = $("#app-shell");
  if (appShellNode) appShellParent = appShellNode.parentNode;
  bindEvents();
  const storedToken = localStorage.getItem(TOKEN_KEY);
  if (!storedToken) {
    showAuth();
    return;
  }
  state.token = storedToken;
  try {
    await loadMe();
    showApp();
  } catch {
    localStorage.removeItem(TOKEN_KEY);
    localStorage.removeItem(USER_KEY);
    state.token = null;
    showAuth();
  }
}

boot();
