"""Compare Isaac builds offline. Reports are review aids, never loader inputs."""

import argparse
from collections import Counter, defaultdict
from hashlib import blake2s
import json
from pathlib import Path
import re
import struct
import sys

import pefile

from game_profiles import ROOT, entrypoint_rvas, source_profile
from native_image import NativeImage

WINDOW = 16
CONTEXT = 96


def normalized(image):
    """Ignore rebasing when matching context, but retain the targets of code references."""
    pe = image.pe
    data = bytearray(pe.get_memory_mapped_image())
    text = [s for s in pe.sections if s.Characteristics & 0x20000000]
    refs = {}
    for block in getattr(pe, "DIRECTORY_ENTRY_BASERELOC", ()):
        for entry in block.entries:
            if entry.type == pefile.RELOCATION_TYPE["IMAGE_REL_BASED_ABSOLUTE"]:
                continue
            if entry.type != pefile.RELOCATION_TYPE["IMAGE_REL_BASED_HIGHLOW"]:
                raise ValueError("Unsupported relocation in x86 image")
            rva = entry.rva
            if any(s.contains_rva(rva) for s in text):
                refs[rva] = struct.unpack_from("<I", data, rva)[0] - pe.OPTIONAL_HEADER.ImageBase
            data[rva : rva + 4] = bytes(4)
    return bytes(data), refs


def token(window):
    # Save only short, non-reversible context IDs, never executable bytes.
    return blake2s(window, digest_size=8).hexdigest()


def context(data, rva):
    result = {}
    for offset in range(-CONTEXT, CONTEXT + 1, WINDOW):
        pos = rva + offset
        block = data[pos : pos + WINDOW]
        if pos >= 0 and len(block) == WINDOW and len(set(block)) >= 4:
            result[str(offset)] = token(block)
    return {"rva": rva, "windows": result}


def plus_catalog(profile, data, root=ROOT):
    """Include references outside the startup table: room images, vtables and HUD guards."""
    directory = root / "src/engine/versions" / profile["backend"]
    addresses = entrypoint_rvas(profile["backend"], root=root)
    signatures = list(profile["signatures"])
    images = (directory / "rooms.cpp").read_text().split(".renderImages = {", 1)[1].split("}", 1)[0]
    for index, rva in enumerate(images.split(",")):
        addresses[f"renderImages[{index}]"] = int(rva, 16)
    layout = (directory / "layout.h").read_text()
    for owner in ("tether", "familiarBody"):
        block = layout.split("namespace " + owner + " {", 1)[1].split("}", 1)[0]
        addresses[f"{owner}.dataVtable"] = int(
            block.split("dataVtable = ", 1)[1].split(";", 1)[0], 16
        )
    hud = (root / "src/netfix/hud/hud_repentance_plus.cpp").read_text()
    for name in ("achievementsBadge", "mapKeyBanner"):
        site = hud.split("code_patch::Site " + name + "{", 1)[1].split("};", 1)[0]
        raw = re.findall(r"0x[0-9a-f]+", site)
        rva = int(raw[0], 16)
        expected = bytes(int(x, 16) for x in raw[1:17])
        if int(raw[17], 16) != 0xFFFF or data[rva : rva + WINDOW] != expected:
            raise ValueError(f"HUD guard mismatch: {name}")
        addresses["hud." + name] = rva
        signatures.append({"rva": rva, "mask": 0xFFFF})
    return addresses, signatures


def reference(data, refs, addresses, signatures):
    """Code and RTTI have stable content. Writable globals are found via their users."""
    by_rva = {s["rva"]: s for s in signatures}
    uses = defaultdict(list)
    for pos, target in refs.items():
        uses[target].append(pos)
    sites = {}
    for name, rva in addresses.items():
        site = {"rva": rva}
        if rva in by_rva:
            mask = by_rva[rva]["mask"]
            site["mask"] = mask
            site["guard"] = guard(data, rva, mask)
        if rva not in by_rva and uses[rva]:
            # Sample different functions, not thousands of accesses to the same global.
            positions = sorted(uses[rva])
            site["references"] = [
                context(data, i) for i in positions[:: max(1, len(positions) // 12)][:12]
            ]
        else:
            site["context"] = context(data, rva)
        sites[name] = site
    return sites


def guard(data, pos, mask):
    return token(bytes(v for i, v in enumerate(data[pos : pos + WINDOW]) if mask & (1 << i)))


def candidates(data, anchor, radius):
    """Require two distinct context blocks at the same displacement. Keep all ties."""
    at = anchor["rva"]
    keys = defaultdict(list)
    for offset, key in anchor["windows"].items():
        keys[key].append(int(offset))
    matches = defaultdict(set)
    lo = max(0, at - radius - CONTEXT)
    hi = min(len(data) - WINDOW, at + radius + CONTEXT)
    for pos in range(lo, hi + 1):
        key = token(data[pos : pos + WINDOW])
        for offset in keys.get(key, ()):
            dest = pos - offset
            if abs(dest - at) <= radius and 0 <= dest <= len(data) - WINDOW:
                matches[dest].add(key)
    # Drop a repeated fragment only if a second position contains every one
    # of its blocks plus other matching context. Conflicting evidence remains.
    return {
        dest
        for dest, blocks in matches.items()
        if len(blocks) >= 2 and not any(blocks < other for other in matches.values())
    }


def compare(data, refs, sites, radius):
    results = {}
    for name, site in sites.items():
        if "references" in site:
            # A repeated load can point into any one of several adjacent slots.
            # Intersect independent uses. Preserve conflicting evidence as ambiguous.
            groups = []
            for anchor in site["references"]:
                matches = candidates(data, anchor, radius)
                targets = {
                    refs[pos] for pos in matches if pos in refs and 0 <= refs[pos] < len(data)
                }
                if targets:
                    groups.append(targets)
            hits = set.intersection(*groups) if groups else set()
            if not hits:
                hits = set().union(*groups)
        else:
            hits = candidates(data, site["context"], radius)
        record = {"before": site["rva"], "candidates": sorted(hits)}
        if len(hits) != 1:
            status = "ambiguous" if hits else "unresolved"
        else:
            dest = next(iter(hits))
            status = "unchanged" if dest == site["rva"] else "moved"
            if "guard" in site and guard(data, dest, site["mask"]) != site["guard"]:
                status = "guard_changed"
        record["status"] = status
        results[name] = record
    return {"counts": dict(Counter(s["status"] for s in results.values())), "sites": results}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable", type=Path)
    parser.add_argument("--output", required=True, type=Path)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument(
        "--snapshot", action="store_true", help="Record the supported Repentance+ build"
    )
    mode.add_argument("--compare", type=Path, help="Local baseline from --snapshot")
    parser.add_argument("--radius", type=int, default=2048, help="Maximum local RVA shift in bytes")
    args = parser.parse_args()
    image = NativeImage(args.executable)
    if args.radius < 0:
        parser.error("Radius cannot be negative")
    data, refs = normalized(image)
    meta = image.describe()
    if args.snapshot:
        sys.path.insert(0, str(ROOT / "package"))
        from install import check_game

        profile = source_profile()
        check_game(image.data, profile)
        sites = reference(data, refs, *plus_catalog(profile, data))
        result = {"format": 1, "baseline": meta, "sites": sites}
        print(f"{profile['game_build']}: {len(sites)} named sites")
    else:
        baseline = json.loads(args.compare.read_text(encoding="utf-8"))
        if baseline.get("format") != 1:
            parser.error("Expected a game update snapshot")
        result = compare(data, refs, baseline["sites"], args.radius)
        result.update(baseline=baseline["baseline"], current=meta)
        print(json.dumps(result["counts"], sort_keys=True))
    with args.output.open("x", encoding="utf-8") as f:
        json.dump(result, f, indent=2)
        f.write("\n")


if __name__ == "__main__":
    main()
