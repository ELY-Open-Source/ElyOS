pragma ComponentBehavior: Bound

// The reboot and power-off buttons at the lower right (docs/design.md section 4), shown while pointed at or focused (D17), with greeter.power.error above them when systemctl fails or cannot start.
import QtQuick
import Quickshell.Io
import Ely.Generated
import qs
import "modules/bar/format.mjs" as Format

Column {
    id: power

    // systemctl's error output of the last failed action, or null while none failed.
    property var failure: null
    // The pointer is in the lower right corner around the buttons.
    property bool pointerIn: false
    readonly property bool shown: pointerIn || reboot.activeFocus || poweroff.activeFocus

    function run(action: string): void {
        if (systemctl.running)
            return;
        failure = null;
        systemctl.began = false;
        systemctl.command = ["systemctl", action];
        console.info(`greeter: systemctl ${action}`);
        systemctl.running = true;
    }

    // Test reader: where each button is on the screen and the error line.
    function snapshot(): var {
        const centre = button => {
            const point = button.mapToItem(null, button.width / 2, button.height / 2);
            return {
                x: point.x,
                y: point.y
            };
        };
        return {
            reboot: centre(reboot),
            poweroff: centre(poweroff),
            opacity: buttons.opacity,
            error: error.visible ? error.text : ""
        };
    }

    spacing: Theme.space.sm

    Text {
        id: error

        anchors.right: parent.right
        visible: power.failure !== null
        text: Format.fill(Strings.text("greeter.power.error"), {
            detail: power.failure ?? ""
        })
        textFormat: Text.PlainText
        color: Theme.color.danger
        font.family: Theme.font.family.sans
        font.pixelSize: Theme.font.size.sm
    }

    Row {
        id: buttons

        anchors.right: parent.right
        spacing: Theme.space.sm
        opacity: power.shown ? 1 : 0

        Behavior on opacity {
            NumberAnimation {
                duration: Theme.motion.duration.fast
                easing.type: Easing.BezierSpline
                easing.bezierCurve: [...Theme.motion.curve.standard, 1, 1]
            }
        }

        PowerButton {
            id: reboot

            glyph: "restart_alt"
            label: Strings.text("greeter.power.reboot")
            onActivated: power.run("reboot")
        }

        PowerButton {
            id: poweroff

            glyph: "power_settings_new"
            label: Strings.text("greeter.power.poweroff")
            onActivated: power.run("poweroff")
        }
    }

    Process {
        id: systemctl

        property bool began: false

        stderr: StdioCollector {
            id: errors
        }
        onStarted: began = true
        onRunningChanged: {
            if (!running && !began) {
                console.error(`greeter: cannot start ${command.join(" ")}`);
                power.failure = "";
            }
        }
        onExited: (code, status) => {
            if (code === 0)
                return;
            console.error(`greeter: ${command.join(" ")} exited with ${code} (${status})`);
            power.failure = errors.text.trim();
        }
    }
}
