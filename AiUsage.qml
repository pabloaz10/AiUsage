pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Shapes
import Yasb
import Yasb.Bar
import Yasb.Common
import Yasb.Themes

// Shows local 5h and weekly token usage for Antigravity, Claude Code, Codex, or a custom harness.
Item {
    id: root

    component Settings: QtObject {
        required property Theme theme

        property string defaultHarness: "antigravity"
        property int updateInterval: 30000
        property real primary5hBudget: 5000000
        property real primaryWeeklyBudget: 18500000
        property real secondary5hBudget: 5000000
        property real secondaryWeeklyBudget: 18500000
        property int barRingSize: 18
        property int popupRingSize: 16
        property real strokeWidth: 2.4
        property string icon: "\ue945"
        property bool showWeeklyOnBar: true
        property bool tooltip: true
        property string hotkey: ""
        property int popupWidth: 330

        property color textColor: theme.colors.text
        property color secondaryColor: theme.colors.textSecondary
        property color tertiaryColor: theme.colors.textTertiary
        property color trackColor: theme.colors.control
        property color controlColor: theme.colors.control
        property color hoverColor: theme.colors.hover
        property color accentColor: theme.colors.accent
        property color warnColor: theme.colors.warning
        property color critColor: theme.colors.critical
        property color dividerColor: theme.colors.divider

        property color popupColor: theme.popup.background
        property color popupBorderColor: theme.popup.border
        property real popupRadius: theme.popup.radius
        property real popupGap: theme.popup.gap
        property int popupOpenDuration: theme.popup.openDuration
        property int popupCloseDuration: theme.popup.closeDuration

        property font font
        property font iconFont
        iconFont.family: theme.bar.iconFont.family
        iconFont.weight: theme.bar.iconFont.weight
        iconFont.variableAxes: theme.bar.iconFont.variableAxes
        property int iconSize: theme.bar.iconFont.pixelSize

        property font popupFont
        popupFont.family: theme.popup.font.family
        popupFont.pixelSize: 12
    }

    required property BarBase bar
    readonly property Theme theme: bar.theme
    readonly property Settings settings: Settings {
        theme: root.theme
    }

    readonly property string edge: bar.edge
    readonly property bool hasBarPopout: Boolean(bar["popout"])
    readonly property string stateFile: "%LOCALAPPDATA%\\YASB\\AiUsage\\state.json"
    readonly property string scriptPath: decodeURIComponent(Qt.resolvedUrl("ai-usage.ps1")
        .toString().replace(/^file:\/\/\/(?=[A-Za-z]:)/, "").replace(/^file:/, ""))

    readonly property var harnesses: [
        { id: "antigravity", label: "Antigravity" },
        { id: "claude", label: "Claude Code" },
        { id: "codex", label: "Codex" },
        { id: "other", label: "Other" }
    ]

    property string activeHarness: loadInitialHarness()
    property bool showOtherSetup: false
    property bool copiedPrompt: false
    property double nowMs: Date.now()

    readonly property string setupPromptText:
        "Configure the YASB AiUsage widget's \"Other\" harness for this tool. " +
        "Find where this AI coding tool stores its local session/token logs (.jsonl) on Windows, " +
        "then write a JSON file at %LOCALAPPDATA%\\YASB\\AiUsage\\custom-harness.json with: " +
        "{\"name\": \"<Tool Name>\", \"logPath\": \"<absolute folder path to .jsonl logs>\", " +
        "\"primaryTitle\": \"<Tool Name>\", \"secondaryTitle\": \"Other Models\", " +
        "\"primary5hBudget\": 5000000, \"primaryWeeklyBudget\": 18500000}. " +
        "Make sure the log files contain timestamp and token count fields (input_tokens/output_tokens or prompt_tokens/completion_tokens)."

    readonly property var emptyBucket: ({
        leftPercent: 100,
        usedWeighted: 0,
        resetsAt: 0,
        inputTokens: 0,
        cacheTokens: 0,
        outputTokens: 0
    })

    readonly property var payload: usageProc.data ?? ({})
    readonly property bool isConfigured: payload?.configured ?? true
    readonly property bool isExact: payload?.exact ?? false
    readonly property string primaryTitle: payload?.primaryTitle ?? qsTr("Primary Models")
    readonly property string secondaryTitle: payload?.secondaryTitle ?? qsTr("Other Models")
    readonly property var primaryWeekly: payload?.primary?.weekly ?? emptyBucket
    readonly property var primary5h: payload?.primary?.fiveHour ?? emptyBucket
    readonly property var secondaryWeekly: payload?.secondary?.weekly ?? emptyBucket
    readonly property var secondary5h: payload?.secondary?.fiveHour ?? emptyBucket
    readonly property int primaryWeeklyLeft: primaryWeekly?.leftPercent ?? 100
    readonly property int primary5hLeft: primary5h?.leftPercent ?? 100
    readonly property real total5hTokens: (primary5h?.inputTokens ?? 0) + (primary5h?.cacheTokens ?? 0) + (primary5h?.outputTokens ?? 0)
        + (secondary5h?.inputTokens ?? 0) + (secondary5h?.cacheTokens ?? 0) + (secondary5h?.outputTokens ?? 0)
    readonly property real totalWeeklyTokens: (primaryWeekly?.inputTokens ?? 0) + (primaryWeekly?.cacheTokens ?? 0) + (primaryWeekly?.outputTokens ?? 0)
        + (secondaryWeekly?.inputTokens ?? 0) + (secondaryWeekly?.cacheTokens ?? 0) + (secondaryWeekly?.outputTokens ?? 0)

    function loadInitialHarness(): string {
        try {
            const raw = FileStore.read(stateFile)
            if (raw) {
                const parsed = JSON.parse(raw)
                if (parsed?.harness && ["antigravity", "claude", "codex", "other"].indexOf(parsed.harness) >= 0)
                    return parsed.harness
            }
        } catch (e) {}
        return settings.defaultHarness
    }

    function selectHarness(harnessId: string) {
        if (activeHarness === harnessId)
            return
        activeHarness = harnessId
        showOtherSetup = false
        FileStore.write(stateFile, JSON.stringify({ harness: harnessId }, null, 2))
        usageProc.run()
    }

    function copySetupPrompt() {
        clipboardHelper.text = setupPromptText
        clipboardHelper.selectAll()
        clipboardHelper.copy()
        copiedPrompt = true
        copiedResetTimer.restart()
    }

    function ringColor(leftPercent: real): color {
        if (leftPercent <= 10)
            return settings.critColor
        if (leftPercent <= 25)
            return settings.warnColor
        return settings.accentColor
    }

    function formatReset(resetsAt: real): string {
        if (!resetsAt)
            return ""
        const diffMs = resetsAt - nowMs
        if (diffMs <= 0)
            return ""
        const totalMin = Math.max(1, Math.floor(diffMs / 60000))
        const days = Math.floor(totalMin / 1440)
        const hours = Math.floor((totalMin % 1440) / 60)
        const mins = totalMin % 60
        if (days > 0)
            return qsTr("Resets in %1d %2h").arg(days).arg(hours)
        if (hours > 0)
            return qsTr("Resets in %1h %2m").arg(hours).arg(mins)
        return qsTr("Resets in %1m").arg(mins)
    }

    function formatTokens(count: real): string {
        if (count >= 1000000)
            return `${(count / 1000000).toFixed(1)}M`
        if (count >= 1000)
            return `${Math.round(count / 1000)}k`
        return `${Math.round(count)}`
    }

    function placePopup() {
        const start = mapToGlobal(0, 0)
        const gap = settings.popupGap
        let px = edge === "left" ? start.x + width + gap
            : edge === "right" ? start.x - popup.width - gap : start.x + (width - popup.width) / 2
        let py = edge === "top" ? start.y + height + gap
            : edge === "bottom" ? start.y - popup.height - gap : start.y + (height - popup.height) / 2
        const screen = root.Screen
        px = Math.max(screen.virtualX + 8, Math.min(px, screen.virtualX + screen.width - popup.width - 8))
        py = Math.max(screen.virtualY + 8, Math.min(py, screen.virtualY + screen.desktopAvailableHeight - popup.height - 8))
        popup.x = Math.round(px)
        popup.y = Math.round(py)
    }

    function togglePopup() {
        if (hasBarPopout) {
            usageProc.run()
            return
        }
        if (popup.visible) {
            popup.close()
            return
        }
        usageProc.run()
        placePopup()
        popup.open()
    }

    implicitWidth: barRow.implicitWidth
    implicitHeight: barRow.implicitHeight
    activeFocusOnTab: true
    Accessible.role: Accessible.Button
    Accessible.name: qsTr("AI usage W %1% 5h %2%").arg(primaryWeeklyLeft).arg(primary5hLeft)
    Accessible.onPressAction: togglePopup()
    Keys.onReturnPressed: togglePopup()
    Keys.onSpacePressed: togglePopup()

    Component.onDestruction: popup.hide()

    TextEdit {
        id: clipboardHelper
        width: 1
        height: 1
        opacity: 0
        readOnly: true
    }

    Timer {
        id: copiedResetTimer
        interval: 2000
        onTriggered: root.copiedPrompt = false
    }

    Process {
        id: usageProc

        command: [
            (Environment.value("SystemRoot") || "C:/Windows") + "/System32/WindowsPowerShell/v1.0/powershell.exe",
            "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass",
            "-File", root.scriptPath,
            "-Harness", root.activeHarness,
            "-Primary5hBudget", String(root.settings.primary5hBudget),
            "-PrimaryWeeklyBudget", String(root.settings.primaryWeeklyBudget),
            "-Secondary5hBudget", String(root.settings.secondary5hBudget),
            "-SecondaryWeeklyBudget", String(root.settings.secondaryWeeklyBudget)
        ]
        format: "json"
        interval: root.settings.updateInterval
        active: root.visible
        onFinished: root.nowMs = Date.now()
    }

    Timer {
        interval: 30000
        repeat: true
        running: root.visible
        onTriggered: root.nowMs = Date.now()
    }

    Hotkey {
        keys: root.settings.hotkey
        onActivated: root.togglePopup()
    }

    Connections {
        target: root.Window.window
        function onVisibleChanged() {
            if (!root.Window.window?.visible)
                popup.hide()
        }
        function onXChanged() { if (popup.visible) root.placePopup() }
        function onYChanged() { if (popup.visible) root.placePopup() }
    }

    Connections {
        target: popup
        function onHeightChanged() { if (popup.visible) root.placePopup() }
    }

    component MiniRing: Item {
        id: ring

        required property real value
        property int size: 16

        implicitWidth: size
        implicitHeight: size

        Shape {
            anchors.fill: parent
            preferredRendererType: Shape.CurveRenderer

            ShapePath {
                fillColor: "transparent"
                strokeColor: root.settings.trackColor
                strokeWidth: root.settings.strokeWidth
                capStyle: ShapePath.RoundCap

                PathAngleArc {
                    centerX: ring.size / 2
                    centerY: ring.size / 2
                    radiusX: (ring.size - root.settings.strokeWidth) / 2
                    radiusY: (ring.size - root.settings.strokeWidth) / 2
                    startAngle: -90
                    sweepAngle: 360
                }
            }

            ShapePath {
                fillColor: "transparent"
                strokeColor: root.ringColor(ring.value)
                strokeWidth: root.settings.strokeWidth
                capStyle: ShapePath.RoundCap

                PathAngleArc {
                    centerX: ring.size / 2
                    centerY: ring.size / 2
                    radiusX: (ring.size - root.settings.strokeWidth) / 2
                    radiusY: (ring.size - root.settings.strokeWidth) / 2
                    startAngle: -90
                    sweepAngle: 360 * Math.max(0.01, Math.min(100, ring.value) / 100)

                    Behavior on sweepAngle {
                        NumberAnimation {
                            duration: 350
                            easing.type: Easing.OutCubic
                        }
                    }
                }
            }
        }
    }

    component LimitRow: RowLayout {
        id: limitRow

        required property string labelText
        required property var entry

        readonly property int leftPct: entry?.leftPercent ?? 100
        readonly property string resetText: root.formatReset(entry?.resetsAt ?? 0)

        Layout.fillWidth: true
        spacing: 12

        ColumnLayout {
            Layout.fillWidth: true
            spacing: 2

            Text {
                text: limitRow.labelText
                color: root.settings.secondaryColor
                font.family: root.settings.popupFont.family
                font.pixelSize: 12
                textFormat: Text.PlainText
            }

            Text {
                visible: limitRow.leftPct < 100 && text !== ""
                text: limitRow.resetText
                color: root.settings.tertiaryColor
                font.family: root.settings.popupFont.family
                font.pixelSize: 11
                textFormat: Text.PlainText
            }
        }

        RowLayout {
            Layout.alignment: Qt.AlignTop | Qt.AlignRight
            spacing: 8

            Text {
                text: qsTr("%1% left").arg(limitRow.leftPct)
                color: root.settings.secondaryColor
                font.family: root.settings.popupFont.family
                font.pixelSize: 12
                textFormat: Text.PlainText
            }

            MiniRing {
                value: limitRow.leftPct
                size: root.settings.popupRingSize
            }
        }
    }

    Rectangle {
        visible: !root.hasBarPopout
        anchors.fill: barRow
        anchors.margins: -4
        radius: 6
        color: (area.containsMouse || popup.visible) ? root.settings.hoverColor : "transparent"

        Behavior on color {
            ColorAnimation { duration: 120 }
        }
    }

    Row {
        id: barRow

        height: parent.height
        spacing: 6

        Text {
            anchors.verticalCenter: parent.verticalCenter
            text: root.settings.icon
            textFormat: Text.PlainText
            color: root.ringColor(Math.min(root.primaryWeeklyLeft, root.primary5hLeft))
            font.family: root.settings.iconFont.family
            font.weight: root.settings.iconFont.weight
            font.variableAxes: root.settings.iconFont.variableAxes
            font.pixelSize: root.settings.iconSize
        }

        Row {
            visible: root.settings.showWeeklyOnBar
            anchors.verticalCenter: parent.verticalCenter
            spacing: 4

            Label {
                anchors.verticalCenter: parent.verticalCenter
                text: "W"
                textFormat: Text.PlainText
                color: root.settings.secondaryColor
                font: root.settings.font
                opacity: 0.85
            }

            Label {
                anchors.verticalCenter: parent.verticalCenter
                text: `${root.primaryWeeklyLeft}%`
                textFormat: Text.PlainText
                color: root.primaryWeeklyLeft <= 25 ? root.ringColor(root.primaryWeeklyLeft) : root.settings.textColor
                font: root.settings.font
            }

            MiniRing {
                anchors.verticalCenter: parent.verticalCenter
                value: root.primaryWeeklyLeft
                size: Math.max(12, root.settings.barRingSize - 2)
            }
        }

        Rectangle {
            visible: root.settings.showWeeklyOnBar
            anchors.verticalCenter: parent.verticalCenter
            width: 1
            height: 12
            color: root.settings.dividerColor
        }

        Row {
            anchors.verticalCenter: parent.verticalCenter
            spacing: 4

            Label {
                anchors.verticalCenter: parent.verticalCenter
                text: "5h"
                textFormat: Text.PlainText
                color: root.settings.secondaryColor
                font: root.settings.font
                opacity: 0.85
            }

            Label {
                anchors.verticalCenter: parent.verticalCenter
                text: `${root.primary5hLeft}%`
                textFormat: Text.PlainText
                color: root.primary5hLeft <= 25 ? root.ringColor(root.primary5hLeft) : root.settings.textColor
                font: root.settings.font
            }

            MiniRing {
                anchors.verticalCenter: parent.verticalCenter
                value: root.primary5hLeft
                size: Math.max(12, root.settings.barRingSize - 2)
            }
        }
    }

    MouseArea {
        id: area

        anchors.fill: parent
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onClicked: root.togglePopup()
    }

    ToolTip {
        popupType: Popup.Window
        visible: !root.hasBarPopout && root.settings.tooltip && area.containsMouse && !popup.visible
        delay: 400
        text: qsTr("%1: W %2% · 5h %3%").arg(root.primaryTitle).arg(root.primaryWeeklyLeft).arg(root.primary5hLeft)
        y: root.edge === "bottom" ? -implicitHeight - root.settings.popupGap : root.height + root.settings.popupGap
    }

    property Component popout: panelContent

    Component {
        id: panelContent

        ColumnLayout {
            implicitWidth: root.settings.popupWidth - 28
            spacing: 12

            // Harness selector bar
            RowLayout {
                Layout.fillWidth: true
                spacing: 4

                Repeater {
                    model: root.harnesses

                    Rectangle {
                        id: tabBtn

                        required property var modelData
                        readonly property bool selected: root.activeHarness === modelData.id

                        Layout.fillWidth: true
                        Layout.preferredWidth: tabLabel.implicitWidth + 14
                        implicitHeight: 26
                        radius: 6
                        color: selected ? root.settings.accentColor
                            : (tabArea.containsMouse ? root.settings.hoverColor : root.settings.controlColor)
                        border.width: 1
                        border.color: selected ? root.settings.accentColor : root.settings.dividerColor

                        Text {
                            id: tabLabel
                            anchors.centerIn: parent
                            text: tabBtn.modelData.label
                            textFormat: Text.PlainText
                            color: tabBtn.selected ? root.settings.popupColor : root.settings.textColor
                            font.family: root.settings.popupFont.family
                            font.pixelSize: 11
                            font.weight: tabBtn.selected ? 700 : 500
                            elide: Text.ElideRight
                            width: Math.min(implicitWidth, parent.width - 10)
                            horizontalAlignment: Text.AlignHCenter
                        }

                        MouseArea {
                            id: tabArea
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: root.selectHarness(tabBtn.modelData.id)
                        }
                    }
                }
            }

            // Header row
            RowLayout {
                Layout.fillWidth: true
                spacing: 8

                Text {
                    text: qsTr("Usage")
                    color: root.settings.secondaryColor
                    font.family: root.settings.popupFont.family
                    font.pixelSize: 12
                    textFormat: Text.PlainText
                }

                Item {
                    Layout.fillWidth: true
                }

                Text {
                    visible: root.activeHarness === "other" && root.isConfigured
                    text: root.showOtherSetup ? qsTr("Hide setup") : qsTr("Setup")
                    color: setupArea.containsMouse ? root.settings.textColor : root.settings.accentColor
                    font.family: root.settings.popupFont.family
                    font.pixelSize: 11
                    textFormat: Text.PlainText

                    MouseArea {
                        id: setupArea
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.showOtherSetup = !root.showOtherSetup
                    }
                }

                Text {
                    visible: root.total5hTokens > 0 || root.totalWeeklyTokens > 0
                    text: {
                        const parts = []
                        if (root.total5hTokens > 0)
                            parts.push(`${root.formatTokens(root.total5hTokens)} · 5h`)
                        if (root.totalWeeklyTokens > 0)
                            parts.push(`${root.formatTokens(root.totalWeeklyTokens)} · 7d`)
                        return parts.join("  |  ")
                    }
                    color: root.settings.tertiaryColor
                    font.family: root.settings.popupFont.family
                    font.pixelSize: 11
                    textFormat: Text.PlainText
                }
            }

            // Onboarding / Setup prompt card for "Other"
            Rectangle {
                visible: root.activeHarness === "other" && (!root.isConfigured || root.showOtherSetup)
                Layout.fillWidth: true
                implicitHeight: setupCol.implicitHeight + 20
                radius: 8
                color: root.settings.controlColor
                border.width: 1
                border.color: root.settings.dividerColor

                ColumnLayout {
                    id: setupCol

                    anchors.fill: parent
                    anchors.margins: 10
                    spacing: 8

                    Text {
                        Layout.fillWidth: true
                        text: qsTr("Paste this prompt into your AI harness so it locates its local logs and configures AiUsage automatically:")
                        color: root.settings.secondaryColor
                        font.family: root.settings.popupFont.family
                        font.pixelSize: 11
                        wrapMode: Text.WordWrap
                        textFormat: Text.PlainText
                    }

                    Rectangle {
                        Layout.fillWidth: true
                        implicitHeight: 28
                        radius: 6
                        color: copyArea.containsMouse ? root.settings.accentColor : root.settings.popupColor
                        border.width: 1
                        border.color: root.settings.accentColor

                        Text {
                            anchors.centerIn: parent
                            text: root.copiedPrompt ? qsTr("Copied to clipboard!") : qsTr("Copy setup prompt")
                            color: copyArea.containsMouse ? root.settings.popupColor : root.settings.accentColor
                            font.family: root.settings.popupFont.family
                            font.pixelSize: 11
                            font.weight: 600
                            textFormat: Text.PlainText
                        }

                        MouseArea {
                            id: copyArea
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: root.copySetupPrompt()
                        }
                    }
                }
            }

            // Primary models section
            ColumnLayout {
                visible: root.isConfigured
                Layout.fillWidth: true
                spacing: 8

                Text {
                    text: root.primaryTitle
                    color: root.settings.textColor
                    font.family: root.settings.popupFont.family
                    font.pixelSize: 13
                    font.weight: 700
                    textFormat: Text.PlainText
                }

                LimitRow {
                    labelText: root.isExact ? qsTr("Weekly limit") : qsTr("Est. weekly")
                    entry: root.primaryWeekly
                }

                LimitRow {
                    labelText: root.isExact ? qsTr("5h limit") : qsTr("Est. 5h")
                    entry: root.primary5h
                }
            }

            Rectangle {
                visible: root.isConfigured
                Layout.fillWidth: true
                implicitHeight: 1
                color: root.settings.dividerColor
            }

            // Secondary models section
            ColumnLayout {
                visible: root.isConfigured
                Layout.fillWidth: true
                spacing: 8

                Text {
                    text: root.secondaryTitle
                    color: root.settings.textColor
                    font.family: root.settings.popupFont.family
                    font.pixelSize: 13
                    font.weight: 700
                    textFormat: Text.PlainText
                }

                LimitRow {
                    labelText: root.isExact ? qsTr("Weekly limit") : qsTr("Est. weekly")
                    entry: root.secondaryWeekly
                }

                LimitRow {
                    labelText: root.isExact ? qsTr("5h limit") : qsTr("Est. 5h")
                    entry: root.secondary5h
                }
            }
        }
    }

    BackdropPopup {
        id: popup

        property real reveal: 0

        title: "AI Usage"
        width: root.settings.popupWidth
        height: popupLoader.implicitHeight + 28
        anchor: root
        font: root.settings.popupFont
        theme: root.theme
        backdropItem: surface
        enter: NumberAnimation { target: popup; property: "reveal"; to: 1; duration: root.settings.popupOpenDuration; easing.type: Easing.OutCubic }
        exit: NumberAnimation { target: popup; property: "reveal"; to: 0; duration: root.settings.popupCloseDuration; easing.type: Easing.InCubic }
        onVisibleChanged: {
            if (!visible)
                reveal = 0
        }

        Rectangle {
            id: surface

            anchors.fill: parent
            radius: root.settings.popupRadius
            color: root.settings.popupColor
            border.width: 1
            border.color: root.settings.popupBorderColor
            opacity: popup.reveal
            scale: 0.85 + popup.reveal * 0.15
            transformOrigin: root.edge === "bottom" ? Item.Bottom : Item.Top

            Loader {
                id: popupLoader

                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                anchors.margins: 14
                active: !root.hasBarPopout
                sourceComponent: panelContent
            }
        }
    }
}
