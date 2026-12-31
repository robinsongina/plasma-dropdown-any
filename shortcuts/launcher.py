#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
#
# Dropdown Any shortcuts cheat-sheet window.
#
# The KWin script's cheat-sheet shortcut (contents/code/main.js,
# listConfiguredShortcuts) cannot spawn processes, so it calls the
# org.kde.dropdownany.shortcuts D-Bus method Show(entriesJson). The session bus
# starts this helper through the org.kde.dropdownany.shortcuts.service
# activation file that install.sh writes, and delivers the queued Show(...)
# call once this process owns the name.
#
# The entries are built only by the KWin script; this helper hands the JSON
# string to ShortcutsWindow.qml and exposes ShortcutStore so edits made in the
# window are written back to kwinrc and the KWin script is reloaded. Closing
# the window ends the process; the next shortcut press activates a fresh one.
import json
import os
import shutil
import subprocess
import sys

from PyQt6.QtCore import QObject, QProcess, QTimer, QUrl, pyqtSignal, pyqtSlot
from PyQt6.QtDBus import QDBusConnection
from PyQt6.QtGui import QGuiApplication, QIcon
from PyQt6.QtQml import QQmlApplicationEngine

BUS_NAME = "org.kde.dropdownany.shortcuts"
OBJECT_PATH = "/org/kde/dropdownany/Shortcuts"
INTERFACE = "org.kde.dropdownany.Shortcuts"
KWIN_GROUP = "Script-plasma-dropdown-any"
DBUS_COMMANDS = ("qdbus6", "qdbus-qt6", "qdbus")


class ShortcutStore(QObject):
    """Writes edited shortcuts back to kwinrc and reloads the KWin script.

    Same keys and kwinrc group as the plasmoid (config-helper.sh); the reload
    is the same `org.kde.KWin /KWin reconfigure` that config-helper.sh's
    reload-script subcommand runs, so the script re-registers the shortcuts.
    """

    # Async conflict-query result: (requestId, JSON list or "" when unknown).
    conflictsReady = pyqtSignal(int, str)

    def __init__(self):
        super().__init__()
        self._conflict_queue = []
        self._conflict_process = None
        self._conflict_request_id = 0

    def _conflicts_helper(self):
        sync_path = os.path.expanduser(
            "~/.local/share/plasma/plasmoids/org.kde.plasma.dropdownany/contents/code"
        )
        return os.path.join(sync_path, "config-helper.sh")

    @pyqtSlot(int, str)
    def checkConflicts(self, request_id, sequence):
        """Queue an asynchronous conflict query (never blocks the UI)."""
        self._conflict_queue.append((request_id, sequence))
        self._pump_conflicts()

    def _pump_conflicts(self):
        if self._conflict_process is not None or not self._conflict_queue:
            return
        request_id, sequence = self._conflict_queue.pop(0)
        helper = self._conflicts_helper()
        if not os.path.isfile(helper):
            self.conflictsReady.emit(request_id, "")
            QTimer.singleShot(0, self._pump_conflicts)
            return
        self._conflict_request_id = request_id
        process = QProcess(self)
        self._conflict_process = process
        process.finished.connect(self._on_conflict_finished)
        process.errorOccurred.connect(self._on_conflict_error)
        process.start(helper, ["shortcut-conflicts", sequence])

    def _on_conflict_finished(self, exit_code, exit_status):
        process = self._conflict_process
        if process is None:
            return
        stdout = bytes(process.readAllStandardOutput()).decode(
            "utf-8", "replace"
        ).strip()
        self._conflict_process = None
        process.deleteLater()
        ok = (exit_code == 0
              and exit_status == QProcess.ExitStatus.NormalExit)
        self.conflictsReady.emit(self._conflict_request_id,
                                 stdout if ok else "")
        self._pump_conflicts()

    def _on_conflict_error(self, error):
        process = self._conflict_process
        if process is None or error != QProcess.ProcessError.FailedToStart:
            return
        self._conflict_process = None
        process.deleteLater()
        self.conflictsReady.emit(self._conflict_request_id, "")
        QTimer.singleShot(0, self._pump_conflicts)

    @pyqtSlot(str, result=bool)
    def save(self, changes_json):
        try:
            changes = json.loads(changes_json)
        except (TypeError, ValueError):
            return False
        if not isinstance(changes, dict):
            return False

        # Validate every key before writing any, so a bad entry cannot leave a
        # partially applied set of shortcuts behind.
        for key in changes:
            if not isinstance(key, str) or not key.replace("_", "").isalnum():
                return False

        for key, sequence in changes.items():
            try:
                result = subprocess.run(
                    ["kwriteconfig6", "--file", "kwinrc", "--group", KWIN_GROUP,
                     "--key", key, str(sequence)],
                    capture_output=True, text=True, timeout=5,
                )
            except (OSError, subprocess.SubprocessError):
                return False
            if result.returncode != 0:
                return False

        # Report failure when the script could not be reloaded, so the window
        # keeps its dirty state instead of pretending Apply took effect.
        for command in DBUS_COMMANDS:
            if shutil.which(command) is None:
                continue
            try:
                reload = subprocess.run(
                    [command, "org.kde.KWin", "/KWin", "reconfigure"],
                    capture_output=True, text=True, timeout=10,
                )
            except (OSError, subprocess.SubprocessError):
                continue
            return reload.returncode == 0
        return False


class ShortcutsService(QObject):

    """D-Bus surface the KWin script calls: Show(entriesJson)."""

    def __init__(self):
        super().__init__()
        self._engine = None
        self._window = None
        self._store = ShortcutStore()

    def _qml_path(self):
        return os.path.join(
            os.path.dirname(os.path.abspath(__file__)), "ShortcutsWindow.qml"
        )

    @pyqtSlot(str)
    def Show(self, entries_json):
        if self._window is None:
            self._engine = QQmlApplicationEngine()
            self._engine.rootContext().setContextProperty("shortcutStore", self._store)
            self._engine.load(QUrl.fromLocalFile(self._qml_path()))
            roots = self._engine.rootObjects()
            if not roots:
                print(
                    "dropdownany-shortcuts: failed to load " + self._qml_path(),
                    file=sys.stderr,
                )
                return
            self._window = roots[0]

        # A second press while the window is open just refreshes the content.
        self._window.setProperty("entriesJson", entries_json)
        self._window.requestActivate()


def main():
    app = QGuiApplication(sys.argv)
    app.setApplicationName(BUS_NAME)
    app.setWindowIcon(QIcon.fromTheme("preferences-desktop-keyboard-shortcuts"))

    bus = QDBusConnection.sessionBus()
    if not bus.registerService(BUS_NAME):
        print(
            "dropdownany-shortcuts: could not own " + BUS_NAME + ": "
            + bus.lastError().message(),
            file=sys.stderr,
        )
        return 1

    service = ShortcutsService()
    if not bus.registerObject(
        OBJECT_PATH, INTERFACE, service,
        QDBusConnection.RegisterOption.ExportAllSlots,
    ):
        print(
            "dropdownany-shortcuts: could not register " + OBJECT_PATH + ": "
            + bus.lastError().message(),
            file=sys.stderr,
        )
        return 1

    return app.exec()


if __name__ == "__main__":
    sys.exit(main())
