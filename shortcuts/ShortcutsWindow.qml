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

    function entriesFor(sectionKey) {
        return entries.filter(function (entry) {
            return entry.section === sectionKey
        })
    }

    pageStack.initialPage: Kirigami.ScrollablePage {
        title: "Dropdown Any — Shortcuts"

        ColumnLayout {
            spacing: Kirigami.Units.largeSpacing

            Repeater {
                model: root.sections

                delegate: Kirigami.Card {
                    id: card
                    Layout.fillWidth: true
                    visible: sectionRows.count > 0

                    readonly property var sectionEntries: root.entriesFor(modelData.key)

                    header: Kirigami.Heading {
                        level: 3
                        padding: Kirigami.Units.smallSpacing
                        text: modelData.title
                    }

                    contentItem: ColumnLayout {
                        spacing: Kirigami.Units.smallSpacing

                        Repeater {
                            id: sectionRows
                            model: card.sectionEntries

                            delegate: RowLayout {
                                spacing: Kirigami.Units.smallSpacing

                                QQC.Label {
                                    text: modelData.label
                                    Layout.fillWidth: true
                                    elide: Text.ElideRight
                                }

                                Rectangle {
                                    Layout.preferredWidth: keyLabel.implicitWidth + Kirigami.Units.largeSpacing * 2
                                    Layout.preferredHeight: keyLabel.implicitHeight + Kirigami.Units.smallSpacing * 2
                                    radius: Kirigami.Units.smallSpacing * 0.75
                                    color: Kirigami.Theme.alternateBackgroundColor
                                    border.width: 1
                                    border.color: Kirigami.Theme.disabledTextColor

                                    QQC.Label {
                                        id: keyLabel
                                        anchors.centerIn: parent
                                        text: modelData.shortcut
                                        textFormat: Text.PlainText
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
