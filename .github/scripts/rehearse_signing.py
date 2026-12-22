"""Répéter la signature d'une version avec une clé d'essai, puis sa réception par le client v1.4.0.

Seule la clé publique embarquée est remplacée, dans des copies. Rien n'est publié ni installé :
les téléchargements du client lisent les fichiers signés ici et son lancement final est enregistré.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import types

ROOT = Path(__file__).resolve().parents[2]
CLIENT_TAG = 'v1.4.0'
CLIENT_FILES = ('autoloot_update.py', 'update_trust.py', 'runtime_paths.py', 'mod_version.py')
KEY_COMMAND = ('$r=New-Object System.Security.Cryptography.RSACryptoServiceProvider(3072); '
               '@{private=$r.ToXmlString($true);public=$r.ToXmlString($false)}|ConvertTo-Json -Compress; $r.Dispose()')


def with_trial_key(source, public):
    text, count = re.subn(r"^PUBLIC_KEY_XML = '[^']+'", lambda _: "PUBLIC_KEY_XML = '" + public + "'", source, flags=re.M)
    if count != 1:
        raise RuntimeError('Pinned public key not found exactly once')
    return text


def sign(installer, version, work, key):
    tools, unsigned, release, python = (work / name for name in ('tools', 'unsigned', 'release', 'python'))
    tools.mkdir()
    unsigned.mkdir()
    shutil.copy2(ROOT / 'tools/sign_update.py', tools)
    trust = (ROOT / 'tools/update_trust.py').read_text(encoding='utf-8')
    (tools / 'update_trust.py').write_text(with_trial_key(trust, key['public']), encoding='utf-8')
    shutil.copy2(installer, unsigned)
    checksum = hashlib.sha256(installer.read_bytes()).hexdigest()
    (unsigned / (installer.name + '.sha256')).write_text(checksum + '  ' + installer.name + '\n', encoding='ascii')
    subprocess.run(['pwsh', '-NoProfile', '-File', ROOT / '.github/scripts/PrepareSigner.ps1', '-Tag', 'v' + version,
                    '-InstallerDir', unsigned, '-OutputDir', release, '-ToolsDir', tools, '-PythonDir', python], check=True)
    subprocess.run([python / 'python.exe', tools / 'sign_update.py', '--installer', release / installer.name,
                    '--version', version, '--output', release],
                   env=dict(os.environ, AUTOLOOT_UPDATE_SIGNING_KEY=key['private']), check=True)
    expected = sorted([installer.name, installer.name + '.sha256', 'update-manifest.json', 'update-manifest.sig'])
    if sorted(path.name for path in release.iterdir()) != expected:
        raise RuntimeError('Unexpected signed files')
    return release


def load_client(work, key):
    tools = work / 'client-tools'
    tools.mkdir()
    for name in CLIENT_FILES:
        source = subprocess.run(['git', 'show', CLIENT_TAG + ':tools/' + name], cwd=ROOT,
                                capture_output=True, check=True).stdout.decode('utf-8')
        if name == 'update_trust.py':
            source = with_trial_key(source, key['public'])
        (tools / name).write_text(source, encoding='utf-8')
    sys.path.insert(0, str(tools))
    import autoloot_update
    if autoloot_update.VERSION != CLIENT_TAG[1:]:
        raise RuntimeError('Unexpected client version')
    return autoloot_update


def update(client, root, version, files):
    """Exécuter la vérification puis l'installation du client ; rendre son état et ses lancements."""
    (root / 'evidence/updates').mkdir(parents=True)
    (root / '.autoloot-owned').write_text('BetterAutoLoot-DLTB-v1')
    prefix = 'https://github.com/' + client.REPOSITORY + '/releases/download/v' + version + '/'
    served = {prefix + name: data for name, data in files.items()}
    served[client.RELEASE_URL] = json.dumps({
        'draft': False, 'prerelease': False, 'tag_name': 'v' + version,
        'assets': [{'name': name, 'browser_download_url': prefix + name} for name in files]}).encode()

    def download(url, limit):
        if len(served[url]) > limit:
            raise ValueError('Download exceeds size limit')
        return served[url]
    launched = []
    client.download = download
    client.subprocess = types.SimpleNamespace(Popen=lambda command, **_: launched.append(command),
                                              DEVNULL=subprocess.DEVNULL, CREATE_NO_WINDOW=subprocess.CREATE_NO_WINDOW)
    client.run(root, True)
    return client.read_state(root), launched


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--installer', type=Path, required=True)
    parser.add_argument('--version', required=True)
    parser.add_argument('--work', type=Path, required=True)
    args = parser.parse_args()
    args.work.mkdir()
    powershell = Path(os.environ['SystemRoot']) / 'System32/WindowsPowerShell/v1.0/powershell.exe'
    key = json.loads(subprocess.run([powershell, '-NoProfile', '-NonInteractive', '-Command', KEY_COMMAND],
                                    capture_output=True, text=True, check=True, timeout=60).stdout)
    release = sign(args.installer, args.version, args.work, key)
    files = {path.name: path.read_bytes() for path in release.iterdir()}
    client = load_client(args.work, key)

    root = args.work / 'installed'
    state, launched = update(client, root, args.version, files)
    target = root / 'evidence/updates' / args.installer.name
    if state.get('status') != 'installer_started' or state.get('error') or \
            launched != [[str(target), '/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', '/SP-', '/DIR=' + str(root)]] or \
            target.read_bytes() != files[args.installer.name]:
        raise RuntimeError('Client refused the signed release: ' + json.dumps(state))
    print(CLIENT_TAG + ' accepted and would install ' + args.version, flush=True)

    tampered = dict(files, **{'update-manifest.json': files['update-manifest.json'] + b' '})
    state, launched = update(client, args.work / 'installed-tampered', args.version, tampered)
    if state.get('status') != 'error' or launched:
        raise RuntimeError('Client accepted a tampered manifest')
    print(CLIENT_TAG + ' refused a tampered manifest: ' + state['error'], flush=True)


if __name__ == '__main__':
    main()
