GIT = "git -c user.name=test -c user.email=test@localhost -C /etc/nixos"
IDLE, LOGIN, THEME, FONT, PLACE = (STRINGS[f"settings.{name}.label"] for name in ["idle_lock", "auto_login", "apps_theme", "font", "weather"])
PANELS = [STRINGS[f"settings.panel.{name}"] for name in ["control_center", "ai", "weather", "session"]]
ROWS = [IDLE, LOGIN, THEME, FONT, PLACE, *PANELS]
DEFAULT, NOWHERE = STRINGS["settings.font.default"], STRINGS["settings.weather.none"]
ON, NEVER = STRINGS["settings.value.on"], STRINGS["settings.idle_lock.never"]

# The host flake the installer writes, with no settings, whose system is the one that runs.
def install(host, system):
    machine.succeed(f"mkdir -p /etc/nixos && git -C /etc/nixos init -b main && printf '%s' {shlex.quote(host)} > /etc/nixos/flake.nix && echo '{{}}' > /etc/nixos/ely-settings.json && {GIT} add . && {GIT} commit -m install && {GIT} notes --ref ely-system add -m {system} main")
    machine.succeed("systemctl restart ely-configd.service")
    wait_for_output(machine, "journalctl -b -o cat -t ely-shell", lambda output: "launcher: is the session's polkit agent" in output)

# The launcher's QML of the shell that runs gave no warning.
def check_warnings():
    journal = machine.succeed(user_shell(qs_line("log", "--no-color")))
    warnings = [line for line in journal.splitlines() if "modules/launcher/" in line and 'Signal detected: "shownChanged"' not in line]
    assert warnings == [], warnings

def fill(key, **values):
    text = STRINGS[key]
    for name, value in values.items():
        text = text.replace("{" + name + "}", str(value))
    return text

def minutes(count):
    return fill("settings.idle_lock.minutes", minutes=count)

def summary(before, after, setting=IDLE):
    return fill("settings.change.summary", setting=setting, **{"from": before, "to": after})

def wait_state(predicate, timeout=60):
    state = json.loads(wait_for_output(machine, ipc_command("launcher", "state"), lambda output: predicate(json.loads(output)), timeout))
    machine.log(f"launcher state: {json.dumps(state, ensure_ascii=False)}")
    return state

def titles(state):
    return [row["title"] for row in state["rows"]]

# Waits until the settings show exactly these titles from the capsule up, at rest and with the keyboard.
def wait_rows(expected, timeout=60):
    return wait_state(lambda state: state["layer"] == "settings" and titles(state) == expected and state["focused"] and state["settled"], timeout)

# The end of a system switch: 10 to 30 s here, over 60 s on a loaded host.
def wait_switched(expected):
    return wait_rows(expected, timeout=300)

# Moves the selection to the row with this title and presses Enter.
def choose(title):
    state = wait_state(lambda state: title in titles(state) and state["focused"])
    for _ in range(titles(state).index(title) - state["selected"]):
        machine.send_key("up")
    wait_state(lambda state: title in titles(state) and state["selected"] == titles(state).index(title))
    machine.send_key("ret")

def open_settings():
    machine.send_key("meta_l-spc")
    wait_state(lambda state: state["shown"] and state["focused"])
    machine.send_chars("settings")
    wait_state(lambda state: state["query"] == "settings" and STRINGS["settings.title"] in titles(state))
    choose(STRINGS["settings.title"])
    wait_state(lambda state: state["layer"] == "settings" and state["query"] == "" and state["focused"] and state["settled"])

def closed():
    wait_state(lambda state: not state["shown"] and not state["visible"])

def close():
    ipc_void("launcher", "close")
    closed()

def proposals():
    return machine.succeed(f"{GIT} for-each-ref --format='%(refname:short)' refs/heads/proposal").split()

# Waits until the change's layer shows exactly these titles from the capsule up.
def wait_change(expected):
    return wait_state(lambda state: state["layer"] == "settings" and titles(state) == expected)

# Waits until the change the settings tell so can be applied.
def wait_applicable(telling):
    return wait_state(lambda state: state["layer"] == "settings" and titles(state)[:2] == [STRINGS["settings.change.apply"], STRINGS["settings.change.discard"]] and titles(state)[-1] == telling)

# Waits until the change from before to after can be applied.
def wait_ready(before, after, setting=IDLE):
    return wait_applicable(summary(before, after, setting))

def running():
    return machine.succeed("readlink -f /run/current-system").strip()

def wait_news(key, setting=IDLE):
    expected = {"app": STRINGS["settings.title"], "summary": fill(key, setting=setting), "body": ""}
    wait_ipc(lambda output: json.loads(output) == expected, "notifications", "latest")

def type_password(password):
    wait_state(lambda state: state["layer"] == "auth" and state["answerable"] and state["focused"] and state["placeholder"] == STRINGS["auth.password.placeholder"])
    machine.send_chars(f"{password}\n")
