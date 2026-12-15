"""One-time local identity creation. Private key is retained in login Keychain only."""
import json
import os
import secrets
from pathlib import Path
import subprocess
import tempfile
from sign_app import CONFIG

def run(*args):
    result = subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    if result.returncode:
        raise SystemExit(result.stdout)
    return result.stdout.strip()

def main():
    if CONFIG.exists():
        print('Existing identity retained:', CONFIG)
        return
    keychain = run('security', 'default-keychain', '-d', 'user').strip('"')
    name = 'Cue Watch Local Code Signing'
    # A previous incomplete setup must be recovered, not silently replaced.
    if name in run('security', 'find-identity', '-p', 'codesigning', keychain):
        raise SystemExit('Identity already exists in Keychain; recover its configuration instead of creating another.')
    os.umask(0o077)
    CONFIG.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='cue-watch-signing-') as tmp:
        tmp = Path(tmp)
        cfg = tmp / 'openssl.cnf'
        cfg.write_text('[req]\nprompt = no\ndistinguished_name = dn\nx509_extensions = ext\n[dn]\nCN = Cue Watch Local Code Signing\n[ext]\nbasicConstraints = critical,CA:false\nkeyUsage = critical,digitalSignature\nextendedKeyUsage = critical,codeSigning\nsubjectKeyIdentifier = hash\n')
        run('/usr/bin/openssl', 'req', '-new', '-newkey', 'rsa:3072', '-nodes', '-x509', '-days', '3650', '-config', str(cfg), '-keyout', str(tmp/'key.pem'), '-out', str(tmp/'cert.pem'))
        password = secrets.token_hex(24)
        (tmp/'password').write_text(password)
        run('/usr/bin/openssl', 'pkcs12', '-export', '-inkey', str(tmp/'key.pem'), '-in', str(tmp/'cert.pem'), '-name', name, '-out', str(tmp/'identity.p12'), '-passout', 'file:' + str(tmp/'password'))
        fingerprint = run('/usr/bin/openssl', 'x509', '-in', str(tmp/'cert.pem'), '-noout', '-fingerprint', '-sha1').split('=')[1].replace(':','').upper()
        run('security', 'import', str(tmp/'identity.p12'), '-k', keychain, '-P', password, '-T', '/usr/bin/codesign')
        # No system trust changes: this certificate is only the app's identity.
        (CONFIG.parent/'certificate.pem').write_text((tmp/'cert.pem').read_text())
        CONFIG.write_text(json.dumps({'sha1':fingerprint,'keychain':keychain}, indent=2)+'\n')
    print('Persistent identity created:', fingerprint)
    print('Private key stored in:', keychain)

if __name__ == '__main__':
    main()
