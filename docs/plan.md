# Postix.app — implementation plan

> Execution: in the same session, task by task (native). Tick `- [ ]` boxes as you go.

**Goal:** the Postix window (a Postman-like app) on top of `PostixCore`, everything in `docs/design.md`.
**Architecture:** the core gets UI-free models and logic (workspace, storage, Postman Collection v2.1, history, cookies, collection runner, logging) tested in `postix-check --selftest`; the `Postix` target is the SwiftUI window, with some views brought over from Curlix.
**Tech Stack:** Swift 6 toolchain (language mode 5), SwiftUI + AppKit, JavaScriptCore, no dependencies.
**Spec:** `docs/design.md`

## Global Constraints
- macOS 14+, no Xcode: `swift build`, `@State` → `UIState`, tests only in `postix-check --selftest`.
- Data: `~/Library/Application Support/Postix/`; atomic writes; a backup before any format migration.
- `build.sh`: removes only `dist/Postix.app`; never installs while Postix is running; never launches the app. Bundle id `com.umid.postix`.
- Curlix is not changed.
- All text in English, Postman's terms as in Postman (Params, Headers, Body, Pre-request…).

## Review Focus
1. A Postman collection with `auth: inherit` (no auth on the request): the request must go out with the parent's auth.
2. A big response (5+ MB): the window doesn't freeze; highlighting is limited; history keeps at most 64 KB of the body.
3. A damaged file in `collections/`: the other collections load; the damaged file is never overwritten.
4. Closing a changed tab of a collection request: a "Save?" question, never a silent loss.
5. An environment variable changed by a script during a request: the environment table shows the new value and it's saved.

---

### Task 1: Postman Collection v2.1 (core)
**Files:** Create `Sources/PostixCore/Model/PostmanCollection.swift`; Test `Sources/postix-check/CollectionTests.swift`
**Produces:** `RequestCollection.init(postman: Data) throws`, `RequestCollection.postmanJSON() throws -> Data`, `var postmanFileName: String`.
- Parse: `info.name`, `item[]` (a folder has `item`), `request` (string or object), `url` (string or `{raw}`), `header[{key,value,disabled}]`, `body.mode` raw/urlencoded/formdata/file/graphql + `options.raw.language`, `auth` bearer/basic/apikey (`{key,value}` arrays), `noauth`, `event[listen=prerequest|test].script.exec` (array of lines or a string), `variable[]`; `description` is ignored.
- Auth inheritance: a request without `auth` takes the nearest parent's (folder → collection) at import (builder's call: folders have no auth in the model).
- Tests: import a sample with a folder, bearer on the collection, a request without auth gets bearer; scripts at the right levels; form/urlencoded/raw json; export→import round trip keeps the tree, methods, URLs, headers, bodies, scripts; non-JSON and JSON without `info` → error.

### Task 2: Workspace and storage (core)
**Files:** Create `Sources/PostixCore/Workspace/Workspace.swift`, `Sources/PostixCore/Model/CollectionTree.swift`; Test `WorkspaceTests.swift`
**Produces:**
- `struct Workspace { collections: [RequestCollection]; environments: [RequestEnvironment]; globals: [EnvVariable]; activeEnvironmentId: UUID? }`, `var activeEnvironment`.
- Tree: `RequestCollection.item(_ id) -> CollectionItem?`, `mutating update(_ id, (inout CollectionItem)->Void)`, `remove(_ id) -> CollectionItem?`, `insert(_ item, into folderId: UUID?, at: Int?)`, `move(_ id, into folderId: UUID?, at: Int?)` (never into itself or a descendant), `duplicate(_ id) -> UUID?` (new ids).
- `WorkspaceStore(directory: URL)`: `load() -> (Workspace, problems: [String])`, `save(_ Workspace) throws` — files `collections/<id>.json`, `environments/<id>.json`, `globals.json`, `state.json`; a deleted collection/environment file moves to `Trash/` inside the folder (never erased).
- Tests: tree operations (insert, move into a folder, refuse a move into a descendant, duplicate with new ids); save→load is identical; a damaged file → in problems, the rest loaded, the damaged file untouched; a deleted collection goes to Trash.

### Task 3: History and cookies (core)
**Files:** Create `Sources/PostixCore/HTTP/History.swift`, `Sources/PostixCore/HTTP/Cookies.swift`; Test `HistoryTests.swift`
**Produces:** `struct HistoryItem: Codable, Identifiable { id, date, name, spec: RequestSpec, scripts: Scripts, execution: Execution }` (response body cut to 64 KB, `truncated` flag), `HistoryStore(file:)` `load()/save()`, limit 2000; `HistoryStore.days(_ items)`. `Cookie { name, value, domain, path, expires: Date?, httpOnly, secure }`, `Cookie.parse(setCookie:url:) -> Cookie?`, `Cookie.from(headers:url:)`.
- Tests: body cutting; the limit; grouping by day; Set-Cookie with attributes, domain defaults to the URL's, garbage → nil.

### Task 4: Collection Runner (core)
**Files:** Create `Sources/PostixCore/HTTP/CollectionRunner.swift`; Test in `CollectionTests.swift`
**Produces:** `struct RunPlan { collection, folderId: UUID?, iterations: Int, delayMs: Int, environment: RequestEnvironment?, globals }`; `final class CollectionRunner { func run(_ plan, onResult: @Sendable (RunResult) -> Void) async -> RunSummary }`, cancel with `Task.cancel()`; `RunResult { iteration, requestId, name, execution }`; `RunSummary { total, passed, failed, errors, durationMs, cancelled, environment, globals }`.
- Order: `allRequests` of the folder/collection; `pm.execution.setNextRequest` is not supported (builder's call, noted in README).
- Tests: 2 iterations × 2 requests = 4 results in order; the test summary; environment changes carried between requests; cancel after the first result.

### Task 5: App skeleton
**Files:** `Package.swift` (+ executableTarget `Postix`), `Sources/Postix/main.swift`, brought over from Curlix: `Theme.swift`, `CodeEditor.swift`, `Highlighter.swift` (colors + `apply/attributed` over `PostixCore.Syntax`), `CodeFolding.swift` (without FoldModel/FoldRegion — they're in the core), `Snippets.swift`, `TabStrip.swift`; `build.sh`, `tools/make-icon.swift`, `Resources/icon-1024.png`.
- Postix brand: its own color (indigo → violet), unlike Curlix's orange.
- Check: `swift build` passes; `./build.sh` builds `dist/Postix.app`.

### Task 6: App model
**Files:** `Sources/Postix/AppModel.swift`, `Sources/Postix/Tabs.swift`, `Sources/Postix/TabActions.swift`
**Produces:** `enum TabKind { request, environment(UUID), globals, collection(UUID), folder(UUID), runner(UUID) }`; `struct RequestTab { id, kind, spec, scripts, customName, source, saved, editor, groupId }`; `AppModel`: `workspace`, `tabs`, `selectedId`, `history`, `send(tabId)`, `executions[tabId]`, `save(tabId)`, `open(request:in:)`, `open(_ kind)`, tree CRUD, `activeEnvironmentId`, saving 0.5 s after changes and on quit; after a request — `environment.update(from:)` and globals.

### Task 7: Request editor and response
**Files:** `Sources/Postix/RequestEditor.swift` (URLBar with Send/Cancel, SectionBar, KVTable, Auth/Body/Scripts/Settings/Params — from Curlix), `Sources/Postix/ResponseView.swift`
- Response: status pill, time, size; Body (Pretty/Raw, highlighting up to 400 KB, plain text above that, "Save Response to File"), Headers, Cookies, Test Results (All/Passed/Failed), Console; empty state "Press Send".
- A draggable split between editor and response.

### Task 8: Sidebar, environments, collections
**Files:** `Sources/Postix/Sidebar.swift`, `Sources/Postix/EnvironmentEditor.swift`, `Sources/Postix/CollectionEditor.swift`, `Sources/Postix/ContentView.swift`
- Sidebar: Collections / Environments / History switch; an expandable tree, a context menu (Add Request, Add Folder, Rename, Duplicate, Delete, Run, Export), drag and drop of requests/folders; a search filter.
- Environment: `☐ | Variable | Value | Type` table, Secret hidden (eye button), a script row opens a code editor below the table; Export.
- Collection/folder: Variables (collection), Scripts (Pre-request/Post-response), Run.
- The environment picker at the top right of the tab strip.

### Task 9: History, Runner, import/export
**Files:** `Sources/Postix/RunnerView.swift`, `Sources/Postix/ImportExport.swift` (History list lives in `Sidebar.swift`)
- Import (⌘O and the Import button): a file or text, detected automatically: Postman collection, Postman environment/globals, curl.
- Export: collection → `.postman_collection.json`, environment → `.postman_environment.json`; "Code" in the URL bar copies curl.
- Runner: iterations, delay, Run/Stop, a results table, a summary.

### Task 10: Look check and install
**Files:** `Sources/Postix/Preview.swift`, `Sources/Postix/UICheck.swift`, README
- `Postix --ui-check <dir>` types into fields, performs every button's action against a fake server, and saves a PNG of every screen (light and dark); look at the pictures and fix until tidy.
- `./build.sh` → `/Applications/Postix.app`; `postix-check --selftest` OK; `--ui-check` 0 failed.

### Task 11: Logs and English (added after the first build)
- `PostixCore/Log/Log.swift`: `LogFile` (rotation at 5 MB, 3 kept) + `Log` (unified log, subsystem `com.umid.postix`); the app turns the file on at launch; no bodies or variable values in the log.
- Every user-visible string, error message, sample, test and document in English; dates and sizes formatted in English regardless of the system language.
