#!/usr/bin/env python3
"""Turn a Sweet Home 3D OBJ export into files Godot 4.3 can import.

    ./prepare-obj.py sweet_home_3d/home.obj godot_game_sh3d_obj/project/home

The export folder is read-only SOURCE. The destination is GENERATED from it:

    home.obj                   the house, minus door leaves and window sashes
    home.mtl + images          copied from the export
    home_opening_<n>_h<k>.obj  one swinging part per door/window hinge, with the
                               hinge axis at its origin
    home_openings.json         where each door and window is, and how far it swings
    home_scene.json            the building's footprint, for the camera to frame,
                               and the ground colour around it

Nothing in the export is modified and nothing is edited in place, so a fresh
export always wins and re-running is always safe.

Why the companions are copied
-----------------------------
An OBJ names its material library (`mtllib home.mtl`) and the MTL names its
textures, both relative to their own folder. Copy only the .obj and Godot finds
neither: every surface imports as default white, with one line in the import
log as the only trace. So every referenced file is resolved before anything is
written, and a missing one stops the run.

Why the OBJ is rewritten
------------------------
Godot's OBJ importer fails on Sweet Home 3D's export in two ways:

1. Missing UVs crash the importer ("UVs are required to generate tangents").
   Sweet Home 3D writes texture coordinates only for textured surfaces. A dummy
   `vt 0 0` at index 1 covers every corner without one; it must come first,
   because the importer builds its UV array as it reads.

2. Too many surfaces silently drop geometry (MAX_MESH_SURFACES). The export
   switches material once per object part while using few distinct materials,
   and Godot starts a surface at every switch. Faces are regrouped so each
   material appears once.

Where the doors come from
-------------------------
The OBJ has geometry but no meaning: a door leaf is just a group called
`sweethome3d_opening_on_hinge_1_door_164`, and Sweet Home 3D names wardrobe and
cabinet doors exactly the same way. The .sh3d beside the export supplies the
meaning — its <doorOrWindow> elements give each door and window's position,
size and rotation, and a <sash> per hinge with its swing angle.

A moving group belongs to an opening only if its centre lies inside that
opening's own rotated box: its width, its wall depth, and its sill-to-head
height. Wardrobe doors fall outside every such box and stay in the house.

The hinge axis comes from the same opening's hinge knuckles
(`sweethome3d_hinge_<k>`), which the export already places exactly in world
space; it matches the pivot computed from <sash> to about 2 cm. The swing is
the sash's endAngle minus startAngle, negated for mirrored models, since
mirroring a model reverses its rotation.

Where the building is
---------------------
Sweet Home 3D has no notion of "the house" either, but a room without a ceiling
is outdoors: a garden or a terrace. The indoor rooms, grown by the walls that
touch them (outer walls stand outside the room outlines), give the building's
footprint. The camera frames that, and lets the outdoor rooms fill the screen
around it. Past their edge, Godot lays out the ground in the colour set under
3D view > Modify 3D view, as Sweet Home 3D's own view does.
"""

import json
import math
import re
import shutil
import sys
import zipfile
from collections import OrderedDict, defaultdict
from pathlib import Path
import xml.etree.ElementTree as ET

DUMMY_UV_INDEX = 1
MARKER = "# prepared-by prepare-obj.py"

# MTL statements whose last argument is a file path.
_MTL_FILE_KEYS = ("map_", "bump", "disp", "decal", "refl")

_MOVING = re.compile(r"^sweethome3d_(?:opening|window_pane)_on_hinge_(\d+)")
_KNUCKLE = re.compile(r"^sweethome3d_hinge_(\d+)")

# How far beyond an opening's own box a part may reach and still count as part
# of it (cm): leaves stand slightly proud of the wall, handles further.
_MARGIN_WIDTH, _MARGIN_DEPTH, _MARGIN_HEIGHT = 3.0, 10.0, 5.0

# Sweet Home 3D does not tag doors versus windows; windows sit above the floor.
_WINDOW_MIN_ELEVATION = 1.0  # cm


# ── Companion files ──────────────────────────────────────────────────────────

def _referenced_files(mtl_path: Path) -> list[str]:
    """Image paths named by an MTL, in first-seen order."""
    files: list[str] = []
    for line in mtl_path.read_text(errors="ignore").splitlines():
        stripped = line.strip()
        if not stripped or stripped.startswith("#"):
            continue
        key, _, rest = stripped.partition(" ")
        if key.lower().startswith(_MTL_FILE_KEYS) and rest:
            name = rest.split()[-1]  # options like "-s 1 1 1" may precede it
            if name not in files:
                files.append(name)
    return files


# ── OBJ parsing and writing ──────────────────────────────────────────────────

def _resolve(token: str, count: int) -> int:
    """OBJ index (1-based, or negative = relative) → 0-based, or -1 if absent."""
    if not token:
        return -1
    i = int(token)
    return i - 1 if i > 0 else count + i


def _parse_obj(lines: list[str]) -> dict:
    v_lines: list[str] = []
    vt_lines: list[str] = []
    vn_lines: list[str] = []
    positions: list[tuple[float, float, float]] = []
    preamble: list[str] = []
    faces: list[tuple[str, str, list[tuple[int, int, int]]]] = []  # group, material, corners
    group = material = ""

    for line in lines:
        if line.startswith("v "):
            v_lines.append(line)
            p = line.split()
            positions.append((float(p[1]), float(p[2]), float(p[3])))
        elif line.startswith("vt "):
            vt_lines.append(line)
        elif line.startswith("vn "):
            vn_lines.append(line)
        elif line.startswith("g "):
            parts = line.split(maxsplit=1)
            group = parts[1].strip() if len(parts) > 1 else ""
        elif line.startswith("usemtl "):
            parts = line.split(maxsplit=1)
            material = parts[1].strip() if len(parts) > 1 else ""
        elif line.startswith("f "):
            corners = []
            for tok in line.split()[1:]:
                bits = tok.split("/")
                corners.append((
                    _resolve(bits[0], len(positions)),
                    _resolve(bits[1] if len(bits) > 1 else "", len(vt_lines)),
                    _resolve(bits[2] if len(bits) > 2 else "", len(vn_lines)),
                ))
            faces.append((group, material, corners))
        elif line.startswith(("#", "mtllib")):
            preamble.append(line)

    return {"v": v_lines, "vt": vt_lines, "vn": vn_lines, "positions": positions,
            "preamble": preamble, "faces": faces}


def _emit(preamble: list[str], v_lines: list[str], vt_lines: list[str], vn_lines: list[str],
          faces: list[tuple[str, list[tuple[int, int, int]]]]) -> tuple[list[str], int, int]:
    """Write an OBJ Godot can import: dummy UV first, one surface per material."""
    by_material: "OrderedDict[str, list[str]]" = OrderedDict()
    patched = 0
    for material, corners in faces:
        toks = []
        for vi, ti, ni in corners:
            if ti < 0:
                uv = DUMMY_UV_INDEX
                patched += 1
            else:
                uv = ti + 2  # 0-based → 1-based, then past the dummy
            toks.append(f"{vi + 1}/{uv}/{ni + 1}" if ni >= 0 else f"{vi + 1}/{uv}")
        by_material.setdefault(material, []).append("f " + " ".join(toks))

    out = [*preamble, "vt 0.0 0.0", *v_lines, *vt_lines, *vn_lines]
    for material, face_lines in by_material.items():
        out.append(f"usemtl {material}")
        out.extend(face_lines)
    return out, patched, len(by_material)


def _group_boxes(parsed: dict) -> dict[str, list[float]]:
    """Axis-aligned bounds per group: [xmin, xmax, ymin, ymax, zmin, zmax]."""
    boxes: dict[str, list[float]] = {}
    pos = parsed["positions"]
    for group, _, corners in parsed["faces"]:
        b = boxes.get(group)
        for vi, _, _ in corners:
            x, y, z = pos[vi]
            if b is None:
                b = [x, x, y, y, z, z]
            else:
                b[0] = min(b[0], x); b[1] = max(b[1], x)
                b[2] = min(b[2], y); b[3] = max(b[3], y)
                b[4] = min(b[4], z); b[5] = max(b[5], z)
        if b is not None:
            boxes[group] = b
    return boxes


def _reindex(faces, positions, vt_all, vn_all, pivot):
    """Copy just the vertices these faces use, shifted so the hinge is at x=z=0."""
    vmap: dict[int, int] = {}
    tmap: dict[int, int] = {}
    nmap: dict[int, int] = {}
    v_lines: list[str] = []
    vt_lines: list[str] = []
    vn_lines: list[str] = []
    out = []
    for material, corners in faces:
        new = []
        for vi, ti, ni in corners:
            if vi not in vmap:
                vmap[vi] = len(v_lines)
                x, y, z = positions[vi]
                v_lines.append(f"v {x - pivot[0]:.4f} {y:.4f} {z - pivot[1]:.4f}")
            if ti >= 0 and ti not in tmap:
                tmap[ti] = len(vt_lines)
                vt_lines.append(vt_all[ti])
            if ni >= 0 and ni not in nmap:
                nmap[ni] = len(vn_lines)
                vn_lines.append(vn_all[ni])  # translation leaves normals unchanged
            new.append((vmap[vi], tmap[ti] if ti >= 0 else -1, nmap[ni] if ni >= 0 else -1))
        out.append((material, new))
    return v_lines, vt_lines, vn_lines, out


# ── Doors and windows ────────────────────────────────────────────────────────

def _read_openings(sh3d: Path) -> list[dict]:
    with zipfile.ZipFile(sh3d) as z:
        root = ET.fromstring(z.read("Home.xml"))
    openings = []
    for i, e in enumerate(root.iter("doorOrWindow")):
        num = lambda key, default=0.0: float(e.get(key, default))
        openings.append({
            "id": i,
            "name": e.get("name") or f"Opening {i}",
            "x": num("x"), "y": num("y"), "elevation": num("elevation"),
            "width": num("width"), "depth": num("depth"), "height": num("height"),
            "angle": num("angle"),
            "mirrored": e.get("modelMirrored") == "true",
            "sashes": [{
                "x_axis": float(s.get("xAxis", 0.5)), "y_axis": float(s.get("yAxis", 0.5)),
                "start": float(s.get("startAngle", 0.0)), "end": float(s.get("endAngle", 0.0)),
            } for s in e.findall("sash")],
        })
    return openings


def _inside(opening: dict, box: list[float]) -> bool:
    """Is the box's centre within the opening's own rotated footprint and height?"""
    cx, cy, cz = (box[0] + box[1]) / 2, (box[2] + box[3]) / 2, (box[4] + box[5]) / 2
    dx, dz = cx - opening["x"], cz - opening["y"]  # export z is the plan's y
    c, s = math.cos(opening["angle"]), math.sin(opening["angle"])
    lx, lz = dx * c + dz * s, -dx * s + dz * c
    return (abs(lx) <= opening["width"] / 2 + _MARGIN_WIDTH
            and abs(lz) <= opening["depth"] / 2 + _MARGIN_DEPTH
            and opening["elevation"] - _MARGIN_HEIGHT <= cy
            <= opening["elevation"] + opening["height"] + _MARGIN_HEIGHT)


def _sash_pivot(opening: dict, sash: dict) -> tuple[float, float]:
    """Hinge position from <sash> fractions and the piece transform (plan space)."""
    lx = (sash["x_axis"] - 0.5) * opening["width"] * (-1.0 if opening["mirrored"] else 1.0)
    lz = (sash["y_axis"] - 0.5) * opening["depth"]
    c, s = math.cos(opening["angle"]), math.sin(opening["angle"])
    return (opening["x"] + lx * c - lz * s, opening["y"] + lx * s + lz * c)


# ── Building and ground ──────────────────────────────────────────────────────

def _read_scene(sh3d: Path) -> dict:
    """The building's footprint and the ground colour, as far as the .sh3d says."""
    with zipfile.ZipFile(sh3d) as z:
        root = ET.fromstring(z.read("Home.xml"))
    scene = {}
    building = _building(root)
    if building:
        scene["building"] = building
    env = root.find("environment")
    if env is not None and env.get("groundColor"):
        scene["ground_color"] = "#" + env.get("groundColor")[-6:].lower()  # AARRGGBB; alpha unused
    return scene


def _building(root: ET.Element) -> dict | None:
    """Plan-space box around the indoor rooms and the walls touching them."""
    indoor = [r for r in root.iter("room") if r.get("ceilingVisible") != "false"]
    points = [(float(p.get("x")), float(p.get("y"))) for r in indoor for p in r.findall("point")]
    if not points:
        return None
    rx0, rx1 = min(p[0] for p in points), max(p[0] for p in points)
    ry0, ry1 = min(p[1] for p in points), max(p[1] for p in points)

    x0, x1, y0, y1 = rx0, rx1, ry0, ry1
    walls = 0
    for w in root.iter("wall"):
        half = float(w.get("thickness", 0.0)) / 2
        xs = (float(w.get("xStart")), float(w.get("xEnd")))
        ys = (float(w.get("yStart")), float(w.get("yEnd")))
        wx0, wx1, wy0, wy1 = min(xs) - half, max(xs) + half, min(ys) - half, max(ys) + half
        # Touching the rooms, within one wall thickness — a garden fence is not.
        if wx0 <= rx1 + 2 * half and wx1 >= rx0 - 2 * half and wy0 <= ry1 + 2 * half and wy1 >= ry0 - 2 * half:
            x0, x1, y0, y1 = min(x0, wx0), max(x1, wx1), min(y0, wy0), max(y1, wy1)
            walls += 1
    return {"min": [round(x0, 3), round(y0, 3)], "max": [round(x1, 3), round(y1, 3)],
            "rooms": len(indoor), "walls": walls}


# ── Main ─────────────────────────────────────────────────────────────────────

def prepare(src_obj: Path, dest_dir: Path) -> int:
    if not src_obj.is_file():
        print(f"error: no such export: {src_obj}", file=sys.stderr)
        return 1
    lines = src_obj.read_text(errors="ignore").splitlines()
    if lines and lines[0].startswith(MARKER):
        print(f"error: {src_obj} has already been prepared. Point this at the raw "
              "Sweet Home 3D export, not at a generated file.", file=sys.stderr)
        return 1

    src_dir, stem = src_obj.parent, src_obj.stem

    # 1. Resolve every companion BEFORE writing anything.
    mtl_names = [l.split(maxsplit=1)[1].strip() for l in lines if l.startswith("mtllib ")]
    to_copy: list[tuple[Path, Path]] = []
    missing: list[str] = []
    for mtl_name in mtl_names:
        mtl_src = src_dir / mtl_name
        if not mtl_src.is_file():
            missing.append(str(mtl_src))
            continue
        to_copy.append((mtl_src, dest_dir / mtl_name))
        for image in _referenced_files(mtl_src):
            image_src = mtl_src.parent / image
            (to_copy if image_src.is_file() else missing).append(
                (image_src, dest_dir / image) if image_src.is_file() else str(image_src))
    if missing:
        print("error: the export references files that are not there — nothing was written:",
              file=sys.stderr)
        for m in missing:
            print(f"  {m}", file=sys.stderr)
        return 1

    # 2. Doors and windows, from the .sh3d the export was made from.
    sh3d = src_obj.with_suffix(".sh3d")
    openings = _read_openings(sh3d) if sh3d.is_file() else []
    scene = _read_scene(sh3d) if sh3d.is_file() else {}
    building = scene.get("building")

    parsed = _parse_obj(lines)
    boxes = _group_boxes(parsed)

    moving: dict[tuple[int, int], list[str]] = defaultdict(list)
    knuckles: dict[tuple[int, int], list[list[float]]] = defaultdict(list)
    for group, box in boxes.items():
        m, k = _MOVING.match(group), _KNUCKLE.match(group)
        if not (m or k):
            continue
        hits = [o for o in openings if _inside(o, box)]
        if len(hits) != 1:
            continue  # furniture doors, or genuinely ambiguous — leave in the house
        key = (hits[0]["id"], int((m or k).group(1)))
        if m:
            moving[key].append(group)
        else:
            knuckles[key].append(box)

    mtllib = [l for l in parsed["preamble"] if l.startswith("mtllib")]
    extracted: set[str] = set()
    parts: list[tuple[str, list[str]]] = []
    json_openings = []
    report: list[str] = []

    for o in openings:
        kind = "window" if o["elevation"] > _WINDOW_MIN_ELEVATION else "door"
        entry = {
            "id": o["id"], "name": o["name"], "kind": kind,
            "center": [round(o["x"], 3), round(o["elevation"] + o["height"] / 2, 3), round(o["y"], 3)],
            "width": o["width"], "height": o["height"], "elevation": o["elevation"],
            # Plan rotation and wall depth: Godot needs them to place a walk-through
            # link across the wall and to block the doorway when baking.
            "depth": o["depth"], "angle": round(o["angle"], 6),
            "sashes": [],
        }
        for hinge in sorted({h for (oid, h) in moving if oid == o["id"]}):
            if hinge > len(o["sashes"]):
                report.append(f"  [{o['id']:2}] {o['name']:<12} {kind:<6} hinge {hinge}: "
                              "moving parts but no <sash> — left fixed")
                continue
            sash = o["sashes"][hinge - 1]
            sash_pivot = _sash_pivot(o, sash)
            kn = knuckles.get((o["id"], hinge))
            if kn:
                pivot = (sum((b[0] + b[1]) / 2 for b in kn) / len(kn),
                         sum((b[4] + b[5]) / 2 for b in kn) / len(kn))
                source = "hinge knuckles"
            else:
                pivot, source = sash_pivot, "sash"

            groups = set(moving[(o["id"], hinge)])
            extracted |= groups
            faces = [(mat, c) for g, mat, c in parsed["faces"] if g in groups]
            v, vt, vn, reindexed = _reindex(faces, parsed["positions"], parsed["vt"], parsed["vn"], pivot)
            preamble = [f"{MARKER} from {src_obj.name}: {o['name']} #{o['id']} hinge {hinge}", *mtllib]
            out, _, _ = _emit(preamble, v, vt, vn, reindexed)
            file_name = f"{stem}_opening_{o['id']}_h{hinge}.obj"
            parts.append((file_name, out))

            swing = (sash["end"] - sash["start"]) * (-1.0 if o["mirrored"] else 1.0)
            entry["sashes"].append({
                "hinge": hinge, "mesh": file_name,
                "pivot": [round(pivot[0], 3), round(pivot[1], 3)],
                "open_angle": round(swing, 6), "pivot_source": source,
            })
            delta = math.hypot(pivot[0] - sash_pivot[0], pivot[1] - sash_pivot[1])
            report.append(f"  [{o['id']:2}] {o['name']:<12} {kind:<6} hinge {hinge}: "
                          f"{len(groups)} part(s), pivot from {source} "
                          f"(Δ {delta:.1f} cm vs sash), swings {math.degrees(swing):+.0f}°")
        if not entry["sashes"]:
            report.append(f"  [{o['id']:2}] {o['name']:<12} {kind:<6} no swinging parts found — "
                          "asked about, but will not move")
        json_openings.append(entry)

    static_faces = [(mat, c) for g, mat, c in parsed["faces"] if g not in extracted]
    static_out, patched, surfaces = _emit([f"{MARKER} from {src_obj.name}", *parsed["preamble"]],
                                          parsed["v"], parsed["vt"], parsed["vn"], static_faces)

    # 3. Write. Parts from an earlier export are removed first, so a door that no
    #    longer exists cannot linger as a stale file.
    dest_dir.mkdir(parents=True, exist_ok=True)
    for stale in dest_dir.glob(f"{stem}_opening_*.obj*"):
        stale.unlink()
    for src, dst in to_copy:
        dst.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(src, dst)
    (dest_dir / src_obj.name).write_text("\n".join(static_out) + "\n")
    for file_name, out in parts:
        (dest_dir / file_name).write_text("\n".join(out) + "\n")
    json_path = dest_dir / f"{stem}_openings.json"
    json_path.write_text(json.dumps({
        "units": "cm",
        "space": f"the same coordinate space as {src_obj.name}; pivots are [x, z]",
        "openings": json_openings,
    }, indent=2) + "\n")
    scene_path = dest_dir / f"{stem}_scene.json"
    scene_json: dict = {"units": "cm", "space": f"building min/max are [x, z] of {src_obj.name}"}
    if building:
        scene_json["building"] = {"min": building["min"], "max": building["max"]}
    if "ground_color" in scene:
        scene_json["ground_color"] = scene["ground_color"]
    scene_path.write_text(json.dumps(scene_json, indent=2) + "\n")

    print(f"{src_obj}  →  {dest_dir}/")
    print(f"  UVs        : {len(parsed['vt'])} kept (shifted +1), dummy at index "
          f"{DUMMY_UV_INDEX}, {patched} corners patched")
    print(f"  surfaces   : {surfaces} in the house (Godot's cap is 256)")
    print(f"  companions : {len(to_copy)} copied — {', '.join(d.name for _, d in to_copy) or 'none'}")
    if not mtl_names:
        print("  warning    : the OBJ names no material library; it will import untextured")
    if sh3d.is_file():
        doors = sum(1 for e in json_openings if e["kind"] == "door")
        print(f"  openings   : {len(json_openings)} from {sh3d.name} ({doors} doors, "
              f"{len(json_openings) - doors} windows) → {json_path.name}")
        print(f"  extracted  : {len(parts)} swinging part file(s), {len(extracted)} groups moved out of the house")
        for line in report:
            print(line)
        if building:
            print(f"  building   : {(building['max'][0] - building['min'][0]) / 100:.1f} m x "
                  f"{(building['max'][1] - building['min'][1]) / 100:.1f} m from "
                  f"{building['rooms']} indoor room(s) and {building['walls']} wall(s) → {scene_path.name}")
        else:
            print("  building   : no indoor rooms — the camera frames the whole model")
        print(f"  ground     : {scene.get('ground_color', 'no colour set — Godot uses its default')}")
    else:
        print(f"  warning    : no {sh3d.name} beside the export — no doors or windows can open")
    return 0


def main() -> None:
    if len(sys.argv) != 3:
        print(f"usage: {sys.argv[0]} <export.obj> <destination-dir>", file=sys.stderr)
        sys.exit(2)
    sys.exit(prepare(Path(sys.argv[1]), Path(sys.argv[2])))


if __name__ == "__main__":
    main()
