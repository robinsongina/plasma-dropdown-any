// SPDX-License-Identifier: GPL-2.0-or-later
//
// Cheat-sheet window for the Dropdown Any shortcuts.
//
// Opened by the "List configured slots/tiles and global shortcuts" shortcut
// (default Meta+Shift+S). The text itself is built by the KWin script
// (contents/code/main.js, listConfiguredShortcuts) and delivered over D-Bus to
// launcher.py, which sets \`sheetText\` below — the window only renders it.
import QtQuick
import QtQuick.Controls as QQC
import QtQuick.Layouts
import org.kde.kirigami as Kirigami

Kirigami.ApplicationWindow {
    id: root
    title: "Dropdown Any — Shortcuts"
    width: Kirigami.Units.gridUnit * 26
    height: Kirigami.Units.gridUnit * 34
    minimumWidth: Kirigami.Units.gridUnit * 18
    minimumHeight: Kirigami.Units.gridUnit * 14

    // Filled by launcher.py on every Show(text) D-Bus call.
    property string sheetText: ""

    pageStack.initialPage: Kirigami.Page {
        title: "Dropdown Any — Shortcuts"

        QQC.ScrollView {
            anchors.fill: parent

            QQC.TextArea {
                readOnly: true
                selectByMouse: true
                wrapMode: TextEdit.Wrap
                font.family: "monospace"
                text: root.sheetText
            }
        }
    }
}
