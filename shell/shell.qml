// The desktop shell: the nine modules of docs/design.md section 2.1 in one Quickshell process.
import Quickshell
import "modules/background"
import "modules/bar"
import "modules/launcher"
import "modules/notifications"
import "modules/control-center"
import "modules/ai-panel"
import "modules/osd"
import "modules/session"
import "modules/lock"

ShellRoot {
    Background {
        locked: lock.locks.running
    }
    Bar {}
    Launcher {}
    Notifications {}
    ControlCenter {}
    AiPanel {}
    Osd {}
    Session {}
    Lock {
        id: lock
    }
}
