#!/usr/bin/env python3
"""Query OSV for advisories affecting the exact checked-in SwiftPM revisions."""
import json
from pathlib import Path
import urllib.request

root = Path(__file__).resolve().parents[1]
pins = json.loads((root / 'GitTok.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved').read_text())['pins']
queries = [{'commit': pin['state']['revision']} for pin in pins]
request = urllib.request.Request('https://api.osv.dev/v1/querybatch', data=json.dumps({'queries': queries}).encode(), headers={'Content-Type': 'application/json'}, method='POST')
with urllib.request.urlopen(request, timeout=60) as response:
    result = json.load(response)
assert len(result['results']) == len(pins), 'OSV returned an incomplete dependency result'
failed = False
for pin, answer in zip(pins, result['results']):
    assert 'error' not in answer, f"OSV could not evaluate {pin['identity']}: {answer['error']}"
    vulnerabilities = answer.get('vulns', [])
    print(json.dumps({'dependency': pin['identity'], 'revision': pin['state']['revision'], 'advisories': [v['id'] for v in vulnerabilities]}))
    failed = failed or bool(vulnerabilities)
print('OSV reports only indexed advisories; an empty result is not proof of safety.')
raise SystemExit(1 if failed else 0)
