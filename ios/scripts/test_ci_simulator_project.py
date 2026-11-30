import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
LOCK = 'Configuration/Xcode16Firebase-Package.resolved'
GENERATED = 'WoowAssistant.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved'


class SimulatorProjectTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        (self.root / 'scripts').mkdir()
        (self.root / 'Configuration').mkdir()
        (self.root / 'bin').mkdir()
        for name in ('ci_simulator_project.sh', 'firebase_xcode16_candidate.py'):
            shutil.copyfile(ROOT / 'scripts' / name, self.root / 'scripts' / name)
        shutil.copyfile(ROOT / LOCK, self.root / LOCK)
        (self.root / 'project-xcode16-validation.yml').write_text('fixture')
        self.tool('xcodebuild', '#!/bin/sh\nprintf "Xcode %s\\nBuild version 16F6\\n" "$FAKE_XCODE_VERSION"\n')
        self.tool('xcodegen', '#!/bin/sh\nprintf "%s\\n" "$*" >> xcodegen-calls\nmkdir -p WoowAssistant.xcodeproj\n')
        self.env = {**os.environ, 'PATH': str(self.root / 'bin') + os.pathsep + os.environ['PATH'],
                    'WOOW_XCODE_VERSION': '16.4', 'FAKE_XCODE_VERSION': '16.4'}

    def tool(self, name, text):
        path = self.root / 'bin' / name
        path.write_text(text)
        path.chmod(0o755)

    def run_helper(self, action, expected=0):
        proc = subprocess.run(['bash', 'scripts/ci_simulator_project.sh', action], cwd=self.root,
                              env=self.env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        self.assertEqual(proc.returncode == 0, expected == 0, proc.stdout)

    def test_xcode16_copies_exact_lock_and_detects_mutation(self):
        self.run_helper('prepare')
        self.assertEqual((self.root / GENERATED).read_bytes(), (self.root / LOCK).read_bytes())
        self.assertEqual((self.root / 'xcodegen-calls').read_text(), 'generate --spec project-xcode16-validation.yml\n')
        self.run_helper('verify')
        (self.root / GENERATED).write_text('changed')
        self.run_helper('verify', expected=1)

    def test_wrong_toolchain_missing_lock_and_existing_generated_lock_fail(self):
        self.env['FAKE_XCODE_VERSION'] = '26.2'
        self.run_helper('prepare', expected=1)
        self.assertFalse((self.root / 'xcodegen-calls').exists())
        self.env['FAKE_XCODE_VERSION'] = '16.4'
        (self.root / LOCK).unlink()
        self.run_helper('prepare', expected=1)
        shutil.copyfile(ROOT / LOCK, self.root / LOCK)
        generated = self.root / GENERATED
        generated.parent.mkdir(parents=True)
        generated.write_text('stale')
        self.run_helper('prepare', expected=1)
        self.assertEqual(generated.read_text(), 'stale')

    def test_xcode26_uses_unchanged_default_spec_and_no_legacy_lock(self):
        self.env.update(WOOW_XCODE_VERSION='26.2', FAKE_XCODE_VERSION='26.2')
        (self.root / LOCK).unlink()
        self.run_helper('prepare')
        self.run_helper('verify')
        self.assertEqual((self.root / 'xcodegen-calls').read_text(), 'generate\n')
        self.assertFalse((self.root / GENERATED).exists())

    def test_unknown_matrix_version_fails_closed(self):
        self.env['WOOW_XCODE_VERSION'] = '17.0'
        self.run_helper('prepare', expected=1)
        self.run_helper('verify', expected=1)

    def test_lock_matches_recorded_run(self):
        self.assertEqual(hashlib.sha256((ROOT / LOCK).read_bytes()).hexdigest(),
                         '99174a149e077d6c46e89f8bd2d87c124a8b7dc041ad8596ee6c0fde6f1c4b66')

    def test_only_simulator_generation_jobs_select_candidate(self):
        source = (ROOT / '.github/workflows/ios.yml').read_text()
        full = source.split('  full-regression-build:\n', 1)[1].split('  full-regression-test:\n', 1)[0]
        focused = source.split('  build-and-test:\n', 1)[1].split('  unsigned-device-for-local-signing:\n', 1)[0]
        self.assertEqual(source.count('ci_simulator_project.sh prepare'), 2)
        self.assertEqual(full.count('ci_simulator_project.sh verify'), 1)
        self.assertEqual(focused.count('ci_simulator_project.sh verify'), 3)
        self.assertEqual(full.count('package_options+=(-onlyUsePackageVersionsFromResolvedFile)'), 1)
        self.assertEqual(focused.count('package_options+=(-onlyUsePackageVersionsFromResolvedFile)'), 3)
        self.assertIn('Xcode16Firebase-Package.resolved >> SHA256SUMS.txt', full)
        self.assertIn('WOOW_XCODE_VERSION: ${{ matrix.xcode }}', full)
        self.assertIn('WOOW_XCODE_VERSION: ${{ matrix.xcode }}', focused)
        test_job = source.split('  full-regression-test:\n', 1)[1].split('  full-regression-gate:\n', 1)[0]
        self.assertIn('cmp Configuration/Xcode16Firebase-Package.resolved build/full-products/Xcode16Firebase-Package.resolved', test_job)


if __name__ == '__main__':
    unittest.main()
