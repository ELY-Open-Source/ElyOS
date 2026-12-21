"""Usage: cursor.py <cursors_scalable> <colors.json> <theme name> <out>. Writes the recoloured SVG cursors to <out>/hyprcursor, a theme source for hyprcursor-util, and renders them to <out>/xcursor, an XCursor theme."""

import concurrent.futures
import json
import pathlib
import re
import subprocess
import sys

# The sizes phinger-cursors ships.
SIZES = [24, 32, 48, 64, 72, 96, 128]
HEX = re.compile(r"#[0-9A-Fa-f]{6}\b")
# White also fills masks and clip paths, which stay white; only the outline is translucent.
OUTLINE = re.compile(r'(fill|stroke)="white" \1-opacity="0\.65"')


def recolour(svg, colors, used):
    svg = HEX.sub(lambda match: used.add(match[0]) or colors[match[0]], svg)
    svg = OUTLINE.sub(lambda match: f'{match[1]}="{colors["outline"]}" {match[1]}-opacity="0.65"', svg)
    assert not re.search(r'="white" \w+-opacity', svg), "an outline kept its colour"
    return svg


def main():
    source, colors_file, name, out = sys.argv[1:]
    colors = json.loads(pathlib.Path(colors_file).read_text())
    hyprcursor, xcursor = pathlib.Path(out, "hyprcursor"), pathlib.Path(out, "xcursor")
    (xcursor / "cursors").mkdir(parents=True)
    (hyprcursor / "hyprcursors").mkdir(parents=True)
    (hyprcursor / "manifest.hl").write_text(f"name = {name}\ncursors_directory = hyprcursors\n")
    (xcursor / "index.theme").write_text(f"[Icon Theme]\nName={name}\n")

    entries = sorted(pathlib.Path(source).iterdir())
    shapes = [entry for entry in entries if not entry.is_symlink()]
    aliases = {shape.name: [] for shape in shapes}
    for link in entries:
        if link.is_symlink():
            aliases[str(link.readlink())].append(link.name)
            (xcursor / "cursors" / link.name).symlink_to(link.readlink())

    used, renders, configs = set(), [], {}
    for shape in shapes:
        folder = hyprcursor / "hyprcursors" / shape.name
        folder.mkdir()
        images = json.loads((shape / "metadata.json").read_text())
        hotspot = {(image["hotspot_x"] / image["nominal_size"], image["hotspot_y"] / image["nominal_size"]) for image in images}
        assert len(hotspot) == 1, f"{shape.name}: frames with different hotspots {hotspot}"
        x, y = hotspot.pop()
        meta = [f"hotspot_x = {x}", f"hotspot_y = {y}", *(f"define_override = {alias}" for alias in aliases[shape.name])]
        config = []
        for image in images:
            svg = folder / image["filename"]
            svg.write_text(recolour((shape / image["filename"]).read_text(), colors, used))
            delay = f", {image['delay']}" if "delay" in image else ""
            meta.append(f"define_size = 0, {svg.name}{delay}")
            for size in SIZES:
                png = pathlib.Path(out, "png", f"{svg.stem}-{size}.png")
                renders.append(["rsvg-convert", "--width", str(size), "--height", str(size), "--output", png, svg])
                # Rounded half up, as Hyprcursor rounds a hotspot.
                config.append(f"{size} {int(x * size + 0.5)} {int(y * size + 0.5)} {png} {image.get('delay', '')}")
        (folder / "meta.hl").write_text("\n".join(meta) + "\n")
        configs[shape.name] = "\n".join(config) + "\n"
    unused = colors.keys() - used - {"outline"}
    assert not unused, f"no cursor has {unused}"

    pathlib.Path(out, "png").mkdir()
    with concurrent.futures.ThreadPoolExecutor() as pool:
        list(pool.map(lambda command: subprocess.run(command, check=True), renders))
    for shape, config in configs.items():
        subprocess.run(["xcursorgen", "-", xcursor / "cursors" / shape], input=config, text=True, check=True)
    print(f"{len(shapes)} cursors, {sum(map(len, aliases.values()))} more names, {len(renders)} XCursor images")


main()
