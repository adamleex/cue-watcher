"""Verify changed binaries retain identity and an unrelated certificate cannot match."""
import json
from pathlib import Path
import plistlib
import re
import subprocess
import tempfile
from sign_app import sign, CONFIG

def capture(*args):
    return subprocess.check_output(args, stderr=subprocess.STDOUT, text=True)

with tempfile.TemporaryDirectory(prefix='cue-signing-test-') as directory:
    root = Path(directory)
    results = []
    for version in (0, 1):
        app = root / f'v{version}.app'
        exe = app / 'Contents/MacOS/CueWatch'
        exe.parent.mkdir(parents=True)
        (app/'Contents/Info.plist').write_bytes(plistlib.dumps({'CFBundleIdentifier':'local.adam.cuewatch', 'CFBundleExecutable':'CueWatch', 'CFBundlePackageType':'APPL','CFBundleVersion':str(version)}))
        src = root / f'v{version}.c'
        src.write_text(f'int main(void) {{return {version};}}\n')
        capture('clang', str(src), '-o', str(exe))
        sign(app)
        output = capture('codesign', '-d', '-r-', '--verbose=4', str(app))
        results.append((re.search(r'^designated => (.+)$',output,re.M)[1], re.search(r'^CDHash=(.+)$',output,re.M)[1]))
        wrong = '=identifier "local.adam.cuewatch" and anchor = H"' + '0'*40 + '"'
        test = subprocess.run(['codesign','--verify','-R',wrong,str(app)],capture_output=True)
        assert test.returncode != 0, 'Unrelated certificate unexpectedly accepted'
    assert results[0][0] == results[1][0], 'Update changed app identity'
    assert results[0][1] != results[1][1], 'Test binaries were not distinct'
    print('PASS: different binary hashes, same certificate-bound identity; unrelated certificate rejected')
