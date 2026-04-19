# Notes — Minimal 2-Screen Navigation Demo

## What we're building

A trivially small notes app. Two screens with navigation between them. The point is not to be useful — the point is to exercise the minimum viable web-app flow end-to-end: a list screen, a create screen, and the navigation between them, backed by a real database.

## Screens

### 1. Notes List (path: `/`)

- Shows every note that has ever been saved, newest first.
- Each row shows the note's **title** and **creation timestamp** (local time, format `YYYY-MM-DD HH:mm`).
- If there are zero notes, the screen shows an empty-state message ("No notes yet. Create your first one.").
- A primary **"New Note"** button is visible at the top of the screen. Clicking it navigates to the New Note screen.

### 2. New Note (path: `/new`)

- A form with two fields:
  - **Title** (required, 1–200 characters)
  - **Body** (optional, up to 5000 characters)
- A **"Save"** button submits the form. On success, the user is navigated back to the Notes List, and the new note appears at the top.
- A **"Cancel"** link returns the user to the Notes List without saving.
- If the user submits with an empty or whitespace-only title, the form shows an inline validation error ("Title is required") and does not navigate away. Nothing is persisted.

## Data model

- A **Note** has: `id`, `title` (string), `body` (string, may be empty), `created_at` (timestamp).
- Stored in PostgreSQL.
- Notes are never edited or deleted once created (no UI for that).

## Behavior summary

- Two pages, two endpoints (list + create), one entity, one migration.
- Server renders the UI (no SPA). Forms use standard HTML POST.
- Validation errors are rendered server-side and shown on the New Note screen.

## Explicitly out of scope

- No authentication, no users, no sessions. Any visitor can list and create.
- No edit, no delete, no search, no tags, no pagination.
- No realtime, no WebSockets.
- No attachments, no images, no rich text.
- No error tracking, no analytics.
