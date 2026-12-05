"""Exercise the separate Direct pairing public cache with bounded synthetic bytes."""
from contextlib import contextmanager, redirect_stdout
import hashlib
import importlib.util
import io
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location('prepare_pairing_ci', ROOT / 'tools/native-pairing-test/prepare-ci.py')
prepare = importlib.util.module_from_spec(spec)
spec.loader.exec_module(prepare)


class PairingCacheTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()
        self.destination = self.root / 'native-workspace-test-jars'
        self.destination.mkdir()
        self.base = self.destination / 'existing-compiler.jar'
        self.base.write_bytes(b'unchanged compiler fixture')
        self.environment = self.root / 'github-env'
        self.environment.touch()
        self.cache = self.root / 'direct-pairing-public-cache'
        self.bytes = [b'public serialization fixture', b'public crypto fixture']
        self.deps = [dict(group='example', artifact=name, version='1', size=len(data),
                          sha256=hashlib.sha256(data).hexdigest())
                     for name, data in zip(['serialization', 'crypto'], self.bytes)]
        self.env = dict(CI='true', GITHUB_ACTIONS='true', RUNNER_TEMP=str(self.root),
                        WORKSPACE_TEST_JARS=str(self.destination), GITHUB_ENV=str(self.environment),
                        PAIRING_PUBLIC_CACHE_HIT='false')

    @contextmanager
    def settings(self):
        with patch.dict(os.environ, self.env), patch.object(prepare, 'EXTRA', self.deps), redirect_stdout(io.StringIO()):
            yield

    def fill_cache(self):
        self.cache.mkdir()
        for dep, data in zip(self.deps, self.bytes):
            (self.cache / prepare.filename(dep)).write_bytes(data)

    def download(self, args, **kwargs):
        name = Path(args[args.index('--output') + 1]).name
        i = [prepare.filename(dep) for dep in self.deps].index(name)
        self.assertTrue(kwargs['check'])
        self.assertEqual(args[-1], f'https://repo.maven.apache.org/maven2/example/{self.deps[i]["artifact"]}/1/{name}')
        for flag, expected in [('--proto', '=https'), ('--proto-redir', '=https'), ('--connect-timeout', '20'),
                               ('--max-time', '120'), ('--retry', '3'), ('--retry-max-time', '180'),
                               ('--max-filesize', str(len(self.bytes[i])))]:
            self.assertEqual(args[args.index(flag) + 1], expected)
        Path(args[args.index('--output') + 1]).write_bytes(self.bytes[i])

    def assert_not_published(self):
        self.assertEqual({p.name for p in self.destination.iterdir()}, {self.base.name})
        self.assertEqual(self.base.read_bytes(), b'unchanged compiler fixture')
        self.assertEqual(self.environment.read_text(), '')
        self.assertEqual(list(self.root.glob('direct-pairing-stage-*')), [])
        self.assertEqual(list(self.root.glob('direct-pairing-cache-stage-*')), [])

    def test_exact_hit_reverifies_both_and_does_not_download(self):
        self.fill_cache()
        self.env['PAIRING_PUBLIC_CACHE_HIT'] = 'true'
        with self.settings(), patch.object(prepare.subprocess, 'run', side_effect=AssertionError('must be offline')) as fetch:
            prepare.main()
        fetch.assert_not_called()
        for dep in self.deps:
            self.assertTrue(prepare.verify(self.destination / prepare.filename(dep), dep))
        self.assertEqual({p.name for p in self.cache.iterdir()}, {prepare.filename(dep) for dep in self.deps})
        self.assertEqual(self.environment.read_text(), f'TINK_JAR={self.destination / prepare.filename(self.deps[1])}\n')

    def test_cold_success_caches_only_public_extras_and_keeps_download_bounds(self):
        with self.settings(), patch.object(prepare.subprocess, 'run', side_effect=self.download) as fetch:
            prepare.main()
        self.assertEqual(fetch.call_count, 2)
        self.assertEqual({p.name for p in self.cache.iterdir()}, {prepare.filename(dep) for dep in self.deps})
        self.assertEqual(self.base.read_bytes(), b'unchanged compiler fixture')

    def test_incomplete_or_corrupt_cache_is_rejected_without_fallback(self):
        self.fill_cache()
        entry = self.cache / prepare.filename(self.deps[1])
        for data in [None, b'wrong length', b'x' * len(self.bytes[1])]:
            with self.subTest(data=data):
                entry.unlink(missing_ok=True)
                if data is not None:
                    entry.write_bytes(data)
                with self.settings(), patch.object(prepare.subprocess, 'run') as fetch:
                    with self.assertRaises(SystemExit):
                        prepare.main()
                fetch.assert_not_called()
                self.assert_not_published()

    def test_extra_file_and_symlink_entry_are_rejected(self):
        self.fill_cache()
        unexpected = self.cache / 'credential-or-compiler'
        unexpected.write_bytes(b'never cached')
        with self.settings(), patch.object(prepare.subprocess, 'run') as fetch:
            with self.assertRaises(SystemExit):
                prepare.main()
            unexpected.unlink()
            entry = self.cache / prepare.filename(self.deps[0])
            entry.unlink()
            entry.symlink_to(self.base)
            with self.assertRaises(SystemExit):
                prepare.main()
        fetch.assert_not_called()
        self.assert_not_published()

    def test_symlink_cache_or_reported_hit_without_cache_rejected(self):
        self.env['PAIRING_PUBLIC_CACHE_HIT'] = 'true'
        with self.settings(), patch.object(prepare.subprocess, 'run') as fetch:
            with self.assertRaises(SystemExit):
                prepare.main()
            self.cache.symlink_to(self.destination, target_is_directory=True)
            with self.assertRaises(SystemExit):
                prepare.main()
        fetch.assert_not_called()
        self.assert_not_published()

    def test_second_download_429_or_bad_hash_publishes_neither_extra(self):
        for fail in ['429', 'tamper']:
            with self.subTest(fail=fail):
                calls = []
                def fetch(args, **kwargs):
                    calls.append(args)
                    if len(calls) == 2 and fail == '429':
                        raise subprocess.CalledProcessError(22, 'curl')
                    self.download(args, **kwargs)
                    if len(calls) == 2:
                        Path(args[args.index('--output') + 1]).write_bytes(b'x' * len(self.bytes[1]))
                with self.settings(), patch.object(prepare.subprocess, 'run', side_effect=fetch):
                    with self.assertRaises((SystemExit, subprocess.CalledProcessError)):
                        prepare.main()
                self.assertFalse(self.cache.exists())
                self.assert_not_published()

    def test_staged_copy_tamper_is_reverified(self):
        self.fill_cache()
        copy = prepare.shutil.copyfile
        def corrupt(src, dst):
            copy(src, dst)
            Path(dst).write_bytes(b'x' * Path(dst).stat().st_size)
        with self.settings(), patch.object(prepare.shutil, 'copyfile', side_effect=corrupt), \
                patch.object(prepare.subprocess, 'run') as fetch:
            with self.assertRaises(SystemExit):
                prepare.main()
        fetch.assert_not_called()
        self.assert_not_published()

    def test_cache_publication_copy_tamper_never_publishes_extras(self):
        copy = prepare.shutil.copyfile
        def corrupt(src, dst):
            copy(src, dst)
            if Path(dst).parent.name.startswith('direct-pairing-cache-stage-'):
                Path(dst).write_bytes(b'x' * Path(dst).stat().st_size)
        with self.settings(), patch.object(prepare.shutil, 'copyfile', side_effect=corrupt), \
                patch.object(prepare.subprocess, 'run', side_effect=self.download):
            with self.assertRaises(SystemExit):
                prepare.main()
        self.assertFalse(self.cache.exists())
        self.assert_not_published()

    def test_preexisting_extra_or_wrong_destination_refused_before_download(self):
        existing = self.destination / prepare.filename(self.deps[1])
        existing.write_bytes(b'existing')
        with self.settings(), patch.object(prepare.subprocess, 'run') as fetch:
            with self.assertRaises(SystemExit):
                prepare.main()
            self.assertEqual(existing.read_bytes(), b'existing')
            existing.unlink()
            alternate = self.root / 'another'
            alternate.mkdir()
            with patch.dict(os.environ, WORKSPACE_TEST_JARS=str(alternate)):
                with self.assertRaises(SystemExit):
                    prepare.main()
        fetch.assert_not_called()
        self.assert_not_published()

    def test_workflow_uses_exact_separate_cache_and_success_only_save(self):
        text = (ROOT / '.github/workflows/ci.yml').read_text().split('  native-workspace-candidate:', 1)[1].split('\n  core:', 1)[0]
        self.assertEqual(text.count('path: ${{ runner.temp }}/direct-pairing-public-cache'), 2)
        self.assertIn("hashFiles('tools/native-pairing-test/prepare-ci.py', 'tools/native-workspace-test/dependencies.py')", text)
        self.assertIn("if: ${{ success() && steps.pairing-dependencies-cache.outputs.cache-hit != 'true' }}", text)
        self.assertIn('PAIRING_PUBLIC_CACHE_HIT: ${{ steps.pairing-dependencies-cache.outputs.cache-hit }}', text)
        self.assertNotIn('restore-keys:', text)
        self.assertLess(text.index('Restore pinned public Direct'), text.index('Prepare pinned Direct'))
        self.assertGreater(text.index('Save verified public Direct'), text.index('Disabled entry and synthetic signed profile'))


if __name__ == '__main__':
    unittest.main()
