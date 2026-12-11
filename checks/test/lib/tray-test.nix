# A StatusNotifierItem program whose menu has child menus two levels deep and one wider and taller than the screen (docs/design.md 2.10); it prints each entry it runs, SIGUSR1 takes Alpha out of its menu or puts it back, and SIGUSR2 turns Sub off or on 100 ms later. With the argument plain it has no menu and a tooltip longer than a popout.
{ pkgs }:
pkgs.writeShellScript "ely-tray-test" ''
  export QT_QPA_PLATFORM=wayland QT_PLUGIN_PATH=${pkgs.qt6.qtwayland}/lib/qt-6/plugins
  exec ${
    pkgs.python3.withPackages (python: [ python.pyqt6 ])
  }/bin/python3 ${./ely-tray-test.py} "$@" >/tmp/ely-tray-test.out 2>&1
''
