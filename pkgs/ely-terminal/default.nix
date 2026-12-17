# ELY Terminal built from its source (PRD 4.4 item 1): the binary, its desktop entry and its icon.
{
  lib,
  craneLib,
  vendor,
  runtimeLibraries,
  pkg-config,
  makeWrapper,
  curl,
  xdg-utils,
  bashInteractive,
  coreutils,
  fish,
  git,
  ncurses,
  xvfb,
  zsh,
  src,
}:
let
  id = "com.zacharyzhang.elyterminal";
  # One program per file, so a running sleep is named sleep and not coreutils.
  separateCoreutils = coreutils.override { singleBinary = false; };
  common = {
    inherit src;
    cargoVendorDir = vendor src;
    cargoExtraArgs = "--locked --package elyterminal";
    strictDeps = true;
    nativeBuildInputs = [ pkg-config ];
    buildInputs = runtimeLibraries;
  };
in
craneLib.buildPackage (
  common
  // {
    # Dependencies build against vendor/xim-ctext, a patched crate the dummy source would empty.
    cargoArtifacts = craneLib.buildDepsOnly (
      common
      // {
        extraDummyScript = "rm -r $out/vendor/xim-ctext && cp -r --no-preserve=mode ${src}/vendor/xim-ctext $out/vendor/";
      }
    );
    # Forwards each ended command to elyd and opens the ctl socket elyd decides (PRD 4.4 item 3, TASKS.md T53).
    patches = [ ./patches/elyd.patch ];
    # The sandbox has no /bin/sleep or /bin/bash, and its /bin/sh, busybox, runs only under its own name.
    postPatch = ''
      substituteInPlace src/term/busy/tests.rs --replace-fail '"/bin/sleep"' '"${separateCoreutils}/bin/sleep"'
      substituteInPlace src/term/pty/tests.rs --replace-fail 'symlink("/bin/sh"' 'symlink("${bashInteractive}/bin/sh"'
      substituteInPlace src/term/pty/resets.rs src/term/shell/tests/resets.rs --replace-fail '"/bin/bash"' '"${bashInteractive}/bin/bash"'
    '';
    # Upstream's tests start these shells, git, clear and Xvfb, and open libwayland.
    nativeCheckInputs = [
      bashInteractive
      fish
      git
      ncurses
      xvfb
      zsh
    ];
    # A temporary folder apart from the source, and an XDG_DATA_DIRS short enough for one screen line.
    preCheck = ''
      export TMPDIR=$(mktemp -d)
      export HOME=$(mktemp -d) PATH=${separateCoreutils}/bin:$PATH XDG_DATA_DIRS=${fish}/share
      export LD_LIBRARY_PATH=${lib.makeLibraryPath runtimeLibraries}
    '';
    nativeBuildInputs = common.nativeBuildInputs ++ [ makeWrapper ];
    postInstall = ''
      install -Dm644 packaging/linux/${id}.desktop $out/share/applications/${id}.desktop
      install -Dm644 assets/icons/elyterminal.svg $out/share/icons/hicolor/scalable/apps/${id}.svg
    '';
    postFixup = ''
      patchelf --add-rpath ${lib.makeLibraryPath runtimeLibraries} $out/bin/elyterminal
      # The programs upstream's deb and rpm depend on.
      wrapProgram $out/bin/elyterminal --suffix PATH : ${
        lib.makeBinPath [
          git
          curl
          xdg-utils
        ]
      }
    '';
    passthru = {
      appId = id;
      desktopId = "${id}.desktop";
    };
    meta = {
      license = lib.licenses.mit;
      mainProgram = "elyterminal";
    };
  }
)
