# SDD ledger — plan: docs/plan.md
Ruling: not a git repo, no commits/worktree — user did not ask for git; ledger here instead — cost: no per-task diff history
Task 1: complete (tests: postix-check --selftest → OK)
Task 1: Ruling: imported requests follow redirects unless protocolProfileBehavior says no — Postman default — cost: curl-imported ones still default off
Task 1: Ruling: oauth2/digest auth fall back to parent auth — not in model — cost: such requests send without that auth
Task 2: complete (tests: postix-check --selftest → OK)
Task 2: Ruling: deleted collections/envs move to <dir>/Trash instead of being erased — never delete user data — cost: Trash grows
Task 3: complete (tests: postix-check --selftest → OK)
Task 4: complete (tests: postix-check --selftest → OK)
Task 4: Ruling: setNextRequest not supported in runner — plan said so — cost: flows using it run linearly
Task 5-10: complete (tests: postix-check --selftest → OK; Postix --ui-check → 63 passed, 0 failed; build.sh installed /Applications/Postix.app)
Ruling: cookies are not kept between requests (ephemeral sessions, as in core) — Cookies tab shows Set-Cookie of the response — cost: login-by-cookie flows need pm scripts
Ruling: imported collection/env with an existing id gets a new id — keep both, never overwrite — cost: duplicates if imported twice
Ruling: request/response split is a custom drag bar (45%), VSplitView ignored ideal heights — cost: none
Final review: self-review (no subagent tool by session rules)
Task 11: Ruling: URLs are logged in full (query included), bodies/header values/variable values never — useful for debugging like Postman console — cost: a token passed in a query string lands in the log
Task 11: Ruling: English forced for dates and sizes (en_US), CFBundleDevelopmentRegion en — cost: none
Flows Task 1: complete (selftest OK)
Flows Task 2: complete (selftest OK)
Flows: Ruling: a problem = no response, HTTP >= 400, failed test, missing extract — spec builder call — cost: a 4xx that is expected stops Run all (Next step continues)
Flows Tasks 3-5: complete (selftest OK, ui-check 83/83)
