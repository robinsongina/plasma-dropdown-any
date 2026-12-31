// SPDX-License-Identifier: GPL-2.0-or-later
//
// Shortcuts window for Dropdown Any.
//
// Opened by the "List configured slots/tiles and global shortcuts" shortcut
// (default Meta+Shift+S). The entries are built by the KWin script
// (contents/code/main.js, listConfiguredShortcuts) and delivered over D-Bus to
// launcher.py, which sets entriesJson below — the window renders label + key
// rows like the plasmoid's config editor. Rows whose entry carries a kwinrc
// `key` are editable with KQuickControls.KeySequenceItem; Apply writes the
// changed keys and reloads the KWin script through launcher.py's
// shortcutStore. Entries with an empty key (list-windows) stay read-only.
import QtQuick
import QtQuick.Controls as QQC
import QtQuick.Layouts
import org.kde.kirigami as Kirigami
import org.kde.kquickcontrols as KQuickControls

Kirigami.ApplicationWindow {
    id: root
    title: "Dropdown Any — Shortcuts"
    width: Kirigami.Units.gridUnit * 28
    height: Kirigami.Units.gridUnit * 32
    minimumWidth: Kirigami.Units.gridUnit * 20
    minimumHeight: Kirigami.Units.gridUnit * 16

    // JSON array of { section, label, shortcut, key } — filled by launcher.py
    // on every Show(entriesJson) D-Bus call. Empty `key` = read-only entry.
    property string entriesJson: "[]"

    // Unsaved edits, kwinrc key -> key sequence; also what the rows display
    // until the next Show() refreshes the entries.
    property var overrides: ({})
    property bool dirty: false
    // Bumped to force KeySequenceItem bindings to re-read after a cancelled
    // reassignment (the model did not change, so the binding needs a nudge).
    property int sequenceTick: 0
    property var pendingShortcut: null
    // Async conflict queries: requests and their results are paired FIFO;
    // only one modal decision is active at a time so choices keep their order.
    property int _nextConflictId: 1
    property var _conflictRequests: []
    property var _conflictResults: []

    onEntriesJsonChanged: {
        overrides = ({})
        dirty = false
    }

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
                out.push({
                    label: items[i].label,
                    shortcut: items[i].shortcut,
                    key: items[i].key || ""
                })
        }
        return out
    }

    function displaySequence(entry) {
        void sequenceTick
        var edited = overrides[entry.key]
        return edited !== undefined ? edited : entry.shortcut
    }

    Connections {
        target: shortcutStore
        function onConflictsReady(requestId, result) {
            root._onConflictsReady(requestId, result)
        }
    }

    // Own reassignment question: the KeySequenceItem built-in conflict dialog
    // renders "%1(I18N_ARGUMENT_MISSING)" for multiple conflicting actions in
    // the installed KQuickControlsPrivate. Conflicts are queried off the GUI
    // thread via shortcutStore.checkConflicts; the result arrives later.
    function requestShortcut(entry, sequence) {
        var requestId = _nextConflictId++
        _conflictRequests.push({ id: requestId, entry: entry, sequence: sequence })
        shortcutStore.checkConflicts(requestId, sequence)
    }

    function _onConflictsReady(requestId, result) {
        _conflictResults.push({ id: requestId, result: result })
        _processConflictQueue()
    }

    function _processConflictQueue() {
        while (pendingShortcut === null
               && _conflictRequests.length > 0
               && _conflictResults.length > 0) {
            var request = _conflictRequests[0]
            var resultIndex = -1
            for (var r = 0; r < _conflictResults.length; r++) {
                if (_conflictResults[r].id === request.id) {
                    resultIndex = r
                    break
                }
            }
            if (resultIndex < 0)
                return
            _conflictRequests.shift()
            var response = _conflictResults.splice(resultIndex, 1)[0].result
            var list = null
            if (response !== "") {
                try {
                    list = JSON.parse(response)
                } catch (e) {
                    list = null
                }
            }
            if (list === null) {
                pendingShortcut = { entry: request.entry, sequence: request.sequence }
                conflictDialog.message = qsTr("Could not check whether shortcut '%1' is already used by another action.\n\nAssign it anyway?")
                    .arg(request.sequence)
                conflictDialog.open()
                return
            }
            if (list.length === 0) {
                setShortcut(request.entry, request.sequence)
                continue
            }
            var lines = []
            for (var i = 0; i < list.length; i++)
                lines.push(qsTr("Action '%1' of %2").arg(list[i].friendly).arg(list[i].component_friendly))
            pendingShortcut = { entry: request.entry, sequence: request.sequence }
            conflictDialog.message = qsTr("Shortcut '%1' is already assigned to the following actions:\n%2\n\nDo you want to reassign it?")
                .arg(request.sequence)
                .arg(lines.join("\n"))
            conflictDialog.open()
            return
        }
    }

    QQC.Dialog {
        id: conflictDialog
        modal: true
        title: qsTr("Shortcut already assigned")
        property string message: ""

        contentItem: QQC.Label {
            text: conflictDialog.message
            wrapMode: Text.Wrap
            padding: Kirigami.Units.largeSpacing
        }

        footer: QQC.DialogButtonBox {
            QQC.Button {
                text: qsTr("Reassign")
                highlighted: true
                onClicked: conflictDialog.accept()
            }
            QQC.Button {
                text: qsTr("Cancel")
                onClicked: conflictDialog.reject()
            }
        }

        onAccepted: {
            var p = root.pendingShortcut
            root.pendingShortcut = null
            if (p)
                root.setShortcut(p.entry, p.sequence)
        }
        onRejected: {
            root.pendingShortcut = null
            root.sequenceTick++
        }
        onClosed: {
            var p = root.pendingShortcut
            root.pendingShortcut = null
            if (p)
                root.sequenceTick++
            Qt.callLater(function() { root._processConflictQueue() })
        }
    }

    function setShortcut(entry, sequence) {
        var next = {}
        for (var k in overrides)
            next[k] = overrides[k]
        next[entry.key] = sequence
        overrides = next
        dirty = true
    }

    function applyChanges() {
        if (!dirty)
            return
        if (shortcutStore.save(JSON.stringify(overrides)))
            dirty = false
    }

    pageStack.initialPage: Kirigami.Page {
        id: page
        title: "Dropdown Any — Shortcuts"

        footer: QQC.ToolBar {
            RowLayout {
                anchors.fill: parent

                Item { Layout.fillWidth: true }

                QQC.Button {
                    text: "Apply"
                    icon.name: "dialog-ok-apply"
                    enabled: root.dirty
                    onClicked: root.applyChanges()
                }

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

            delegate: ColumnLayout {
                id: row

                required property var modelData

                readonly property bool isHeader: modelData.header !== undefined
                readonly property bool editable: !isHeader && modelData.key !== ""

                width: ListView.view.width
                spacing: Kirigami.Units.smallSpacing

                Kirigami.Heading {
                    visible: row.isHeader
                    Layout.fillWidth: true
                    level: 3
                    topPadding: Kirigami.Units.smallSpacing
                    text: row.isHeader ? row.modelData.header : ""
                }

                Kirigami.Separator {
                    visible: row.isHeader
                    Layout.fillWidth: true
                }

                RowLayout {
                    visible: !row.isHeader
                    Layout.fillWidth: true
                    spacing: Kirigami.Units.smallSpacing

                    QQC.Label {
                        Layout.fillWidth: true
                        text: row.isHeader ? "" : row.modelData.label
                        elide: Text.ElideRight
                    }

                    Rectangle {
                        visible: !row.editable
                        implicitWidth: keyLabel.implicitWidth + Kirigami.Units.largeSpacing * 2
                        implicitHeight: keyLabel.implicitHeight + Kirigami.Units.smallSpacing * 2
                        radius: Kirigami.Units.smallSpacing * 0.75
                        color: Kirigami.Theme.alternateBackgroundColor
                        border.width: 1
                        border.color: Kirigami.Theme.disabledTextColor

                        QQC.Label {
                            id: keyLabel
                            anchors.centerIn: parent
                            text: row.isHeader ? "" : row.modelData.shortcut
                            textFormat: Text.PlainText
                        }
                    }

                    KQuickControls.KeySequenceItem {
                        visible: row.editable
                        Layout.preferredWidth: 130
                        keySequence: row.editable ? root.displaySequence(row.modelData) : ""
                        checkForConflictsAgainst: 0  // asked by requestShortcut
                        onKeySequenceModified: root.requestShortcut(row.modelData, keySequence.toString())
                    }
                }
            }
        }
    }
}
