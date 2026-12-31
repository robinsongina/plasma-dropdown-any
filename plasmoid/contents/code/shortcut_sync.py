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


def _gdbus(method, *args):
    if shutil.which("gdbus") is None:
        return None
    cmd = [
        "gdbus", "call", "--session",
        "--dest", "org.kde.kglobalaccel",
        "--object-path", "/kglobalaccel",
        "--method", "org.kde.KGlobalAccel." + method,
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
    try:
        return ast.literal_eval(cleaned)
    except (SyntaxError, ValueError):
        return None


def _owners_of_key(key):
    """Actions currently holding `key`, as dicts from globalShortcutsByKey.

    KGlobalShortcutInfo's D-Bus tuple (ssssssaiai) has this field order:
      [0] uniqueName          = action unique name
      [1] friendlyName        = action friendly name
      [2] componentUniqueName
      [3] componentFriendlyName
      [4] contextUniqueName   [5] contextFriendlyName
      [6] keys (active)       [7] defaultKeys
    Note this differs from the QStringList actionId used by setShortcut,
    whose order is (componentUnique, actionUnique, componentFriendly,
    actionFriendly); the fields are mapped by name below, never positionally.
    """
    # globalShortcutsByKey's D-Bus signature takes the key as the one-field
    # struct '(ai)' and the match type as '(i)': gdbus tuple syntax.
    raw = _gdbus("globalShortcutsByKey", "([%d],)" % key, "(0,)")
    if raw is None:
        # Query failed (gdbus missing, daemon unreachable, timeout): report
        # the failure separately from an empty owner list so callers do not
        # treat "unknown" as "no conflicts".
        return None
    parsed = _parse_gvariant(raw)
    if parsed is None:
        return None
    if not isinstance(parsed, (list, tuple)) or not parsed:
        return []
    records = parsed[0]
    if not isinstance(records, (list, tuple)):
        return []
    owners = []
    for record in records:
        if not isinstance(record, (list, tuple)) or len(record) < 8:
            continue
        active_keys = record[6]
        if not isinstance(active_keys, (list, tuple)):
            continue
        owners.append({
            "action": str(record[0]),
            "friendly": str(record[1]),
            "component": str(record[2]),
            "component_friendly": str(record[3]),
            "active_keys": active_keys,
        })
    return owners


def _set_shortcut(component, action, component_friendly, friendly, keys):
    # KGlobalAccel actionId order: componentUnique, actionUnique,
    # componentFriendly, actionFriendly.
    action_id = "[%s]" % ", ".join(
        _gvariant_str(s) for s in (component, action, component_friendly, friendly)
    )
    key_list = "[%s]" % ", ".join(str(k) for k in keys)
    return _gdbus(
        "setShortcut", action_id, key_list, "uint32 %d" % NO_AUTOLOADING
    )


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

    # Assign our binding FIRST and require the daemon to confirm it; only then
    # clear the conflicting owners. If this call times out or fails, no other
    # action has been touched (clearing first could lose the old owner's valid
    # shortcut while the requested one is never installed).
    out = _set_shortcut(component, action, component_friendly, description, keys)
    if out is None:
        return False
    if keys:
        parsed = _parse_gvariant(out)
        if not (isinstance(parsed, (list, tuple)) and parsed and parsed[0]):
            return False

    # Reassign: clear the other actions that still hold the same keys, now
    # that our own binding is committed in the daemon.
    for key in keys:
        owners = _owners_of_key(key)
        if owners is None:
            # Cannot verify the current owners; leave them untouched rather
            # than guessing (our own binding above is already committed).
            continue
        for owner in owners:
            owner_component = owner["component"]
            owner_action = owner["action"]
            if owner_component == component and owner_action == action:
                continue
            # Never clear another action of this same plugin here; slot/tile
            # duplicates are validated separately and stale actions are removed
            # by the KWin script on load.
            if owner_component == component and owner_action.startswith(OUR_PREFIXES):
                continue
            _set_shortcut(
                component=owner_component,
                action=owner_action,
                component_friendly=owner["component_friendly"],
                friendly=owner["friendly"],
                keys=[],
            )
    return True


def apply_shortcuts(entries):
    """entries: iterable of (action, description, shortcut)."""
    ok = True
    for action, description, shortcut in entries:
        if not apply_shortcut(action, description, shortcut):
            ok = False
    return ok
