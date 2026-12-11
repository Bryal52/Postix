# Flows — step-by-step request chains (design)

Agreed with the user on 2026-11-20.

## Why
Today the user sends request 1, reads the response, copies a value from it by hand and pastes it into request 2. Flows remove the copying: a value is picked once from a response and every later run carries it forward by itself.

## Goals
1. A **Flows** section in the left rail, under Environments: create, rename, duplicate, delete flows.
2. A flow is an ordered list of **steps**; a step is a request (method, URL, params, auth, headers, body, scripts, settings), edited with the usual request editor.
3. Steps are **copies**: added from a collection (drag a request in, or "Add step → From collection…") or empty. A step remembers where it came from ("from Bank / Payments / Pay") and has **Update from collection** (pulls the current request, keeps the step's extracts). Editing a step never changes the collection.
4. **Extracts without code**: click a value in a step's JSON response → "Save as variable" → a name. The rule ("step ① body path `data.token` → `{{token}}`") is stored on the step and applied on every run. Header and status extracts are available from the step's extract list too.
5. **Running**: "Next step" sends one step and stops; "Run all" sends the remaining steps and stops at the first problem; "Stop" cancels; "Reset" starts over. Each step shows status, time and what was extracted.
6. Flow variables (extracted values and `pm.variables.set` from scripts) are visible in the flow and have the highest priority (above environment, collection and globals).
7. The active environment, globals and scripts work as for ordinary requests; `pm.environment.set` lands in the environment table. Every step goes to History and to the log.
8. Storage: `~/Library/Application Support/Postix/flows/<id>.json`, same rules as collections (damaged file left alone, deleted flows go to `Trash/`).

## Non-goals
A visual node canvas (Postman Flows), branches/conditions, loops, parallel steps, import/export of flows.

## Anti-goals
- Silently changing collection requests from inside a flow.
- "Run all" carrying on after a broken step and sending requests with unresolved `{{variables}}`.

## Approaches
1. **Steps as copies, with "Update from collection"** — chosen: a flow can be tuned freely, it survives renames/deletes in collections; cost: an API change has to be pulled into the step (one click).
2. Steps as links to collection requests — always current, but edits made for a scenario would change the user's working requests, and deleting a request breaks the flow.

## Builder's calls
- "Problem" that stops Run all: no response (network/script error), HTTP status ≥ 400, a failed test, or an extract that found nothing.
- Extract paths use dots and brackets: `data.items[0].id`; keys with dots or spaces use `["key name"]`.
- A disabled step is skipped.
- Step order is changed with "Move Up/Down" in the step's menu and by dropping a collection request onto a step (inserted before it).
