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
# The entries are built only by the KWin script; this helper just hands the
# JSON string to ShortcutsWindow.qml. Closing the window ends the process; the
# next shortcut press activates a fresh one.
import os
import sys

from PyQt6.QtCore import QObject, QUrl, pyqtSlot
from PyQt6.QtDBus import QDBusConnection
from PyQt6.QtGui import QGuiApplication, QIcon
from PyQt6.QtQml import QQmlApplicationEngine

BUS_NAME = "org.kde.dropdownany.shortcuts"
OBJECT_PATH = "/org/kde/dropdownany/Shortcuts"
INTERFACE = "org.kde.dropdownany.Shortcuts"


class ShortcutsService(QObject):
    """D-Bus surface the KWin script calls: Show(text)."""

    def __init__(self):
        super().__init__()
        self._engine = None
        self._window = None

    def _qml_path(self):
        return os.path.join(
            os.path.dirname(os.path.abspath(__file__)), "ShortcutsWindow.qml"
        )

    @pyqtSlot(str)
    def Show(self, entries_json):
        if self._window is None:
            self._engine = QQmlApplicationEngine()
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
