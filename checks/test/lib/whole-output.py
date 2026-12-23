import os

def whole_execute(node, command):
    """execute() with the whole output, by the shared directory. What the driver returns itself comes over a serial console, which on a busy machine can lose blocks of a long output while the command still succeeds (TASKS.md T79c)."""
    status, _ = node.execute(f"({command}\n) >/tmp/whole-output")
    node.copy_from_machine("/tmp/whole-output", "whole-output")
    copied = os.path.join(node.out_dir, "whole-output", "whole-output")
    with open(copied, "r", encoding="utf-8", errors="replace") as file:
        text = file.read()
    os.remove(copied)
    os.rmdir(os.path.dirname(copied))
    node.succeed("rm /tmp/whole-output")
    return status, text

def whole_output(node, command):
    status, text = whole_execute(node, command)
    assert status == 0, f"{command!r} exited with {status}: {text[-2000:]!r}"
    return text
