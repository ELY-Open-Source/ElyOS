pragma Singleton

// Written only by the launcher's settings (docs/design.md section 2.1).
import Quickshell

Singleton {
    // The system switched to changed settings, or may have: what a module read from /etc/ely may be another file now.
    signal applied
}
