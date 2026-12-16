// SPDX-License-Identifier: GPL-2.0-or-later
//
// Cheat-sheet window for the Dropdown Any shortcuts.
//
// Opened by the "List configured slots/tiles and global shortcuts" shortcut
// (default Meta+Shift+S). The entries are built by the KWin script
// (contents/code/main.js, listConfiguredShortcuts) and delivered over D-Bus to
// launcher.py, which sets entriesJson below — the window only renders them,
// in the same label + key arrangement the plasmoid's config editor uses.
import QtQuick
import QtQuick.Controls as QQC
import QtQuick.Layouts
import org.kde.kirigami as Kirigami

Kirigami.ApplicationWindow {
    id: root
    title: "Dropdown Any — Shortcuts"
    width: Kirigami.Units.gridUnit * 28
    height: Kirigami.Units.gridUnit * 32
    minimumWidth: Kirigami.Units.gridUnit * 20
    minimumHeight: Kirigami.Units.gridUnit * 16

    // JSON array of { section, label, shortcut } — filled by launcher.py on
    // every Show(entriesJson) D-Bus call.
    property string entriesJson: "[]"

    readonly property var entries: {
        try {
            var parsed = JSON.parse(entriesJson)
            return Array.isArray(parsed) ? parsed : []
        } catch (e) {
            return []
        }
    }

    readonly property var sections: [
        { key: "slots", title: "Slots" },
        { key: "tiles", title: "Tile pairs" },
        { key: "global", title: "Global shortcuts" }
    ]

    // Flat list for the ListView: a heading entry per non-empty section,
    // followed by that section's label + shortcut rows.
    readonly property var rows: {
        var out = []
        for (var s = 0; s < sections.length; s++) {
            var section = sections[s]
            var items = entries.filter(function (entry) {
                return entry.section === section.key
            })
            if (items.length === 0)
                continue
            out.push({ header: section.title })
            for (var i = 0; i < items.length; i++)
                out.push({ label: items[i].label, shortcut: items[i].shortcut })
        }
        return out
    }

    pageStack.initialPage: Kirigami.Page {
        id: page
        title: "Dropdown Any — Shortcuts"

        footer: QQC.ToolBar {
            RowLayout {
                anchors.fill: parent

                Item { Layout.fillWidth: true }

                QQC.Button {
                    text: "Close"
                    icon.name: "window-close"
                    onClicked: root.close()
                }
            }
        }

        ListView {
            anchors.fill: parent
            clip: true
            spacing: Kirigami.Units.smallSpacing
            model: root.rows

            delegate: Item {
                id: row
                width: ListView.view.width
                implicitHeight: isHeader
                    ? heading.implicitHeight
                    : Math.max(label.implicitHeight, keyBadge.implicitHeight)

                readonly property bool isHeader: modelData.header !== undefined

                Kirigami.Heading {
                    id: heading
                    visible: row.isHeader
                    level: 3
                    topPadding: Kirigami.Units.smallSpacing
                    text: row.isHeader ? modelData.header : ""
                }

                Kirigami.Separator {
                    visible: row.isHeader
                    anchors.bottom: parent.bottom
                    width: parent.width
                }

                QQC.Label {
                    id: label
                    visible: !row.isHeader
                    anchors.left: parent.left
                    anchors.right: keyBadge.left
                    anchors.rightMargin: Kirigami.Units.smallSpacing
                    anchors.verticalCenter: parent.verticalCenter
                    text: row.isHeader ? "" : modelData.label
                    elide: Text.ElideRight
                }

                Rectangle {
                    id: keyBadge
                    visible: !row.isHeader
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    width: keyLabel.implicitWidth + Kirigami.Units.largeSpacing * 2
                    height: keyLabel.implicitHeight + Kirigami.Units.smallSpacing * 2
                    radius: Kirigami.Units.smallSpacing * 0.75
                    color: Kirigami.Theme.alternateBackgroundColor
                    border.width: 1
                    border.color: Kirigami.Theme.disabledTextColor

                    QQC.Label {
                        id: keyLabel
                        anchors.centerIn: parent
                        text: row.isHeader ? "" : modelData.shortcut
                        textFormat: Text.PlainText
                    }
                }
            }
        }
    }
}
