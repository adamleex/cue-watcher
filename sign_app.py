"""Sign with the persistent Cue Watch identity; never fall back to ad-hoc."""
import json
from pathlib import Path
import subprocess
import sys

CONFIG = Path.home() / 'Library/Application Support/Cue Watch/signing/identity.json'

def sign(app):
    if not CONFIG.exists():
        raise SystemExit('Persistent signing identity missing. Run setup_signing.py once; do not use ad-hoc signing.')
    config = json.loads(CONFIG.read_text())
    fingerprint = config['sha1']
    if len(fingerprint) != 40 or any(c not in '0123456789ABCDEF' for c in fingerprint):
        raise SystemExit('Invalid signing certificate fingerprint')
    requirement = f'identifier "local.adam.cuewatch" and anchor = H"{fingerprint}"'
    subprocess.run(['codesign', '--force', '--deep', '--sign', fingerprint,
                    '--keychain', config['keychain'], '--timestamp=none',
                    '--requirements', '=designated => ' + requirement, str(app)], check=True)
    subprocess.run(['codesign', '--verify', '--deep', '--strict', '-R', '=' + requirement, str(app)], check=True)

if __name__ == '__main__':
    sign(Path(sys.argv[1]))
