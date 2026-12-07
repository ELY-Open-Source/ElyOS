pragma Singleton

// The zh_CN interface text by key, and the one way to format dates (docs/design.md section 2.7).
import QtQuick
import Quickshell
import Quickshell.Io

Singleton {
    id: root

    function text(key: string): string {
        const value = JSON.parse(file.text())[key];
        if (typeof value !== "string") {
            const message = `Strings: no zh_CN text for key "${key}"`;
            console.error(message);
            throw new Error(message);
        }
        return value;
    }

    function formatDate(date: date, formatKey: string): string {
        return Qt.locale("zh_CN").toString(date, root.text(formatKey));
    }

    FileView {
        id: file

        path: Quickshell.shellPath("strings/zh_CN.json")
        blockLoading: true
    }
}
