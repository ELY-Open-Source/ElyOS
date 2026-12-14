# The bar test's state readers (checks/test/bar.nix): colours, the bar's state over IPC, the shell's log, monitors, and the check of popout lines.

BG, FOCUS, DANGER = rgb("bg"), rgb("focus"), rgb("danger")

def active_workspace(state):
    active = [slot["id"] for slot in state["workspaces"]["slots"] if slot["kind"] == "active"]
    assert len(active) <= 1, state["workspaces"]
    return active[0] if active else None

# Once its edges have arrived the capsule covers the active slot exactly.
def capsule_settled(state):
    active = [slot for slot in state["workspaces"]["slots"] if slot["kind"] == "active"]
    return len(active) == 1 and state["workspaces"]["capsule"] == {"visible": True, "x": active[0]["x"], "width": active[0]["width"], "height": BAR["workspaceActive"], "settled": True}

# Cursor of the last journal entry; log_since_cmd reads only ely-shell lines after it, avoiding full-log command output over the backdoor (which can arrive short past ~100 KiB, TASKS.md T27) and qs log's async file writer.
def log_cursor():
    cursor = machine.succeed("journalctl --no-pager -n 1 -o cat --show-cursor").splitlines()[-1]
    assert cursor.startswith("-- cursor: "), cursor
    return cursor.removeprefix("-- cursor: ")

def log_since_cmd(cursor):
    return f"journalctl --no-pager -q -t ely-shell -o cat --after-cursor={shlex.quote(cursor)}"

def log_since(cursor):
    return machine.succeed(log_since_cmd(cursor))

# Full ely-shell log of this boot via the shared directory, so large logs never arrive short over the backdoor (recording.py).
def shell_log():
    machine.succeed("journalctl --no-pager -b -t ely-shell -o cat >/tmp/ely-shell.log")
    machine.copy_from_machine("/tmp/ely-shell.log", "log")
    copied = os.path.join(machine.out_dir, "log", "ely-shell.log")
    with open(copied, "r", encoding="utf-8", errors="replace") as file:
        text = file.read()
    os.remove(copied)
    os.rmdir(os.path.dirname(copied))
    machine.succeed("rm -f /tmp/ely-shell.log")
    return text

# A popout is no wider than a preview and its lines end inside its padding; a line longer than its room elides, and a line starting with each text in `long` is among those.
def check_lines(popout, long):
    rect = popout["rect"]
    machine.log(f"{popout['item']} popout {rect}: {popout['lines']}")
    assert rect["width"] <= BAR["popoutPreview"] + 2 * GAP, popout
    for line in popout["lines"]:
        assert line["x"] + line["width"] <= rect["x"] + rect["width"] - GAP + 0.5 and line["truncated"] == (line["implicitWidth"] > line["width"] + 0.5), (line, rect)
    assert all(any(line["text"].startswith(text) and line["truncated"] for line in popout["lines"]) for text in long), (long, popout["lines"])

def popout_closed(state):
    return state["popout"]["engaged"] is False and state["popout"]["item"] == ""

# reserved is [left, top, right, bottom].
def wait_reserved(top):
    wait_json("hyprctl -i 0 -j monitors", lambda monitors: [m["reserved"] for m in monitors] == [[FRAME, top, FRAME, FRAME]])

def layer_namespaces():
    layers = json.loads(machine.succeed(user_shell("hyprctl -i 0 -j layers")))
    return [layer["namespace"] for screen in layers.values() for level in screen["levels"].values() for layer in level]

def darker(a, b):
    return all(x <= y for x, y in zip(a, b)) and sum(a) < sum(b)
