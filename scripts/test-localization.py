#!/usr/bin/env python3
"""Check shared catalog completeness, placeholder safety, and generated platform parity."""
import json
from pathlib import Path
import re
import subprocess
ROOT = Path(__file__).resolve().parent.parent
catalog = json.loads((ROOT / 'localization/en.json').read_text())
for source, translated in catalog.items():
    assert translated and not re.search('[\u4e00-\u9fff]',translated), source
    assert sorted(re.findall(r'\{[^}]*\}',source)) == sorted(re.findall(r'\{[^}]*\}',translated)), source
for directory, pattern in [('macos/Sources/PocketSSH','*.swift'),('android/app/src/main/kotlin/com/example/pocketssh','*.kt')]:
    for path in (ROOT / directory).glob(pattern):
        if path.name.startswith('Localization'): continue
        for key in re.findall(r'\bL\("((?:\\.|[^"\\])*)"',path.read_text()):
            key = key.replace('\\n','\n').replace('\\"','"').replace('\\$','$')
            assert key in catalog, f'{path.name}: missing {key}'
outputs = [ROOT / 'macos/Sources/PocketSSH/LocalizationCatalog.swift', ROOT / 'android/app/src/main/kotlin/com/example/pocketssh/LocalizationCatalog.kt']
before = [p.read_bytes() for p in outputs]
subprocess.run(['python3',str(ROOT / 'scripts/generate-localizations.py')],check=True)
assert before == [p.read_bytes() for p in outputs], 'Generated catalogs were stale'
assert '<string>en</string>' in (ROOT / 'scripts/build-macos.sh').read_text()
assert 'android:name="zh"' in (ROOT / 'android/app/src/main/res/xml/locales_config.xml').read_text()
print(f'PASS: {len(catalog)} translations, matching placeholders, all UI lookups, and platform catalog parity')
