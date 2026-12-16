#!/usr/bin/env python3
"""Validate the OnDeviceUI model-brand asset catalog against ODModelBrand.swift.

Checks that:
  * every non-Apple ODModelBrand case has a unique asset mapping,
  * every referenced imageset exists with an SVG and a Contents.json,
  * each imageset's ``template-rendering-intent`` matches ``isTemplate``
    (template marks tint with the foreground; original marks keep brand color),
  * no SVG still contains ``currentColor`` (unresolved by Xcode asset catalogs).
"""
from __future__ import annotations

import json
import re
import sys
from pathlib import Path
from typing import NoReturn

ROOT = Path(__file__).resolve().parent.parent
SWIFT = ROOT / "Packages/OnDeviceUI/Sources/OnDeviceUI/Components/ODModelBrand.swift"
ASSETS = ROOT / "Packages/OnDeviceUI/Sources/OnDeviceUI/Resources/DesignAssets.xcassets/ModelBrands"


def fail(message: str) -> NoReturn:
    print(f"error: {message}", file=sys.stderr)
    raise SystemExit(1)


def main() -> None:
    if not SWIFT.is_file():
        fail(f"missing {SWIFT}")
    if not ASSETS.is_dir():
        fail(f"missing asset directory {ASSETS}")

    source = SWIFT.read_text(encoding="utf-8")

    asset_map = dict(
        re.findall(r'case \.(\w+): return "(ODBrand_[A-Za-z0-9_]+)"', source)
    )
    if not asset_map:
        fail("could not parse ODModelBrand.assetName mappings")

    cases = re.search(r"public enum ODModelBrand:[^{]+\{(.*?)\n\s*/// Asset name", source, re.S)
    if not cases:
        fail("could not parse ODModelBrand cases")
    all_cases = re.findall(r"^\s*case (\w+)\s*$", cases.group(1), re.M)
    if not all_cases:
        fail("ODModelBrand has no cases")

    expected_nil = {"apple"}
    if set(all_cases) - set(asset_map) != expected_nil:
        fail(
            "ODModelBrand cases without an asset mapping must be exactly "
            f"{sorted(expected_nil)}; got {sorted(set(all_cases) - set(asset_map))}"
        )
    if set(asset_map) - set(all_cases):
        fail(f"asset mappings for unknown cases: {sorted(set(asset_map) - set(all_cases))}")
    if len(set(asset_map.values())) != len(asset_map):
        fail("duplicate ODModelBrand asset names")

    template_block = re.search(
        r"public var isTemplate: Bool \{(.*?)\n\s*\}", source, re.S
    )
    if not template_block:
        fail("could not parse ODModelBrand.isTemplate")
    body = template_block.group(1).replace("\n", " ")
    template_cases: set[str] = set()
    original_cases: set[str] = set()
    for match in re.finditer(r"case([^:]+):\s*(?:return\s+)?(true|false)", body):
        names = {name.strip().lstrip(".") for name in match.group(1).split(",")}
        (template_cases if match.group(2) == "true" else original_cases).update(names)
    if template_cases & original_cases:
        fail(f"isTemplate lists cases twice: {sorted(template_cases & original_cases)}")
    template_covered = (template_cases | original_cases) - {"apple"}
    if template_covered != set(asset_map):
        missing = set(asset_map) - template_covered
        extra = template_covered - set(asset_map)
        fail(f"isTemplate must cover every mapped case (missing={sorted(missing)}, extra={sorted(extra)})")

    for case, asset_name in sorted(asset_map.items()):
        imageset = ASSETS / f"{asset_name}.imageset"
        if not imageset.is_dir():
            fail(f"missing imageset for .{case}: {imageset.relative_to(ROOT)}")
        contents_path = imageset / "Contents.json"
        if not contents_path.is_file():
            fail(f"missing Contents.json in {imageset.relative_to(ROOT)}")
        contents = json.loads(contents_path.read_text(encoding="utf-8"))
        intent = contents.get("properties", {}).get("template-rendering-intent")
        expected_intent = "template" if case in template_cases else "original"
        if intent != expected_intent:
            fail(
                f".{case} ({asset_name}) intent is {intent!r}, expected {expected_intent!r} "
                "to match ODModelBrand.isTemplate"
            )
        svgs = sorted(imageset.glob("*.svg"))
        if len(svgs) != 1:
            fail(f"{imageset.relative_to(ROOT)} must contain exactly one SVG, found {len(svgs)}")
        svg_text = svgs[0].read_text(encoding="utf-8")
        if "currentColor" in svg_text:
            fail(f"{svgs[0].relative_to(ROOT)} still uses currentColor")
        if 'viewBox="0 0 24 24"' not in svg_text:
            fail(f"{svgs[0].relative_to(ROOT)} is not normalized to a 24x24 viewBox")

    print(f"Model brand asset checks passed: {len(asset_map)} icons, template/original intents match.")


if __name__ == "__main__":
    main()
