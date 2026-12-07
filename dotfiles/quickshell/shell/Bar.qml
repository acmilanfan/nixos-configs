import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Wayland
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Services.Pipewire
import Quickshell.Services.SystemTray

PanelWindow {
    id: bar

    property bool dual: true
    property bool enabled: true
    property bool barsReady: true
    signal openControlCenter()
    signal openQuickMenu()
    signal openTouchMenu()
    signal openKanata()

    readonly property string screenName: screen ? screen.name : ""
    readonly property bool bottom: screenName === "eDP-2"
    readonly property bool top: screenName === "eDP-1"
    readonly property bool internalBottom: screenName === "eDP-2"
    readonly property bool external: !top && !internalBottom

    // Same test as yb-mode's xreal_monitor: only the glasses take the 1-10
    // bank. Any other external monitor keeps whatever workspaces it has.
    function isGlasses(m) {
        return m !== null && /XREAL/i.test(m.description || "")
    }
    readonly property bool glasses: external && isGlasses(monitor)
    readonly property bool glassesPresent: {
        const monitors = Hyprland.monitors.values
        for (let i = 0; i < monitors.length; i++)
            if (isGlasses(monitors[i]))
                return true
        return false
    }

    function numericRange(lo, hi) {
        const out = []
        for (let i = lo; i <= hi; i++)
            out.push(i)
        return out
    }

    // Numeric workspaces currently on this bar's monitor, for a screen that
    // owns no bank.
    readonly property var ownWorkspaces: {
        const values = Hyprland.workspaces.values
        const out = []
        for (let i = 0; i < values.length; i++)
            if (values[i].id > 0 && values[i].monitor && values[i].monitor.name === screenName)
                out.push(values[i].id)
        return out.sort((a, b) => a - b)
    }

    // The 1-10 bank belongs to the active second screen: eDP-2 in Yoga dual
    // mode, otherwise the XREAL glasses. With no second screen, eDP-1 shows
    // both banks. Other external monitors show their own workspaces.
    readonly property var bank: {
        if (dual)
            return top ? numericRange(11, 20)
                : internalBottom ? numericRange(1, 10)
                : ownWorkspaces
        if (glasses)
            return numericRange(1, 10)
        if (external)
            return ownWorkspaces
        if (top)
            return glassesPresent ? numericRange(11, 20) : numericRange(1, 20)
        return numericRange(1, 10)
    }

    readonly property var monitor: Hyprland.monitorFor(screen)
    readonly property int activeWorkspaceId: monitor && monitor.activeWorkspace
        ? monitor.activeWorkspace.id : -1

    readonly property color background: "#16161f"
    readonly property color border: "#2a2a3c"
    readonly property color foreground: "#c6d0f5"
    readonly property color muted: "#7f849c"
    readonly property color accent: "#7b5cff"

    // Keep the layer surface mapped and collapse it instead of unmapping it.
    // Unmapping and remapping a layer-shell bar is unreliable in Quickshell, so
    // a hidden bar would flash and could fail to come back.
    readonly property bool shown: barsReady && enabled && (!bottom || dual)

    visible: true
    anchors {
        top: true
        left: true
        right: true
    }
    margins {
        top: 3
        left: 3
        right: 3
    }
    implicitHeight: shown ? 28 : 1
    exclusiveZone: shown ? 31 : 0
    color: "transparent"
    WlrLayershell.namespace: "quickshell-shell"

    SystemClock {
        id: clock
        precision: SystemClock.Minutes
    }

    PwObjectTracker {
        objects: Pipewire.defaultAudioSink ? [Pipewire.defaultAudioSink] : []
    }

    RowLayout {
        anchors.fill: parent
        spacing: 4

        Item {
            Layout.fillWidth: true
            Layout.preferredWidth: 0
            implicitHeight: 28

            Rectangle {
                width: leftRow.implicitWidth + 10
                height: parent.height
                radius: 8
                color: bar.background
                border.width: 1
                border.color: bar.border

                RowLayout {
                    id: leftRow
                    anchors.fill: parent
                    anchors.leftMargin: 5
                    anchors.rightMargin: 5
                    spacing: 6

                    Row {
                        spacing: 2

                        Repeater {
                            model: bar.bank

                            delegate: Rectangle {
                                id: pill
                                required property int modelData

                                readonly property bool active: bar.activeWorkspaceId === modelData
                                readonly property var ws: {
                                    const values = Hyprland.workspaces.values
                                    for (let i = 0; i < values.length; i++)
                                        if (values[i].id === modelData)
                                            return values[i]
                                    return null
                                }
                                readonly property bool occupied: ws !== null
                                    && ws.toplevels.values.length > 0

                                visible: active || occupied
                                width: 22
                                height: 24
                                radius: 4
                                color: active ? bar.accent
                                    : (hover.hovered ? "#242436" : "transparent")

                                Text {
                                    anchors.centerIn: parent
                                    text: pill.modelData
                                    color: pill.active ? bar.background : bar.foreground
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 13
                                }

                                HoverHandler { id: hover }

                                MouseArea {
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: Quickshell.execDetached(["hyprctl", "dispatch", "hl.dsp.focus({workspace = \u0027" + pill.modelData + "\u0027})"])
                                }
                            }
                        }
                    }

                    ScriptLabel {
                        visible: text !== ""
                        command: "hyprctl -j clients | jq -r 'if ([.[] | select(.workspace.id < 0)] | length) > 0 then \"S\" else \"\" end'"
                        interval: 2
                        textColor: bar.accent
                        leftCommand: 'hyprctl dispatch "hl.dsp.workspace.toggle_special()"'
                    }

                    ScriptLabel {
                        visible: bar.monitor && bar.monitor.focused
                        command: "hyprctl -j activewindow | jq -r '(.title // \"\")[0:38]'"
                        interval: 2
                    }

                    ScriptLabel {
                        command: "hypr-idle-inhibit status >/dev/null 2>&1 && echo '󰅶' || echo '󰒲'"
                        interval: 2
                        leftCommand: "hypr-idle-inhibit toggle"
                    }

                    Item {
                        implicitWidth: touch.implicitWidth
                        implicitHeight: 14

                        Text {
                            id: touch
                            anchors.centerIn: parent
                            text: "󰀻"
                            color: bar.foreground
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 15
                        }

                        MouseArea {
                            anchors.fill: parent
                            onClicked: bar.openTouchMenu()
                        }
                    }
                }
            }
        }

        Rectangle {
            width: clockLabel.implicitWidth + 12
            height: 24
            radius: 6
            color: bar.background
            border.width: 1
            border.color: bar.border

            Text {
                id: clockLabel
                anchors.centerIn: parent
                text: Qt.formatDateTime(clock.date, "HH:mm")
                color: bar.foreground
                font.family: "JetBrainsMono Nerd Font"
                font.pixelSize: 16
            }

            MouseArea {
                anchors.fill: parent
                onClicked: bar.openControlCenter()
            }
        }

        Item {
            Layout.fillWidth: true
            Layout.preferredWidth: 0
            implicitHeight: 28

            Rectangle {
                anchors.right: parent.right
                width: rightRow.implicitWidth + 10
                height: parent.height
                radius: 8
                color: bar.background
                border.width: 1
                border.color: bar.border

                RowLayout {
                    id: rightRow
                    anchors.fill: parent
                    anchors.leftMargin: 5
                    anchors.rightMargin: 5
                    spacing: 6

                    ScriptLabel {
                        visible: text !== ""
                        command: "hypr-kanata-status | jq -r '.text // \"\"'"
                        interval: 5
                        onClicked: bar.openKanata()
                    }

                    ScriptLabel {
                        command: "hypr-layout-icon"
                        interval: 2
                        leftCommand: "hypr-cycle-layout"
                    }

                    ScriptLabel {
                        command: "hypr-power-watts | jq -r '.text // \"\"'"
                        interval: 30
                        onClicked: bar.openControlCenter()
                    }

                    ScriptLabel {
                        visible: text !== ""
                        command: "hypr-timer output | jq -r 'if .class == \"finished\" then \"\" else (.text // \"\") end'"
                        interval: 1
                        leftCommand: "hypr-timer stop"
                        rightCommand: "hypr-timer reset"
                        middleCommand: "hypr-timer start 25"
                    }

                    ScriptLabel {
                        visible: text !== ""
                        command: "hypr-ai-agents | jq -r '.text // \"\"'"
                        interval: 10
                        leftCommand: "hypr-ai-agents --menu"
                    }

                    Text {
                        readonly property var sink: Pipewire.defaultAudioSink
                        text: !sink || !sink.audio ? "󰕾 --"
                            : (sink.audio.muted ? "󰝟 muted"
                                : "󰕾 " + Math.round(sink.audio.volume * 100) + "%")
                        color: bar.muted
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 15

                        MouseArea {
                            anchors.fill: parent
                            onClicked: bar.openControlCenter()
                        }
                    }

                    ScriptLabel {
                        visible: text !== ""
                        command: "upower -i /org/freedesktop/UPower/devices/DisplayDevice 2>/dev/null | awk '/state:/{s=$2} /percentage:/{p=$2} END{if (s==\"charging\"||s==\"discharging\") printf \"󰁹 %s\", p}'"
                        interval: 30
                        onClicked: bar.openControlCenter()
                    }

                    ScriptLabel {
                        command: "nmcli -t -f TYPE,STATE device 2>/dev/null | awk -F: '$2==\"connected\"{print ($1==\"wifi\"?\"󰤢\":\"󰈀\"); f=1; exit} END{if(!f) print \"󰤠\"}'"
                        interval: 5
                        onClicked: bar.openControlCenter()
                    }

                    ScriptLabel {
                        command: "top -bn1 | awk '/Cpu\\(s\\)/ {printf \"󰻠 %d%%\", 100-$8}'"
                        interval: 2
                        onClicked: bar.openControlCenter()
                    }

                    ScriptLabel {
                        command: "free -m | awk '/Mem:/ {printf \"󰍛 %d%%\", $3/$2*100}'"
                        interval: 30
                        onClicked: bar.openControlCenter()
                    }

                    Row {
                        spacing: 5

                        Repeater {
                            model: SystemTray.items

                            delegate: Image {
                                required property var modelData
                                source: modelData.icon
                                sourceSize.width: 12
                                sourceSize.height: 12
                                width: 12
                                height: 12

                                MouseArea {
                                    anchors.fill: parent
                                    onClicked: (mouse) => modelData.display(bar, mouse.x, mouse.y)
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
