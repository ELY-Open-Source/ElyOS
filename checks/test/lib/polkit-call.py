"""Runs a command with polkit's own text agent registered for it, types the password the given file holds when asked, prints what both print and exits with the command's status."""

import os
import pty
import sys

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
while True:
    try:
        read = os.read(terminal, 4096)
    except OSError:
        # The terminal's other end is closed: the command, its session's leader, has ended.
        break
    os.write(1, read)
    output += read
    if not typed and b"Password:" in output:
        with open(password_file, "rb") as password:
            os.write(terminal, password.read() + b"\n")
        typed = True
_, status = os.waitpid(pid, 0)
sys.exit(os.waitstatus_to_exitcode(status))
