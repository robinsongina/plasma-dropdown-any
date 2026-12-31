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


class FakeKGlobalAccel:
    """Minimal in-memory KGlobalAccel D-Bus fake for shortcut_sync tests."""

    def __init__(self):
        self.records = {
            "/component/kwin": [
                ["Expose", "Toggle Present Windows", "kwin", "KWin",
                 "default", "Default", [CONFLICT_KEY], []],
            ],
            "/component/app": [
                ["Other", "Other app", "app", "App",
                 "default", "Default", [CONFLICT_KEY], []],
            ],
        }
        self.configured = {
            "Expose": [CONFLICT_KEY],
            "Other": [CONFLICT_KEY],
        }
        self.fail_configured_actions = set()
        self.malformed_configured_actions = set()
        self.fail_live_keys = set()
        self.set_calls = []

    def _infos(self, path):
        records = self.records.get(path, [])
        if not records:
            return "([],)"
        return "([" + ", ".join(repr(tuple(r)) for r in records) + "],)"

    def _parse_action_id(self, raw):
        comp, action, comp_friendly, friendly = ast.literal_eval(raw)
        return comp, action, comp_friendly, friendly

    def gdbus(self, object_path, interface, method, *args):
        if method == "allComponents":
            return "(['/component/kwin', '/component/app'],)"
        if method == "allShortcutInfos":
            return self._infos(str(object_path))
        if method == "getGlobalShortcutsByKey":
            key = int(args[0])
            if key in self.fail_live_keys:
                return None
            matches = []
            for path in ("/component/kwin", "/component/app"):
                for record in self.records[path]:
                    if key in [int(k) for k in record[6]]:
                        matches.append(record)
            if not matches:
                return "([],)"
            return "([" + ", ".join(repr(tuple(r)) for r in matches) + "],)"
        if method == "shortcut":
            _comp, action, _cf, _friendly = self._parse_action_id(args[0])
            if action in self.fail_configured_actions:
                return None
            if action in self.malformed_configured_actions:
                return "not-a-valid-reply"
            keys = self.configured.get(action, [])
            return "([%s],)" % ", ".join(str(k) for k in keys)
        if method == "setShortcut":
            comp, action, comp_friendly, friendly = self._parse_action_id(args[0])
            keys = list(ast.literal_eval(args[1]))
            self.set_calls.append((action, keys))
            for path in self.records:
                self.records[path] = [
                    r for r in self.records[path]
                    if not (r[2] == comp and r[0] == action)
                ]
            if keys:
                target = "/component/kwin" if comp == "kwin" else "/component/app"
                self.records[target].append(
                    [action, friendly, comp, comp_friendly,
                     "default", "Default", keys, []]
                )
            self.configured[action] = keys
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

    def owner_calls(self):
        return [
            (action, keys) for action, keys in self.daemon.set_calls
            if action != "DropdownAny-kitty"
        ]

    def test_preserves_configured_inactive_key(self):
        self.daemon.configured["Expose"] = [CONFLICT_KEY, SECONDARY_KEY]
        self.daemon.records["/component/app"] = []

        result = shortcut_sync.apply_shortcuts([
            ("DropdownAny-kitty", "Dropdown toggle: kitty", "Ctrl+F12"),
        ])

        self.assertTrue(result)
        self.assertIn(("Expose", [SECONDARY_KEY]), self.daemon.set_calls)
        self.assertIn(
            ("DropdownAny-kitty", [CONFLICT_KEY]), self.daemon.set_calls
        )

    def test_deduplicates_configured_and_live_active_keys(self):
        self.daemon.configured["Expose"] = [CONFLICT_KEY, SECONDARY_KEY]
        self.daemon.records["/component/kwin"][0][6] = [
            CONFLICT_KEY, SECONDARY_KEY, ACTIVE_ONLY_KEY,
        ]
        self.daemon.records["/component/app"] = []

        result = shortcut_sync.apply_shortcuts([
            ("DropdownAny-kitty", "Dropdown toggle: kitty", "Ctrl+F12"),
        ])

        self.assertTrue(result)
        self.assertIn(
            ("Expose", [SECONDARY_KEY, ACTIVE_ONLY_KEY]),
            self.daemon.set_calls,
        )

    def test_failed_configured_lookup_aborts_owner_clearing(self):
        self.daemon.fail_configured_actions.add("Other")

        result = shortcut_sync.apply_shortcuts([
            ("DropdownAny-kitty", "Dropdown toggle: kitty", "Ctrl+F12"),
        ])

        self.assertFalse(result)
        self.assertEqual([], self.owner_calls())

    def test_malformed_configured_lookup_aborts_owner_clearing(self):
        self.daemon.malformed_configured_actions.add("Expose")

        result = shortcut_sync.apply_shortcuts([
            ("DropdownAny-kitty", "Dropdown toggle: kitty", "Ctrl+F12"),
        ])

        self.assertFalse(result)
        self.assertEqual([], self.owner_calls())

    def test_live_owner_query_failure_aborts_owner_clearing(self):
        self.daemon.fail_live_keys.add(CONFLICT_KEY)

        result = shortcut_sync.apply_shortcuts([
            ("DropdownAny-kitty", "Dropdown toggle: kitty", "Ctrl+F12"),
        ])

        self.assertFalse(result)
        self.assertEqual([], self.owner_calls())


if __name__ == "__main__":
    unittest.main()
