// SPDX-License-Identifier: GPL-2.0-or-later
import QtQuick
import QtQuick.Controls as Controls
import QtQuick.Layouts
import org.kde.kirigami as Kirigami
import org.kde.kquickcontrols as KQuickControls

/**
 * ConfigEditor — full slot-management UI with KCM parity.
 *
 * Data flow:
 *   Component.onCompleted → bridge.run("load") + bridge.run("check-tools")
 *                         + bridge.run("list-windows")
 *   bridge.finished("load")         → populate regularSlotModel/tempSlotModel + debugMode
 *   bridge.finished("check-tools")  → show capability banner if tools absent
 *   bridge.finished("list-windows") → populate windowClassModel
 *   Apply clicked                   → bridge.run("save", json)
 *   bridge.finished("save", 0, …)  → bridge.run("reload-script")
 *   bridge.finished("reload-script") → show result, clear dirty flag
 *
 * Screen names are built from Qt.application.screens (no subprocess),
 * producing the same ordering as the C++ rebuildScreenNames():
 *   index 0 = "At cursor screen"
 *   index 1 = "Screen 1" … index N = "Screen N"
 */
Item {
    id: root

    implicitWidth:  700
    implicitHeight: 600

    // ── models ───────────────────────────────────────────────────────────────
    // Regular and temporary slots are separate models (separate tabs in the
    // UI) even though config-helper.sh persists them as one flat "slots"
    // array — each entry's own temporary flag tells them apart on save/load.
    ListModel { id: regularSlotModel }
    ListModel { id: tempSlotModel }
    ListModel { id: tileModel }
    ListModel { id: windowClassModel }

    // ── state ─────────────────────────────────────────────────────────────────
    property bool debugMode:      false
    property bool dirty:          false
    property bool _saving:        false
    property bool _loadingWindows: false
    // Shortcut assignments waiting for their conflict query, FIFO: the bridge
    // serialises config-helper calls, so responses arrive in request order.
    property var  _pendingShortcuts: []
    // Responses from finished conflict queries, paired FIFO with
    // _pendingShortcuts once the modal dialog has a decision.
    property var  _shortcutResults: []
    // Bumped to force KeySequenceItem bindings to re-read the model after a
    // cancelled reassignment (the model did not change, so the binding needs
    // a nudge; writing empty then prev fails when prev is already empty).
    property int  sequenceTick: 0
    // Monotonic row ids for slot/temp/tile models so queued conflict requests
    // keep targeting the same row when rows are inserted or removed.
    property int  _nextRowUid: 1

    // Fixed global shortcuts (not per-slot) — repeat-last and live resize.
    // Defaults mirror what main.js used before these became configurable.
    property string repeatLastShortcut:      "Meta+Shift+R"
    property string resizeHeightIncShortcut: "Alt+Shift+Up"
    property string resizeHeightDecShortcut: "Alt+Shift+Down"
    property string resizeWidthIncShortcut:  "Alt+Shift+Right"
    property string resizeWidthDecShortcut:  "Alt+Shift+Left"
    property string releaseTempSlotShortcut: "Meta+Shift+X"
    property string listShortcutsShortcut:   "Meta+Shift+S"

    // Dock (global) — shared offset + the three dock shortcuts. Defaults
    // mirror main.js readDockOffset()/readConfig keys exactly (fixed by A3).
    property int    dockOffsetPx:           24
    property int    minimizeDelayMs:        300
    property string dockLeftShortcut:       "Ctrl+Shift+Left"
    property string dockRightShortcut:      "Ctrl+Shift+Right"
    property string dockReleaseAllShortcut: "Ctrl+Shift+H"

    // Dock animation — style/duration for parked/expanded dock windows.
    // Defaults mirror effect/contents/code/main.js readConfig keys exactly.
    property string dockStyle:     "Smooth"
    property int    dockDurationMs: 250

    // Shared fallback animation for temporary slots — the slide effect can't
    // look up a per-slot style/duration for these (class unknown ahead of
    // time), so all temporary slots share this one instead.
    property string tempSlotAnimationStyle:    "Smooth"
    property int    tempSlotAnimationDuration: 250

    // Screen names built natively from Qt.application.screens
    // Declarative catalog for the Global shortcuts section. Rendered via a
    // Repeater outside any Kirigami.Card, which avoids the card height bug
    // while keeping one single list to add/remove/reorder entries.
    readonly property var globalShortcuts: [
        { label: qsTr("Repeat last activated slot/tile"), prop: "repeatLastShortcut" },
        { label: qsTr("Increase height"),                 prop: "resizeHeightIncShortcut" },
        { label: qsTr("Decrease height"),                 prop: "resizeHeightDecShortcut" },
        { label: qsTr("Increase width"),                  prop: "resizeWidthIncShortcut" },
        { label: qsTr("Decrease width"),                  prop: "resizeWidthDecShortcut" },
        { label: qsTr("Release active temp slot"),        prop: "releaseTempSlotShortcut" },
        { label: qsTr("List slots/tiles + shortcuts"),    prop: "listShortcutsShortcut" },
        { label: qsTr("Dock focused window to left edge"),  prop: "dockLeftShortcut" },
        { label: qsTr("Dock focused window to right edge"), prop: "dockRightShortcut" },
        { label: qsTr("Release all docked windows"),         prop: "dockReleaseAllShortcut" }
    ]

    readonly property var screenNames: {
        var names = [qsTr("At cursor screen")]
        for (var i = 0; i < Qt.application.screens.length; i++) {
            names.push(qsTr("Screen %1").arg(i + 1))
        }
        return names
    }

    // Edge the dropdown slides in from/out to. Index-aligned with directionValues.
    readonly property var directionValues: ["top", "bottom", "left", "right", "center"]
    readonly property var directionLabels: [qsTr("Top"), qsTr("Bottom"), qsTr("Left"), qsTr("Right"), qsTr("Center")]

    // Per-slot animation style, matching effect/contents/code/main.js's
    // CURVE_NAMES exactly (index-aligned isn't required here since the
    // value is stored/sent as the plain name string, not an index).
    readonly property var styleValues: ["Smooth", "Elastic", "Bounce", "Back", "Linear", "Flip3D"]
    readonly property var styleLabels: [qsTr("Smooth"), qsTr("Elastic"), qsTr("Bounce"), qsTr("Back"), qsTr("Linear"), qsTr("Flip 3D")]

    // Tile layout templates: each cell is [x, y, width, height] as fractions
    // of the tile box. Must match TILE_LAYOUTS in contents/code/main.js.
    readonly property var tileLayouts: [
        { id: "full", label: qsTr("Full"), cells: [[0, 0, 1, 1]] },
        { id: "cols2", label: qsTr("2 columns"), cells: [[0, 0, 0.5, 1], [0.5, 0, 0.5, 1]] },
        { id: "cols3", label: qsTr("3 columns"), cells: [[0, 0, 1/3, 1], [1/3, 0, 1/3, 1], [2/3, 0, 1/3, 1]] },
        { id: "rows2", label: qsTr("2 rows"), cells: [[0, 0, 1, 0.5], [0, 0.5, 1, 0.5]] },
        { id: "focus", label: qsTr("Focus 1:2:1"), cells: [[0, 0, 0.25, 1], [0.25, 0, 0.5, 1], [0.75, 0, 0.25, 1]] },
        { id: "cols4", label: qsTr("4 columns"), cells: [[0, 0, 0.25, 1], [0.25, 0, 0.25, 1], [0.5, 0, 0.25, 1], [0.75, 0, 0.25, 1]] },
        { id: "grid2x2", label: qsTr("2x2 grid"), cells: [[0, 0, 0.5, 0.5], [0.5, 0, 0.5, 0.5], [0, 0.5, 0.5, 0.5], [0.5, 0.5, 0.5, 0.5]] },
        { id: "fillSide", label: qsTr("Fill + side"), cells: [[0, 0, 0.75, 1], [0.75, 0, 0.25, 1]] },
        { id: "grid4x2", label: qsTr("4x2 grid"), cells: [[0, 0, 0.25, 0.5], [0.25, 0, 0.25, 0.5], [0.5, 0, 0.25, 0.5], [0.75, 0, 0.25, 0.5], [0, 0.5, 0.25, 0.5], [0.25, 0.5, 0.25, 0.5], [0.5, 0.5, 0.25, 0.5], [0.75, 0.5, 0.25, 0.5]] }
    ]

    // Tile layout dialog state (drag class from list onto a cell).
    property int    _tileEditIndex: -1
    property string _tileDialogLayout: "cols2"
    property var    _tileDialogClasses: []
    property int    _tileDialogSelectedCell: -1
    property bool   _tileDragging: false
    property string _tileDragClass: ""
    property real   _tileDragX: 0
    property real   _tileDragY: 0
    property int    _tileDragHoverCell: -1

    // ── subprocess bridge ─────────────────────────────────────────────────────
    ExecBridge {
        id: bridge
        onFinished: function(verb, exitCode, stdout, stderr) {
            _dispatch(verb, exitCode, stdout, stderr)
        }
    }

    // ── shortcut reassignment question ────────────────────────────────────────
    // Own dialog instead of the KeySequenceItem built-in conflict dialog,
    // whose multi-action text is broken by a missing i18n argument in the
    // installed KQuickControlsPrivate ("%1(I18N_ARGUMENT_MISSING)").
    Controls.Dialog {
        id: conflictDialog
        modal: true
        title: qsTr("Shortcut already assigned")
        property var pending: null
        property string message: ""

        contentItem: Controls.Label {
            text: conflictDialog.message
            wrapMode: Text.Wrap
            padding: Kirigami.Units.largeSpacing
        }

        footer: Controls.DialogButtonBox {
            Controls.Button {
                text: qsTr("Reassign")
                highlighted: true
                onClicked: conflictDialog.accept()
            }
            Controls.Button {
                text: qsTr("Cancel")
                onClicked: conflictDialog.reject()
            }
        }

        onAccepted: {
            var p = pending
            pending = null
            if (p) {
                root._applyShortcut(p)
            }
        }
        onRejected: {
            pending = null
            root._revertShortcut()
        }
        onClosed: {
            var p = pending
            pending = null
            if (p) {
                root._revertShortcut()
            }
            // Defer until the close path has fully finished, otherwise a new
            // dialog opened here can be closed/reverted by the dying dialog.
            Qt.callLater(function() { root._processShortcutQueue() })
        }
    }

    // ── tile layout picker dialog ────────────────────────────────────────────
    Controls.Dialog {
        id: tileDialog
        modal: true
        title: root._tileEditIndex >= 0 ? qsTr("Edit tile layout") : qsTr("Add tile layout")
        width: Math.min(root.width - 24, 780)
        height: Math.min(root.height - 24, 600)
        x: Math.max(12, Math.round((root.width - width) / 2))
        y: Math.max(12, Math.round((root.height - height) / 2))
        closePolicy: Controls.Popup.CloseOnEscape

        onClosed: {
            root._tileDragging = false
            root._tileDragClass = ""
            root._tileDragHoverCell = -1
        }

        contentItem: ColumnLayout {
            spacing: Kirigami.Units.smallSpacing

            Controls.Label {
                text: qsTr("Choose a layout")
                font.bold: true
            }

            GridLayout {
                Layout.fillWidth: true
                columns: 3
                columnSpacing: Kirigami.Units.smallSpacing
                rowSpacing: Kirigami.Units.smallSpacing

                Repeater {
                    model: root.tileLayouts
                    delegate: Controls.Button {
                        id: layoutCard
                        property var layoutData: modelData
                        Layout.fillWidth: true
                        implicitHeight: 86
                        checkable: true
                        checked: root._tileDialogLayout === layoutCard.layoutData.id
                        onClicked: root.selectTileLayout(layoutCard.layoutData.id)
                        contentItem: ColumnLayout {
                            spacing: 2
                            Item {
                                id: cardPreview
                                Layout.fillWidth: true
                                Layout.preferredHeight: 52
                                Repeater {
                                    model: layoutCard.layoutData.cells
                                    delegate: Rectangle {
                                        x: modelData[0] * cardPreview.width + 2
                                        y: modelData[1] * cardPreview.height + 2
                                        width: Math.max(2, modelData[2] * cardPreview.width - 4)
                                        height: Math.max(2, modelData[3] * cardPreview.height - 4)
                                        radius: 2
                                        color: Kirigami.Theme.alternateBackgroundColor
                                        border.width: 1
                                        border.color: Kirigami.Theme.disabledTextColor
                                    }
                                }
                            }
                            Controls.Label {
                                Layout.fillWidth: true
                                text: layoutCard.layoutData.label
                                horizontalAlignment: Text.AlignHCenter
                                font.pointSize: 8
                                elide: Text.ElideRight
                            }
                        }
                    }
                }
            }

            Kirigami.Separator { Layout.fillWidth: true }

            RowLayout {
                Layout.fillWidth: true
                Layout.fillHeight: true
                spacing: Kirigami.Units.largeSpacing

                ColumnLayout {
                    Layout.preferredWidth: 190
                    Layout.fillHeight: true
                    spacing: Kirigami.Units.smallSpacing

                    Controls.Label {
                        text: qsTr("Windows (drag onto a cell)")
                        font.bold: true
                    }

                    Controls.Label {
                        Layout.fillWidth: true
                        visible: windowClassModel.count === 0
                        text: qsTr("No windows detected yet…")
                        color: Kirigami.Theme.disabledTextColor
                        wrapMode: Text.WordWrap
                    }

                    ListView {
                        id: windowClassList
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        clip: true
                        spacing: 2
                        model: windowClassModel
                        delegate: Rectangle {
                            id: classRow
                            property string cls: model.cls
                            width: windowClassList.width
                            height: 32
                            radius: 4
                            color: root._tileDragging && root._tileDragClass === classRow.cls
                                ? Kirigami.Theme.highlightColor
                                : Kirigami.Theme.alternateBackgroundColor
                            border.width: 1
                            border.color: Kirigami.Theme.disabledTextColor
                            Controls.Label {
                                anchors.fill: parent
                                anchors.leftMargin: 6
                                anchors.rightMargin: 6
                                verticalAlignment: Text.AlignVCenter
                                text: classRow.cls
                                elide: Text.ElideRight
                                font.family: "monospace"
                                color: root._tileDragging && root._tileDragClass === classRow.cls
                                    ? Kirigami.Theme.highlightedTextColor
                                    : Kirigami.Theme.textColor
                            }
                            MouseArea {
                                id: classDragArea
                                anchors.fill: parent
                                cursorShape: Qt.OpenHandCursor
                                preventStealing: true
                                onPressed: function(mouse) {
                                    var pt = mapToItem(layoutPreviewCanvas, mouse.x, mouse.y)
                                    root._tileDragClass = classRow.cls
                                    root._tileDragX = pt.x
                                    root._tileDragY = pt.y
                                    root._tileDragHoverCell = root.tileCellAt(pt.x, pt.y)
                                    root._tileDragging = true
                                }
                                onPositionChanged: function(mouse) {
                                    if (!root._tileDragging) return
                                    var pt = mapToItem(layoutPreviewCanvas, mouse.x, mouse.y)
                                    root._tileDragX = pt.x
                                    root._tileDragY = pt.y
                                    root._tileDragHoverCell = root.tileCellAt(pt.x, pt.y)
                                }
                                onReleased: function(mouse) {
                                    if (!root._tileDragging) return
                                    var pt = mapToItem(layoutPreviewCanvas, mouse.x, mouse.y)
                                    var cell = root.tileCellAt(pt.x, pt.y)
                                    if (cell >= 0) {
                                        root.setTileDialogClass(cell, root._tileDragClass)
                                        root.selectTileDialogCell(cell)
                                    }
                                    root._tileDragging = false
                                    root._tileDragClass = ""
                                    root._tileDragHoverCell = -1
                                }
                                onCanceled: {
                                    root._tileDragging = false
                                    root._tileDragClass = ""
                                    root._tileDragHoverCell = -1
                                }
                            }
                        }
                    }
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    spacing: Kirigami.Units.smallSpacing

                    Controls.Label {
                        text: root.tileLayoutById(root._tileDialogLayout).label
                        font.bold: true
                    }

                    Rectangle {
                        id: layoutPreviewFrame
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        color: Kirigami.Theme.backgroundColor
                        border.width: 1
                        border.color: Kirigami.Theme.disabledTextColor
                        radius: 6

                        Item {
                            id: layoutPreviewCanvas
                            anchors.fill: parent
                            anchors.margins: 6

                            Repeater {
                                model: root.tileLayoutCells(root._tileDialogLayout)
                                delegate: Rectangle {
                                    id: cellRect
                                    property var cell: modelData
                                    property int cellIndex: index
                                    x: cell[0] * layoutPreviewCanvas.width
                                    y: cell[1] * layoutPreviewCanvas.height
                                    width: Math.max(2, cell[2] * layoutPreviewCanvas.width - 2)
                                    height: Math.max(2, cell[3] * layoutPreviewCanvas.height - 2)
                                    radius: 4
                                    color: root._tileDragging && root._tileDragHoverCell === cellIndex
                                        ? Kirigami.Theme.highlightColor
                                        : (root._tileDialogSelectedCell === cellIndex
                                            ? Kirigami.Theme.alternateBackgroundColor
                                            : Kirigami.Theme.backgroundColor)
                                    border.width: root._tileDialogSelectedCell === cellIndex ? 2 : 1
                                    border.color: root._tileDialogSelectedCell === cellIndex
                                        ? Kirigami.Theme.focusColor
                                        : Kirigami.Theme.disabledTextColor
                                    Controls.Label {
                                        anchors.fill: parent
                                        anchors.margins: 4
                                        horizontalAlignment: Text.AlignHCenter
                                        verticalAlignment: Text.AlignVCenter
                                        text: (root._tileDialogClasses[cellRect.cellIndex] || "")
                                            || qsTr("Drop class")
                                        color: root._tileDialogClasses[cellRect.cellIndex]
                                            ? Kirigami.Theme.textColor
                                            : Kirigami.Theme.disabledTextColor
                                        elide: Text.ElideRight
                                        wrapMode: Text.WrapAnywhere
                                        font.family: "monospace"
                                        font.pointSize: 8
                                    }
                                    MouseArea {
                                        anchors.fill: parent
                                        onClicked: root.selectTileDialogCell(cellRect.cellIndex)
                                    }
                                }
                            }

                            Rectangle {
                                id: tileDragGhost
                                visible: root._tileDragging && root._tileDragClass !== ""
                                x: root._tileDragX - width / 2
                                y: root._tileDragY - height / 2
                                z: 100
                                width: Math.min(layoutPreviewCanvas.width, dragGhostLabel.implicitWidth + 12)
                                height: dragGhostLabel.implicitHeight + 6
                                radius: 4
                                color: Kirigami.Theme.highlightColor
                                border.width: 1
                                border.color: Kirigami.Theme.focusColor
                                Controls.Label {
                                    id: dragGhostLabel
                                    anchors.centerIn: parent
                                    text: root._tileDragClass
                                    color: Kirigami.Theme.highlightedTextColor
                                    font.family: "monospace"
                                    font.pointSize: 8
                                }
                            }
                        }
                    }

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Kirigami.Units.smallSpacing

                        Controls.Label {
                            text: root._tileDialogSelectedCell >= 0
                                ? qsTr("Cell %1:").arg(root._tileDialogSelectedCell + 1)
                                : qsTr("Select a cell or drag a class onto it")
                        }

                        Controls.ComboBox {
                            id: cellClassCombo
                            visible: root._tileDialogSelectedCell >= 0
                            Layout.fillWidth: true
                            editable: true
                            model: windowClassModel
                            textRole: "cls"
                            onActivated: function(comboIdx) {
                                var cls = windowClassModel.get(comboIdx).cls
                                root.setTileDialogClass(root._tileDialogSelectedCell, cls)
                            }
                            onAccepted: {
                                root.setTileDialogClass(root._tileDialogSelectedCell, editText)
                            }
                            onActiveFocusChanged: {
                                if (!activeFocus && root._tileDialogSelectedCell >= 0) {
                                    root.setTileDialogClass(root._tileDialogSelectedCell, editText)
                                }
                            }
                        }

                        Controls.ToolButton {
                            visible: root._tileDialogSelectedCell >= 0
                            icon.name: "edit-clear"
                            Controls.ToolTip.text: qsTr("Clear this cell")
                            Controls.ToolTip.visible: hovered
                            Controls.ToolTip.delay: 500
                            onClicked: root.setTileDialogClass(root._tileDialogSelectedCell, "")
                        }
                    }
                }
            }
        }

        footer: Controls.DialogButtonBox {
            Controls.Button {
                text: qsTr("Cancel")
                onClicked: tileDialog.reject()
            }
            Controls.Button {
                text: root._tileEditIndex >= 0 ? qsTr("Save") : qsTr("Add tile")
                highlighted: true
                onClicked: root.acceptTileDialog()
            }
        }
    }


    // ── lifecycle ─────────────────────────────────────────────────────────────
    Component.onCompleted: {
        bridge.run("load")
        bridge.run("check-tools")
        _loadingWindows = true
        bridge.run("list-windows")
    }

    // ── bridge dispatch ───────────────────────────────────────────────────────
    function _dispatch(verb, exitCode, stdout, stderr) {
        if      (verb === "load")          _onLoad(exitCode, stdout, stderr)
        else if (verb === "list-windows")  _onListWindows(exitCode, stdout, stderr)
        else if (verb === "check-tools")   _onCheckTools(exitCode, stdout)
        else if (verb === "save")          _onSave(exitCode, stderr)
        else if (verb === "reload-script") _onReload(exitCode, stderr)
        else if (verb === "shortcut-conflicts") _onShortcutConflicts(exitCode, stdout)
    }

    // ── shortcut conflict flow ────────────────────────────────────────────────
    // Ask config-helper.sh which other KGlobalAccel actions hold `seq`; apply
    // immediately when it is free, otherwise show our own reassignment dialog.
    // Targets are resolved when the request is processed (not snapshotted at
    // enqueue time), so a cancelled second edit cannot restore a stale value
    // and a row removal/index shift cannot redirect the edit to another row.
    function requestShortcut(target, seq) {
        _pendingShortcuts.push({ target: target, seq: seq })
        bridge.run("shortcut-conflicts", seq)
    }

    function _rowIndexOf(model, rowId) {
        for (var i = 0; i < model.count; i++) {
            if (model.get(i).rowId === rowId)
                return i
        }
        return -1
    }

    function _applyShortcut(pending) {
        var target = pending.target
        if (target.kind === "prop") {
            root[target.prop] = pending.seq
            root.dirty = true
        } else if (target.kind === "model") {
            var idx = _rowIndexOf(target.model, target.rowId)
            if (idx >= 0) {
                target.model.set(idx, { shortcut: pending.seq })
                root.dirty = true
            }
        }
        root.sequenceTick++
    }

    function _revertShortcut() {
        // Just force the KeySequenceItem to re-read the current model value.
        root.sequenceTick++
    }

    // Force KeySequenceItem bindings to re-read when sequenceTick changes.
    function displaySequence(value) {
        void sequenceTick
        return value
    }

    function _onShortcutConflicts(exitCode, stdout) {
        _shortcutResults.push({ exitCode: exitCode, stdout: stdout })
        _processShortcutQueue()
    }

    // Strictly serial: while the modal dialog awaits a decision no later
    // queued response is shifted, applied or allowed to overwrite pending.
    function _processShortcutQueue() {
        while (conflictDialog.pending === null
               && _shortcutResults.length > 0
               && _pendingShortcuts.length > 0) {
            var pending = _pendingShortcuts.shift()
            var result = _shortcutResults.shift()
            if (result.exitCode !== 0) {
                // Could not check: do not silently treat it as conflict-free.
                conflictDialog.message = qsTr("Could not check whether shortcut '%1' is already used by another action.\n\nAssign it anyway?")
                    .arg(pending.seq)
                conflictDialog.pending = pending
                conflictDialog.open()
                return
            }
            var list = []
            try {
                list = JSON.parse(result.stdout)
            } catch (e) {
                list = null
            }
            if (list === null) {
                conflictDialog.message = qsTr("Could not check whether shortcut '%1' is already used by another action.\n\nAssign it anyway?")
                    .arg(pending.seq)
                conflictDialog.pending = pending
                conflictDialog.open()
                return
            }
            if (list.length === 0) {
                root._applyShortcut(pending)
                continue
            }
            var lines = []
            for (var i = 0; i < list.length; i++) {
                lines.push(qsTr("Action '%1' of %2").arg(list[i].friendly).arg(list[i].component_friendly))
            }
            conflictDialog.message = qsTr("Shortcut '%1' is already assigned to the following actions:\n%2\n\nDo you want to reassign it?")
                .arg(pending.seq)
                .arg(lines.join("\n"))
            conflictDialog.pending = pending
            conflictDialog.open()
            return
        }
    }

    function _onLoad(exitCode, stdout, stderr) {
        if (exitCode !== 0) {
            _showStatus(qsTr("Failed to load config: %1").arg(stderr || "unknown error"), true)
            return
        }
        try {
            var data = JSON.parse(stdout)
            debugMode = data.debugMode || false
            repeatLastShortcut      = data.repeatLastShortcut      || "Meta+Shift+R"
            resizeHeightIncShortcut = data.resizeHeightIncShortcut || "Alt+Shift+Up"
            resizeHeightDecShortcut = data.resizeHeightDecShortcut || "Alt+Shift+Down"
            resizeWidthIncShortcut  = data.resizeWidthIncShortcut  || "Alt+Shift+Right"
            resizeWidthDecShortcut  = data.resizeWidthDecShortcut  || "Alt+Shift+Left"
            releaseTempSlotShortcut = data.releaseTempSlotShortcut || "Meta+Shift+X"
            listShortcutsShortcut   = data.listShortcutsShortcut   || "Meta+Shift+S"
            dockOffsetPx           = data.dockOffsetPx           !== undefined ? data.dockOffsetPx : 24
            minimizeDelayMs        = data.minimizeDelayMs        !== undefined ? data.minimizeDelayMs : 300
            dockLeftShortcut       = data.dockLeftShortcut       || "Ctrl+Shift+Left"
            dockRightShortcut      = data.dockRightShortcut      || "Ctrl+Shift+Right"
            dockReleaseAllShortcut = data.dockReleaseAllShortcut || "Ctrl+Shift+H"
            dockStyle            = data.dockStyle            || "Smooth"
            dockDurationMs       = data.dockDurationMs       !== undefined ? data.dockDurationMs : 250
            tempSlotAnimationStyle    = data.tempSlotAnimationStyle    || "Smooth"
            tempSlotAnimationDuration = data.tempSlotAnimationDuration !== undefined ? data.tempSlotAnimationDuration : 250
            regularSlotModel.clear()
            tempSlotModel.clear()
            var slots = data.slots || []
            for (var i = 0; i < slots.length; i++) {
                var s = slots[i]
                var isTemp = s.temporary === true
                var entry = {
                    rowId:         _nextRowUid++,
                    windowClass:   isTemp ? "" : (s.windowClass || ""),
                    shortcut:      s.shortcut      || "",
                    widthPercent:  s.widthPercent  !== undefined ? s.widthPercent  : 100,
                    heightPercent: s.heightPercent !== undefined ? s.heightPercent : 50,
                    screenTarget:  s.screenTarget  !== undefined ? s.screenTarget  : 0,
                    opacity:       s.opacity       !== undefined ? s.opacity       : 100,
                    allDesktops:   s.allDesktops   !== undefined ? s.allDesktops   : false,
                    autoHide:      s.autoHide      !== undefined ? s.autoHide      : false,
                    keepAbove:     s.keepAbove     !== undefined ? s.keepAbove     : true,
                    direction:     s.direction     || "top",
                    animationStyle: s.animationStyle || "Smooth",
                    animationDuration: s.animationDuration !== undefined ? s.animationDuration : 250
                }
                if (isTemp) tempSlotModel.append(entry)
                else regularSlotModel.append(entry)
            }
            tileModel.clear()
            var tiles = data.tiles || []
            for (var j = 0; j < tiles.length; j++) {
                var t = tiles[j]
                var rawClasses = (t.classes && typeof t.classes.length === "number")
                    ? t.classes
                    : [t.classLeft || "", t.classRight || ""]
                var layoutId = t.layout || ((t.orientation === "vertical") ? "rows2" : "cols2")
                layoutId = tileLayoutById(layoutId).id
                tileModel.append({
                    rowId:         _nextRowUid++,
                    layout:        layoutId,
                    classesJson:   JSON.stringify(normalizeTileClasses(layoutId, rawClasses)),
                    shortcut:      t.shortcut      || "",
                    splitPercent:  t.splitPercent  !== undefined ? t.splitPercent  : 50,
                    widthPercent:  t.widthPercent  !== undefined ? t.widthPercent  : 100,
                    heightPercent: t.heightPercent !== undefined ? t.heightPercent : 100,
                    screenTarget:  t.screenTarget  !== undefined ? t.screenTarget  : 0,
                    opacity:       t.opacity       !== undefined ? t.opacity       : 100,
                    allDesktops:   t.allDesktops   !== undefined ? t.allDesktops   : false,
                    autoHide:      t.autoHide      !== undefined ? t.autoHide      : false,
                    direction:     t.direction     || "top",
                    animationStyle: t.animationStyle || "Smooth",
                    animationDuration: t.animationDuration !== undefined ? t.animationDuration : 250
                })
            }
            dirty = false
        } catch (e) {
            _showStatus(qsTr("Failed to parse config JSON: %1").arg(String(e)), true)
        }
    }

    function _onListWindows(exitCode, stdout, stderr) {
        _loadingWindows = false
        windowClassModel.clear()
        if (exitCode !== 0 || stdout.length === 0) return
        var lines = stdout.split("\n")
        for (var i = 0; i < lines.length; i++) {
            var line = lines[i].trim()
            if (!line) continue
            var sep   = line.indexOf(" → ")  // " → "
            var cls   = sep >= 0 ? line.substring(0, sep).trim() : line
            var title = sep >= 0 ? line.substring(sep + 3).trim() : ""
            if (cls) windowClassModel.append({ cls: cls, title: title })
        }
        // Some KWin builds don't route script print() output to the user
        // journal (see config-helper.sh cmd_list_windows comment) — when
        // that happens the helper falls back to an OSD popup + Klipper
        // clipboard round-trip (restoring the previous clipboard contents
        // afterward), and flags it via this stderr marker.
        if (stderr && stderr.indexOf("FALLBACK_CLIPBOARD_OSD") >= 0) {
            _showStatus(
                qsTr("Window list detected via clipboard fallback (your clipboard was used briefly and restored)."),
                false
            )
        }
    }

    function _onCheckTools(exitCode, stdout) {
        if (exitCode !== 0) return  // check-tools always exits 0; non-zero is unexpected
        try {
            var tools   = JSON.parse(stdout)
            var missing = []
            for (var t in tools) {
                if (Object.prototype.hasOwnProperty.call(tools, t) && !tools[t]) {
                    missing.push(t)
                }
            }
            if (missing.length > 0) {
                capabilityBanner.text    = qsTr("Missing tools: %1 — some features may be unavailable.").arg(missing.join(", "))
                capabilityBanner.visible = true
            }
        } catch (e) {
            // Non-critical; ignore JSON parse errors from check-tools
        }
    }

    function _onSave(exitCode, stderr) {
        if (exitCode !== 0) {
            _saving = false
            _showStatus(qsTr("Save failed: %1").arg(stderr || "unknown error"), true)
            return
        }
        // Save succeeded — notify user to manually reload the script AND
        // the slide effect (its per-window animation styles won't update
        // otherwise — confirmed live, /KWin reconfigure alone isn't enough).
        _saving = false
        dirty = false
        _showStatus(
            qsTr("Config saved. To apply: System Settings → KWin Scripts → disable and re-enable \"Dropdown Any Window\", and Desktop Effects → disable and re-enable \"Dropdown Any — Slide\"."),
            false
        )
    }

    function _onReload(exitCode, stderr) {
        // No longer used — kept for compatibility with ExecBridge signal routing
        _saving = false
    }

    function _showStatus(msg, isError) {
        statusMessage.type    = isError ? Kirigami.MessageType.Error
                                        : Kirigami.MessageType.Positive
        statusMessage.text    = msg
        statusMessage.visible = true
    }

    // ── slot helpers ──────────────────────────────────────────────────────────
    function addSlot() {
        regularSlotModel.append({
            rowId: _nextRowUid++,
            windowClass: "", shortcut: "",
            widthPercent: 100, heightPercent: 50,
            screenTarget: 0, opacity: 100,
            allDesktops: false, autoHide: false, keepAbove: true,
            direction: "top", animationStyle: "Smooth", animationDuration: 250
        })
        dirty = true
    }

    function addSlotWithClass(cls) {
        regularSlotModel.append({
            rowId: _nextRowUid++,
            windowClass: cls, shortcut: "",
            widthPercent: 100, heightPercent: 50,
            screenTarget: 0, opacity: 100,
            allDesktops: false, autoHide: false, keepAbove: true,
            direction: "top", animationStyle: "Smooth", animationDuration: 250
        })
        dirty = true
    }

    function removeSlot(idx) {
        regularSlotModel.remove(idx)
        dirty = true
    }

    // ── temp slot helpers ────────────────────────────────────────────────────
    // Temp slot: no class — binds to whatever window is focused the first
    // time its shortcut is triggered, and frees itself when that app closes
    // (or via the global "Release active temp slot" shortcut).
    function addTempSlot() {
        tempSlotModel.append({
            rowId: _nextRowUid++,
            shortcut: "",
            widthPercent: 100, heightPercent: 50,
            screenTarget: 0, opacity: 100,
            allDesktops: false, autoHide: false, keepAbove: true,
            direction: "top", animationStyle: "Smooth", animationDuration: 250
        })
        dirty = true
    }

    function removeTempSlot(idx) {
        tempSlotModel.remove(idx)
        dirty = true
    }

    // Checked in both the Slots and Temporary slots tabs so a duplicate
    // shortcut is caught across both, not just within the same list.
    function isShortcutDuplicated(sc, ownModel, ownIdx) {
        if (!sc) return false
        for (var i = 0; i < regularSlotModel.count; i++) {
            if (ownModel === regularSlotModel && i === ownIdx) continue
            if (regularSlotModel.get(i).shortcut === sc) return true
        }
        for (var j = 0; j < tempSlotModel.count; j++) {
            if (ownModel === tempSlotModel && j === ownIdx) continue
            if (tempSlotModel.get(j).shortcut === sc) return true
        }
        return false
    }

    // ── tile layout helpers ──────────────────────────────────────────────────
    function tileLayoutById(id) {
        for (var i = 0; i < tileLayouts.length; i++) {
            if (tileLayouts[i].id === id)
                return tileLayouts[i]
        }
        // Preserve legacy vertical pairs when no known layout matches.
        return (id === "rows2") ? tileLayouts[3] : tileLayouts[1]
    }

    function tileLayoutCells(id) {
        return tileLayoutById(id).cells
    }

    function parseTileClasses(jsonText) {
        try {
            var parsed = JSON.parse(String(jsonText || "[]"))
            return (parsed && typeof parsed.length === "number") ? parsed : []
        } catch (e) {
            return []
        }
    }

    function normalizeTileClasses(id, classes) {
        var cells = tileLayoutCells(id)
        var arr = []
        if (classes && typeof classes.length === "number") {
            for (var j = 0; j < classes.length; j++)
                arr.push(classes[j])
        }
        var out = []
        for (var i = 0; i < cells.length; i++) {
            var value = (i < arr.length && arr[i] !== undefined && arr[i] !== null)
                ? String(arr[i]).trim() : ""
            out.push(value)
        }
        return out
    }

    function tileCellAt(x, y) {
        var cells = tileLayoutCells(_tileDialogLayout)
        var w = layoutPreviewCanvas.width
        var h = layoutPreviewCanvas.height
        if (w <= 0 || h <= 0)
            return -1
        for (var i = 0; i < cells.length; i++) {
            var c = cells[i]
            var cx = c[0] * w, cy = c[1] * h
            var cw = c[2] * w, ch = c[3] * h
            if (x >= cx && x <= cx + cw && y >= cy && y <= cy + ch)
                return i
        }
        return -1
    }

    function commitTileCellEditor() {
        if (_tileDialogSelectedCell < 0
                || typeof cellClassCombo === "undefined" || !cellClassCombo)
            return
        var text = String(cellClassCombo.editText || "").trim()
        if ((_tileDialogClasses[_tileDialogSelectedCell] || "") === text)
            return
        var arr = _tileDialogClasses.slice()
        arr[_tileDialogSelectedCell] = text
        _tileDialogClasses = arr
    }

    function selectTileDialogCell(idx) {
        if (idx !== _tileDialogSelectedCell)
            commitTileCellEditor()
        _tileDialogSelectedCell = idx
        if (typeof cellClassCombo !== "undefined" && cellClassCombo) {
            cellClassCombo.editText = idx >= 0 ? (_tileDialogClasses[idx] || "") : ""
        }
    }

    function setTileDialogClass(cell, cls) {
        if (cell < 0 || cell >= _tileDialogClasses.length)
            return
        var arr = _tileDialogClasses.slice()
        arr[cell] = String(cls || "").trim()
        _tileDialogClasses = arr
        if (_tileDialogSelectedCell === cell && typeof cellClassCombo !== "undefined" && cellClassCombo)
            cellClassCombo.editText = arr[cell]
    }

    function selectTileLayout(id) {
        commitTileCellEditor()
        var layoutId = tileLayoutById(id).id
        var arr = normalizeTileClasses(layoutId, _tileDialogClasses)
        _tileDialogLayout = layoutId
        _tileDialogClasses = arr
        selectTileDialogCell(-1)
    }

    function openTileDialog(idx) {
        _tileEditIndex = idx
        if (idx >= 0) {
            var t = tileModel.get(idx)
            var layoutId = (t && t.layout) ? tileLayoutById(t.layout).id : "cols2"
            _tileDialogLayout = layoutId
            _tileDialogClasses = normalizeTileClasses(
                layoutId, parseTileClasses(t ? t.classesJson : "[]"))
        } else {
            _tileDialogLayout = "cols2"
            _tileDialogClasses = normalizeTileClasses("cols2", [])
        }
        _tileDragging = false
        _tileDragClass = ""
        _tileDragHoverCell = -1
        _tileDialogSelectedCell = -1
        if (typeof cellClassCombo !== "undefined" && cellClassCombo)
            cellClassCombo.editText = ""
        tileDialog.open()
    }

    function addTileWithLayout(layoutId, classes) {
        var id = tileLayoutById(layoutId).id
        tileModel.append({
            rowId: _nextRowUid++,
            layout: id,
            classesJson: JSON.stringify(normalizeTileClasses(id, classes)),
            shortcut: "",
            splitPercent: 50, widthPercent: 100, heightPercent: 100,
            screenTarget: 0, opacity: 100,
            allDesktops: false, autoHide: false,
            direction: "top", animationStyle: "Smooth", animationDuration: 250
        })
        dirty = true
    }

    function editTile(idx, layoutId, classes) {
        var id = tileLayoutById(layoutId).id
        tileModel.set(idx, {
            layout: id,
            classesJson: JSON.stringify(normalizeTileClasses(id, classes))
        })
        dirty = true
    }

    function acceptTileDialog() {
        commitTileCellEditor()
        var layoutId = tileLayoutById(_tileDialogLayout).id
        var classes = normalizeTileClasses(layoutId, _tileDialogClasses)
        if (_tileEditIndex >= 0)
            editTile(_tileEditIndex, layoutId, classes)
        else
            addTileWithLayout(layoutId, classes)
        tileDialog.close()
    }

    function removeTile(idx) {
        tileModel.remove(idx)
        dirty = true
    }

    function _buildConfig() {
        var slots = []
        for (var i = 0; i < regularSlotModel.count; i++) {
            var s = regularSlotModel.get(i)
            slots.push({
                windowClass:   s.windowClass,
                shortcut:      s.shortcut,
                widthPercent:  s.widthPercent,
                heightPercent: s.heightPercent,
                screenTarget:  s.screenTarget,
                opacity:       s.opacity,
                allDesktops:   s.allDesktops,
                autoHide:      s.autoHide,
                keepAbove:     s.keepAbove,
                direction:     s.direction,
                animationStyle: s.animationStyle,
                animationDuration: s.animationDuration,
                temporary:     false
            })
        }
        for (var ti = 0; ti < tempSlotModel.count; ti++) {
            var ts = tempSlotModel.get(ti)
            slots.push({
                windowClass:   "",
                shortcut:      ts.shortcut,
                widthPercent:  ts.widthPercent,
                heightPercent: ts.heightPercent,
                screenTarget:  ts.screenTarget,
                opacity:       ts.opacity,
                allDesktops:   ts.allDesktops,
                autoHide:      ts.autoHide,
                keepAbove:     ts.keepAbove,
                direction:     ts.direction,
                animationStyle: ts.animationStyle,
                animationDuration: ts.animationDuration,
                temporary:     true
            })
        }
        var tiles = []
        for (var j = 0; j < tileModel.count; j++) {
            var t = tileModel.get(j)
            var layoutId = tileLayoutById(t.layout || "cols2").id
            tiles.push({
                layout:        layoutId,
                classes:       normalizeTileClasses(layoutId, parseTileClasses(t.classesJson)),
                shortcut:      t.shortcut,
                splitPercent:  t.splitPercent,
                widthPercent:  t.widthPercent,
                heightPercent: t.heightPercent,
                screenTarget:  t.screenTarget,
                opacity:       t.opacity,
                allDesktops:   t.allDesktops,
                autoHide:      t.autoHide,
                direction:     t.direction,
                animationStyle: t.animationStyle,
                animationDuration: t.animationDuration
            })
        }
        return JSON.stringify({
            slotCount: slots.length,
            debugMode: debugMode,
            slots:     slots,
            tileCount: tiles.length,
            tiles:     tiles,
            repeatLastShortcut:      repeatLastShortcut,
            resizeHeightIncShortcut: resizeHeightIncShortcut,
            resizeHeightDecShortcut: resizeHeightDecShortcut,
            resizeWidthIncShortcut:  resizeWidthIncShortcut,
            resizeWidthDecShortcut:  resizeWidthDecShortcut,
            releaseTempSlotShortcut: releaseTempSlotShortcut,
            listShortcutsShortcut:   listShortcutsShortcut,
            dockOffsetPx:          dockOffsetPx,
            minimizeDelayMs:       minimizeDelayMs,
            dockLeftShortcut:      dockLeftShortcut,
            dockRightShortcut:     dockRightShortcut,
            dockReleaseAllShortcut: dockReleaseAllShortcut,
            dockStyle:             dockStyle,
            dockDurationMs:        dockDurationMs,
            tempSlotAnimationStyle:    tempSlotAnimationStyle,
            tempSlotAnimationDuration: tempSlotAnimationDuration
        })
    }

    function applyConfig() {
        _saving = true
        statusMessage.visible = false
        bridge.run("save", _buildConfig())
    }

    // One row of the Global shortcuts grid: label + editable key sequence.
    component GlobalShortcutField: RowLayout {
        id: field
        property string label: ""
        property string prop: ""
        spacing: Kirigami.Units.smallSpacing

        Controls.Label {
            text: field.label
            Layout.preferredWidth: 190
        }

        KQuickControls.KeySequenceItem {
            Layout.preferredWidth: 130
            keySequence: root.displaySequence(root[field.prop])
            checkForConflictsAgainst: 0  // asked by requestShortcut
            onKeySequenceModified: {
                root.requestShortcut(
                    { kind: "prop", prop: field.prop },
                    keySequence.toString())
            }
        }
    }

    // ── UI ────────────────────────────────────────────────────────────────────
    Controls.ScrollView {
        id: scrollView
        anchors.fill: parent

        ColumnLayout {
            width:   scrollView.availableWidth
            spacing: Kirigami.Units.largeSpacing

            // ── Capability banner ─────────────────────────────────────────────
            Kirigami.InlineMessage {
                id: capabilityBanner
                Layout.fillWidth: true
                Layout.topMargin: Kirigami.Units.smallSpacing
                type: Kirigami.MessageType.Warning
                showCloseButton: true
                visible: false
            }

            // ── Status message (save/reload result) ───────────────────────────
            Kirigami.InlineMessage {
                id: statusMessage
                Layout.fillWidth: true
                showCloseButton: true
                visible: false
            }

            // ── Active windows ────────────────────────────────────────────────
            Kirigami.Card {
                Layout.fillWidth: true

                header: RowLayout {
                    Kirigami.Heading {
                        level: 3
                        padding: Kirigami.Units.smallSpacing
                        text: qsTr("Active windows")
                        Layout.fillWidth: true
                    }
                    Controls.ToolButton {
                        icon.name: "view-refresh"
                        enabled: !_loadingWindows
                        Controls.ToolTip.text: qsTr("Refresh window list")
                        Controls.ToolTip.visible: hovered
                        Controls.ToolTip.delay: 500
                        onClicked: {
                            _loadingWindows = true
                            bridge.run("list-windows")
                        }
                    }
                }

                contentItem: ColumnLayout {
                    spacing: 0

                    // Column header
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Kirigami.Units.smallSpacing
                        Controls.Label {
                            text: qsTr("Window class")
                            font.bold: true
                            Layout.preferredWidth: 200
                        }
                        Controls.Label {
                            text: qsTr("App title")
                            font.bold: true
                            Layout.fillWidth: true
                        }
                    }
                    Kirigami.Separator { Layout.fillWidth: true }

                    // One row per running window
                    Repeater {
                        model: windowClassModel
                        delegate: Column {
                            width: parent.width

                            Controls.ItemDelegate {
                                width: parent.width
                                contentItem: RowLayout {
                                    spacing: Kirigami.Units.smallSpacing
                                    Controls.Label {
                                        text: model.cls
                                        font.family: "monospace"
                                        Layout.preferredWidth: 200
                                        elide: Text.ElideRight
                                    }
                                    Controls.Label {
                                        text: model.title
                                        Layout.fillWidth: true
                                        elide: Text.ElideRight
                                        color: Kirigami.Theme.disabledTextColor
                                    }
                                }
                                hoverEnabled: true
                                Controls.ToolTip.visible: hovered
                                Controls.ToolTip.delay: 500
                                Controls.ToolTip.text: qsTr("Add \"%1\" as a new dropdown slot").arg(model.cls)
                                onClicked: {
                                    var cls = model.cls
                                    // Fill first empty slot, or create a new one
                                    for (var i = 0; i < regularSlotModel.count; i++) {
                                        if (regularSlotModel.get(i).windowClass === "") {
                                            regularSlotModel.set(i, { windowClass: cls })
                                            dirty = true
                                            return
                                        }
                                    }
                                    addSlotWithClass(cls)
                                }
                            }
                            Kirigami.Separator { width: parent.width }
                        }
                    }

                    // Busy indicator while list-windows is running (~1.2 s)
                    Controls.BusyIndicator {
                        Layout.alignment: Qt.AlignHCenter
                        running: _loadingWindows
                        visible: _loadingWindows
                        padding: Kirigami.Units.largeSpacing
                    }

                    // Empty placeholder
                    Controls.Label {
                        visible: windowClassModel.count === 0 && !_loadingWindows
                        Layout.fillWidth: true
                        text: qsTr("No windows detected yet…")
                        horizontalAlignment: Text.AlignHCenter
                        color: Kirigami.Theme.disabledTextColor
                        padding: Kirigami.Units.largeSpacing
                    }
                }
            }

            // ── Slots / Temporary slots / Tile pairs ────────────────────────────
            Kirigami.Card {
                Layout.fillWidth: true

                header: Controls.TabBar {
                    id: slotsTabBar
                    Controls.TabButton { text: qsTr("Slots") }
                    Controls.TabButton { text: qsTr("Temporary slots") }
                    Controls.TabButton { text: qsTr("Tile pairs") }
                    Controls.TabButton { text: qsTr("Dock") }
                }

                contentItem: StackLayout {
                    id: slotsStack
                    currentIndex: slotsTabBar.currentIndex
                    // StackLayout sized to its TALLEST page by default, so the
                    // card kept the height of the most populated tab (many slots
                    // -> tall card even on the Temporary slots tab with one
                    // row). Bind the height to the page being shown instead.
                    Layout.preferredHeight: currentItem ? currentItem.implicitHeight : 0

                    // ── Slots tab ────────────────────────────────────────────
                    ColumnLayout {
                    spacing: 0

                    // Column header
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Kirigami.Units.smallSpacing
                        Controls.Label { text: "#";                 font.bold: true; Layout.preferredWidth: 20 }
                        Controls.Label { text: qsTr("Window class"); font.bold: true; Layout.fillWidth: true }
                        Controls.Label { text: qsTr("Shortcut");     font.bold: true; Layout.preferredWidth: 140 }
                        Controls.Label { text: qsTr("Width %");      font.bold: true; Layout.preferredWidth: 75 }
                        Controls.Label { text: qsTr("Height %");     font.bold: true; Layout.preferredWidth: 75 }
                        Item { Layout.preferredWidth: 60 }
                    }
                    Kirigami.Separator { Layout.fillWidth: true }

                    Repeater {
                        model: regularSlotModel
                        delegate: Column {
                            id: slotRow
                            // index is a built-in Repeater property; bind slotIdx so
                            // nested functions always see the current position.
                            property int slotIdx: index
                            // savedClass holds the editable ComboBox text across
                            // model rebuilds (same pattern as kcm/ui/main.qml).
                            property string savedClass: ""
                            // Advanced fields (Screen, Opacity, Slides from, Style,
                            // Duration, All workspaces, Auto-hide) start collapsed —
                            // only App/Shortcut/Width/Height show by default.
                            property bool expanded: false
                            Component.onCompleted: savedClass = model.windowClass

                            width: parent.width

                            // Row 1: primary fields
                            RowLayout {
                                width: parent.width
                                spacing: Kirigami.Units.smallSpacing

                                Controls.Label {
                                    text: index + 1
                                    Layout.preferredWidth: 20
                                }

                                Controls.ComboBox {
                                    id: classCombo
                                    Layout.preferredWidth: 220
                                    editable: true
                                    model: windowClassModel
                                    textRole: "cls"

                                    // Restore savedClass on creation and after model changes;
                                    // do NOT bind editText to avoid Qt internal override.
                                    Component.onCompleted: editText = slotRow.savedClass
                                    Connections {
                                        target: windowClassModel
                                        function onCountChanged() {
                                            classCombo.editText = slotRow.savedClass
                                        }
                                    }

                                    // Two-line dropdown: class (monospace) + dimmed title
                                    delegate: Controls.ItemDelegate {
                                        width: classCombo.popup.width
                                        highlighted: classCombo.highlightedIndex === index
                                        contentItem: ColumnLayout {
                                            spacing: 1
                                            Controls.Label {
                                                text: model.cls
                                                font.family: "monospace"
                                                Layout.fillWidth: true
                                                elide: Text.ElideRight
                                            }
                                            Controls.Label {
                                                text: model.title
                                                color: Kirigami.Theme.disabledTextColor
                                                Layout.fillWidth: true
                                                visible: model.title !== ""
                                                elide: Text.ElideRight
                                            }
                                        }
                                    }

                                    // User picks from dropdown
                                    onActivated: function(comboIdx) {
                                        var cls = windowClassModel.get(comboIdx).cls
                                        slotRow.savedClass = cls
                                        editText = cls
                                        regularSlotModel.set(slotRow.slotIdx, { windowClass: cls })
                                        dirty = true
                                    }

                                    // User types manually → push on focus loss
                                    onActiveFocusChanged: {
                                        if (!activeFocus) {
                                            slotRow.savedClass = editText
                                            regularSlotModel.set(slotRow.slotIdx, { windowClass: editText })
                                            dirty = true
                                        }
                                    }
                                }

                                KQuickControls.KeySequenceItem {
                                    Layout.preferredWidth: 140
                                    keySequence: root.displaySequence(model.shortcut)
                                    checkForConflictsAgainst: 0  // asked by requestShortcut
                                    onKeySequenceModified: {
                                        root.requestShortcut(
                                            { kind: "model", model: regularSlotModel, rowId: model.rowId },
                                            keySequence.toString())
                                    }
                                }

                                Controls.SpinBox {
                                    Layout.preferredWidth: 75
                                    from: 10; to: 100; stepSize: 5
                                    value: model.widthPercent
                                    textFromValue: function(v) { return v + " %" }
                                    onValueModified: {
                                        regularSlotModel.set(slotRow.slotIdx, { widthPercent: value })
                                        dirty = true
                                    }
                                }

                                Controls.SpinBox {
                                    Layout.preferredWidth: 75
                                    from: 10; to: 100; stepSize: 5
                                    value: model.heightPercent
                                    textFromValue: function(v) { return v + " %" }
                                    onValueModified: {
                                        regularSlotModel.set(slotRow.slotIdx, { heightPercent: value })
                                        dirty = true
                                    }
                                }

                                Controls.ToolButton {
                                    Layout.preferredWidth: 30
                                    icon.name: slotRow.expanded ? "arrow-up" : "arrow-down"
                                    Controls.ToolTip.text: slotRow.expanded ? qsTr("Hide advanced options") : qsTr("Show advanced options")
                                    Controls.ToolTip.visible: hovered
                                    Controls.ToolTip.delay: 500
                                    onClicked: slotRow.expanded = !slotRow.expanded
                                }

                                Controls.ToolButton {
                                    Layout.preferredWidth: 30
                                    icon.name: "list-remove"
                                    Controls.ToolTip.text: qsTr("Remove this slot")
                                    Controls.ToolTip.visible: hovered
                                    Controls.ToolTip.delay: 500
                                    onClicked: removeSlot(slotRow.slotIdx)
                                }
                            }

                            // Advanced fields — collapsed by default. Flow (not
                            // RowLayout) so groups wrap onto new lines instead
                            // of overflowing when the plasmoid is narrow; each
                            // label+control pair is its own RowLayout so a wrap
                            // never separates a label from its control.
                            Flow {
                                width: parent.width
                                spacing: Kirigami.Units.smallSpacing
                                visible: slotRow.expanded

                                RowLayout {
                                    spacing: Kirigami.Units.smallSpacing
                                    Controls.Label { text: qsTr("Screen"); Layout.alignment: Qt.AlignVCenter }
                                    Controls.ComboBox {
                                        Layout.preferredWidth: 120
                                        model: screenNames
                                        currentIndex: regularSlotModel.get(slotRow.slotIdx)
                                                               ? regularSlotModel.get(slotRow.slotIdx).screenTarget || 0
                                                               : 0
                                        onActivated: function(idx) {
                                            regularSlotModel.set(slotRow.slotIdx, { screenTarget: idx })
                                            dirty = true
                                        }
                                    }
                                }

                                RowLayout {
                                    spacing: Kirigami.Units.smallSpacing
                                    Controls.Label { text: qsTr("Opacity"); Layout.alignment: Qt.AlignVCenter }
                                    Controls.SpinBox {
                                        Layout.preferredWidth: 90
                                        from: 0; to: 100; stepSize: 5
                                        value: model.opacity
                                        textFromValue: function(v) { return v + " %" }
                                        onValueModified: {
                                            regularSlotModel.set(slotRow.slotIdx, { opacity: value })
                                            dirty = true
                                        }
                                    }
                                }

                                RowLayout {
                                    spacing: Kirigami.Units.smallSpacing
                                    Controls.Label { text: qsTr("Slides from"); Layout.alignment: Qt.AlignVCenter }
                                    Controls.ComboBox {
                                        Layout.preferredWidth: 100
                                        model: root.directionLabels
                                        currentIndex: {
                                            var row = regularSlotModel.get(slotRow.slotIdx)
                                            var idx = root.directionValues.indexOf(row ? (row.direction || "top") : "top")
                                            return idx >= 0 ? idx : 0
                                        }
                                        onActivated: function(idx) {
                                            regularSlotModel.set(slotRow.slotIdx, { direction: root.directionValues[idx] })
                                            dirty = true
                                        }
                                    }
                                }

                                RowLayout {
                                    spacing: Kirigami.Units.smallSpacing
                                    Controls.Label { text: qsTr("Style"); Layout.alignment: Qt.AlignVCenter }
                                    Controls.ComboBox {
                                        Layout.preferredWidth: 100
                                        model: root.styleLabels
                                        currentIndex: {
                                            var row = regularSlotModel.get(slotRow.slotIdx)
                                            var idx = root.styleValues.indexOf(row ? (row.animationStyle || "Smooth") : "Smooth")
                                            return idx >= 0 ? idx : 0
                                        }
                                        onActivated: function(idx) {
                                            regularSlotModel.set(slotRow.slotIdx, { animationStyle: root.styleValues[idx] })
                                            dirty = true
                                        }
                                    }
                                }

                                RowLayout {
                                    spacing: Kirigami.Units.smallSpacing
                                    Controls.Label { text: qsTr("Duration"); Layout.alignment: Qt.AlignVCenter }
                                    Controls.SpinBox {
                                        Layout.preferredWidth: 110
                                        from: 0; to: 9999; stepSize: 10
                                        value: model.animationDuration !== undefined ? model.animationDuration : 250
                                        textFromValue: function(v) { return v + " ms" }
                                        onValueModified: {
                                            regularSlotModel.set(slotRow.slotIdx, { animationDuration: value })
                                            dirty = true
                                        }
                                    }
                                }

                                Controls.CheckBox {
                                    text: qsTr("All workspaces")
                                    checked: model.allDesktops
                                    onToggled: {
                                        regularSlotModel.set(slotRow.slotIdx, { allDesktops: checked })
                                        dirty = true
                                    }
                                }

                                Controls.CheckBox {
                                    text: qsTr("Auto-hide on focus loss")
                                    checked: model.autoHide
                                    onToggled: {
                                        regularSlotModel.set(slotRow.slotIdx, { autoHide: checked })
                                        dirty = true
                                    }
                                }

                                Controls.CheckBox {
                                    text: qsTr("Keep above other windows")
                                    checked: model.keepAbove !== false
                                    Controls.ToolTip.text: qsTr("When focus moves to another app: checked keeps this dropdown floating on top; unchecked lets it fall behind like a normal window. Only matters while it's shown and auto-hide isn't hiding it.")
                                    Controls.ToolTip.visible: hovered
                                    Controls.ToolTip.delay: 500
                                    onToggled: {
                                        regularSlotModel.set(slotRow.slotIdx, { keepAbove: checked })
                                        dirty = true
                                    }
                                }
                            }

                            // Duplicate shortcut warning (checked against both
                            // Slots and Temporary slots — see isShortcutDuplicated)
                            Kirigami.InlineMessage {
                                width: parent.width
                                type: Kirigami.MessageType.Warning
                                text: qsTr("This shortcut is already assigned to another slot.")
                                visible: root.isShortcutDuplicated(model.shortcut, regularSlotModel, slotRow.slotIdx)
                            }

                            Kirigami.Separator { width: parent.width }
                        }
                    }

                    // Empty placeholder
                    Controls.Label {
                        visible: regularSlotModel.count === 0
                        Layout.fillWidth: true
                        text: qsTr("No slots configured yet — click an active window above or use the Add button below.")
                        horizontalAlignment: Text.AlignHCenter
                        color: Kirigami.Theme.disabledTextColor
                        padding: Kirigami.Units.largeSpacing
                        wrapMode: Text.WordWrap
                    }

                    // Add slot button
                    Controls.Button {
                        Layout.alignment: Qt.AlignHCenter
                        Layout.topMargin: Kirigami.Units.smallSpacing
                        Layout.bottomMargin: Kirigami.Units.smallSpacing
                        icon.name: "list-add"
                        text: qsTr("Add slot")
                        onClicked: addSlot()
                    }
                    } // end Slots tab

                    // ── Temporary slots tab ─────────────────────────────────────
                    ColumnLayout {
                    spacing: 0

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Kirigami.Units.smallSpacing
                        Controls.Label { text: "#";              font.bold: true; Layout.preferredWidth: 20 }
                        Controls.Label { text: qsTr("App");      font.bold: true; Layout.fillWidth: true }
                        Controls.Label { text: qsTr("Shortcut"); font.bold: true; Layout.preferredWidth: 140 }
                        Controls.Label { text: qsTr("Width %");  font.bold: true; Layout.preferredWidth: 75 }
                        Controls.Label { text: qsTr("Height %"); font.bold: true; Layout.preferredWidth: 75 }
                        Item { Layout.preferredWidth: 60 }
                    }
                    Kirigami.Separator { Layout.fillWidth: true }

                    Repeater {
                        model: tempSlotModel
                        delegate: Column {
                            id: tempSlotRow
                            property int slotIdx: index
                            // Advanced fields start collapsed — only Shortcut/
                            // Width/Height show by default.
                            property bool expanded: false

                            width: parent.width

                            RowLayout {
                                width: parent.width
                                spacing: Kirigami.Units.smallSpacing

                                Controls.Label {
                                    text: index + 1
                                    Layout.preferredWidth: 20
                                }

                                Controls.Label {
                                    Layout.fillWidth: true
                                    text: qsTr("(binds to focused app)")
                                    color: Kirigami.Theme.disabledTextColor
                                    font.italic: true
                                }

                                KQuickControls.KeySequenceItem {
                                    Layout.preferredWidth: 140
                                    keySequence: root.displaySequence(model.shortcut)
                                    checkForConflictsAgainst: 0  // asked by requestShortcut
                                    onKeySequenceModified: {
                                        root.requestShortcut(
                                            { kind: "model", model: tempSlotModel, rowId: model.rowId },
                                            keySequence.toString())
                                    }
                                }

                                Controls.SpinBox {
                                    Layout.preferredWidth: 75
                                    from: 10; to: 100; stepSize: 5
                                    value: model.widthPercent
                                    textFromValue: function(v) { return v + " %" }
                                    onValueModified: {
                                        tempSlotModel.set(tempSlotRow.slotIdx, { widthPercent: value })
                                        dirty = true
                                    }
                                }

                                Controls.SpinBox {
                                    Layout.preferredWidth: 75
                                    from: 10; to: 100; stepSize: 5
                                    value: model.heightPercent
                                    textFromValue: function(v) { return v + " %" }
                                    onValueModified: {
                                        tempSlotModel.set(tempSlotRow.slotIdx, { heightPercent: value })
                                        dirty = true
                                    }
                                }

                                Controls.ToolButton {
                                    Layout.preferredWidth: 30
                                    icon.name: tempSlotRow.expanded ? "arrow-up" : "arrow-down"
                                    Controls.ToolTip.text: tempSlotRow.expanded ? qsTr("Hide advanced options") : qsTr("Show advanced options")
                                    Controls.ToolTip.visible: hovered
                                    Controls.ToolTip.delay: 500
                                    onClicked: tempSlotRow.expanded = !tempSlotRow.expanded
                                }

                                Controls.ToolButton {
                                    Layout.preferredWidth: 30
                                    icon.name: "list-remove"
                                    Controls.ToolTip.text: qsTr("Remove this slot")
                                    Controls.ToolTip.visible: hovered
                                    Controls.ToolTip.delay: 500
                                    onClicked: removeTempSlot(tempSlotRow.slotIdx)
                                }
                            }

                            // Advanced fields — collapsed by default (Flow wraps
                            // instead of overflowing on a narrow plasmoid, see
                            // the matching comment in the Slots tab above).
                            Flow {
                                width: parent.width
                                spacing: Kirigami.Units.smallSpacing
                                visible: tempSlotRow.expanded

                                RowLayout {
                                    spacing: Kirigami.Units.smallSpacing
                                    Controls.Label { text: qsTr("Screen"); Layout.alignment: Qt.AlignVCenter }
                                    Controls.ComboBox {
                                        Layout.preferredWidth: 120
                                        model: screenNames
                                        currentIndex: tempSlotModel.get(tempSlotRow.slotIdx)
                                                               ? tempSlotModel.get(tempSlotRow.slotIdx).screenTarget || 0
                                                               : 0
                                        onActivated: function(idx) {
                                            tempSlotModel.set(tempSlotRow.slotIdx, { screenTarget: idx })
                                            dirty = true
                                        }
                                    }
                                }

                                RowLayout {
                                    spacing: Kirigami.Units.smallSpacing
                                    Controls.Label { text: qsTr("Opacity"); Layout.alignment: Qt.AlignVCenter }
                                    Controls.SpinBox {
                                        Layout.preferredWidth: 90
                                        from: 0; to: 100; stepSize: 5
                                        value: model.opacity
                                        textFromValue: function(v) { return v + " %" }
                                        onValueModified: {
                                            tempSlotModel.set(tempSlotRow.slotIdx, { opacity: value })
                                            dirty = true
                                        }
                                    }
                                }

                                RowLayout {
                                    spacing: Kirigami.Units.smallSpacing
                                    Controls.Label { text: qsTr("Slides from"); Layout.alignment: Qt.AlignVCenter }
                                    Controls.ComboBox {
                                        Layout.preferredWidth: 100
                                        model: root.directionLabels
                                        currentIndex: {
                                            var row = tempSlotModel.get(tempSlotRow.slotIdx)
                                            var idx = root.directionValues.indexOf(row ? (row.direction || "top") : "top")
                                            return idx >= 0 ? idx : 0
                                        }
                                        onActivated: function(idx) {
                                            tempSlotModel.set(tempSlotRow.slotIdx, { direction: root.directionValues[idx] })
                                            dirty = true
                                        }
                                    }
                                }

                                RowLayout {
                                    spacing: Kirigami.Units.smallSpacing
                                    Controls.Label { text: qsTr("Style"); Layout.alignment: Qt.AlignVCenter }
                                    Controls.ComboBox {
                                        Layout.preferredWidth: 100
                                        model: root.styleLabels
                                        currentIndex: {
                                            var row = tempSlotModel.get(tempSlotRow.slotIdx)
                                            var idx = root.styleValues.indexOf(row ? (row.animationStyle || "Smooth") : "Smooth")
                                            return idx >= 0 ? idx : 0
                                        }
                                        onActivated: function(idx) {
                                            tempSlotModel.set(tempSlotRow.slotIdx, { animationStyle: root.styleValues[idx] })
                                            dirty = true
                                        }
                                    }
                                }

                                RowLayout {
                                    spacing: Kirigami.Units.smallSpacing
                                    Controls.Label { text: qsTr("Duration"); Layout.alignment: Qt.AlignVCenter }
                                    Controls.SpinBox {
                                        Layout.preferredWidth: 110
                                        from: 0; to: 9999; stepSize: 10
                                        value: model.animationDuration !== undefined ? model.animationDuration : 250
                                        textFromValue: function(v) { return v + " ms" }
                                        onValueModified: {
                                            tempSlotModel.set(tempSlotRow.slotIdx, { animationDuration: value })
                                            dirty = true
                                        }
                                    }
                                }

                                Controls.CheckBox {
                                    text: qsTr("All workspaces")
                                    checked: model.allDesktops
                                    onToggled: {
                                        tempSlotModel.set(tempSlotRow.slotIdx, { allDesktops: checked })
                                        dirty = true
                                    }
                                }

                                Controls.CheckBox {
                                    text: qsTr("Auto-hide on focus loss")
                                    checked: model.autoHide
                                    onToggled: {
                                        tempSlotModel.set(tempSlotRow.slotIdx, { autoHide: checked })
                                        dirty = true
                                    }
                                }

                                Controls.CheckBox {
                                    text: qsTr("Keep above other windows")
                                    checked: model.keepAbove !== false
                                    Controls.ToolTip.text: qsTr("When focus moves to another app: checked keeps this dropdown floating on top; unchecked lets it fall behind like a normal window. Only matters while it's shown and auto-hide isn't hiding it.")
                                    Controls.ToolTip.visible: hovered
                                    Controls.ToolTip.delay: 500
                                    onToggled: {
                                        tempSlotModel.set(tempSlotRow.slotIdx, { keepAbove: checked })
                                        dirty = true
                                    }
                                }
                            }

                            Kirigami.InlineMessage {
                                width: parent.width
                                type: Kirigami.MessageType.Warning
                                text: qsTr("This shortcut is already assigned to another slot.")
                                visible: root.isShortcutDuplicated(model.shortcut, tempSlotModel, tempSlotRow.slotIdx)
                            }

                            Kirigami.Separator { width: parent.width }
                        }
                    }

                    Controls.Label {
                        visible: tempSlotModel.count === 0
                        Layout.fillWidth: true
                        text: qsTr("No temporary slots configured yet — click Add temporary slot below.")
                        horizontalAlignment: Text.AlignHCenter
                        color: Kirigami.Theme.disabledTextColor
                        padding: Kirigami.Units.largeSpacing
                        wrapMode: Text.WordWrap
                    }

                    Controls.Button {
                        Layout.alignment: Qt.AlignHCenter
                        Layout.topMargin: Kirigami.Units.smallSpacing
                        Layout.bottomMargin: Kirigami.Units.smallSpacing
                        icon.name: "list-add"
                        text: qsTr("Add temporary slot")
                        Controls.ToolTip.text: qsTr("No fixed app — binds to whichever window is focused when its shortcut is first triggered, and frees itself once that app closes.")
                        Controls.ToolTip.visible: hovered
                        Controls.ToolTip.delay: 500
                        onClicked: addTempSlot()
                    }

                    Kirigami.Separator { Layout.fillWidth: true; Layout.topMargin: Kirigami.Units.smallSpacing }

                    // Shared fallback animation — the slide effect can't look
                    // up a per-slot style/duration for temp slots (class
                    // unknown ahead of time), see
                    // effect/contents/code/main.js header comment.
                    RowLayout {
                        Layout.fillWidth: true
                        Layout.topMargin: Kirigami.Units.smallSpacing
                        Layout.bottomMargin: Kirigami.Units.smallSpacing
                        spacing: Kirigami.Units.smallSpacing

                        Controls.Label {
                            text: qsTr("Shared animation style/duration (their app isn't known in advance):")
                            Layout.fillWidth: true
                            wrapMode: Text.WordWrap
                        }

                        Controls.ComboBox {
                            Layout.preferredWidth: 100
                            model: root.styleLabels
                            currentIndex: {
                                var idx = root.styleValues.indexOf(root.tempSlotAnimationStyle)
                                return idx >= 0 ? idx : 0
                            }
                            onActivated: function(idx) {
                                root.tempSlotAnimationStyle = root.styleValues[idx]
                                dirty = true
                            }
                        }

                        Controls.SpinBox {
                            Layout.preferredWidth: 110
                            from: 0; to: 9999; stepSize: 10
                            value: root.tempSlotAnimationDuration
                            textFromValue: function(v) { return v + " ms" }
                            onValueModified: {
                                root.tempSlotAnimationDuration = value
                                dirty = true
                            }
                        }
                    }
                    } // end Temporary slots tab

                    // ── Tile pairs tab ───────────────────────────────────────────
                    ColumnLayout {
                    spacing: 0

                    // Column header
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Kirigami.Units.smallSpacing
                        Controls.Label { text: "#";         font.bold: true; Layout.preferredWidth: 20 }
                        Controls.Label { text: qsTr("Layout");   font.bold: true; Layout.fillWidth: true }
                        Controls.Label { text: qsTr("Shortcut"); font.bold: true; Layout.preferredWidth: 140 }
                        Item { Layout.preferredWidth: 30 }
                    }
                    Kirigami.Separator { Layout.fillWidth: true }

                    Repeater {
                        model: tileModel
                        delegate: Column {
                            id: tileRow
                            property int tileIdx: index
                            property string layoutId: model.layout || "cols2"
                            property var rowClasses: normalizeTileClasses(
                                model.layout || "cols2", parseTileClasses(model.classesJson))

                            width: parent.width

                            // Row 1: layout preview + edit + shortcut + remove
                            RowLayout {
                                width: parent.width
                                spacing: Kirigami.Units.smallSpacing

                                Controls.Label {
                                    text: index + 1
                                    Layout.preferredWidth: 20
                                }

                                Item {
                                    id: tilePreview
                                    Layout.preferredWidth: 190
                                    Layout.preferredHeight: 64

                                    Rectangle {
                                        anchors.fill: parent
                                        color: "transparent"
                                        border.width: 1
                                        border.color: Kirigami.Theme.disabledTextColor
                                        radius: 4

                                        Repeater {
                                            model: root.tileLayoutCells(tileRow.layoutId)
                                            delegate: Rectangle {
                                                x: modelData[0] * tilePreview.width + 3
                                                y: modelData[1] * tilePreview.height + 3
                                                width: Math.max(2, modelData[2] * tilePreview.width - 6)
                                                height: Math.max(2, modelData[3] * tilePreview.height - 6)
                                                radius: 2
                                                color: Kirigami.Theme.alternateBackgroundColor
                                                border.width: 1
                                                border.color: Kirigami.Theme.disabledTextColor
                                                Controls.Label {
                                                    anchors.fill: parent
                                                    anchors.margins: 2
                                                    horizontalAlignment: Text.AlignHCenter
                                                    verticalAlignment: Text.AlignVCenter
                                                    text: tileRow.rowClasses[index] || ""
                                                    color: Kirigami.Theme.textColor
                                                    elide: Text.ElideRight
                                                    font.family: "monospace"
                                                    font.pointSize: 7
                                                }
                                            }
                                        }
                                    }

                                    MouseArea {
                                        anchors.fill: parent
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: root.openTileDialog(tileRow.tileIdx)
                                    }
                                }

                                Controls.Button {
                                    text: qsTr("Edit layout")
                                    icon.name: "document-edit"
                                    onClicked: root.openTileDialog(tileRow.tileIdx)
                                }

                                Item { Layout.fillWidth: true }

                                KQuickControls.KeySequenceItem {
                                    Layout.preferredWidth: 140
                                    keySequence: root.displaySequence(model.shortcut)
                                    checkForConflictsAgainst: 0  // asked by requestShortcut
                                    onKeySequenceModified: {
                                        root.requestShortcut(
                                            { kind: "model", model: tileModel, rowId: model.rowId },
                                            keySequence.toString())
                                    }
                                }

                                Controls.ToolButton {
                                    Layout.preferredWidth: 30
                                    icon.name: "list-remove"
                                    Controls.ToolTip.text: qsTr("Remove this tile layout")
                                    Controls.ToolTip.visible: hovered
                                    Controls.ToolTip.delay: 500
                                    onClicked: removeTile(tileRow.tileIdx)
                                }
                            }

                            // Row 2: geometry fields
                            RowLayout {
                                width: parent.width
                                spacing: Kirigami.Units.smallSpacing

                                Item { Layout.preferredWidth: 20 }

                                Controls.Label {
                                    visible: tileRow.layoutId === "cols2" || tileRow.layoutId === "rows2"
                                    text: qsTr("Split")
                                    Layout.alignment: Qt.AlignVCenter
                                }

                                Controls.SpinBox {
                                    visible: tileRow.layoutId === "cols2" || tileRow.layoutId === "rows2"
                                    Layout.preferredWidth: 90
                                    from: 10; to: 90; stepSize: 5
                                    value: model.splitPercent
                                    textFromValue: function(v) { return v + " % / " + (100 - v) + " %" }
                                    onValueModified: {
                                        tileModel.set(tileRow.tileIdx, { splitPercent: value })
                                        dirty = true
                                    }
                                }

                                Controls.Label {
                                    text: qsTr("Width")
                                    Layout.alignment: Qt.AlignVCenter
                                }

                                Controls.SpinBox {
                                    Layout.preferredWidth: 75
                                    from: 10; to: 100; stepSize: 5
                                    value: model.widthPercent
                                    textFromValue: function(v) { return v + " %" }
                                    onValueModified: {
                                        tileModel.set(tileRow.tileIdx, { widthPercent: value })
                                        dirty = true
                                    }
                                }

                                Controls.Label {
                                    text: qsTr("Height")
                                    Layout.alignment: Qt.AlignVCenter
                                }

                                Controls.SpinBox {
                                    Layout.preferredWidth: 75
                                    from: 10; to: 100; stepSize: 5
                                    value: model.heightPercent
                                    textFromValue: function(v) { return v + " %" }
                                    onValueModified: {
                                        tileModel.set(tileRow.tileIdx, { heightPercent: value })
                                        dirty = true
                                    }
                                }

                                Controls.ComboBox {
                                    Layout.preferredWidth: 120
                                    model: screenNames
                                    currentIndex: tileModel.get(tileRow.tileIdx)
                                                           ? tileModel.get(tileRow.tileIdx).screenTarget || 0
                                                           : 0
                                    onActivated: function(idx) {
                                        tileModel.set(tileRow.tileIdx, { screenTarget: idx })
                                        dirty = true
                                    }
                                }

                                Controls.ComboBox {
                                    Layout.preferredWidth: 100
                                    model: root.directionLabels
                                    currentIndex: {
                                        var row = tileModel.get(tileRow.tileIdx)
                                        var idx = root.directionValues.indexOf(row ? (row.direction || "top") : "top")
                                        return idx >= 0 ? idx : 0
                                    }
                                    onActivated: function(idx) {
                                        tileModel.set(tileRow.tileIdx, { direction: root.directionValues[idx] })
                                        dirty = true
                                    }
                                }

                                Controls.ComboBox {
                                    Layout.preferredWidth: 100
                                    model: root.styleLabels
                                    currentIndex: {
                                        var row = tileModel.get(tileRow.tileIdx)
                                        var idx = root.styleValues.indexOf(row ? (row.animationStyle || "Smooth") : "Smooth")
                                        return idx >= 0 ? idx : 0
                                    }
                                    onActivated: function(idx) {
                                        tileModel.set(tileRow.tileIdx, { animationStyle: root.styleValues[idx] })
                                        dirty = true
                                    }
                                }

                                Controls.SpinBox {
                                    Layout.preferredWidth: 110
                                    from: 0; to: 9999; stepSize: 10
                                    value: model.animationDuration !== undefined ? model.animationDuration : 250
                                    textFromValue: function(v) { return v + " ms" }
                                    onValueModified: {
                                        tileModel.set(tileRow.tileIdx, { animationDuration: value })
                                        dirty = true
                                    }
                                }

                                Item { Layout.fillWidth: true }
                            }

                            // Row 3: opacity + toggles
                            RowLayout {
                                width: parent.width
                                spacing: Kirigami.Units.smallSpacing

                                Item { Layout.preferredWidth: 20 }

                                Controls.Label {
                                    text: qsTr("Opacity")
                                    Layout.alignment: Qt.AlignVCenter
                                }

                                Controls.SpinBox {
                                    Layout.preferredWidth: 90
                                    from: 0; to: 100; stepSize: 5
                                    value: model.opacity
                                    textFromValue: function(v) { return v + " %" }
                                    onValueModified: {
                                        tileModel.set(tileRow.tileIdx, { opacity: value })
                                        dirty = true
                                    }
                                }

                                Controls.CheckBox {
                                    text: qsTr("All workspaces")
                                    checked: model.allDesktops
                                    onToggled: {
                                        tileModel.set(tileRow.tileIdx, { allDesktops: checked })
                                        dirty = true
                                    }
                                }

                                Controls.CheckBox {
                                    text: qsTr("Auto-hide on focus loss")
                                    checked: model.autoHide
                                    onToggled: {
                                        tileModel.set(tileRow.tileIdx, { autoHide: checked })
                                        dirty = true
                                    }
                                }

                                Item { Layout.fillWidth: true }
                            }

                            Kirigami.Separator { width: parent.width }
                        }
                    }

                    // Empty placeholder
                    Controls.Label {
                        visible: tileModel.count === 0
                        Layout.fillWidth: true
                        text: qsTr("No tile layouts configured — click Add tile layout to pick a layout and drag apps into its cells.")
                        horizontalAlignment: Text.AlignHCenter
                        color: Kirigami.Theme.disabledTextColor
                        padding: Kirigami.Units.largeSpacing
                        wrapMode: Text.WordWrap
                    }

                    // Add tile button
                    Controls.Button {
                        Layout.alignment: Qt.AlignHCenter
                        Layout.topMargin: Kirigami.Units.smallSpacing
                        Layout.bottomMargin: Kirigami.Units.smallSpacing
                        icon.name: "list-add"
                        text: qsTr("Add tile layout")
                        onClicked: root.openTileDialog(-1)
                    }
                    } // end Tile pairs tab
                    ColumnLayout {
                        spacing: 0
                        id: dockTabPage
                    // ── Dock ─────────────────────────────────────────────────────────
                    // Global offset for the dock feature: any focused window is parked
                    // at its own screen's left/right edge with a dockOffsetPx sliver
                    // visible. Applies on script reload, which save triggers.
                    Kirigami.Card {
                        Layout.fillWidth: true
    
                        header: Kirigami.Heading {
                            level: 3
                            padding: Kirigami.Units.smallSpacing
                            text: qsTr("Dock")
                        }
    
                        contentItem: ColumnLayout {
                            spacing: Kirigami.Units.smallSpacing
    
                            RowLayout {
                                Layout.fillWidth: true
                                spacing: Kirigami.Units.smallSpacing
    
                                Controls.Label {
                                    text: qsTr("Visible sliver width")
                                    Layout.alignment: Qt.AlignVCenter
                                    Layout.fillWidth: true
                                }
    
                                Controls.SpinBox {
                                    Layout.preferredWidth: 120
                                    from: 1; to: 400; stepSize: 4
                                    value: root.dockOffsetPx
                                    editable: true
                                    textFromValue: function(v) { return v + qsTr(" px") }
                                    valueFromText: function(t) {
                                        var n = parseInt(t)
                                        return isNaN(n) ? from : Math.max(from, Math.min(to, n))
                                    }
                                    onValueModified: {
                                        root.dockOffsetPx = value
                                        dirty = true
                                    }
                                }
                            }
    
                            RowLayout {
                                Layout.fillWidth: true
                                spacing: Kirigami.Units.smallSpacing
    
                                Controls.Label {
                                    text: qsTr("Minimize hidden dropdown after")
                                    Layout.alignment: Qt.AlignVCenter
                                    Layout.fillWidth: true
                                    Controls.ToolTip.text: qsTr("A hidden dropdown slides out, fades, and is then minimized to stay hidden on KWin 6.8. This is how long the slide/fade may run before the minimize. Needs a script reload (Apply does it).")
                                    Controls.ToolTip.visible: hovered
                                }
    
                                Controls.SpinBox {
                                    Layout.preferredWidth: 120
                                    from: 0; to: 2000; stepSize: 50
                                    value: root.minimizeDelayMs
                                    editable: true
                                    textFromValue: function(v) { return v + qsTr(" ms") }
                                    valueFromText: function(t) {
                                        var n = parseInt(t)
                                        return isNaN(n) ? from : Math.max(from, Math.min(to, n))
                                    }
                                    onValueModified: {
                                        root.minimizeDelayMs = value
                                        dirty = true
                                    }
                                }
                            }
    
                            RowLayout {
                                Layout.fillWidth: true
                                spacing: Kirigami.Units.smallSpacing
    
                                Controls.Label {
                                    text: qsTr("Style")
                                    Layout.alignment: Qt.AlignVCenter
                                }
    
                                Controls.ComboBox {
                                    Layout.preferredWidth: 130
                                    model: ["Smooth", "Elastic", "Bounce", "Back", "Linear", "Flip3D"]
                                    currentIndex: {
                                        var idx = root.styleValues.indexOf(root.dockStyle)
                                        return idx >= 0 ? idx : 0
                                    }
                                    onActivated: function(idx) {
                                        root.dockStyle = root.styleValues[idx]
                                        dirty = true
                                    }
                                }
    
                                Controls.Label {
                                    text: qsTr("Duration")
                                    Layout.alignment: Qt.AlignVCenter
                                }
    
                                Controls.SpinBox {
                                    Layout.preferredWidth: 120
                                    from: 50; to: 1000; stepSize: 50
                                    value: root.dockDurationMs
                                    editable: true
                                    textFromValue: function(v) { return v + qsTr(" ms") }
                                    valueFromText: function(t) {
                                        var n = parseInt(t)
                                        return isNaN(n) ? from : Math.max(from, Math.min(to, n))
                                    }
                                    onValueModified: {
                                        root.dockDurationMs = value
                                        dirty = true
                                    }
                                }
    
                                Item { Layout.fillWidth: true }
                            }
    
                            Controls.Label {
                                Layout.fillWidth: true
                                wrapMode: Text.WordWrap
                                color: Kirigami.Theme.disabledTextColor
                                text: qsTr("Applies to any focused window. Minimized, maximized, fullscreen, and panel windows are skipped. Ctrl+Shift+Left / Ctrl+Shift+Right may collide with in-app shortcuts — remap in System Settings → Shortcuts if a second registration loses. The offset applies after the script reloads (Apply saves and reloads).")
                            }
                        }
                    }
                    } // end Dock tab
                }
            }

            // ── Hint ─────────────────────────────────────────────────────────
            Controls.Label {
                Layout.fillWidth: true
                wrapMode: Text.WordWrap
                color: Kirigami.Theme.disabledTextColor
                text: qsTr("After saving, the KWin script is reloaded automatically.\nShortcut format: F12 · Meta+F1 · Ctrl+F12")
            }

            // ── Global shortcuts ────────────────────────────────────────────────
            // Plain heading + separator + Repeater rows outside any Card: a
            // Kirigami.Card with a layout/Repeater contentItem did not
            // propagate the last row's height and overlapped Developer
            // options (same problem fixed in the shortcuts window).
            ColumnLayout {
                Layout.fillWidth: true
                spacing: Kirigami.Units.smallSpacing

                Kirigami.Heading {
                    level: 3
                    text: qsTr("Global shortcuts")
                }
                Kirigami.Separator { Layout.fillWidth: true }

                GridLayout {
                    Layout.fillWidth: true
                    columns: 2
                    columnSpacing: Kirigami.Units.largeSpacing
                    rowSpacing: Kirigami.Units.smallSpacing

                    Repeater {
                        model: root.globalShortcuts
                        delegate: GlobalShortcutField {
                            label: modelData.label
                            prop: modelData.prop
                        }
                    }
                }
            }


            // ── Developer options ─────────────────────────────────────────────
            // Plain heading + separator (outside a Kirigami.Card): the card
            // did not include the wrapped description height, so its bottom
            // border cut through the debug text.
            ColumnLayout {
                Layout.fillWidth: true
                spacing: Kirigami.Units.smallSpacing

                Kirigami.Heading {
                    level: 3
                    text: qsTr("Developer options")
                }
                Kirigami.Separator { Layout.fillWidth: true }

                Controls.CheckBox {
                    text: qsTr("Enable debug mode")
                    checked: root.debugMode
                    onToggled: {
                        root.debugMode = checked
                        dirty = true
                    }
                }

                Controls.Label {
                    Layout.fillWidth: true
                    Layout.leftMargin: Kirigami.Units.gridUnit * 1.5
                    text: qsTr("Shows an OSD notification on every shortcut trigger with the window class, action taken, and any errors")
                    wrapMode: Text.WordWrap
                    color: Kirigami.Theme.disabledTextColor
                }
            }

            // ── Apply button row ──────────────────────────────────────────────
            RowLayout {
                Layout.fillWidth: true
                Layout.bottomMargin: Kirigami.Units.largeSpacing

                Item { Layout.fillWidth: true }

                Controls.BusyIndicator {
                    visible: _saving
                    running: _saving
                    Layout.preferredWidth:  Kirigami.Units.iconSizes.medium
                    Layout.preferredHeight: Kirigami.Units.iconSizes.medium
                }

                Controls.Button {
                    text: qsTr("Apply")
                    icon.name: "dialog-ok-apply"
                    enabled: dirty && !_saving
                    onClicked: applyConfig()
                }
            }
        }
    }
}
