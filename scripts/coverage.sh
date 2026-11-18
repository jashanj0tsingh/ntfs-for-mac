#!/bin/zsh
# Line coverage of our own code (vendored libntfs-3g excluded) from the last test run.
# Fails below MIN (default 90%).
set -euo pipefail
cd "${0:A:h}/.."
MIN=${MIN:-90}
xcrun xccov view --report --json build/tests.xcresult | python3 -c "
import json, sys
data = json.load(sys.stdin)
covered = total = 0
rows = []
for target in data['targets']:
    for f in target['files']:
        path = f['path']
        if '/vendor/' in path or '-tests/' in path:
            continue
        covered += f['coveredLines']; total += f['executableLines']
        rows.append((f['lineCoverage'] * 100, path.split('ntfs-for-mac/')[-1]))
for pct, path in sorted(rows):
    print(f'{pct:6.1f}%  {path}')
pct = covered / total * 100
print(f'TOTAL  {pct:.1f}%  ({covered}/{total} lines)')
sys.exit(0 if pct >= $MIN else f'coverage {pct:.1f}% is below {$MIN}%')
"
