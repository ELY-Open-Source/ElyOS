# The lock test's readers (checks/test/lock.nix), after desktop.nix's helpers with LOCK and UNLOCKED set: the lock process's state, its units and card motions, and the shell's lock: lines.

def wait_locked(node, locked, shell=user_shell):
    """Wait until Hyprland itself reports the session lock as locked or not."""
    wait_for_output(node, shell("hyprctl -i 0 locked"), lambda output: output == ("true\n" if locked else "false\n"))

def parse(output):
    try:
        return json.loads(output)
    except json.JSONDecodeError:
        return None

def lock_state(node, predicate):
    """Wait for the lock process's own state (lock state over its IPC) to satisfy predicate; while it starts or is gone the call answers with an error."""
    command = user_shell("env -u QS_CONFIG_PATH " + qs_line("ipc", "-p", "/etc/ely/lock", "call", "--", "lock", "state"))
    output = wait_for_output(node, command, lambda output: parse(output) is not None and predicate(parse(output)))
    state = json.loads(output)
    node.log(f"lock: {json.dumps(state, ensure_ascii=False)}")
    return state

def shell_state(node, predicate):
    return json.loads(wait_for_output(node, user_shell(ipc_line("lock", "state")), lambda output: parse(output) is not None and predicate(parse(output))))

def lock_lines(log):
    return [line.split("qml: ", 1)[1] for line in log.splitlines() if "qml: lock: " in line]

def shell_lines(node, seen=0, count=0, shell=user_shell):
    """The main shell's lock: lines after its first seen ones, waiting for count of them; its idle monitor logs each change of isIdle."""
    log = wait_for_output(node, shell(qs_line("log", "--no-color")), lambda log: len(lock_lines(log)) >= seen + count, whole=True)
    return lock_lines(log)[seen : seen + count] if count else lock_lines(log)[seen:]

def idle_unlock(node, password, shell=user_shell):
    """Type password into an idle lock and check the shell's lines in the order idle and the confirmed unlock came: the unlock first, then the next idle timeout locks; or idle first, then the shell locks again once the lock ends.
    Either way the lock screen and its unit end, and a new lock screen in a unit of a new name holds the compositor's lock."""
    [unit] = lock_units(node, shell)
    pids = lock_pids(node)
    seen = len(shell_lines(node, shell=shell))
    node.send_chars(password + "\n")
    first = shell_lines(node, seen, 2, shell)
    assert first[0] == "lock: input resumed", first
    if first[1] == UNLOCKED:
        rest = ["lock: idle timeout reached", "lock: starting the lock screen"]
    else:
        assert first[1] == "lock: idle timeout reached", first
        rest = ["lock: the lock screen is already starting or running", UNLOCKED, "lock: still idle after the unlock, starting the lock screen again"]
    lines = shell_lines(node, seen + 2, len(rest), shell)
    assert lines == rest, (first, lines)
    node.log(f"shell: {first + lines}")
    for pid in pids:
        node.wait_until_fails(f"kill -0 {pid}", timeout=60)
    wait_for_output(node, "true", lambda _: len(lock_units(node, shell)) == 1 and lock_units(node, shell) != [unit])
    wait_locked(node, True, shell)
    assert len(lock_pids(node)) == 1 and lock_pids(node) != pids, (lock_pids(node), pids)

def shown(state):
    card = state["card"]
    return state["locked"] and state["secure"] and card is not None and card["visible"] and card["focused"] and card["windowActive"]

def settled(state):
    return shown(state) and state["card"]["settled"]

def card_motions():
    """The lock card's motions every lock process logged so far, oldest first: (kind, frames); the square's are [ms, rotation, width, height], the card's [ms, right edge, bottom edge]."""
    journal = whole_output(machine, "journalctl --no-pager -o cat")
    return [(kind, json.loads(frames)) for kind, frames in re.findall(r"lock: card (square|expand|shrink) ended; frames (\[.*\])", journal)]

def journal_mark():
    """The journal's current end, for --after-cursor."""
    return machine.succeed("journalctl --no-pager -n 1 -o cat --show-cursor").splitlines()[-1].removeprefix("-- cursor: ")

def lock_pids(node):
    status, output = node.execute(LOCK)
    return output.split() if status == 0 else []

def lock_units(node, shell=user_shell):
    """The lock units systemd runs for this user, one per locked Hyprland instance."""
    output = node.succeed(shell("systemctl --user list-units --state=active --plain --no-legend 'ely-lock*'"))
    return [line.split()[0] for line in output.splitlines() if line.strip()]

def lock_instances(node):
    """The Hyprland instance of each lock unit, named ely-lock-<instance>-<UUID>.service."""
    instances = []
    for unit in lock_units(node):
        match = re.fullmatch(r"ely-lock-(.+)-[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}\.service", unit)
        assert match is not None, unit
        instances.append(match.group(1))
    return instances
