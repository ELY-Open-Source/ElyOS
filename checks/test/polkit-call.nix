# lib/polkit-call.py types only once the agent takes it (TASKS.md T79q): polkit's text agent prints its prompt first and then drops what was typed as it turns the echo off; the stand-in here takes its time between the two. An agent that dies in between does not keep the command's status from its caller.
{ pkgs, ... }:
let
  agent = pkgs.writers.writePython3Bin "pkttyagent" { flakeIgnore = [ "E501" ]; } ''
    import os
    import sys
    import termios
    import time

    os.close(int(sys.argv[sys.argv.index("--notify-fd") + 1]))
    with open("/dev/tty", "r+b", buffering=0) as terminal:
        terminal.write(b"Password: ")
        if "DIES" in os.environ:
            open("typed", "wb").close()
            sys.exit(1)
        time.sleep(1)
        attributes = termios.tcgetattr(terminal)
        attributes[3] &= ~termios.ECHO
        termios.tcsetattr(terminal, termios.TCSAFLUSH, attributes)
        typed = terminal.readline()
    with open("typed", "wb") as told:
        told.write(typed)
  '';
in
pkgs.runCommand "test-polkit-call"
  {
    nativeBuildInputs = [
      agent
      pkgs.python3
    ];
  }
  ''
    mkfifo typed
    printf right > secret
    timeout 30 python3 ${./lib/polkit-call.py} secret sh -c 'test "$(cat typed)" = right'
    status=0
    DIES=1 timeout 30 python3 ${./lib/polkit-call.py} secret sh -c 'cat typed; exit 2' || status=$?
    test "$status" = 2
    touch $out
  ''
