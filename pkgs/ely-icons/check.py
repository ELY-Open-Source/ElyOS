# Checks an icon theme's names and sizes: index.theme lists every icon folder, each with a Size and a Type; each holds only .svg icons, unique across the theme, as links within the folder or square drawings of the folder's Size; names follow freedesktop's naming rules, apps' as their own desktop files spell them (TASKS.md T74, D80).
import configparser
import os
import re
import sys
import xml.etree.ElementTree as ET

root = sys.argv[1]
index = configparser.ConfigParser(interpolation=None)
index.optionxform = str
index.read(os.path.join(root, "index.theme"))
listed = index["Icon Theme"]["Directories"].split(",")
# Freedesktop's icon naming spec allows only these; an app's icon is named as its desktop file's Icon= spells it, with capitals and spaces.
STANDARD_NAME = re.compile(r"[a-z0-9_.-]+\.svg")
APP_NAME = re.compile(r"[!-.0-~](?:[ -.0-~]*[!-.0-~])?\.svg")
errors = []
seen = {}
drawings = 0
present = sorted(os.path.relpath(path, root) for path, folders, files in os.walk(root) if files and path != root)
if sorted(listed) != present:
    errors.append(f"index.theme lists {sorted(listed)}, the folders with icons are {present}")
for folder in listed:
    section = index[folder]
    size = int(section["Size"])
    if section["Type"] not in ("Fixed", "Scalable", "Threshold"):
        errors.append(f"{folder}: Type {section['Type']}")
    for name in sorted(os.listdir(os.path.join(root, folder))):
        path = os.path.join(root, folder, name)
        allowed = APP_NAME if section["Context"] == "Applications" else STANDARD_NAME
        if name.startswith(".") or not allowed.fullmatch(name):
            errors.append(f"{folder}/{name}: not an icon name")
        if name in seen:
            errors.append(f"{folder}/{name}: also in {seen[name]}")
        seen[name] = folder
        if os.path.islink(path):
            if "/" in os.readlink(path) or not os.path.isfile(path):
                errors.append(f"{folder}/{name}: links to {os.readlink(path)}")
            continue
        svg = ET.parse(path).getroot()
        box = svg.get("viewBox", "").split()
        if box != ["0", "0", str(size), str(size)] or (svg.get("width"), svg.get("height")) != (str(size), str(size)):
            errors.append(f"{folder}/{name}: {svg.get('width')}x{svg.get('height')}, viewBox {box}, not {size} square")
        drawings += 1
print(f"{root}: {drawings} drawings, {len(seen)} names in {len(listed)} folders checked")
for error in errors:
    print(error)
sys.exit(1 if errors else 0)
