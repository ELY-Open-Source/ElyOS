# The tray menu's close delay (checks/test/bar.nix, T27d2): one check for each change that can move the pointer, the open entry or a child menu's card (docs/design.md 2.10), in a pinned tray menu.

TRAY_OUT = "/tmp/ely-tray-test.out"

def tray_lines():
    return machine.succeed(f"cat {TRAY_OUT}").splitlines()

# Waits until the test tray program printed each of `lines` once more than in `before`.
def tray_printed(before, *lines):
    wait_for_output(machine, f"cat {TRAY_OUT}", lambda output: all(output.splitlines().count(line) > before.count(line) for line in lines))

# Has the pointer's next event send the test tray program the signal `name`: between two commands of the test a slow machine takes longer than the close delay.
def signal_on_move(name):
    program = " ".join(machine.succeed("pgrep -f '[e]ly-tray-test'").split())
    machine.succeed(f"systemd-run -E PATH sh -c 'head -c 1 </dev/input/mice >/dev/null && kill -{name} {program}'")
    machine.wait_until_succeeds("pgrep -x head", timeout=60)

def closings(log, text):
    return [int(ms) for ms in re.findall(rf"tray menu closing {text} ([0-9]+) ms after the pointer left it", log)]

def check_tray_closing(screen):
    with subtest("A child menu that grows under the still pointer cancels menuCloseDelay, closes menuCloseDelay after it shrinks off it, and does so when it grows and shrinks inside one delay (T27d2)"):
        pointer_to(bar_state()["tray"][0], screen)
        press("right")
        state = wait_bar(lambda state: state["popout"]["shown"] is True and state["popout"]["item"] == "tray" and len(state["popout"]["menu"]["entries"]) == 6 and state["popout"]["rect"]["width"] == state["popout"]["menu"]["entries"][0]["width"] + 2 * TOKENS["space"]["lg"])
        drawer, entries = state["popout"]["rect"], state["popout"]["menu"]["entries"]

        def beside(menu):
            return abs(menu["card"]["x"] - (drawer["x"] + drawer["width"])) < 0.5 or abs(menu["card"]["x"] + menu["card"]["width"] - drawer["x"]) < 0.5

        pointer_to(entries[0], screen)
        menu = tray_menu(lambda menu: menu["opened"] == 0 and menu["child"] is not None and len(menu["child"]["entries"]) == 4 and beside(menu))
        card = menu["card"]
        # Two rows below the card: off the drawer, the card and the safe triangle, on the pinned popout's surface; Alpha's four more rows reach it.
        below = (card["x"] + card["width"] / 2, card["y"] + card["height"] + 2 * menu["child"]["entries"][0]["height"])
        cursor, before = log_cursor(), tray_lines()
        signal_on_move("HUP")
        point_on(below, screen)
        tray_printed(before, "alpha entries 8")
        elapse(MENU_CLOSE / 1000 + 0.3)
        menu = bar_state()["popout"]["menu"]
        log = log_since(cursor)
        machine.log(f"tray menu after Alpha grew: {json.dumps(menu)}")
        assert menu["opened"] == 0 and menu["card"]["y"] + menu["card"]["height"] > below[1], (menu["card"], below)
        assert re.search(r"tray menu keeping Alpha open, the pointer is back on it [0-9]+ ms after it left", log), log[-3000:]
        cursor, before = log_cursor(), tray_lines()
        machine.succeed("pkill -HUP -f ely-tray-test")
        tray_printed(before, "alpha entries 4")
        menu = tray_menu(lambda menu: menu["opened"] == -1)
        log = wait_for_output(machine, log_since_cmd(cursor), lambda log: bool(closings(log, "Alpha")))
        assert menu["closedAfter"] >= MENU_CLOSE and closings(log, "Alpha") == [menu["closedAfter"]], (menu, log)
        # Grown 100 ms after the pointer left and shrunk 150 ms later: the close delay starts over at the shrink.
        pointer_to(entries[0], screen)
        tray_menu(lambda menu: menu["opened"] == 0 and menu["child"] is not None and len(menu["child"]["entries"]) == 4 and beside(menu))
        cursor, before = log_cursor(), tray_lines()
        signal_on_move("WINCH")
        point_on(below, screen)
        tray_printed(before, "alpha entries 8", "alpha entries 4")
        menu = tray_menu(lambda menu: menu["opened"] == -1)
        log = wait_for_output(machine, log_since_cmd(cursor), lambda log: "tray menu closing Alpha" in log)
        machine.log(f"tray menu after Alpha grew and shrank: {log[-3000:]}")
        kept = log.find("tray menu keeping Alpha open, the pointer is back on it")
        assert 0 <= kept < log.find("tray menu closing Alpha"), log[-3000:]
        assert menu["closedAfter"] >= MENU_CLOSE, menu

    with subtest("Two levels open: the deepest card shrinking off a still pointer closes every level after menuCloseDelay; with the pointer on the middle level nothing closes (T27d2)"):
        pointer_to(entries[0], screen)
        menu = tray_menu(lambda menu: menu["opened"] == 0 and menu["child"] is not None and len(menu["child"]["entries"]) == 4 and beside(menu))
        deep = menu["child"]["entries"][3]
        pointer_to(deep, screen)
        tray_menu(lambda menu: menu["child"] is not None and menu["child"]["opened"] == 3 and menu["child"]["child"] is not None and len(menu["child"]["child"]["entries"]) == 2)
        before = tray_lines()
        machine.succeed("pkill -HUP -f ely-tray-test")
        tray_printed(before, "alpha entries 8")
        tray_menu(lambda menu: menu["child"] is not None and menu["child"]["child"] is not None and len(menu["child"]["child"]["entries"]) == 6)
        # On Alpha deep, the middle level's open entry: the deepest card shrinking leaves both open.
        cursor, before = log_cursor(), tray_lines()
        machine.succeed("pkill -HUP -f ely-tray-test")
        tray_printed(before, "alpha entries 4")
        tray_menu(lambda menu: menu["child"] is not None and menu["child"]["child"] is not None and len(menu["child"]["child"]["entries"]) == 2)
        elapse(MENU_CLOSE / 1000 + 0.3)
        menu = bar_state()["popout"]["menu"]
        assert menu["opened"] == 0 and menu["child"]["opened"] == 3, menu
        assert "tray menu closing" not in log_since(cursor)
        before = tray_lines()
        machine.succeed("pkill -HUP -f ely-tray-test")
        tray_printed(before, "alpha entries 8")
        menu = tray_menu(lambda menu: menu["child"] is not None and menu["child"]["child"] is not None and len(menu["child"]["child"]["entries"]) == 6)
        pointer_to(menu["child"]["child"]["entries"][5], screen)
        tray_menu(lambda menu: menu["child"]["child"]["selected"] == 5)
        cursor, before = log_cursor(), tray_lines()
        machine.succeed("pkill -HUP -f ely-tray-test")
        tray_printed(before, "alpha entries 4")
        menu = tray_menu(lambda menu: menu["opened"] == -1)
        log = wait_for_output(machine, log_since_cmd(cursor), lambda log: bool(closings(log, "Alpha")))
        machine.log(f"tray menu after the deepest card shrank: {log[-3000:]}")
        assert menu["closedAfter"] >= MENU_CLOSE and closings(log, "Alpha") == [menu["closedAfter"]], menu
        assert all(ms >= MENU_CLOSE for ms in closings(log, "Alpha deep")), log[-3000:]

    with subtest("A scroll that takes the open entry from under a still pointer closes its child menu after menuCloseDelay (T27d2)"):
        click(entries[5])
        menu = tray_menu(lambda menu: menu["opened"] == 5 and menu["child"] is not None and len(menu["child"]["entries"]) == 30)
        pointer_to(menu["child"]["entries"][1], screen)
        tray_menu(lambda menu: menu["child"] is not None and menu["child"]["opened"] == 1)
        for _ in range(3):
            press("wheel-down")
        menu = tray_menu(lambda menu: menu["child"] is not None and menu["child"]["opened"] == -1)
        assert menu["child"]["closedAfter"] >= MENU_CLOSE, menu["child"]

    with subtest("A child menu opened by key while the pointer rests off it does not start menuCloseDelay when the pointer moves away (D17)"):
        click(entries[0])
        tray_menu(lambda menu: menu["opened"] == 0)
        machine.send_key("left")
        tray_menu(lambda menu: menu["opened"] == -1 and menu["selected"] == 0)
        point_on((100, 400), screen)
        tray_menu(lambda menu: menu["opened"] == -1 and menu["selected"] == -1)
        machine.send_key("down")
        tray_menu(lambda menu: menu["opened"] == -1 and menu["selected"] == 0)
        machine.send_key("right")
        tray_menu(lambda menu: menu["opened"] == 0 and menu["child"] is not None)
        cursor = log_cursor()
        point_on((20, 400), screen)
        elapse(MENU_CLOSE / 1000 + 0.3)
        menu = bar_state()["popout"]["menu"]
        log = log_since(cursor)
        assert menu["opened"] == 0 and "tray menu closing" not in log, (menu, log[-2000:])
        click(entries[5])
        tray_menu(lambda menu: menu["opened"] == 5 and menu["child"] is not None and len(menu["child"]["entries"]) == 30)

    with subtest("With Wide open the screen goes from 1280x800 to 1024x640 logical and back: the drawer stays between the frame's corners and the card keeps to the screen, beside the drawer (T27d2)"):

        def capped(width, height):
            def check(state):
                menu, drawer = state["popout"]["menu"], state["popout"]["rect"]
                card = menu["card"]
                return menu["opened"] == 5 and menu["child"] is not None and drawer["x"] >= FRAME + 2 * RADIUS - 0.5 and drawer["x"] + drawer["width"] <= width - FRAME - 2 * RADIUS + 0.5 and abs(card["height"] - height) < 0.5 and card["x"] >= -0.5 and card["x"] + card["width"] <= width + 0.5 and (card["x"] + card["width"] <= drawer["x"] + 0.5 or card["x"] >= drawer["x"] + drawer["width"] - 0.5)
            return check

        # Inside the card at both scales, so no change of the screen takes the pointer off it.
        point_on((100, 400), screen)
        for scale, width, height in [(1, 1280, 800), (1.25, 1024, 640), (1, 1280, 800)]:
            lua = 'hl.monitor({ output = "%s", mode = "1280x800@60", position = "0x0", scale = "%s" })' % (screen["name"], scale)
            machine.log(machine.succeed(user_shell(f"hyprctl -i 0 eval {shlex.quote(lua)}")))
            wait_json("hyprctl -i 0 -j monitors", lambda monitors: [round(m["width"] / m["scale"]) for m in monitors] == [width])
            wait_bar(capped(width, height))
        machine.send_key("esc")
        tray_menu(lambda menu: menu["opened"] == -1)
        machine.send_key("esc")
        pointer_away()
