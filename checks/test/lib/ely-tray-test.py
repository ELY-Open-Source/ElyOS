import signal
import sys
from PyQt6.QtCore import QTimer
from PyQt6.QtGui import QColor, QIcon, QPixmap
from PyQt6.QtWidgets import QApplication, QMenu, QSystemTrayIcon

app = QApplication(sys.argv)
app.setApplicationName("ely-tray-test")
app.setQuitOnLastWindowClosed(False)


def fill(menu, texts):
    for text in texts:
        menu.addAction(text).triggered.connect(lambda _=False, text=text: print(text, flush=True))


root = QMenu()
alpha = root.addMenu("Alpha")
fill(alpha, ["Alpha one", "Alpha two", "Alpha three"])
deep = alpha.addMenu("Alpha deep")
fill(deep, ["Deep one", "Deep two"])
fill(root.addMenu("Beta"), ["Beta one", "Beta two"])
fill(root, ["Gamma"])
root.addSeparator()
fill(root, ["Delta"])
wide = root.addMenu(" ".join(["Wide"] * 60))
fill(wide, [" ".join(["Wide one"] * 40)])
sub = wide.addMenu("Sub")
fill(sub, ["Sub one"])
fill(wide, [f"Row {n}" for n in range(1, 29)])


def toggle(*_):
    if alpha.menuAction() in root.actions():
        root.removeAction(alpha.menuAction())
    else:
        root.insertAction(root.actions()[0], alpha.menuAction())
    print(f"entries {len(root.actions())}", flush=True)


def flip():
    sub.menuAction().setEnabled(not sub.menuAction().isEnabled())
    print(f"sub enabled {sub.menuAction().isEnabled()}", flush=True)


more = []


def grow():
    if more:
        for menu, action in more:
            menu.removeAction(action)
        more.clear()
    else:
        more.extend((menu, menu.addAction(f"{name} more {n}")) for menu, name in [(alpha, "Alpha"), (deep, "Deep")] for n in range(1, 5))
    print(f"alpha entries {len(alpha.actions())}", flush=True)


signal.signal(signal.SIGUSR1, toggle)
signal.signal(signal.SIGHUP, lambda *_: QTimer.singleShot(100, grow))
# Grown 100 ms after the signal and back 150 ms later: inside one close delay.
signal.signal(signal.SIGWINCH, lambda *_: (QTimer.singleShot(100, grow), QTimer.singleShot(250, grow)))
signal.signal(signal.SIGUSR2, lambda *_: QTimer.singleShot(100, flip))
# Python runs the handler between Qt events; the timer makes sure there are some.
ticker = QTimer()
ticker.timeout.connect(lambda: None)
ticker.start(10)
pixmap = QPixmap(32, 32)
pixmap.fill(QColor("#4c8bf5"))
tray = QSystemTrayIcon(QIcon(pixmap))
if sys.argv[1:] == ["plain"]:
    tray.setToolTip(" ".join(["Plain"] * 60))
else:
    tray.setContextMenu(root)
tray.show()
sys.exit(app.exec())
