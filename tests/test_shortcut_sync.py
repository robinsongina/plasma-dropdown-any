#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Regression tests for shortcut_sync conflict clearing.

Run with: python3 -m unittest discover -s tests
"""
import ast
import sys
import unittest
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "plasmoid" / "contents" / "code"))

import shortcut_sync  # noqa: E402

# Ctrl+F12 -> Qt combined key int (same encoding shortcut_sync parses).
CONFLICT_KEY = 0x04000000 | 0x0100003B
SECONDARY_KEY = 0x04000000 | 0x0100003C
ACTIVE_ONLY_KEY = 0x04000000 | 0x0100003D

# KGlobalShortcutInfo D-Bus tuple layout (ssssssaiai):
# action, friendly, component, componentFriendly,
# context, contextFriendly, active keys, default keys.
RECORD_FIELDS = (
    "action",
    "friendly",
    "component",
    "component_friendly",
    "context",
    "context_friendly",
    "active_keys",
    "default_keys",
)


def make_record(component, action, active_keys, friendly=None,
                component_friendly=None, default_keys=None):
    return {
        "action": action,
        "friendly": friendly or action,
        "component": component,
        "component_friendly": component_friendly or component,
        "context": "default",
        "context_friendly": "Default",
        "active_keys": list(active_keys),
        "default_keys": list(default_keys or []),
    }


def record_to_dbus(record):
    return [record[name] for name in RECORD_FIELDS]


def format_records(records):
    if not records:
        return "([],)"
    return "([" + ", ".join(
        repr(tuple(record_to_dbus(record))) for record in records
    ) + "],)"


class FakeKGlobalAccel:
    """Minimal in-memory KGlobalAccel D-Bus fake for shortcut_sync tests."""

    def __init__(self):
        self.records = {
            "/component/kwin": [
                make_record(
                    "kwin", "Expose", [CONFLICT_KEY],
                    friendly="Toggle Present Windows",
                    component_friendly="KWin",
                ),
            ],
            "/component/app": [
                make_record(
                    "app", "Other", [CONFLICT_KEY],
                    friendly="Other app", component_friendly="App",
                ),
            ],
        }
        self.configured = {
            ("kwin", "Expose"): [CONFLICT_KEY],
            ("app", "Other"): [CONFLICT_KEY],
        }
        self.fail_configured_actions = set()
        self.malformed_configured_actions = set()
        self.fail_live_keys = set()
        self.fail_set_actions = set()
        self.malformed_set_actions = set()
        # (component, action, keys) for every setShortcut call
        self.set_calls = []

    def _component_path(self, component):
        return "/component/" + component

    def record(self, component, action):
        for record in self.records[self._component_path(component)]:
            if record["action"] == action:
                return record
        return None

    def _parse_action_id(self, raw):
        comp, action, comp_friendly, friendly = ast.literal_eval(raw)
        return comp, action, comp_friendly, friendly

    def gdbus(self, object_path, interface, method, *args):
        if method == "allComponents":
            return "(['/component/kwin', '/component/app'],)"
        if method == "allShortcutInfos":
            return format_records(self.records.get(str(object_path), []))
        if method == "getGlobalShortcutsByKey":
            key = int(args[0])
            if key in self.fail_live_keys:
                return None
            matches = []
            for path in ("/component/kwin", "/component/app"):
                for record in self.records[path]:
                    if key in [int(k) for k in record["active_keys"]]:
                        matches.append(record)
            return format_records(matches)
        if method == "shortcut":
            comp, action, _cf, _friendly = self._parse_action_id(args[0])
            ident = (comp, action)
            if ident in self.fail_configured_actions:
                return None
            if ident in self.malformed_configured_actions:
                return "not-a-valid-reply"
            keys = self.configured.get(ident, [])
            return "([%s],)" % ", ".join(str(k) for k in keys)
        if method == "setShortcut":
            comp, action, comp_friendly, friendly = self._parse_action_id(args[0])
            keys = list(ast.literal_eval(args[1]))
            ident = (comp, action)
            self.set_calls.append((comp, action, keys))
            if ident in self.malformed_set_actions:
                return "not-a-valid-reply"
            if ident in self.fail_set_actions:
                return None
            path = self._component_path(comp)
            existing = self.record(comp, action)
            if existing is not None:
                # Known actions stay registered with an empty active list.
                existing["active_keys"] = keys
                existing["friendly"] = friendly
                existing["component_friendly"] = comp_friendly
            elif keys:
                self.records[path].append(make_record(
                    comp, action, keys,
                    friendly=friendly, component_friendly=comp_friendly,
                ))
            self.configured[ident] = keys
            return "([%s],)" % ", ".join(str(k) for k in keys)
        raise AssertionError("unexpected D-Bus method " + method)


class ShortcutSyncConflictClearingTests(unittest.TestCase):
    def setUp(self):
        self.daemon = FakeKGlobalAccel()
        self.patch = mock.patch.object(
            shortcut_sync, "_gdbus", self.daemon.gdbus
        )
        self.patch.start()
        shortcut_sync.reset_owner_cache()

    def tearDown(self):
        self.patch.stop()
        shortcut_sync.reset_owner_cache()

    def apply_kitty_conflict(self):
        return shortcut_sync.apply_shortcuts([
            ("DropdownAny-kitty", "Dropdown toggle: kitty", "Ctrl+F12"),
        ])

    def owner_calls(self):
        return [
            (comp, action, keys)
            for comp, action, keys in self.daemon.set_calls
            if action != "DropdownAny-kitty"
        ]

    def test_preserves_configured_inactive_key(self):
        self.daemon.configured[("kwin", "Expose")] = [
            CONFLICT_KEY, SECONDARY_KEY,
        ]
        self.daemon.records["/component/app"] = []

        result = self.apply_kitty_conflict()

        self.assertTrue(result)
        self.assertIn(
            ("kwin", "Expose", [SECONDARY_KEY]), self.daemon.set_calls
        )
        self.assertIn(
            ("kwin", "DropdownAny-kitty", [CONFLICT_KEY]),
            self.daemon.set_calls,
        )

    def test_deduplicates_configured_and_live_active_keys(self):
        self.daemon.configured[("kwin", "Expose")] = [
            CONFLICT_KEY, SECONDARY_KEY,
        ]
        self.daemon.records["/component/kwin"][0]["active_keys"] = [
            CONFLICT_KEY, SECONDARY_KEY, ACTIVE_ONLY_KEY,
        ]
        self.daemon.records["/component/app"] = []

        result = self.apply_kitty_conflict()

        self.assertTrue(result)
        self.assertIn(
            ("kwin", "Expose", [SECONDARY_KEY, ACTIVE_ONLY_KEY]),
            self.daemon.set_calls,
        )

    def test_successful_run_clears_every_conflicting_owner(self):
        result = self.apply_kitty_conflict()

        self.assertTrue(result)
        self.assertIn(("kwin", "Expose", []), self.daemon.set_calls)
        self.assertIn(("app", "Other", []), self.daemon.set_calls)
        self.assertEqual([], self.daemon.record("kwin", "Expose")["active_keys"])
        self.assertEqual([], self.daemon.record("app", "Other")["active_keys"])

    def test_failed_configured_lookup_aborts_owner_clearing(self):
        self.daemon.fail_configured_actions.add(("app", "Other"))

        result = self.apply_kitty_conflict()

        self.assertFalse(result)
        self.assertEqual([], self.owner_calls())

    def test_malformed_configured_lookup_aborts_owner_clearing(self):
        self.daemon.malformed_configured_actions.add(("kwin", "Expose"))

        result = self.apply_kitty_conflict()

        self.assertFalse(result)
        self.assertEqual([], self.owner_calls())

    def test_live_owner_query_failure_aborts_owner_clearing(self):
        self.daemon.fail_live_keys.add(CONFLICT_KEY)

        result = self.apply_kitty_conflict()

        self.assertFalse(result)
        self.assertEqual([], self.owner_calls())

    def test_failed_owner_clear_write_returns_false_and_continues(self):
        self.daemon.fail_set_actions.add(("kwin", "Expose"))

        result = self.apply_kitty_conflict()

        self.assertFalse(result)
        self.assertIn(("app", "Other", []), self.daemon.set_calls)
        self.assertEqual(
            [CONFLICT_KEY],
            self.daemon.record("kwin", "Expose")["active_keys"],
        )

    def test_malformed_owner_clear_write_returns_false(self):
        self.daemon.malformed_set_actions.add(("kwin", "Expose"))

        result = self.apply_kitty_conflict()

        self.assertFalse(result)
        self.assertIn(("app", "Other", []), self.daemon.set_calls)
        self.assertEqual(
            [CONFLICT_KEY],
            self.daemon.record("kwin", "Expose")["active_keys"],
        )


if __name__ == "__main__":
    unittest.main()
