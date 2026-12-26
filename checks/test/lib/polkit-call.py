"""Runs a command with polkit's own text agent registered for it, types the password the given file holds when asked, prints what both print and exits with the command's status."""

import os
import pty
import select
import sys
import termios

password_file, *command = sys.argv[1:]
pid, terminal = pty.fork()
if pid == 0:
    caller = os.getpid()
    ready, registered = os.pipe()
    if os.fork() == 0:
        os.set_inheritable(registered, True)
        os.execvp("pkttyagent", ["pkttyagent", "--process", str(caller), "--notify-fd", str(registered)])
    os.close(registered)
    # The agent closes its end once polkit knows it.
    os.read(ready, 1)
    os.execvp(command[0], command)

output = b""
typed = False
# Asked for nothing, it still tells when the terminal's other end is closed.
hung_up = select.poll()
hung_up.register(terminal, 0)
while True:
    try:
        read = os.read(terminal, 4096)
    except OSError:
        # The terminal's other end is closed: the command, its session's leader, has ended.
        break
    os.write(1, read)
    output += read
    if not typed and b"Password:" in output:
        # The agent turns the echo off after its prompt, and drops what was typed until then.
        while termios.tcgetattr(terminal)[3] & termios.ECHO:
            if hung_up.poll(10):
                break
        else:
            with open(password_file, "rb") as password:
                os.write(terminal, password.read() + b"\n")
            typed = True
_, status = os.waitpid(pid, 0)
sys.exit(os.waitstatus_to_exitcode(status))
