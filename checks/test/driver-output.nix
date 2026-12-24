# The test driver's command output (checks/lib/test-driver-output.patch, TASKS.md T79d): all of it arrives however late the driver reads, with the command's own exit status.
{ pkgs, ... }:
if pkgs.stdenv.hostPlatform.isLinux then
  pkgs.testers.runNixOSTest {
    name = "driver-output";
    nodes.machine = { };
    testScript = ''
      import signal
      import time

      ${builtins.readFile ./lib/elapse.py}

      machine.wait_for_unit("multi-user.target")

      with subtest("An output longer than QEMU's buffer arrives whole when the driver reads late"):
          machine.succeed("seq 1 60000 > /tmp/lines")
          kind: type = type(machine)
          receive = "_next_newline_closed_block_from_shell"
          at_once = getattr(kind, receive)

          def late(self):
              elapse(LATE)
              return at_once(self)

          LATE = 2

          def give_up(*_):
              raise AssertionError("the output's end never arrived")

          signal.signal(signal.SIGALRM, give_up)
          signal.alarm(240)
          setattr(kind, receive, late)
          output = machine.succeed("cat /tmp/lines")
          setattr(kind, receive, at_once)
          signal.alarm(0)
          assert output == "".join(f"{n}\n" for n in range(1, 60001)), f"{len(output)} characters arrived"

      with subtest("The exit status is the command's, with and without output, on a timeout, and -1 when it is not asked for"):
          assert machine.execute("echo out; exit 3") == (3, "out\n")
          assert machine.execute("false | true") == (1, "")
          assert machine.execute("true") == (0, "")
          assert machine.execute("printf 'no newline'") == (0, "no newline")
          assert machine.execute("echo before; exec sleep 30", timeout=1)[0] == 124
          assert machine.execute("echo out; exit 3", check_return=False) == (-1, "out\n")
          assert machine.execute("cat <<EOF\nhere\nEOF") == (0, "here\n")
          machine.execute("echo unread", check_output=False)
          assert machine.execute("false") == (1, "")

      with subtest("Bytes that are no UTF-8 are replaced, but an error when the status is not asked for"):
          assert machine.execute("printf '\\377'") == (0, "\ufffd")
          try:
              machine.execute("printf '\\377'", check_return=False)
          except UnicodeDecodeError:
              pass
          else:
              raise AssertionError("the invalid byte was accepted")

      with subtest("What a command printed before the machine went off arrives when the driver reads it only afterwards"):
          LATE = 15
          setattr(kind, receive, late)
          gone = machine.execute("echo bye; setsid -f sh -c 'sleep 3; poweroff -f' >/dev/null 2>&1", check_return=False)
          setattr(kind, receive, at_once)
          assert gone == (-1, "bye\n"), gone
          machine.wait_for_shutdown()
    '';
  }
else
  null
