"""Exercise the real shell verifier with synthetic Android-tool output only.

No APK build, signing key, account or device is used. This is admission logic
coverage, not verification of a real APK. The workflow still inspects its APK.
"""
import hashlib
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

SCRIPT = Path(__file__).with_name('verify-woowtech-dev-apk.sh')
HEAD = '1' * 40
PACKAGE = 'io.woowtech.agent.pocomediaqa'
CERT = b'synthetic public certificate bytes; not a key'


class ApkAdmissionTest(unittest.TestCase):
    def verify(self, package=PACKAGE, label='WOOWTECH TEST', debug=True,
               internet=True, resource='', manifest='', signer=None, signers=1):
        with tempfile.TemporaryDirectory(prefix='apk-admission-') as temporary:
            root = Path(temporary)
            binaries = root / 'bin'
            binaries.mkdir()
            android = root / 'sdk/build-tools/35.0.0'
            android.mkdir(parents=True)
            fixtures = root / 'fixtures'
            fixtures.mkdir()
            badging = f"package: name='{package}' versionCode='1'\n"
            badging += f"application-label:'{label}'\napplication-label-zh:'{label}'\n"
            if debug:
                badging += 'application-debuggable\n'
            (fixtures / 'badging').write_text(badging)
            (fixtures / 'permissions').write_text(
                "uses-permission: name='android.permission.INTERNET'\n" if internet else '')
            (fixtures / 'resources').write_text(resource)
            (fixtures / 'xmltree').write_text(manifest)
            digest = signer or hashlib.sha256(CERT).hexdigest()
            (fixtures / 'signer').write_text(''.join(
                f'Signer #{index + 1} certificate SHA-256 digest: {digest}\n'
                for index in range(signers)))

            def executable(path, code):
                path.write_text('#!' + sys.executable + '\n' + code)
                path.chmod(0o700)

            executable(android / 'aapt',
                'import pathlib, sys\n'
                f'root = pathlib.Path({str(fixtures)!r})\n'
                'assert sys.argv[1] == "dump"\n'
                'print((root / sys.argv[2]).read_text(), end="")\n')
            executable(android / 'apksigner',
                f'print(open({str(fixtures / "signer")!r}).read(), end="")\n')
            executable(binaries / 'keytool',
                'import pathlib, sys\n'
                f'pathlib.Path(sys.argv[sys.argv.index("-file") + 1]).write_bytes({CERT!r})\n')
            executable(binaries / 'git', f'print({HEAD!r})\n')
            key = root / 'woowtech-ci-debug.keystore'
            key.write_text('synthetic placeholder; not a key')
            apk = root / 'candidate.apk'
            apk.write_text('synthetic placeholder; not an APK')
            output = root / 'verified'
            env = {'PATH': str(binaries) + os.pathsep + os.defpath + ':/usr/sbin:/sbin',
                   'ANDROID_HOME': str(root / 'sdk'), 'RUNNER_TEMP': str(root),
                   'CI_DEBUG_KEYSTORE': str(key), 'GITHUB_SERVER_URL': 'https://example.invalid',
                   'GITHUB_REPOSITORY': 'synthetic/repository', 'GITHUB_RUN_ID': '1',
                   'GITHUB_RUN_ATTEMPT': '1', 'LC_ALL': 'C'}
            result = subprocess.run(['bash', str(SCRIPT), str(apk), str(output), HEAD],
                                    env=env, text=True, capture_output=True, timeout=15)
            self.diagnostic = result.stdout + result.stderr
            delivered = output / 'woowtech-TEST-debug.apk'
            return (result.returncode, delivered.exists(),
                    (output / 'README.txt').read_text() if (output / 'README.txt').exists() else '')

    def test_current_qa_identity_passes_and_metadata_matches(self):
        code, delivered, metadata = self.verify()
        self.assertEqual((0, True), (code, delivered), self.diagnostic)
        self.assertIn('Application ID: ' + PACKAGE, metadata)

    def test_old_release_play_and_lookalike_packages_refused(self):
        for package in ('io.woowtech.agent.dev', 'io.woowtech.agent',
                        'io.woowtech.assistant.dev', 'ioXwoowtechXagentXpocomediaqa'):
            with self.subTest(package=package):
                code, delivered, _ = self.verify(package=package)
                self.assertNotEqual(0, code)
                self.assertFalse(delivered)

    def test_missing_debug_or_internet_or_changed_label_refused(self):
        for args in ({'debug': False}, {'internet': False}, {'label': 'Release App'}):
            with self.subTest(args=args):
                code, delivered, _ = self.verify(**args)
                self.assertNotEqual(0, code)
                self.assertFalse(delivered)

    def test_firebase_configuration_and_entry_points_refused(self):
        for args in ({'resource': ':string/google_app_id: value'},
                     {'manifest': 'com.google.firebase.provider.FirebaseInitProvider'},
                     {'manifest': 'com.wangzan101.mika.woowbot.push.BotFirebaseMessagingService'}):
            with self.subTest(args=args):
                code, delivered, _ = self.verify(**args)
                self.assertNotEqual(0, code)
                self.assertFalse(delivered)

    def test_signer_mismatch_missing_and_multiple_refused(self):
        for args in ({'signer': '0' * 64}, {'signers': 0}, {'signers': 2}):
            with self.subTest(args=args):
                code, delivered, _ = self.verify(**args)
                self.assertNotEqual(0, code)
                self.assertFalse(delivered)


if __name__ == '__main__':
    unittest.main()
