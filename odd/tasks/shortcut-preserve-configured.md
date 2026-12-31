# Preserve owner configured keys when clearing conflicts

Resolve advisory R1-001 from approved review `review-7c39285ae03abf23`.

## Specs

- S1: R1-001 — "Selective conflict clearing derives the retained shortcut list solely from KGlobalAccel activeKeys, not the owner's configured/current keys. If a conflicting owner also has an unrelated configured shortcut that is currently inactive, that key is absent from active_keys, omitted from remaining, and deleted by the subsequent _set_shortcut rewrite. This is newly reachable for an owner that acquired the target key after the old batch snapshot: the baseline did not see or touch that owner, while the new live query rewrites it, violating the requested preservation of unrelated keys and losing user shortcut configuration."

## Tasks

- T1: Read each conflicting owner's current configured keys via KGlobalAccel.shortcut(actionId), union with live active keys minus the conflicting keys, and skip clearing that owner (returning False) if the lookup fails — S1 — inline — commit: 44c2940

## Log

- L1: "dale" (after proposing merge of round 2 branch and attacking advisory R1-001).
- L2: Merged `fix/kglobalaccel-conflict-clear` (`6872451`) into `master` and pushed to `origin/master`; branch `fix/shortcut-preserve-inactive` started.
- L3: Implemented in `44c2940`; verified with fake D-Bus (configured-only extra key retained, lookup failure skips clear, moved/new/failing owners) and live KGlobalAccel save/restore.
