# Flows — implementation plan

> Execution: native, in this session, task by task (as before). Ledger: `docs/progress.md`.

**Goal:** step-by-step request chains with value extraction, as in `docs/flows-design.md`.
**Architecture:** the core gets the model (`Flow`, `FlowStep`, `Extract`), JSON paths, and `FlowRunner` (one variable store per run, extracted values passed as top-priority locals); storage joins `WorkspaceStore`. The app gets a Flows sidebar section, a flow tab (steps list, step editor reusing the request sections, response with click-to-extract) and per-flow sessions in `AppModel`.
**Tech Stack:** Swift (language mode 5), SwiftUI + AppKit, no dependencies.
**Spec:** `docs/flows-design.md`

## Global Constraints
- English everywhere; colours only from `Palette`/`Brand`; nothing clickable in the top `titleBarHeight` (28 pt).
- Data in `~/Library/Application Support/Postix/flows/`; damaged files never overwritten; deleted → `Trash/`.
- No request bodies or variable values in the log.

## Review Focus
1. An extract whose path isn't in the response (or the response isn't JSON): Run all stops on that step with a clear message, nothing unresolved is sent.
2. A step whose collection request was deleted: "Update from collection" says the source is gone, the step keeps working.
3. Run all with a step that fails (status 500): stops after it; Next step can then continue on purpose.
4. Switching tabs while a flow runs: the run continues and results are there when coming back.
5. Very long response bodies: clicking a value still maps to the right path (offset → path on the pretty text).

---

### Task 1: JSON paths (core)
**Files:** Create `Sources/PostixCore/Text/JSONPath.swift`; Test `Sources/postix-check/FlowTests.swift`
**Produces:** `enum JSONPath { static func value(_ path: String, in json: Data) -> String?; static func path(at offset: Int, in text: String) -> (path: String, value: String)? }`
- Paths: `a.b[0].c`, root array `[1].id`, keys needing quotes as `["a b"]`. Values: strings unquoted, numbers/bools/null as text, objects/arrays as compact JSON.
- `path(at:)` scans the (pretty) text and returns the innermost scalar value whose range contains the offset (offset on a key → that key's value).
- Tests: nested object/array lookups; quoted keys; missing path → nil; non-JSON → nil; offset inside `"token": "abc"` value and on the key → `token`; offset inside `items[1].id` → `items[1].id`; offset on punctuation → nil.

### Task 2: Flow model, storage, runner (core)
**Files:** Create `Sources/PostixCore/Model/Flow.swift`, `Sources/PostixCore/HTTP/FlowRunner.swift`; modify `Workspace/Workspace.swift` (flows), `HTTP/RequestRunner.swift` (`Input.locals`); Test `FlowTests.swift`
**Produces:**
- `struct Extract: Codable, Identifiable { id; variable: String; source: ExtractSource }`, `enum ExtractSource: Codable { case body(String), header(String), status }`.
- `struct FlowStep: Codable, Identifiable { id; name; enabled = true; spec: RequestSpec; scripts: Scripts; source: FlowSource?; extracts: [Extract] }`, `struct FlowSource { collectionId, requestId, path: String }`.
- `struct Flow: Codable, Identifiable { id; name; steps: [FlowStep] }`; `Flow.step(from: SavedRequest, in: RequestCollection) -> FlowStep`.
- `Workspace.flows: [Flow]`; `WorkspaceStore` saves/loads `flows/<id>.json` like collections.
- `RequestRunner.Input.locals: [String: String]` (initial local variables).
- `final class FlowRunner` (one per flow session): `init(transport:)`; `func next(_ flow: Flow, environment: RequestEnvironment?, globals: [String: String]) async -> FlowStepResult?` (runs the next enabled step; nil when done); `func runAll(...) async -> [FlowStepResult]` (stops at the first problem); `func reset()`; `var values: [String: String]`; `var nextIndex: Int`; `var environment: RequestEnvironment?` (with scripts' changes); `struct FlowStepResult { stepId; execution; extracted: [String: String]; problem: String? }`.
- Problem rules (spec): no response, status ≥ 400, failed test, extract not found ("token: not found in the response").
- Tests: login→pay chain: token extracted from step 1 body is in step 2's Authorization; `next` twice then nil; disabled step skipped; status 500 stops runAll with a problem; missing extract stops with its message; reset clears values and index; header and status extracts; `pm.variables.set` in a script carries to the next step; workspace save/load round-trips flows.

### Task 3: App — Flows section and session
**Files:** Modify `Sources/Postix/AppModel.swift` (SidebarSection.flows, TabKind.flow, CRUD, `FlowSession`), `Tabs.swift`, `Sidebar.swift` (FlowsList), `ContentView.swift` (rail item, TabBody)
**Produces:** `SidebarSection.flows` (icon `point.3.connected.trianglepath.dotted`, label "Flows"); `TabKind.flow(UUID)`; `AppModel.newFlow() -> UUID`, `renameFlow`, `duplicateFlow`, `deleteFlow`, `updateFlow(_ id, (inout Flow) -> Void)`, `addStep(fromRequest:collection:to flowId:at:)`, `updateStepFromCollection(flowId:stepId:) -> String?` (nil = ok, else message); `@MainActor final class FlowSession: ObservableObject { results: [UUID: FlowStepResult]; running; selectedStep; values; func next(); func runAll(); func stop(); func reset() }` via `AppModel.flowSession(_ flowId)`; results go to History and the log; environment changes applied.

### Task 4: App — flow tab
**Files:** Create `Sources/Postix/FlowView.swift`; modify `ResponseView.swift` (optional `onPick: (String, String) -> Void` on the Pretty body), `CodeEditor.swift` (`onClick: ((Int) -> Void)?` for read-only editors)
- Header: name, Next step / Run all / Stop / Reset, environment name.
- Left: step cards (number, method, name, status pill, ms, extract chips with ×, problem text); menu: Rename, Duplicate, Enable/Disable, Move Up/Down, Update from Collection, Delete; "Add step" → Empty Request / From Collection… (sheet listing requests); drop of a collection request.
- Right: step editor (method + URL + Params/Auth/Headers/Body/Scripts/Settings, reusing the request sections) over the step's response; clicking a JSON value shows "Save as variable" with the last key as the name.
- Flow variables strip (name = value) under the header.

### Task 5: Checks, screenshots, docs
**Files:** `UICheck.swift`, `README.md`, `docs/progress.md`
- ui-check: create a flow, add two steps from the sample collection, extract `access_token` via `JSONPath.path(at:)` on the shown response, Next step ×2 (token reaches step 2), Run all + Reset, a failing step stops Run all; real clicks on Next step / Run all buttons; screenshots light/dark.
- `./build.sh` passes (selftest, ui-check); README gets a Flows section.
