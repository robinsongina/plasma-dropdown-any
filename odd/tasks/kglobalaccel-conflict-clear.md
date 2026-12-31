# KGlobalAccel conflict clearing round 2

Resolve the remaining non-blocking findings from approved review `review-277817ba2ec7eebc` (advisory R1-001, R2-001, R3-003, R4-002; R2-002/R4-001/R3-004 already addressed by 84b7c66).

## Specs

- S1: R1-001 — "Conflict clearing now trusts the batch-cached owner index instead of re-querying KGlobalAccel. If another KGlobalAccel client moves a cached owner from the target key to another valid key after the snapshot but before this clear runs, the clear operation removes that owner's new shortcut; an owner that acquired the key after the snapshot can conversely be missed. Reusing one incrementally maintained snapshot across the batch widens this race compared with rebuilding after each mutation, creating a reachable risk of losing an unrelated shortcut binding."
- S2: R3-003 — "When clearing one conflicting owner fails, apply_shortcut now returns immediately from the owner loop instead of recording the failure and continuing to clear other owners. With multiple conflicting owners or keys, remaining conflicts can stay live even though the baseline attempted to clear all of them before reporting failure."
- S3: R4-002 — "A failed conflict-clearing call now returns immediately instead of recording the failure and continuing through the remaining owners. Because our own binding was already committed, a transient timeout while clearing one owner leaves all later conflicting owners bound as well, increasing the partially applied live state until a later retry succeeds."
- S4: R2-001 — "`apply_shortcuts` is documented as atomic, but it only prevalidates shortcut parsing and index availability before mutating entries sequentially. If a later `apply_shortcut` operation fails, earlier bindings have already been committed even though the function returns False, so the documented contract obscures the partial-failure state callers must handle."

## Tasks

- T1: Query live owners per target key with getGlobalShortcutsByKey and clear only conflicting keys, preserving unrelated keys (R1-001) — S1 — inline — commit: a0d3c71
- T2: Continue clearing remaining owners after a clearing failure and return aggregate failure (R3-003, R4-002) — S2-S3 — inline — commit: a0d3c71
- T3: Correct apply_shortcuts docstring to describe best-effort partial-failure contract (R2-001) — S4 — inline — commit: a0d3c71

## Log

- L1: "dale" (after proposal to merge approved branch and start round 2).
- L2: Merged `fix/shortcut-advisory-findings` (`84b7c66`) into `master` and pushed to `origin/master`; branch `fix/kglobalaccel-conflict-clear` started.
- L3: Implemented T1-T3 in `a0d3c71`; verified with D-Bus fake (moved owner skipped, multi-key owner keeps other key, new owner cleared, clear failure continues, query failure aborts clearing, snapshot/set failures) and live KGlobalAccel save/restore.
