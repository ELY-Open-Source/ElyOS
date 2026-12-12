# An MPRIS player on the session bus for the control-center tests: org.mpris.MediaPlayer2.<name> (ElyTest by default) plays a 3-minute track, can pause, seek and go next (to a second track) but not previous, and prints each change it makes to /tmp/ely-mpris-<name>.out.
{ pkgs }:
pkgs.writeShellScript "ely-mpris-test" ''
  export GI_TYPELIB_PATH=${pkgs.glib.out}/lib/girepository-1.0
  name=''${1:-ElyTest}
  exec ${
    pkgs.python3.withPackages (python: [
      python.dbus-python
      python.pygobject3
    ])
  }/bin/python3 ${./ely-mpris-test.py} "$name" >"/tmp/ely-mpris-$name.out" 2>&1
''
