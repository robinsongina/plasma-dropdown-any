#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
#
# Applies Dropdown Any shortcut changes to the running KGlobalAccel daemon.
#
# Writing kwinrc/kglobalshortcutsrc alone is not enough: kglobalacceld keeps
# the bindings it loaded at startup in memory, and KWin's registerShortcut()
# registers with autoloading, so a changed shortcut string never reaches the
# live registry until the daemon restarts (next login). This helper talks to
# org.kde.kglobalaccel over D-Bus (through gdbus) to
#   * clear any other action currently holding the requested key sequence
#     (the same "reassign" semantic as the Shortcuts KCM), and
#   * set our action's key sequence with the NoAutoloading flag.
#
# Used by config-helper.sh save and by shortcuts/launcher.py (window Apply).
import ast
import re
import shutil
import subprocess
import sys

# KGlobalAccel::NoAutoloading is 0x4 in the KF6 header; the daemon ignores
# 0x1 and autoloads the cached binding instead of applying the requested keys.
NO_AUTOLOADING = 4

MODIFIER_BITS = {
    "shift": 0x02000000,
    "ctrl": 0x04000000,
    "control": 0x04000000,
    "alt": 0x08000000,
    "meta": 0x10000000,
    "super": 0x10000000,
    "logo": 0x10000000,
    "num": 0x20000000,
}

NAMED_KEYS = {
    "space": 0x20,
    "tab": 0x01000001,
    "backtab": 0x01000002,
    "backspace": 0x01000003,
    "return": 0x01000004,
    "enter": 0x01000005,
    "insert": 0x01000006,
    "ins": 0x01000006,
    "delete": 0x01000007,
    "del": 0x01000007,
    "pause": 0x01000008,
    "print": 0x01000009,
    "sysreq": 0x0100000A,
    "help": 0x0100000B,
    "menu": 0x0100000C,
    "escape": 0x01000000,
    "esc": 0x01000000,
    "home": 0x01000010,
    "end": 0x01000011,
    "left": 0x01000012,
    "up": 0x01000013,
    "right": 0x01000014,
    "down": 0x01000015,
    "pageup": 0x01000016,
    "pgup": 0x01000016,
    "pagedown": 0x01000017,
    "pgdown": 0x01000017,
    "capslock": 0x01000024,
    "numlock": 0x01000025,
    "scrolllock": 0x01000026,
    "volume up": 0x01000072,
    "volume down": 0x01000070,
    "volume mute": 0x01000071,
    "media play": 0x01000080,
    "media stop": 0x01000081,
    "media previous": 0x01000082,
    "media next": 0x01000083,
    "media record": 0x01000084,
    "media pause": 0x01000085,
}

OUR_PREFIXES = ("DropdownAny-", "DropdownTile-", "DropdownDock")


def _parse_sequence(seq):
    """One QKeySequence element ('Ctrl+F9') -> Qt combined key int, or None
    when a token is not understood (callers must not clear a live binding on
    an unparseable shortcut)."""
    text = seq.strip()
    if not text:
        return None
    # A bare '+' is a key, not a separator.
    parts = []
    buf = ""
    for ch in text:
        if ch == "+" and buf:
            parts.append(buf)
            buf = ""
        else:
            buf += ch
    if buf:
        parts.append(buf)

    modifiers = 0
    key = 0
    for part in parts:
        low = part.lower()
        if low in MODIFIER_BITS:
            modifiers |= MODIFIER_BITS[low]
            continue
        if re.fullmatch(r"f([1-9]|[12][0-9]|3[0-5])", low):
            key = 0x01000030 + int(low[1:]) - 1
        elif low in NAMED_KEYS:
            key = NAMED_KEYS[low]
        elif len(part) == 1:
            key = ord(part.upper())
        else:
            # Unknown key name: refuse instead of guessing (an empty result
            # would clear the daemon's live binding for a valid shortcut).
            return None
    if key == 0:
        return None
    return modifiers | key


def parse_shortcut(text):
    """'Meta+Shift+F12' (or 'Ctrl+K, Ctrl+C') -> list of combined key ints, or
    None when any sequence cannot be parsed. An empty/blank string is []
    (a deliberately unassigned shortcut). Sequences are separated by ', '
    (comma + whitespace) in Qt portable text, so a literal comma key such as
    'Ctrl+,' stays one sequence."""
    raw = str(text or "").strip()
    if not raw:
        return []
    keys = []
    for seq in re.split(r",\s+", raw):
        if not seq.strip():
            continue
        combined = _parse_sequence(seq)
        if combined is None:
            return None
        keys.append(combined)
    return keys


def _gvariant_str(value):
    return "'" + value.replace("\\", "\\\\").replace("'", "\\'") + "'"


def _gdbus(object_path, interface, method, *args):
    if shutil.which("gdbus") is None:
        return None
    cmd = [
        "gdbus", "call", "--session",
        "--dest", "org.kde.kglobalaccel",
        "--object-path", object_path,
        "--method", interface + "." + method,
    ] + list(args)
    try:
        result = subprocess.run(cmd, capture_output=True, text=True, timeout=5)
    except (OSError, subprocess.SubprocessError):
        return None
    if result.returncode != 0:
        return None
    return result.stdout.strip()


def _parse_gvariant(text):
    if not text:
        return None
    cleaned = re.sub(r"@[A-Za-z0-9()]+ ", "", text)
    cleaned = re.sub(r"\bobjectpath\s+", "", cleaned)
    try:
        return ast.literal_eval(cleaned)
    except (SyntaxError, ValueError):
        return None


# key int -> list of owner dicts, built from every component's
# allShortcutInfos. The snapshot is built once per batch (and retried once when
# a component disappears between allComponents and its per-component query),
# then kept in sync locally after each setShortcut mutation instead of being
# rebuilt after every binding.
_owners_index = None
_known_actions = None


def reset_owner_cache():
    global _owners_index, _known_actions
    _owners_index = None
    _known_actions = None


def _build_owners_index():
    """Build (key -> owners, known action ids) or return None on failure."""
    for _attempt in range(2):
        raw = _gdbus("/kglobalaccel", "org.kde.KGlobalAccel", "allComponents")
        if raw is None:
            continue
        parsed = _parse_gvariant(raw)
        if not isinstance(parsed, (list, tuple)) or not parsed:
            return None
        components = parsed[0]
        if not isinstance(components, (list, tuple)):
            return None
        index = {}
        known_actions = set()
        failed = False
        for component_path in components:
            raw_infos = _gdbus(
                str(component_path),
                "org.kde.kglobalaccel.Component",
                "allShortcutInfos",
            )
            if raw_infos is None:
                # Component registration can change between allComponents and
                # this call; retry the whole snapshot once before giving up.
                failed = True
                break
            infos = _parse_gvariant(raw_infos)
            if not isinstance(infos, (list, tuple)) or not infos:
                continue
            records = infos[0]
            if not isinstance(records, (list, tuple)):
                continue
            for record in records:
                # KGlobalShortcutInfo tuple (ssssssaiai):
                #   [0] uniqueName (action), [1] friendlyName,
                #   [2] componentUniqueName, [3] componentFriendlyName,
                #   [4] contextUniqueName, [5] contextFriendlyName,
                #   [6] keys (active), [7] defaultKeys.
                # KGlobalShortcutInfo (ssssssaiai): six strings + active and
                # default key arrays (eight fields); tolerate seven-field
                # variants defensively, where index 6 is still the active keys.
                if not isinstance(record, (list, tuple)) or len(record) < 7:
                    continue
                active_keys = record[6]
                if not isinstance(active_keys, (list, tuple)):
                    continue
                owner = {
                    "action": str(record[0]),
                    "friendly": str(record[1]),
                    "component": str(record[2]),
                    "component_friendly": str(record[3]),
                    "active_keys": active_keys,
                }
                known_actions.add((owner["component"], owner["action"]))
                for key in active_keys:
                    try:
                        index.setdefault(int(key), []).append(owner)
                    except (TypeError, ValueError):
                        continue
        if failed:
            continue
        return index, known_actions
    return None


def _ensure_index():
    """Populate the owner snapshot once; False when the query failed."""
    global _owners_index, _known_actions
    if _owners_index is not None and _known_actions is not None:
        return True
    built = _build_owners_index()
    if built is None:
        _owners_index = None
        _known_actions = None
        return False
    _owners_index, _known_actions = built
    return True


def _returned_keys(out):
    """Keys returned by KGlobalAccel.setShortcut, or None when unparseable."""
    parsed = _parse_gvariant(out)
    if not (isinstance(parsed, (list, tuple)) and parsed):
        return None
    raw_keys = parsed[0]
    if not isinstance(raw_keys, (list, tuple)):
        return None
    keys = []
    for key in raw_keys:
        try:
            keys.append(int(key))
        except (TypeError, ValueError):
            return None
    return keys


def _update_cached_action(component, action, component_friendly, friendly,
                          active_keys):
    """Apply one successful setShortcut result to the in-memory snapshot."""
    global _owners_index, _known_actions
    if _owners_index is None:
        return
    for key in list(_owners_index.keys()):
        owners = _owners_index[key]
        kept = [
            owner for owner in owners
            if not (owner["component"] == component
                    and owner["action"] == action)
        ]
        if kept:
            _owners_index[key] = kept
        else:
            del _owners_index[key]
    if not active_keys:
        return
    owner = {
        "action": action,
        "friendly": friendly,
        "component": component,
        "component_friendly": component_friendly,
        "active_keys": list(active_keys),
    }
    for key in active_keys:
        try:
            _owners_index.setdefault(int(key), []).append(owner)
        except (TypeError, ValueError):
            continue
    if _known_actions is not None:
        _known_actions.add((component, action))


def _action_exists(component, action):
    """Whether KGlobalAccel knows this action; None when the query failed."""
    if not _ensure_index():
        return None
    return (component, action) in _known_actions


def _owners_of_key(key):
    """Actions currently holding `key`, or None when the query failed."""
    if not _ensure_index():
        return None
    return _owners_index.get(int(key), [])


def _live_owners_for_key(key):
    """Fresh KGlobalAccel owners of `key`, or None when the query failed.

    Uses getGlobalShortcutsByKey(i), which takes a plain key int instead of
    the (ai)/(i) struct parameters of globalShortcutsByKey. Conflict clearing
    uses this instead of the batch snapshot so an owner that moved its key or
    another client that acquired it after the snapshot is handled live.
    """
    raw = _gdbus(
        "/kglobalaccel", "org.kde.KGlobalAccel", "getGlobalShortcutsByKey",
        str(int(key)),
    )
    if raw is None:
        return None
    parsed = _parse_gvariant(raw)
    if not (isinstance(parsed, (list, tuple)) and parsed
            and isinstance(parsed[0], (list, tuple))):
        return None
    owners = []
    for record in parsed[0]:
        if not isinstance(record, (list, tuple)) or len(record) < 7:
            continue
        active_keys = record[6] if isinstance(record[6], (list, tuple)) else []
        owners.append({
            "action": str(record[0]),
            "friendly": str(record[1]),
            "component": str(record[2]),
            "component_friendly": str(record[3]),
            "active_keys": active_keys,
        })
    return owners


def _configured_keys_for_action(component, action, component_friendly,
                                friendly):
    """Owner's current configured keys (KGlobalAccel.shortcut), or None.

    Requested keys from the live query (`keys`) are the active keys; the
    action's current configured list can additionally include keys that are
    not currently active and must survive a selective conflict clear.
    """
    action_id = "[%s]" % ", ".join(
        _gvariant_str(s) for s in (component, action, component_friendly, friendly)
    )
    raw = _gdbus(
        "/kglobalaccel", "org.kde.KGlobalAccel", "shortcut", action_id,
    )
    if raw is None:
        return None
    parsed = _parse_gvariant(raw)
    if not (isinstance(parsed, (list, tuple)) and parsed
            and isinstance(parsed[0], (list, tuple))):
        return None
    keys = []
    for raw_key in parsed[0]:
        try:
            keys.append(int(raw_key))
        except (TypeError, ValueError):
            return None
    return keys


def _set_shortcut(component, action, component_friendly, friendly, keys):
    # KGlobalAccel actionId order: componentUnique, actionUnique,
    # componentFriendly, actionFriendly.
    action_id = "[%s]" % ", ".join(
        _gvariant_str(s) for s in (component, action, component_friendly, friendly)
    )
    key_list = "[%s]" % ", ".join(str(k) for k in keys)
    out = _gdbus(
        "/kglobalaccel", "org.kde.KGlobalAccel", "setShortcut",
        action_id, key_list, "uint32 %d" % NO_AUTOLOADING,
    )
    if out is None:
        # Timeout/transport error can happen after the daemon committed the
        # change; drop the snapshot so the next lookup rebuilds fresh state.
        reset_owner_cache()
    else:
        returned = _returned_keys(out)
        if returned is None:
            reset_owner_cache()
        else:
            _update_cached_action(
                component, action, component_friendly, friendly, returned
            )
    return out


def conflicts_for(shortcut, exclude_component=None, exclude_action=None):
    """Other actions currently holding any key of `shortcut`.

    Returns a list of dicts {action, friendly, component, component_friendly}.
    Used by the config UI to show its own reassignment question instead of
    the (mis-localized) built-in KeySequenceItem conflict dialog.
    """
    keys = parse_shortcut(shortcut)
    if keys is None:
        return None
    if not keys:
        return []
    if not _ensure_index():
        return None
    seen = set()
    conflicts = []
    for key in keys:
        owners = _owners_of_key(key)
        if owners is None:
            return None
        for owner in owners:
            ident = (owner["component"], owner["action"])
            if ident in seen:
                continue
            seen.add(ident)
            if (exclude_component is not None
                    and owner["component"] == exclude_component
                    and owner["action"] == exclude_action):
                continue
            conflicts.append({
                "action": owner["action"],
                "friendly": owner["friendly"],
                "component": owner["component"],
                "component_friendly": owner["component_friendly"],
            })
    return conflicts


def apply_shortcut(action, description, shortcut, component="kwin",
                   component_friendly="KWin"):
    """Push one action's shortcut to the live KGlobalAccel registry.

    Clears any other action holding the same key (reassign), then sets our
    action with NoAutoloading so the daemon stops using its cached value.
    Returns True when the daemon accepted our keys (or they were empty).
    """
    keys = parse_shortcut(shortcut)
    if keys is None:
        # Unparseable shortcut string: keep the daemon's current binding
        # instead of clearing it with an empty key list.
        print("shortcut_sync: cannot parse %r for %s; left unchanged"
              % (shortcut, action), file=sys.stderr)
        return False
    if keys and not _ensure_index():
        # Build the owner snapshot BEFORE mutating anything so an index
        # failure cannot leave live bindings half-applied.
        print("shortcut_sync: cannot read KGlobalAccel owners for %s"
              % action, file=sys.stderr)
        return False

    # Assign our binding FIRST and require the daemon to confirm it; only then
    # clear the conflicting owners. If this call times out or fails, no other
    # action has been touched (clearing first could lose the old owner's valid
    # shortcut while the requested one is never installed).
    out = _set_shortcut(component, action, component_friendly, description, keys)
    if out is None:
        return False
    if keys:
        returned = _returned_keys(out)
        if returned is None:
            return False
        if not returned:
            # An action KGlobalAccel does not know yet (e.g. a new slot class)
            # is registered by KWin's script reload from the saved config.
            # Keep going to the reassignment loop so a confirmed conflict is
            # still cleared from its previous owner. A known action returning
            # no keys is a real rejection.
            if _action_exists(component, action) is not False:
                return False

    # Reassign: query live owners of each target key after our binding is
    # committed rather than trusting the batch snapshot, and clear only the
    # conflicting keys so any unrelated keys of that owner are preserved.
    ok = True
    conflict_plan = {}
    for key in keys:
        owners = _live_owners_for_key(key)
        if owners is None:
            print("shortcut_sync: cannot query owners of key %s" % key,
                  file=sys.stderr)
            ok = False
            continue
        for owner in owners:
            owner_component = owner["component"]
            owner_action = owner["action"]
            if owner_component == component and owner_action == action:
                continue
            ident = (owner_component, owner_action)
            entry = conflict_plan.get(ident)
            if entry is None:
                entry = {"owner": owner, "remove": set()}
                conflict_plan[ident] = entry
            entry["remove"].add(int(key))

    # Preflight every read needed to clear conflicts BEFORE rewriting any
    # owner: a transient query failure must not leave earlier owners cleared
    # while later ones stay bound.
    if not ok:
        return False
    clearing = []
    for entry in conflict_plan.values():
        owner = entry["owner"]
        remove_keys = entry["remove"]
        configured = _configured_keys_for_action(
            owner["component"], owner["action"],
            owner["component_friendly"], owner["friendly"],
        )
        if configured is None:
            print("shortcut_sync: cannot read configured keys of %s"
                  % owner["action"], file=sys.stderr)
            return False
        # Keep both the configured/current keys and the live active keys
        # minus the conflicting ones, so an inactive configured shortcut is
        # not dropped by the rewrite.
        remaining = []
        seen = set()
        for source in (configured, owner.get("active_keys", [])):
            for raw_key in source:
                try:
                    k = int(raw_key)
                except (TypeError, ValueError):
                    continue
                if k in remove_keys or k in seen:
                    continue
                seen.add(k)
                remaining.append(k)
        clearing.append((owner, remaining))

    for owner, remaining in clearing:
        # Reassigning means the confirmed conflicting keys now belong to this
        # action, including another Dropdown Any action the dialog listed.
        # Write failures still clear the remaining owners and report False.
        out = _set_shortcut(
            component=owner["component"],
            action=owner["action"],
            component_friendly=owner["component_friendly"],
            friendly=owner["friendly"],
            keys=remaining,
        )
        # A failed or malformed reply means the owner may still hold the
        # conflict; record failure and keep clearing the remaining owners.
        if out is None or _returned_keys(out) is None:
            ok = False
    return ok


def apply_shortcuts(entries):
    """Apply (action, description, shortcut) entries in order.

    Best-effort, not atomic/transactional: entries committed before a failure
    stay live. Returns True only when every entry succeeded; on False the
    caller must treat the live state as partially applied and retry the same
    delta (config-helper.sh only writes config files after True).
    """
    planned = list(entries)
    need_index = False
    for _action, _description, shortcut in planned:
        if parse_shortcut(shortcut):
            need_index = True
            break
    if need_index and not _ensure_index():
        print("shortcut_sync: cannot read KGlobalAccel owners", file=sys.stderr)
        return False
    ok = True
    for action, description, shortcut in planned:
        if not apply_shortcut(action, description, shortcut):
            ok = False
    return ok
