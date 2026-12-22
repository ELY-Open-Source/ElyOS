"""Usage: kvantum.py <theme.svg> <theme.kvconfig> <colors.json> <name> <out>. Writes the recoloured Kvantum theme to <out>/<name>.svg and <out>/<name>.kvconfig."""

import json
import pathlib
import re
import sys
import xml.etree.ElementTree as ET

SVG = "http://www.w3.org/2000/svg"
HEX = re.compile(r"#[0-9A-Fa-f]{6}\b")
# The section of the colours an application's palette is made of, up to the next section.
GENERAL = re.compile(r"(?<=\[GeneralColors\]\n).*?(?=\n\[)", re.DOTALL)


def recolour(text, colors):
    return HEX.sub(lambda match: colors[match[0].upper()], text)


def recolour_element(element, colors, elements):
    """Recolours `element` and what it holds, an element named in `elements` by its own colours over the others."""
    name = element.get("id", "")
    for prefix, own in elements.items():
        if name == prefix or name.startswith(f"{prefix}-"):
            colors = colors | own
    for key in ["style", "fill", "stroke"]:
        if key in element.attrib:
            element.set(key, recolour(element.get(key), colors))
    for child in element:
        recolour_element(child, colors, elements)


def main():
    svg, kvconfig, colors_file, name, out = sys.argv[1:]
    colors = json.loads(pathlib.Path(colors_file).read_text())
    ET.register_namespace("", SVG)
    ET.register_namespace("xlink", "http://www.w3.org/1999/xlink")
    tree = ET.parse(svg)
    recolour_element(tree.getroot(), colors["svg"], colors["elements"])
    tree.write(pathlib.Path(out, f"{name}.svg"), encoding="utf-8", xml_declaration=True)

    general = "".join(f"{key}={value}\n" for key, value in colors["general"].items())
    text, count = GENERAL.subn(lambda _: general, pathlib.Path(kvconfig).read_text())
    assert count == 1, f"{count} [GeneralColors] sections"
    head, rest = text.split(general)
    text = recolour(head, colors["text"]) + general + recolour(rest, colors["text"])
    pathlib.Path(out, f"{name}.kvconfig").write_text(re.sub(r"(?m)^comment=.*$", f"comment={name}", text))


main()
