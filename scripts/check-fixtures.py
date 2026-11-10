#!/usr/bin/env python3
"""Verify the reviewed fixture capture, optionally against a backend checkout."""
import argparse
import hashlib
import json
from pathlib import Path

root = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--backend', type=Path, help='Explicit backend checkout; never inferred from sibling directories')
args = parser.parse_args()
contract = json.loads((root / 'scripts/fixture-contract.json').read_text())
assert contract['version'] == 1, 'Unsupported fixture manifest version'
for entry in contract['fixtures']:
    fixture = root / entry['path']
    data = fixture.read_bytes()
    assert hashlib.sha256(data).hexdigest() == entry['sha256'], f'{fixture.name}: reviewed capture changed; audit producer output and update manifest'
    value = json.loads(data)
    for preview in value.get('items', [value]):
        assert preview['evidence_mode'] == 'not_executed', f'{fixture.name}: capture must not imply execution'
        assert preview['kind_evidence_status'] in ('supported', 'inferred', 'unknown'), fixture.name
    if args.backend and 'backend_path' in entry:
        source = args.backend / entry['backend_path']
        assert source.read_bytes() == data, f'{fixture.name}: backend contract drift at {source}'
print(f"Verified {len(contract['fixtures'])} captured fixtures" + (' against backend sources' if args.backend else ' against reviewed hashes'))
