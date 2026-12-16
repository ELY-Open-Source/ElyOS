# Each test-* driver script's syntax tree references nothing named sleep outside one copy of lib/elapse.py (AGENTS.md rule 5); shell sleeps in command strings, getattr or exec, and programs run in the guest are out of its reach.
{
  pkgs,
  lib,
  self,
  ...
}:
if pkgs.stdenv.hostPlatform.isLinux then
  let
    tests = lib.filterAttrs (
      name: _: lib.hasPrefix "test-" name
    ) self.checks.${pkgs.stdenv.hostPlatform.system};
    scripts = pkgs.writeText "test-scripts.json" (
      builtins.toJSON (
        lib.mapAttrs (
          _: check:
          if check ? config then builtins.unsafeDiscardStringContext check.config.testScriptString else null
        ) tests
      )
    );
    script = pkgs.writeText "test-no-sleep.py" ''
      import ast, json, sys

      ELAPSE = open(sys.argv[1]).read()
      CANONICAL = ast.dump(ast.parse(ELAPSE).body[0])

      def violations(text):
          tree = ast.parse(text)
          kept = [node for node in tree.body if ast.dump(node) != CANONICAL]
          found = [] if len(tree.body) - len(kept) <= 1 else ["elapse is defined more than once"]
          for node in ast.walk(ast.Module(kept, [])):
              named = getattr(node, "attr", None) if isinstance(node, ast.Attribute) else getattr(node, "id", None) if isinstance(node, ast.Name) else None
              if named == "sleep" or isinstance(node, ast.alias) and "sleep" in (node.name, node.asname):
                  found.append(f"line {node.lineno}: {ast.get_source_segment(text, node) or ast.dump(node)}")
          return found

      # Each of these must fail and the bare helper must pass, or the rule itself is broken.
      CONTROLS = {
          "a direct sleep": ELAPSE + "machine.sleep(1)\n",
          "a sleep in place of the docstring": ELAPSE.replace(ELAPSE.splitlines()[1].strip(), "machine.sleep(1)"),
          "a sleep in a default argument": ELAPSE.replace("(seconds)", "(seconds=time.sleep(1))", 1),
          "no docstring": "\n".join(line for index, line in enumerate(ELAPSE.splitlines()) if index != 1) + "\n",
          "an alias": ELAPSE + "nap = time.sleep\nnap(1)\n",
          "an imported alias": ELAPSE + "from time import sleep as nap\nnap(1)\n",
          "a method named elapse": ELAPSE + "class Other:\n    def elapse(self):\n        machine.sleep(1)\n",
          "a second elapse": ELAPSE + ELAPSE,
      }
      broken = [name for name, text in CONTROLS.items() if not violations(text)] + (["the bare helper"] if violations(ELAPSE) else [])
      assert not broken, f"the rule misjudges: {broken}"

      found = []
      for name, text in sorted(json.load(open(sys.argv[2])).items()):
          if text is None:
              print(f"{name}: not a NixOS test, no driver script to check")
              continue
          found += [f"{name}: {v}" for v in violations(text)]
      print("\n".join(found))
      sys.exit(1 if found else 0)
    '';
  in
  pkgs.runCommand "rule-test-no-sleep" { nativeBuildInputs = [ pkgs.python3 ]; } ''
    python3 ${script} ${../test/lib/elapse.py} ${scripts}
    touch $out
  ''
else
  null
