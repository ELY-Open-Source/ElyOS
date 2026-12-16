# Each test-* driver script's syntax tree references nothing named sleep outside one copy of lib/elapse.py (AGENTS.md rule 5), and no fail or wait_until_fails command holds a pipe, a pipe node of bashlex's grammar (parser.py p_pipeline), or is one bashlex cannot parse (T48a); out of its reach: shell sleeps in command strings, commands that are not string literals (variables, calls, concatenation, formatting), pipes inside a quoted nested shell such as su -c '…', the && and ; forms set -e also hides, getattr or exec, and programs run in the guest.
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
      import bashlex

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
          for node in ast.walk(tree):
              if isinstance(node, ast.Call) and isinstance(node.func, ast.Attribute) and node.func.attr in ("fail", "wait_until_fails"):
                  for arg in node.args + [keyword.value for keyword in node.keywords]:
                      try:
                          piped = pipes(arg)
                      except (bashlex.errors.ParsingError, NotImplementedError) as error:
                          found.append(f"line {node.lineno}: bashlex cannot check this command ({type(error).__name__}: {error}): {ast.get_source_segment(text, node)}")
                          continue
                      if piped:
                          found.append(f"line {node.lineno}: a negative check through a pipe passes when any command in it fails; assert on succeed's or execute's output: {ast.get_source_segment(text, node)}")
          return found

      def pipes(arg):
          """Whether arg, a string or an f-string with each placeholder read as X, is a shell command holding a pipe."""
          parts = [arg] if isinstance(arg, ast.Constant) and isinstance(arg.value, str) else arg.values if isinstance(arg, ast.JoinedStr) else []
          if not parts:
              return False
          command = "".join(part.value if isinstance(part, ast.Constant) else "X" for part in parts)
          kinds = []
          class Kinds(bashlex.ast.nodevisitor):
              def visitnode(self, node):
                  kinds.append(node.kind)
          for tree in bashlex.parse(command):
              Kinds().visit(tree)
          return "pipe" in kinds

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
          "a negative check through a pipe": ELAPSE + 'machine.fail("journalctl | grep -F x")\n',
          "a waited negative check through a pipe in an f-string": ELAPSE + 'machine.wait_until_fails(f"cat {path} | grep x", timeout=5)\n',
          "a pipe in a keyword argument": ELAPSE + 'machine.wait_until_fails(command="journalctl | grep x")\n',
          "a pipe right after a subshell": ELAPSE + 'machine.fail("(journalctl)|grep x")\n',
          "a pipe of both streams": ELAPSE + 'machine.fail("journalctl |& grep x")\n',
          "a pipe after a word holding #": ELAPSE + 'machine.fail("echo x#y | grep x")\n',
          "a pipe in a command substitution": ELAPSE + "machine.wait_until_fails(\"test \\\"$(sed 1p f | cut -f1)\\\" = 5\")\n",
          "a pipe in backticks": ELAPSE + 'machine.fail("test `a | b` = 5")\n',
          "a pipe in a process substitution": ELAPSE + 'machine.fail("diff <(a | b) f")\n',
          "a pipe in a subshell": ELAPSE + 'machine.fail("(a | b)")\n',
          "a pipe in a brace group": ELAPSE + 'machine.fail("{ a | b; }")\n',
          "a pipe in an if": ELAPSE + 'machine.fail("if a | b; then c; fi")\n',
          "a pipe in a for": ELAPSE + 'machine.fail("for i in 1; do a | b; done")\n',
          "a pipe in a while": ELAPSE + 'machine.fail("while a | b; do c; done")\n',
          "a pipe in an until": ELAPSE + 'machine.fail("until a; do b | c; done")\n',
          "a pipe in a function": ELAPSE + 'machine.fail("f() { a | b; }; f")\n',
          "a negated pipe": ELAPSE + 'machine.fail("! a | b")\n',
          "a case, which bashlex cannot parse": ELAPSE + 'machine.fail("case x in a|b) c;; esac")\n',
          "a [[ test, which bashlex cannot parse": ELAPSE + 'machine.fail("[[ -e f ]]")\n',
          "a time, which bashlex cannot parse": ELAPSE + 'machine.fail("time a | b")\n',
      }
      # These must pass: none holds a pipe node.
      KEPT = {
          "the bare helper": ELAPSE,
          "an or-list": ELAPSE + 'machine.wait_until_fails("grep -q x f || test $? -ne 1")\n',
          "a quoted bar in a pattern": ELAPSE + "machine.wait_until_fails(\"pgrep -f '^a( |$)'\")\n",
          "a quoted bar alone": ELAPSE + "machine.fail(\"grep -F '|' /tmp/log\")\n",
          "an escaped bar": ELAPSE + "machine.fail(\"grep -F \\\\| /tmp/log\")\n",
          "a negated command": ELAPSE + 'machine.fail("! test -f /tmp/f")\n',
          "a clobbering redirect": ELAPSE + 'machine.fail("a >| /tmp/f")\n',
      }
      broken = [name for name, text in CONTROLS.items() if not violations(text)] + [name for name, text in KEPT.items() if violations(text)]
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
  pkgs.runCommand "rule-test-no-sleep"
    { nativeBuildInputs = [ (pkgs.python3.withPackages (p: [ p.bashlex ])) ]; }
    ''
      python3 ${script} ${../test/lib/elapse.py} ${scripts}
      touch $out
    ''
else
  null
