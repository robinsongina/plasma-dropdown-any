# Shortcut advisory findings

Resolve the non-blocking findings from approved reviews `review-6df2017f23c6b9dc` and `review-69daac5779d709c5`.

## Specs

- S1: R3-001 — "requestShortcut snapshots prev when the request is enqueued, but the model is only updated later when earlier queued conflict responses are processed. If the same field is changed twice while queries are pending, the second entry's rollback closure restores a stale value; canceling the second conflict can therefore discard the shortcut already accepted and applied by the first response."
- S2: R3-002 — "The cancel path attempts to force KeySequenceItem to re-read the model by writing an empty shortcut and then prev. When prev is already empty, as for a newly assigned slot or tile shortcut, both writes leave the model unchanged, so the control can continue displaying the rejected sequence even though the model and dirty state did not accept it. ShortcutsWindow avoids this with an explicit sequenceTick nudge."
- S3: R4-001 — "The asynchronous shortcut queue snapshots `prev` when a request is enqueued and later restores that stale value on cancel. If a user enters two shortcuts for the same row before the first conflict check returns, the first can be accepted and applied, then cancelling the second conflict overwrites it with the value from before the first edit. The same delayed closures also retain an index that can shift if rows change while the check is in flight."
- S4: R4-002 — "Shortcut conflict checking is now performed by a synchronous Python slot directly from the QML GUI thread. That path enumerates every KGlobalAccel component and launches a separate gdbus process for each component, with each call allowed to block for five seconds. Every shortcut edit therefore blocks the window for the full scan, and a slow or unavailable KGlobalAccel daemon freezes the window instead of degrading gracefully."
- S5: R4-003 — "Every `_set_shortcut` mutation resets the owner cache, so applying each changed binding immediately rebuilds the complete index by querying `allComponents` and then invoking gdbus once per component. Saving a batch with many changed slots or tiles therefore grows as changed bindings times installed components, producing hundreds or thousands of sequential subprocesses and potentially multi-second or longer save latency; conflict clearing can trigger further rebuilds. The previous implementation issued one targeted key query per shortcut."
- S6: R4-004 — "A failure of any single component's `allShortcutInfos` call aborts construction of the entire owner index. During save, the target shortcut has already been committed through `setShortcut` before the owner lookup fails, causing the save to abort with KGlobalAccel partially mutated while the config files remain old. A realistic component-registration change between `allComponents` and its per-component query can trigger this transient inconsistency; retrying may recover it, but the first save both fails and leaves live bindings out of sync with persistence."
- S7: R2-001 — "The Repeater-backed shortcut list was replaced by five near-identical RowLayout blocks and ten repeated GlobalShortcutField invocations. Although the new inline component removes individual-field boilerplate, the shortcut catalog is still duplicated across hand-written rows, so adding, removing, or reordering a shortcut now requires editing several paired blocks and makes a label/property mismatch easy to overlook. A Repeater or GridLayout outside the problematic Kirigami.Card could preserve the single declarative shortcut list while still avoiding the reported card-height issue."

## Tasks

- T1: Fix stale prev/index and cancel re-read in ConfigEditor conflict queue (R3-001, R3-002, R4-001) — S1-S3 — inline — commit: 8fec1b6
- T2: Make Global shortcuts catalog declarative with Repeater outside Card (R2-001) — S7 — inline — commit: 8fec1b6
- T3: Move shortcuts window conflict query off GUI thread/blocking path (R4-002) — S4 — inline — commit: d905d1e
- T4: Make shortcut_sync owner index update incrementally after mutations (R4-003) — S5 — inline — commit: af06286
- T5: Build owner snapshot atomically before mutations with transient retry (R4-004) — S6 — inline — commit: af06286

## Log

- L1: "Haz el merge y luego empezemos a resolver Los hallazgo"
- L2: Merged `fix/config-global-shortcuts-overlap` (`1b1799c`) into `master` and pushed to `origin/master`; started branch `fix/shortcut-advisory-findings`.
- L3: Implemented T1-T5 on `fix/shortcut-advisory-findings` in commits `8fec1b6`, `d905d1e`, `af06286`; verified with mocked D-Bus snapshot tests, live KGlobalAccel save/restore, async QProcess conflict query (2 queued requests returned in order), and offscreen ConfigEditor/ShortcutsWindow loads.
