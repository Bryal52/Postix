# Postix.app — the app window (design)

Agreed with the user on 2026-11-20.

## Why
A personal Postman-like app for macOS on top of `PostixCore`. The first version has "everything" except Postman's cloud features.

## Goals
1. Collections: a tree of folders and requests; create, rename, delete, duplicate, drag and drop. Collections and folders have their own variables (collection only) and scripts (Pre-request / Post-response).
2. Environments: a `☐ | Variable | Value | Type` table (Default, Secret, Pre-request Script, Post-response Script), the active environment picked at the top right (`No Environment` / Dev / …), Globals. `*.postman_environment.json` import and export.
3. Request tabs in Chrome style (as in Curlix). Pasting curl into the URL field fills every field. A tab remembers which collection request it came from; Save (⌘S) writes the changes back; an unsaved tab shows a dot.
4. Request editor: method, URL, Send (⌘↩); Params, Authorization, Headers, Body (none/raw/form-data/urlencoded/binary/GraphQL), Scripts (Pre-request/Post-response), Settings.
5. Response: a status line (code, time, size); Body (Pretty with highlighting and folding / Raw), Headers, Cookies, Test Results (passed/failed), Console (console.log).
6. History: every sent request (what went out and what came back), grouped by day; click to open in a tab.
7. Collection Runner: a collection or folder, N iterations, a delay between requests; a results table and a test summary; Stop.
8. Import/export: Postman Collection v2.1 (folders, requests, auth, body, `event` scripts, variables), Postman environments, curl; "Code" copies the request as curl.
9. Storage: `~/Library/Application Support/Postix/` — `collections/*.json`, `environments/*.json`, `globals.json`, `history.json`, `tabs.json`, `state.json`. Atomic writes, debounced after edits.
10. Build: `./build.sh` → `/Applications/Postix.app` (as Curlix: never installs over a running app, removes only `dist/Postix.app`, doesn't launch the app).
11. Logs (added 2026-11-20): `~/Library/Logs/Postix/postix.log` with rotation, plus the unified system log; no bodies or variable values.
12. English everywhere (added 2026-11-20): UI, messages, docs, whatever the system language.

## Non-goals
Postman's cloud (sync, teams, mock servers, monitors, published docs), WebSocket, gRPC, load testing (that's Curlix).

## Anti-goals
- An ugly or unfinished-looking window: the user reacts sharply. Check the look with screenshots (`--ui-check`) before reporting.
- Losing user data: no overwrites without a backup, no `rm -rf` of folders.
- Breaking Curlix: its code isn't touched.

## Constraints
- No Xcode: Swift Package + `build.sh`; `swift test` doesn't work → tests in `--selftest`; the `@State` macro is unavailable → the `UIState` alias (as in Curlix).
- macOS 14+, no third-party dependencies.

## Approaches
1. **Bring window parts over from Curlix and wire them to PostixCore**: chosen. Fast, the look is already approved by the user, Curlix stays untouched. Downside: copied code in two places.
2. A shared UI module for Curlix and Postix: no copies, but Curlix has to be restructured (risk of breaking a working app).
3. Write the window from scratch: slowest, and the look would need polishing again.

## Structure (builder's calls)
- `PostixCore` gains: a workspace model (`Workspace`: collections, environments, globals), disk storage, Postman Collection v2.1 import/export, history, the Collection Runner, cookie parsing, logging. All covered by `postix-check --selftest`.
- The `Postix` target (SwiftUI app): `AppModel` (@MainActor ObservableObject) holds the workspace, tabs and active environment and runs `RequestRunner`.
- Window: `NavigationSplitView` — a sidebar (Collections / Environments / History) on the left; tabs, editor and response (vertical split) on the right.
- Brought over from Curlix: Theme, CodeEditor, Highlighter, CodeFolding, TabStrip, Snippets, parts of RequestEditor.
