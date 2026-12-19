import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Hyprland

ShellRoot {
    id: root

    property string yogaMode: "dual"
    property bool dual: true
    property bool backpack: false
    property string popover: ""
    property var popoverScreen: null
    property bool barsReady: false

    readonly property bool tablet: yogaMode !== "dual"

    FileView {
        path: Quickshell.env("XDG_RUNTIME_DIR") + "/yb-mode/mode"
        watchChanges: true
        onFileChanged: reload()
        onTextChanged: {
            const mode = text().trim()
            root.yogaMode = mode === "" ? "dual" : mode
            root.dual = root.yogaMode === "dual"
        }
    }

    FileView {
        path: Quickshell.env("XDG_RUNTIME_DIR") + "/yb-mode/backpack-state"
        watchChanges: true
        onFileChanged: reload()
        onTextChanged: root.backpack = text().trim() === "active"
        onLoadFailed: root.backpack = false
    }

    FileView {
        id: barsState
        path: Quickshell.env("HOME") + "/.local/state/quickshell-bars.json"
        atomicWrites: true
        onAdapterUpdated: writeTimer.restart()
        onLoaded: root.barsReady = true
        onLoadFailed: root.barsReady = true

        JsonAdapter {
            id: bars
            property bool top: true
            property bool bottom: true
            property bool external: true
        }
    }

    // Toggling all three flags at once fires one adapter update per property.
    // Writing each update raced itself and left stale values on disk, so wait
    // for the batch to settle and write the final state once.
    Timer {
        id: writeTimer
        interval: 50
        onTriggered: barsState.writeAdapter()
    }

    function open(page, screen) {
        if (root.popover === page && root.popoverScreen === screen) {
            root.popover = ""
            return
        }
        root.popoverScreen = screen
        root.popover = page
    }

    Variants {
        model: Quickshell.screens

        Bar {
            required property var modelData
            screen: modelData
            dual: root.dual
            backpack: root.backpack
            barsReady: root.barsReady
            enabled: modelData.name === "eDP-1" ? bars.top
                : modelData.name === "eDP-2" ? bars.bottom
                : bars.external
            onOpenControlCenter: root.open("control", modelData)
            onOpenQuickMenu: root.open("quick", modelData)
            onOpenTouchMenu: root.open("touch", modelData)
            onOpenKanata: {
                if (root.popover === "control" && controlCenter.detail === "kanata") {
                    root.popover = ""
                    return
                }
                root.popoverScreen = modelData
                root.popover = "control"
                controlCenter.detail = "kanata"
            }
        }
    }

    // Never leave the bars collapsed forever if the state file is missing.
    Timer {
        interval: 250
        running: !root.barsReady
        onTriggered: root.barsReady = true
    }

    IpcHandler {
        target: "shell"

        function control(): string {
            if (root.popover === "control") {
                root.popover = ""
                return "ok"
            }
            root.popoverScreen = Quickshell.screens[0]
            root.popover = "control"
            return "ok"
        }

        function quick(): string {
            root.popoverScreen = Quickshell.screens[0]
            root.popover = "quick"
            return "ok"
        }

        function touch(): string {
            root.popoverScreen = Quickshell.screens[0]
            root.popover = "touch"
            return "ok"
        }

        function close(): string {
            root.popover = ""
            return "ok"
        }

        function workspace(id: string): string {
            Quickshell.execDetached(["hyprctl", "dispatch", "hl.dsp.focus({workspace = \u0027" + id + "\u0027})"])
            return "ok"
        }

        function bars(mode: string): string {
            // eDP-2 is the touchpad in laptop/virtual-laptop mode. Its bar is
            // intentionally unavailable there, so leave the saved bottom state
            // alone; otherwise a toggle in laptop mode would hide the bar after
            // switching back to dual-screen mode.
            const dual = root.dual
            if (mode === "all-on") {
                bars.top = true
                bars.external = true
                if (dual) bars.bottom = true
            } else if (mode === "all-off") {
                bars.top = false
                bars.external = false
                if (dual) bars.bottom = false
            } else if (mode === "top") {
                bars.top = !bars.top
            } else if (mode === "bottom") {
                if (dual) bars.bottom = !bars.bottom
            } else if (mode === "external") {
                bars.external = !bars.external
            } else if (mode === "all") {
                const show = dual
                    ? !(bars.top || bars.bottom || bars.external)
                    : !(bars.top || bars.external)
                bars.top = show
                bars.external = show
                if (dual) bars.bottom = show
            } else if (mode === "both") {
                if (dual) {
                    const show = !(bars.top && bars.bottom)
                    bars.top = show
                    bars.bottom = show
                } else {
                    bars.top = !bars.top
                }
            }
            return "ok"
        }
    }

    ControlCenter {
        id: controlCenter
        page: root.popover
        targetScreen: root.popoverScreen
        tablet: root.tablet
        onCloseRequested: root.popover = ""
    }
}
