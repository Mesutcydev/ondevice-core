#!/usr/bin/env python3
"""Bundle the licenses accompanying the native and Swift code in an IPA."""
from pathlib import Path
import argparse
import re
import sys

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('app', type=Path)
parser.add_argument('log', type=Path, nargs='?')
parser.add_argument('--checkouts-root', type=Path)
args = parser.parse_args()
root = Path(__file__).resolve().parent.parent
app = args.app
paths = [root / 'LICENSE', root / 'THIRD_PARTY_NOTICES.md']
paths.extend(sorted((root / 'LICENSES').glob('*')))
for pattern in ['*LICENSE*', '*NOTICE*', '*COPYING*']:
    paths.extend(sorted((root / 'LICENSES' / 'Models').rglob(pattern)))
paths.append(root / 'Docs/audits/appstore-model-license-inventory-2026-10-01.json')
for folder in ['LICENSES', 'Packages/VoiceAgentOrb', 'Packages/coreai-models',
               'Packages/LocalMCPKit',
               'ThirdParty/llama.cpp', 'ThirdParty/whisper.cpp', 'ThirdParty/thinking-orbs',
               'IOSLocalLLM/Vendor/StableDiffusion', 'IOSLocalLLM/Resources/Voice',
               'Pods/onnxruntime-c', 'Pods/onnxruntime-objc']:
    base = root / folder
    for pattern in ['LICENSE*', 'NOTICE*', 'COPYING*']:
        paths.extend(sorted(base.glob(pattern)))
def discover_checkouts(log_text: str) -> list[str]:
    matches = re.findall(r'(/[^\n"\']+/SourcePackages/checkouts)(?=/|\b)', log_text)
    existing: set[str] = set()
    for raw in matches:
        if Path(raw).is_dir():
            existing.add(raw)
            continue
        # Handle unquoted lines with multiple arguments (and spaces in paths).
        for slash in re.finditer(r'/', raw):
            candidate = raw[slash.start():]
            if Path(candidate).is_dir():
                existing.add(candidate)
                break
    return sorted(existing) if existing else sorted(set(matches))


checkouts = ([str(args.checkouts_root)] if args.checkouts_root else
             discover_checkouts(args.log.read_text())
             if args.log else [])
if not checkouts:
    raise SystemExit('No resolved package checkout paths found in archive log')
for location in checkouts:
    if not Path(location).is_dir():
        raise SystemExit('Resolved package checkout directory is missing')
    for package in sorted(Path(location).iterdir()):
        if package.is_dir():
            for pattern in ['LICENSE*', 'NOTICE*', 'COPYING*']:
                paths.extend(sorted(package.glob(pattern)))
sections = ['Token AI — bundled third-party notices\n']
seen = set()
for path in paths:
    if not path.is_file() or path.resolve() in seen:
        continue
    seen.add(path.resolve())
    label = path.relative_to(root) if path.is_relative_to(root) else Path(path.parent.name) / path.name
    sections.append(f'\n=== {label} ===\n\n' + path.read_text(errors='replace'))
if len(seen) < 10:
    raise SystemExit('Incomplete license inventory')
(app / 'THIRD-PARTY-NOTICES.txt').write_text('\n'.join(sections))
print(f'Bundled {len(seen)} license and notice files')
