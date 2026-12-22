"""La clé de signature reste hors de la fabrication ; outils et actions sont fixés."""
import hashlib
from pathlib import Path
import re
import sys
import unittest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'tools'))
import build_installer as builder

WORKFLOWS = {path.name: path.read_text(encoding='utf-8') for path in (ROOT / '.github/workflows').iterdir()}


def release_jobs():
    body = WORKFLOWS['release.yml'].split('\njobs:\n')[1]
    parts = re.split(r'^  ([\w-]+):\n', body, flags=re.M)
    return dict(zip(parts[1::2], parts[2::2]))


class ReleaseWorkflowTests(unittest.TestCase):
    def test_only_the_signing_step_receives_the_secret(self):
        jobs = release_jobs()
        self.assertEqual(list(jobs), ['build', 'sign', 'publish'])
        # Toute mention du contexte secrets compte, y compris secrets[...] ou toJSON(secrets).
        mentions = [(name, line.strip()) for name, text in WORKFLOWS.items()
                    for line in text.splitlines() if re.search(r'\bsecrets\b', line, re.I)]
        self.assertEqual(mentions, [('release.yml', 'AUTOLOOT_UPDATE_SIGNING_KEY: ${{ secrets.AUTOLOOT_UPDATE_SIGNING_KEY }}')])
        steps = re.split(r'^      - ', jobs['sign'], flags=re.M)
        holders = [step for step in steps if 'secrets.' in step]
        self.assertEqual(len(holders), 1)
        self.assertTrue(holders[0].startswith('name: Sign automatic update manifest\n'))

    def test_signing_job_has_no_build_tool_and_trusts_no_build_output(self):
        sign = re.sub(r'^\s*#.*\n', '', release_jobs()['sign'], flags=re.M)
        self.assertEqual(re.findall(r'uses: actions/([\w-]+)@', sign), ['checkout', 'download-artifact', 'upload-artifact'])
        self.assertEqual(sign.count('uses:'), 3)
        self.assertNotRegex(sign, r'(?i)\bpip\b|requirements|venv|iscc|innosetup|build_installer|setup-python|needs\.build')
        script = (ROOT / '.github/scripts/PrepareSigner.ps1').read_text(encoding='utf-8')
        self.assertEqual(re.search(r"\$PythonUrl = '([^']+)'", script)[1], builder.PYTHON_EMBED_URL)
        self.assertEqual(re.search(r"\$PythonSha256 = '([^']+)'", script)[1], builder.PYTHON_EMBED_SHA256)
        # Ce script s'exécute avant l'étape qui reçoit le secret : toute modification impose de le relire,
        # puis de mettre à jour cette empreinte (fins de ligne LF).
        self.assertEqual(hashlib.sha256(script.encode()).hexdigest(),
                         'af7aa30b2238525c80df1228655eb5ca9397c41d4218ea7c81c22482d60bd800')

    def test_release_stays_a_draft_until_every_file_is_uploaded(self):
        publish = release_jobs()['publish']
        self.assertIn('needs: [build, sign]', publish)
        order = [publish.index(text) for text in ('gh release create "$RELEASE_TAG" --repo "$GH_REPO" --draft ',
                                                  'gh release upload ', 'gh release view ', '--draft=false')]
        self.assertEqual(order, sorted(order))

    def test_images_actions_and_python_are_pinned(self):
        for name, text in WORKFLOWS.items():
            with self.subTest(workflow=name):
                for action in re.findall(r'uses: (.+)', text):
                    self.assertRegex(action, r'^actions/[\w-]+@[0-9a-f]{40} # v\d+\.\d+\.\d+$')
                self.assertNotRegex(text, r'runs-on: \S+-latest')
                for version in re.findall(r'python-version: (.+)', text):
                    self.assertRegex(version, r"^'\d+\.\d+\.\d+'$")
                for command in re.findall(r'pip install.*', text):
                    self.assertEqual(command, 'pip install --require-hashes -r requirements-build.txt')

    def test_build_lock_matches_shipped_packages(self):
        lock = (ROOT / 'requirements-build.txt').read_text(encoding='utf-8')
        entries = re.findall(r'^(\S+)==(\S+) --hash=sha256:[0-9a-f]{64}$', lock, re.M)
        self.assertEqual(dict(entries), builder.PACKAGES)
        self.assertEqual(len(entries), sum(1 for line in lock.splitlines() if line and not line.startswith('#')))


if __name__ == '__main__':
    unittest.main()
