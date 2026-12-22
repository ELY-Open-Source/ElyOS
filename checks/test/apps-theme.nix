# Opens a GTK 3, a GTK 4 and a Qt window in the session: each window's background and entry have the token colours, the pointer drawn over it is the module's cursor theme, which Hyprland draws from its Hyprcursor files at a scale the XCursor ones have no size for, the icon theme and font each toolkit uses are the module's, ely-icons drawing an icon OmaPixIcon has and Adwaita one it lacks, and the Qt palette is TASKS.md T18's table; after a switch to changed tokens, a new Qt window has the new ones.
{
  pkgs,
  lib,
  self,
}:
let
  desktop = import ./lib/desktop.nix {
    inherit pkgs self;
    user = "alice";
  };
  python = pkgs.python3.withPackages (p: [
    p.pygobject3
    p.pyqt6
  ]);
  tokens = lib.importJSON ../../design/tokens.json;
  cursors = import ../../design/cursor.nix { inherit pkgs tokens; };
  # The Hyprcursor theme's pointer at 30 px, a size its XCursor theme lacks: 24 px at scale 1.25.
  scaledPointer =
    pkgs.runCommand "ely-test-pointer.png"
      {
        nativeBuildInputs = [
          pkgs.librsvg
          pkgs.unzip
        ];
      }
      ''
        unzip ${cursors}/share/icons/${cursors.themeName}/hyprcursors/default.hlc
        rsvg-convert --width 30 --height 30 --output $out default.svg
      '';
  # The specialisation's changed tokens: the window background and the font size.
  recoloured = lib.recursiveUpdate tokens {
    color.bg = "#2a3340";
    font.size.md = tokens.font.size.md + 2;
  };
  # A few widgets in the top-left corner; the rest of the window is bare background. After the first frame, writes the settings GTK uses and the entry's rectangle in window coordinates to the report file.
  gtkScript = pkgs.writeScript "ely-test-gtk" ''
    #!${python.interpreter}
    import json, os, sys
    import gi
    version, name, report = sys.argv[1:]
    from gi.repository import GLib
    GLib.set_prgname(name)
    gi.require_version("Gtk", version)
    from gi.repository import Gtk

    gtk4 = Gtk.get_major_version() == 4
    window = Gtk.Window(title=name)
    window.set_default_size(800, 600)
    box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=12, halign=Gtk.Align.START, valign=Gtk.Align.START, margin_top=24, margin_start=24)
    entry = Gtk.Entry(text=name)
    for widget in [Gtk.Label(label=name), entry, Gtk.Button(label=name), Gtk.CheckButton(label=name, active=True)]:
        box.append(widget) if gtk4 else box.add(widget)
    window.set_child(box) if gtk4 else window.add(box)

    def write_report():
        settings = Gtk.Settings.get_default()
        values = {key: settings.get_property(key) for key in ["gtk-theme-name", "gtk-icon-theme-name", "gtk-cursor-theme-name", "gtk-font-name"]}
        # The files an icon OmaPixIcon draws and one it lacks resolve to.
        icons = ["folder", "text-x-generic"]
        if gtk4:
            theme = Gtk.IconTheme.get_for_display(window.get_display())
            values["icons"] = {icon: theme.lookup_icon(icon, None, 64, 1, Gtk.TextDirection.NONE, 0).get_file().get_path() for icon in icons}
        else:
            values["icons"] = {icon: Gtk.IconTheme.get_default().lookup_icon(icon, 64, 0).get_filename() for icon in icons}
        if gtk4:
            found, bounds = entry.compute_bounds(window)
            assert found
            values["entry"] = [bounds.get_x(), bounds.get_y(), bounds.get_width(), bounds.get_height()]
        else:
            *_, x, y = entry.translate_coordinates(window, 0, 0)
            values["entry"] = [x, y, entry.get_allocated_width(), entry.get_allocated_height()]
        with open(report + ".part", "w") as out:
            json.dump(values, out)
        os.rename(report + ".part", report)

    def mapped(*_):
        clock = window.get_frame_clock()

        def painted(*_):
            clock.disconnect(handler)
            write_report()

        handler = clock.connect("after-paint", painted)

    window.connect("map", mapped)
    if gtk4:
        window.present()
        GLib.MainLoop().run()
    else:
        window.show_all()
        Gtk.main()
  '';
  # Built like a nixpkgs GTK app: wrapGAppsHook gives it the typelibs and the GSettings schemas.
  gtkApp =
    version: hook: gtk:
    pkgs.stdenv.mkDerivation {
      name = "ely-test-gtk${version}";
      dontUnpack = true;
      nativeBuildInputs = [
        hook
        pkgs.gobject-introspection
      ];
      buildInputs = [ gtk ];
      installPhase = "install -Dm755 ${gtkScript} $out/bin/ely-test-gtk${version}";
      preFixup = "gappsWrapperArgs+=(--add-flags ${version}.0)";
    };
  gtk3App = gtkApp "3" pkgs.wrapGAppsHook3 pkgs.gtk3;
  gtk4App = gtkApp "4" pkgs.wrapGAppsHook4 pkgs.gtk4;
  qtApp = pkgs.writeScript "ely-test-qt" ''
    #!${python.interpreter}
    import json, os, sys
    from PyQt6.QtCore import QPoint, Qt, QTimer
    from PyQt6.QtGui import QColor, QIcon, QPalette
    from PyQt6.QtWidgets import QApplication, QCheckBox, QLabel, QLineEdit, QPushButton, QVBoxLayout, QWidget
    name, report = sys.argv[1:]
    app = QApplication([name])
    app.setDesktopFileName(name)
    window = QWidget()
    window.setWindowTitle(name)
    window.resize(800, 600)
    layout = QVBoxLayout(window)
    layout.setAlignment(Qt.AlignmentFlag.AlignTop | Qt.AlignmentFlag.AlignLeft)
    entry = QLineEdit(name)
    # Fixed, so the reported rectangle holds after the compositor resizes the window.
    entry.setFixedWidth(200)
    check = QCheckBox(name)
    check.setChecked(True)
    for widget in [QLabel(name), entry, QPushButton(name), check]:
        layout.addWidget(widget)
    window.show()

    def roles(group):
        return {role.name: app.palette().color(group, role).name(QColor.NameFormat.HexArgb) for role in QPalette.ColorRole if role.name not in ("NoRole", "NColorRoles")}

    def shown():
        origin = entry.mapTo(window, QPoint(0, 0))
        darker = app.palette().color(QPalette.ColorGroup.Active, QPalette.ColorRole.Highlight)
        darker.setHsv(darker.hue(), darker.saturation(), darker.value() - 1)
        values = {
            "platform": app.platformName(),
            "style": app.style().name(),
            "icon": QIcon.themeName(),
            "font": [app.font().family(), app.font().pointSizeF()],
            "palette": {group: roles(getattr(QPalette.ColorGroup, group)) for group in ["Active", "Inactive", "Disabled"]},
            "darker": darker.name(QColor.NameFormat.HexArgb),
            "entry": [origin.x(), origin.y(), entry.width(), entry.height()],
        }
        with open(report + ".part", "w") as out:
            json.dump(values, out)
        os.rename(report + ".part", report)

    QTimer.singleShot(0, shown)
    app.exec()
  '';
in
if pkgs.stdenv.hostPlatform.isLinux then
  pkgs.testers.runNixOSTest (
    { nodes, ... }:
    {
      name = "apps-theme";
      nodes.machine = {
        imports = [ desktop.node ];
        specialisation.recoloured.configuration.ely.desktop.tokens = lib.mkForce recoloured;
      };
      extraPythonPackages = python: [ python.pillow ];
      testScript = ''
        import configparser
        import struct
        from typing import cast
        from PIL import Image

        ${desktop.pythonHelpers}
        ${desktop.ipcHelpers}
        ${desktop.pointerHelpers}
        ${desktop.imageHelpers}

        TOKENS = json.load(open("${../../design/tokens.json}"))
        SETTINGS = {}
        for name, text in [("gtk-3.0", ${
          builtins.toJSON nodes.machine.environment.etc."xdg/gtk-3.0/settings.ini".text
        }), ("gtk-4.0", ${builtins.toJSON nodes.machine.environment.etc."xdg/gtk-4.0/settings.ini".text})]:
            parser = configparser.ConfigParser()
            parser.read_string(text)
            SETTINGS[name] = parser["Settings"]
        CURSOR = SETTINGS["gtk-3.0"]["gtk-cursor-theme-name"]
        ICONS = SETTINGS["gtk-3.0"]["gtk-icon-theme-name"]
        COLOR = TOKENS["color"]
        RECOLOURED = json.loads(${builtins.toJSON (builtins.toJSON recoloured)})
        # TASKS.md T78's QPalette role to token table, with the alpha as in #AARRGGBB; Kvantum makes PlaceholderText 128/255 and the disabled HighlightedText 102/255 opaque.
        ACTIVE = {role: ("#ff", token) for role, token in {"WindowText": "fg", "Button": "surface", "Light": "hover", "Midlight": "overlay", "Dark": "sunken", "Mid": "border", "Text": "fg", "BrightText": "fg", "ButtonText": "fg", "Base": "surface", "Window": "bg", "Shadow": "shadow", "Highlight": "focus", "HighlightedText": "onAccent", "Link": "link", "LinkVisited": "link", "AlternateBase": "surface", "ToolTipBase": "tooltipBg", "ToolTipText": "tooltipFg", "Accent": "focus"}.items()} | {"PlaceholderText": ("#80", "fg")}
        DISABLED = ACTIVE | {role: ("#ff", "fgDisabled") for role in ["WindowText", "Text", "BrightText", "ButtonText"]} | {"HighlightedText": ("#66", "onAccent")}
        # Inset from the window's bottom-right corner, clear of the border and the rounded corner.
        INSET = 24
        # Inset from an entry's right end: inside its border, past its short text.
        ENTRY_INSET = 6
        TOLERANCE = 2
        CURSOR_SIZE = 24
        CURSOR_TOLERANCE = 8

        def token_rgb(token, color=COLOR):
            return tuple(int(color[token][i:i + 2], 16) for i in (1, 3, 5))

        def xcursor(path, size):
            """Returns width, height, hotspot and premultiplied ARGB pixels of the image of nominal size `size` in an Xcursor file."""
            data = open(path, "rb").read()
            magic, header, _, count = struct.unpack_from("<4sIII", data, 0)
            assert magic == b"Xcur", path
            for index in range(count):
                kind, nominal, position = struct.unpack_from("<III", data, header + 12 * index)
                if kind == 0xFFFD0002 and nominal == size:
                    width, height, xhot, yhot = struct.unpack_from("<4I", data, position + 16)
                    return width, height, xhot, yhot, struct.unpack_from(f"<{width * height}I", data, position + 36)
            raise AssertionError(f"{path}: no {size} px image")

        # A window then shows in one change of the screen; a reboot brings back both the animations and the drift.
        def hold_screen():
            machine.succeed(user_shell(f"hyprctl -i 0 eval {shlex.quote('hl.config({ animations = { enabled = false } })')}"))
            ipc_void("background", "toggle")
            wait_ipc(lambda paused: paused != "", "background", "pausedScreens")

        # The window, the values it reported and the screen before it opened.
        def open_window(name, command):
            report = f"/tmp/{name}.json"
            before = screenshot(f"{name}-before")
            dispatch(f'hl.dsp.exec_cmd("{command} {report}")')
            clients = wait_json("hyprctl -i 0 -j clients", lambda clients: any(c["class"] == name and c["mapped"] for c in clients))
            client = next(c for c in clients if c["class"] == name)
            values = json.loads(wait_for_output(machine, f"cat {report}", lambda output: output != ""))
            machine.log(f"{name}: {client} {values}")
            return client, values, before

        def matches(name, what, picture, point, token, color):
            sample = cast(tuple[int, int, int], picture.getpixel(point))
            machine.log(f"{name}: {what} {sample} at {point}, {token} {token_rgb(token, color)}")
            return all(abs(a - b) <= TOLERANCE for a, b in zip(sample, token_rgb(token, color)))

        # Samples the window once it is drawn and still, changed from `before`.
        def colours(name, client, entry, before, color=COLOR):
            (x, y), (w, h) = client["at"], client["size"]
            ex, ey, ew, eh = entry
            picture = wait_for_drawn(before, (x, y, w, h)).crop((x, y, x + w, y + h))
            picture.save(os.path.join(machine.out_dir, f"apps-{name}.png"))
            samples = [matches(name, "background", picture, (w - 1 - INSET, h - 1 - INSET), "bg", color), matches(name, "entry", picture, (round(ex + ew) - ENTRY_INSET, round(ey + eh / 2)), "sunken", color)]
            assert all(samples), f"{name}: background or entry is not the token colour, see the log above"

        def cursor(name, client, image, scale=1.0):
            """Puts the pointer over the window's bare background and compares the drawn pointer with the theme's own image over that background."""
            (x, y), (w, h) = client["at"], client["size"]
            # Multiples of 4, so scale 1.25 puts the pointer on a whole pixel.
            px, py = (x + w // 2) // 4 * 4, (y + h * 3 // 4) // 4 * 4
            dispatch(f"hl.dsp.cursor.move({{ x = {px}, y = {py} }})")
            px, py = round(px * scale), round(py * scale)
            width, height, xhot, yhot, pixels = image
            background = token_rgb("bg")
            expected = [tuple((p >> shift & 0xFF) + b * (255 - (p >> 24)) // 255 for shift, b in zip((16, 8, 0), background)) for p in pixels]
            path = os.path.join(machine.out_dir, f"cursor-{name}.png")

            def drawn(last_try):
                machine.screenshot(path)
                region = Image.open(path).convert("RGB").crop((px - xhot, py - yhot, px - xhot + width, py - yhot + height))
                shown = [cast(tuple[int, int, int], region.getpixel((i % width, i // width))) for i in range(width * height)]
                worst = max(abs(a - b) for got, want in zip(shown, expected) for a, b in zip(got, want))
                machine.log(f"{name}: the drawn pointer differs from {CURSOR}'s by at most {worst}")
                if last_try and worst > CURSOR_TOLERANCE:
                    raise AssertionError(f"{name}: the drawn pointer differs from {CURSOR}'s by {worst}, more than {CURSOR_TOLERANCE}")
                return worst <= CURSOR_TOLERANCE

            retry(drawn, timeout=dt.timedelta(seconds=60))
            # Kept only when the check fails; docs/screenshots takes every picture in the output.
            os.remove(path)

        def close(client):
            machine.succeed(f"kill {client['pid']}")
            wait_json("hyprctl -i 0 -j clients", lambda clients: all(c["pid"] != client["pid"] for c in clients))

        CURSOR_IMAGE = xcursor(f"${cursors}/share/icons/{CURSOR}/cursors/default", CURSOR_SIZE)
        SCALED_POINTER = Image.open("${scaledPointer}").convert("RGBA").convert("RGBa")
        # The pointer's hotspot is its top left corner at every size.
        SCALED_IMAGE = (*SCALED_POINTER.size, 0, 0, [a << 24 | r << 16 | g << 8 | b for r, g, b, a in struct.iter_unpack("4B", SCALED_POINTER.tobytes())])

        machine.start()
        wait_for_shell(machine)
        hold_screen()
        monitors = json.loads(machine.succeed(user_shell("hyprctl -i 0 -j monitors")))
        assert len(monitors) == 1 and monitors[0]["scale"] == 1, monitors

        with subtest("The cursor theme's license text and attribution, and the icon theme's license, are installed"):
            licenses = f"/run/current-system/sw/share/licenses/{CURSOR}"
            machine.succeed(f"test -s {licenses}/CC-BY-SA-4.0.txt")
            machine.log(machine.succeed(f"cat {licenses}/ATTRIBUTION"))
            machine.succeed("grep -q 'MIT License' /run/current-system/sw/share/licenses/ely-icons/LICENSE")

        for version, command in [("3", "${gtk3App}/bin/ely-test-gtk3"), ("4", "${gtk4App}/bin/ely-test-gtk4")]:
            with subtest(f"A GTK {version} window has the token colours, the module's theme, icons and font, and draws the module's cursor"):
                name = f"gtk{version}"
                client, values, before = open_window(name, f"{command} {name}")
                expected = SETTINGS[f"gtk-{version}.0"]
                for key in ["gtk-theme-name", "gtk-icon-theme-name", "gtk-cursor-theme-name", "gtk-font-name"]:
                    assert values[key] == expected[key], f"{name}: {key} is {values[key]!r}, the module sets {expected[key]!r}"
                assert "/share/icons/ely-icons/" in values["icons"]["folder"], values["icons"]
                assert "/share/icons/Adwaita/" in values["icons"]["text-x-generic"], values["icons"]
                colours(name, client, values["entry"], before)
                cursor(name, client, CURSOR_IMAGE)
                # A second window takes the focus; the first one's entry keeps the token colour in the backdrop state.
                other, _, before = open_window(f"{name}-other", f"{command} {name}-other")
                wait_json("hyprctl -i 0 -j activewindow", lambda active: active.get("pid") == other["pid"])
                client = next(c for c in json.loads(machine.succeed(user_shell("hyprctl -i 0 -j clients"))) if c["pid"] == client["pid"])
                colours(f"{name}-backdrop", client, values["entry"], before)
                close(other)
                close(client)

        def assert_qt(values, tokens):
            assert values["platform"] == "wayland", values
            assert values["icon"] == ICONS, values
            assert values["font"] == [tokens["font"]["family"]["sans"], tokens["font"]["size"]["md"] * 0.75], values
            color = tokens["color"]
            assert values["style"] == "kvantum", values
            expected = {group: {role: alpha + color[token][1:] for role, (alpha, token) in table.items()} for group, table in [("Active", ACTIVE), ("Inactive", ACTIVE), ("Disabled", DISABLED)]}
            # Kvantum keeps the inactive highlight one step darker than the active one, for a Qt bug.
            expected["Inactive"]["Highlight"] = values["darker"]
            assert values["palette"] == expected, f"palette {values['palette']}, expected {expected}"

        QT_FILES = ["qt6ct/qt6ct.conf", "Kvantum/kvantum.kvconfig"]

        # home-manager links each file through store links of its generation to the fixed system path.
        def assert_qt_linked():
            for name in QT_FILES:
                hops = [machine.succeed(user_shell(f"echo ~/.config/{name}")).strip()]
                while hops[-1].startswith("/nix/store/") or len(hops) == 1:
                    hops.append(machine.succeed(f"readlink {shlex.quote(hops[-1])}").strip())
                assert hops[-1] == f"/etc/xdg/{name}", f"~/.config/{name} links through {hops}"

        with subtest("A file put in place of a Qt link is renamed to .pre-ely at the next boot, replacing an older backup, and the link is back (D38)"):
            assert_qt_linked()
            for name in QT_FILES:
                machine.succeed(user_shell(f"cd ~/.config && echo older > {name}.pre-ely && rm {name} && echo replaced > {name}"))
            machine.shutdown()
            machine.start()
            wait_for_shell(machine)
            hold_screen()
            machine.succeed(f"systemctl is-active home-manager-{USER}.service")
            assert_qt_linked()
            for name in QT_FILES:
                backup = machine.succeed(user_shell(f"cat ~/.config/{name}.pre-ely")).strip()
                assert backup == "replaced", f"{name}.pre-ely holds {backup!r}"

        with subtest("A Qt window has Kvantum's style with the token colours, the module's icons and font, and draws the module's cursor"):
            client, values, before = open_window("qt", "${qtApp} qt")
            assert_qt(values, TOKENS)
            colours("qt", client, values["entry"], before)
            cursor("qt", client, CURSOR_IMAGE)

        with subtest("At scale 1.25 the pointer is the Hyprcursor theme's drawing at 30 px, a size the XCursor theme lacks"):
            def set_scale(scale):
                lua = f'hl.monitor({{ output = "{monitors[0]["name"]}", mode = "preferred", position = "auto", scale = "{scale}" }})'
                machine.succeed(user_shell(f"hyprctl -i 0 eval {shlex.quote(lua)}"))
                wait_json("hyprctl -i 0 -j monitors", lambda screens: screens[0]["scale"] == scale)

            before_size = client["size"]
            set_scale(1.25)
            clients = wait_json("hyprctl -i 0 -j clients", lambda clients: any(c["pid"] == client["pid"] and c["size"] != before_size for c in clients))
            cursor("qt-scaled", next(c for c in clients if c["pid"] == client["pid"]), SCALED_IMAGE, 1.25)
            machine.screenshot("apps-cursor")
            set_scale(1.0)
            close(client)

        with subtest("After a system switch to changed tokens, a new Qt window has the new colours and font"):
            machine.succeed("/run/current-system/specialisation/recoloured/bin/switch-to-configuration test")
            # The link is not rebuilt: the system file behind its fixed path changed.
            assert_qt_linked()
            client, values, before = open_window("qt-recoloured", "${qtApp} qt-recoloured")
            assert_qt(values, RECOLOURED)
            colours("qt-recoloured", client, values["entry"], before, RECOLOURED["color"])
            close(client)
        assert_shell_kept(machine)
      '';
    }
  )
else
  null
