# Postix — a Postman-like app for macOS

## The app

`./build.sh` builds Postix, runs both checks and installs `/Applications/Postix.app`. If Postix is running, it doesn't install and asks you to quit it first.

- On the left: **Collections** (folders, requests, drag and drop, right-click for every action), **Environments** (Globals and environments; the green check marks the active one) and **History**.
- Tabs work like Chrome's: groups, drag and drop. A dot on a tab means unsaved changes; ⌘S saves.
- A request has a method, a URL (you can paste a whole curl command), **Send** (⌘↩), **Save** and `</>` (copy as curl). Below are Params, Authorization, Headers, Body, Scripts and Settings.
- The response has Body (Pretty/Raw), Headers, Cookies, Test Results and Console. Drag the bar between request and response to resize them.
- The active environment is picked at the top right. Each environment variable has a type: Default, Secret, Pre-request Script or Post-response Script.
- **Import** (⌘O) takes Postman v2.1 collections, Postman environments and globals, or a curl command. To export, right-click a collection or an environment.
- **Runner**: right-click a collection or a folder → Run.
- **Flows** (left rail): requests sent one after another, each using values taken from the earlier responses. Add steps from collections (drag a request in, or Add step → From Collection…; a step is a copy, "Update from Collection" pulls the current version). Click a value in a step's JSON response → name it → it becomes `{{name}}` for the next steps, on every run. **Next step** sends one step and stops, **Run all** sends the rest and stops at the first problem (no response, HTTP ≥ 400, a failed test, a value not found), **Reset** starts over.
- Data lives in `~/Library/Application Support/Postix/`. Deleted collections and environments go to its `Trash/` folder instead of being erased.

## Logs

- File: `~/Library/Logs/Postix/postix.log`. A new file starts at 5 MB; the last 3 are kept (`postix.1.log` … `postix.3.log`). Help → Show Log File in Finder.
- The same events go to the system log: open Console.app and filter by subsystem `com.umid.postix`.
- One line per event: `<ISO 8601 time> [LEVEL] [category] message`. Categories: `app`, `http`, `script`, `console`, `collections`, `environment`, `import`, `export`, `runner`, `history`, `store`.
- What gets logged: launch and quit, every request (method, URL, status, time, size, test counts), network and script errors, cancels, saves, imports, exports, Runner runs and failed disk writes.
- What never gets logged: request and response bodies, header values, variable values, `console.log` text (only the line count), query values and passwords in URLs (`?token=***`).

## Windows

`windows/Postix.Windows` is the Windows version (.NET 10 + Avalonia, scripts in Jint): collections, environments and
Globals (Secret values encrypted with DPAPI for your Windows user), history (encrypted), tabs, Params / Authorization /
Headers / Body / Scripts / Settings, curl paste and export, Postman import and export, the collection runner, the
response's arrival time and coloured duration, and the "Report a bug" button. Flows are Mac-only for now.

- Download `Postix-<version>-Setup.exe` (or the portable `.zip`) from the release.
- Data lives in `%APPDATA%\Postix`, logs in `%APPDATA%\Postix\Logs`.
- It's built by `.github/workflows/windows.yml` on a real Windows machine, which runs `Postix.exe --selftest` and the
  headless window check `Postix.exe --ui-check <dir>` before making the installer.
- On a Mac: `cd windows/Postix.Windows && dotnet run -- --selftest` (or `--ui-check <dir>`).

## Reporting a bug

The round bug button in the bottom-right corner opens "Report a bug" (on the first launch it pulses with a hint).
It fills in a GitHub issue — what happened, the Postix and macOS versions and, if you leave the box on, the last
200 log lines with host names, query strings, quoted names, e-mails and the home folder hidden — and opens it in your
browser. Nothing is sent until you read it there and press Submit. "Show what will be sent" shows the exact text.
A screenshot of the window can be saved to Downloads to drag into the issue.

## Security

- Data and log folders are readable only by you (folders 0700, files 0600); older files are tightened on launch.
- A followed redirect to another site (or from https to http) drops `Authorization`, `Cookie` and `Proxy-Authorization`, as curl does.
- A pasted or imported curl never reads local files: `-d @file`, `--data-binary @file`, `--json @file` become Body → binary with the path shown, `-F x=@file` a form-data File row; the file is read only on Send.
- Importing a collection or environment says when it has scripts (they run on Send and can read your variables) or requests that upload local files.
- Only `http://` and `https://` are sent, from the editor, a script's `pm.sendRequest` or an import: `file://` would read local files and a script could forward them.
- Methods and header names must be HTTP tokens; a line break in a header value (also from a `{{variable}}`) is refused, so nothing can smuggle extra headers.
- Responses stop at 256 MB (also endless streams without Content-Length), so a server can't eat all memory.
- A script is stopped after 30 s of its own work (`while (true) {}`); time spent waiting for `pm.sendRequest` doesn't count.
- Copied curl is safe to paste into a shell: odd methods are quoted, text form fields go as `--form-string` (with `-F` a value `@/path` would upload that file), a URL starting with `-` goes after `--url`.
- Values of Secret rows (environments and Globals) live in the macOS Keychain (service `com.umid.postix.secrets`); the JSON keeps the row with an empty value. Older files are moved on launch. If the Keychain refuses a value, it stays in the file, so nothing is lost. Deleting a row or an environment removes its Keychain item.
- History (requests as sent, real tokens included) is encrypted with AES-GCM; the key is in the Keychain. A history that can't be decrypted is moved aside as `history-unreadable-*.bin`, never erased.
- Not encrypted: collections and tabs (they hold `{{variables}}`, plus whatever you type into Auth fields directly: prefer a Secret variable there). Exported environments contain secret values, as in Postman.

## Checks

```sh
swift build
.build/debug/postix-check --selftest                              # core tests
.build/debug/postix-check run "curl https://…" pre.js post.js     # one request through the core
.build/debug/postix-check keychain                                # the real Keychain, under a test service
.build/debug/Postix --ui-check <dir>                             # window check, saves a PNG of every screen
```

`swift test` needs Xcode, so the tests live in `postix-check`.

The window check types into the real fields (URL, a pasted curl, body, environment table, sidebar rename, search), performs what every button does (Send, Cancel, Save, New, Rename, Duplicate, Move, Delete, Import, Run, tabs and groups) against a fake server, and checks the log. It never touches your files.

# The PostixCore engine

`PostixCore` is the engine without any UI; the app window is built on top of it. It's the same engine as Curlix's, minus request rate and batches, plus collections, a swappable transport, history, the Collection Runner and logging.

## What's inside

| Folder | What it does |
|---|---|
| `Curl/` | Parses curl (like "Copy as cURL" from Chrome and Postman) and exports back |
| `Model/RequestSpec` | A request by fields: method, URL, Params, Authorization, Headers, Body (raw, form-data, urlencoded, binary, GraphQL), Settings |
| `Model/Collection`, `CollectionTree` | Collections → folders → requests, scripts on every level, tree editing |
| `Model/PostmanCollection` | Postman Collection v2.1 import and export (auth inherited from the parent on import) |
| `Model/Environment` | Environments: rows with a type (Default, Secret, Pre-request Script, Post-response Script); `*.postman_environment.json` import and export |
| `Workspace/` | Collections, environments and globals on disk, one JSON file each |
| `Variables/` | `{{name}}` variables: local → environment → collection → globals, `{{$guid}}`, `{{$uuidv1}}` (time-based, like a sessionId), `{{$timestamp}}` and more |
| `Scripting/` | Pre-request and Post-response scripts with the Postman API: `pm.test`, `pm.expect`, `pm.request`, `pm.response`, `pm.sendRequest`, CryptoJS |
| `HTTP/Transport` | Sending through the `HTTPTransport` protocol: `URLSessionTransport` (network) or `MockTransport` (tests, offline) |
| `HTTP/RequestRunner` | One request end to end: collection → folder → request scripts, variables, sending, tests |
| `HTTP/CollectionRunner` | Postman's Collection Runner: requests in order, N iterations, a delay, cancel |
| `Model/Flow`, `HTTP/FlowRunner`, `Text/JSONPath` | Flows: steps, extracts (body path / header / status), step-by-step runs; JSON paths and click-to-path |
| `HTTP/History`, `HTTP/Cookies` | Sent-request history (bodies cut to 64 KB) and `Set-Cookie` parsing |
| `Log/` | The log file with rotation and the unified system log |
| `Text/` | JSON doctor (check and Fix), formatting without reordering keys, highlighting tokens, foldable blocks |

## Example

```swift
import PostixCore

let store = VariableStore()
store.set(.environment, "base", "https://api.example.com")
let runner = RequestRunner(store: store)            // the real network by default

let spec = try RequestSpec(curl: "curl '{{base}}/pay' --data-raw '{\"sum\": 500}'")
let result = await runner.run(.init(spec: spec, scripts: [
    Scripts(post: "pm.test('200', () => pm.response.to.have.status(200));")
]))
print(result.response?.status, result.passed, result.failed)
```

A request from a collection (collection and environment variables, the script chain as in Postman):

```swift
let result = await runner.run(request.id, in: collection, environment: dev)
```

Environments from Postman and back:

```swift
var env = try RequestEnvironment(postman: Data(contentsOf: url))   // a file from Postman → Export
env.values.append(EnvVariable("auth", "pm.environment.set('t', '1')", type: .preScript))
try env.postmanJSON().write(to: dir.appending(path: env.postmanFileName))
env.update(from: runner.store.all(.environment))                    // after a run: what pm.environment.set/unset changed
```

Environment scripts run first: environment → collection → folders → request.
Postman has no script-type variables, so on export such a row goes out as a plain variable holding the code, with an extra `_postix_type` field. Postman ignores that field; on import Postix uses it to restore the row's type.
