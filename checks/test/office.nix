# ElyOffice (TASKS.md T71, T72): its document apps are the defaults for the types ElyOffice lists for them, and opening an ODT file in the session opens it in ElyDoc, which loads it and draws it; a new document has a Documents folder to save into.
{ pkgs, self, ... }:
let
  desktop = import ./lib/desktop.nix {
    inherit pkgs self;
    user = "alice";
  };
  office = self.packages.${pkgs.stdenv.hostPlatform.system}.ely-office or null;
  # The smallest ODF text document: the uncompressed mimetype first, the manifest and one paragraph.
  odt = pkgs.runCommand "plan.odt" { nativeBuildInputs = [ pkgs.zip ]; } ''
    mkdir META-INF
    printf %s application/vnd.oasis.opendocument.text > mimetype
    cat > META-INF/manifest.xml <<'EOF'
    <?xml version="1.0" encoding="UTF-8"?>
    <manifest:manifest xmlns:manifest="urn:oasis:names:tc:opendocument:xmlns:manifest:1.0" manifest:version="1.3">
      <manifest:file-entry manifest:full-path="/" manifest:media-type="application/vnd.oasis.opendocument.text"/>
      <manifest:file-entry manifest:full-path="content.xml" manifest:media-type="text/xml"/>
    </manifest:manifest>
    EOF
    cat > content.xml <<'EOF'
    <?xml version="1.0" encoding="UTF-8"?>
    <office:document-content xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0" office:version="1.3">
      <office:body><office:text><text:p>ElyOS</text:p></office:text></office:body>
    </office:document-content>
    EOF
    zip -X -0 $out mimetype
    zip -X -r $out META-INF content.xml
  '';
in
if office != null then
  pkgs.testers.runNixOSTest {
    name = "office";
    nodes.machine = {
      imports = [ desktop.node ];
      environment.systemPackages = [ pkgs.xdg-utils ];
    };
    extraPythonPackages = python: [ python.pillow ];
    testScript = ''
      ${desktop.pythonHelpers}
      ${desktop.ipcHelpers}
      ${desktop.pointerHelpers}
      ${desktop.imageHelpers}

      DOCUMENT_APPS = ["ely-doc", "ely-table", "ely-show", "ely-pdf", "ely-mark"]
      TYPES = [line.split("\t") for line in open("${office.types}").read().splitlines() if line]

      machine.start()
      wait_for_shell(machine)

      with subtest("Each type ElyOffice lists for a document app opens in that app by default"):
          for app, _, mime in TYPES:
              chosen = machine.succeed(user_shell(f"xdg-mime query default {mime}")).strip()
              if app in DOCUMENT_APPS:
                  assert chosen == f"{app}.desktop", (mime, chosen)

      # What the machine ran short of while ElyDoc started, on success too, to compare a failure with.
      def log_start():
          for command in ["cat /tmp/ely-office.log", "grep . /proc/pressure/*", "free -m", "top -b -n 1 -w 200 | head -n 25"]:
              machine.log(f"{command}: {machine.execute(command)[1]}")

      # Where the text is on the page ElyDoc draws, in pixels of the page: None without a page, the only solid white of the window, or without anything dark on it.
      def page_text(window):
          from PIL import ImageChops, ImageFilter
          page = window.convert("L").point(lambda value: 255 * (value == 255)).filter(ImageFilter.MinFilter(9)).getbbox()
          if page is None:
              return None
          red, green, blue = window.crop(page).split()
          return ImageChops.lighter(red, ImageChops.lighter(green, blue)).point(lambda value: 255 * (value < 96)).getbbox()

      with subtest("Opening an ODT file opens it in ElyDoc, which loads it and draws it"):
          machine.succeed(user_shell(f"hyprctl -i 0 eval {shlex.quote('hl.config({ animations = { enabled = false } })')}"))
          output = machine.succeed(user_shell(f"{QS} ipc call background toggle 2>&1"))
          assert output == "", repr(output)
          wait_for_output(machine, user_shell(f"{QS} ipc call background pausedScreens"), lambda output: output.strip() != "")
          screen = monitor()
          corner = (1, round(screen["height"] / screen["scale"]) - 1)
          pointer_at(*corner)
          machine.succeed(user_shell("cp ${odt} ~/plan.odt && chmod u+w ~/plan.odt"))
          machine.succeed(user_shell("setsid -f xdg-open ~/plan.odt > /tmp/ely-office.log 2>&1"))
          try:
              clients = wait_json("hyprctl -i 0 -j clients", lambda clients: any(c["class"] == "ely-doc" and c["mapped"] for c in clients))
          finally:
              log_start()
          client = next(c for c in clients if c["class"] == "ely-doc")
          machine.log(f"ElyDoc's window: {client['title']!r} at {client['at']}, {client['size']}")
          (x, y), (width, height) = client["at"], client["size"]
          # ElyOffice's crates/ely-office/src/open.rs logs this once the engine has loaded the file into a tab.
          log = wait_for_output(machine, "cat /tmp/ely-office.log", lambda output: "ely-doc: opened plan.odt as tab" in output)
          machine.log(log)
          box = tuple(round(value * screen["scale"]) for value in (x, y, x + width, y + height))

          # A caret alone is taller than wide.
          def has_line(picture):
              text = page_text(picture.crop(box))
              return text is not None and text[2] - text[0] > text[3] - text[1]

          with machine.nested("waiting for the paragraph to be drawn"):
              retry(lambda _: has_line(screenshot("office")), timeout=dt.timedelta(seconds=60))
          picture = wait_for_drawn(None, (x, y, width, height))
          picture.save(os.path.join(machine.out_dir, "office.png"))
          assert has_line(picture), "ElyDoc's window came to rest without the paragraph"

      with subtest("A new document has the Documents folder user-dirs.dirs names to save into"):
          # ElyOffice's crates/ely-office/src/save/paths.rs takes it from directories::UserDirs, which reads only this file on Linux.
          documents = machine.succeed(user_shell('. ~/.config/user-dirs.dirs && test -d "$XDG_DOCUMENTS_DIR" && echo "$XDG_DOCUMENTS_DIR"')).strip()
          assert documents == "/home/alice/Documents", documents
    '';
  }
else
  null
