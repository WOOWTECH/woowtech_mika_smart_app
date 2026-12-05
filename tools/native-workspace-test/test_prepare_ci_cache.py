"""Public-JAR cache checks using small synthetic bytes; no network/JVM/Gradle."""
from contextlib import contextmanager
import hashlib
import importlib.util
import io
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch
from contextlib import redirect_stdout

import dependencies

spec = importlib.util.spec_from_file_location('prepare_cached_ci', Path(__file__).with_name('prepare-ci.py'))
prepare = importlib.util.module_from_spec(spec)
spec.loader.exec_module(prepare)


class CandidateCacheTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.cache = self.root / 'native-workspace-public-cache'
        self.destination = self.root / 'native-workspace-test-jars'
        self.environment = self.root / 'github-env'
        self.environment.touch()
        self.repo = self.root / 'private-compiler'
        self.public_bytes = b'pinned public jar'
        self.compiler_bytes = b'pinned compiler jar'

        def dep(group, artifact, data):
            return dict(group=group, artifact=artifact, version='1', size=len(data),
                        sha256=hashlib.sha256(data).hexdigest())

        self.public = dep('example', 'public-fixture', self.public_bytes)
        self.compiler = dep('org.jetbrains.kotlin', 'kotlin-compiler-embeddable', self.compiler_bytes)
        self.compiler_path = self.repo / 'org/jetbrains/kotlin/kotlin-compiler-embeddable/1' / dependencies.filename(self.compiler)
        self.compiler_path.parent.mkdir(parents=True)
        self.compiler_path.write_bytes(self.compiler_bytes)
        (self.repo / 'credentials-fixture').write_text('must never be cached')
        self.env = dict(CI='true', GITHUB_ACTIONS='true', RUNNER_TEMP=str(self.root),
                        CI_VERIFIED_COMPILER_REPO=str(self.repo), GITHUB_ENV=str(self.environment),
                        CANDIDATE_PUBLIC_CACHE_HIT='false')

    @contextmanager
    def settings(self):
        with patch.dict(os.environ, self.env), patch.object(prepare, 'DEPENDENCIES', [self.compiler, self.public]), \
                redirect_stdout(io.StringIO()):
            yield

    def fill_cache(self):
        self.cache.mkdir()
        (self.cache / dependencies.filename(self.public)).write_bytes(self.public_bytes)

    def assert_unpublished(self):
        self.assertFalse(self.destination.exists())
        self.assertEqual(self.environment.read_text(), '')
        self.assertEqual(list(self.root.glob('native-workspace-stage-*')), [])
        self.assertEqual(list(self.root.glob('native-workspace-cache-stage-*')), [])

    def test_complete_hit_has_no_download_and_compiler_stays_separate(self):
        self.fill_cache()
        self.env['CANDIDATE_PUBLIC_CACHE_HIT'] = 'true'
        with self.settings(), patch.object(prepare.subprocess, 'run', side_effect=AssertionError('no download')) as download:
            prepare.main()
        download.assert_not_called()
        for dep in (self.public, self.compiler):
            self.assertTrue(dependencies.verify(self.destination / dependencies.filename(dep), dep))
        self.assertEqual({p.name for p in self.cache.iterdir()}, {dependencies.filename(self.public)})
        self.assertEqual(self.environment.read_text(), f'WORKSPACE_TEST_JARS={self.destination}\n')

    def test_reported_exact_hit_with_absent_directory_never_downloads(self):
        self.env['CANDIDATE_PUBLIC_CACHE_HIT'] = 'true'
        with self.settings(), patch.object(prepare.subprocess, 'run') as download:
            with self.assertRaises(SystemExit):
                prepare.main()
        download.assert_not_called()
        self.assert_unpublished()

    def test_restored_bad_size_hash_or_missing_entry_rejects_without_download(self):
        self.cache.mkdir()
        for contents in (b'wrong size', b'x' * len(self.public_bytes), None):
            with self.subTest(contents=contents):
                path = self.cache / dependencies.filename(self.public)
                path.unlink(missing_ok=True)
                if contents is not None:
                    path.write_bytes(contents)
                with self.settings(), patch.object(prepare.subprocess, 'run') as download:
                    with self.assertRaises(SystemExit):
                        prepare.main()
                download.assert_not_called()
                self.assert_unpublished()

    def test_restored_extra_compiler_or_credential_file_rejected(self):
        self.fill_cache()
        for name in (dependencies.filename(self.compiler), 'credentials-fixture'):
            with self.subTest(name=name):
                extra = self.cache / name
                extra.write_text('not part of public pins')
                with self.settings(), patch.object(prepare.subprocess, 'run') as download:
                    with self.assertRaises(SystemExit):
                        prepare.main()
                download.assert_not_called()
                self.assert_unpublished()
                extra.unlink()

    def test_symlinked_entry_or_cache_directory_rejected(self):
        self.cache.mkdir()
        linked = self.root / 'public-original'
        linked.write_bytes(self.public_bytes)
        entry = self.cache / dependencies.filename(self.public)
        entry.symlink_to(linked)
        with self.settings(), patch.object(prepare.subprocess, 'run') as download:
            with self.assertRaises(SystemExit):
                prepare.main()
            entry.unlink()
            self.cache.rmdir()
            external = self.root / 'elsewhere'
            external.mkdir()
            self.cache.symlink_to(external, target_is_directory=True)
            with self.assertRaises(SystemExit):
                prepare.main()
        download.assert_not_called()
        self.assert_unpublished()

    def test_cold_success_uses_same_central_bounds_and_saves_only_public_pins(self):
        def download(args, **kwargs):
            self.assertTrue(kwargs['check'])
            self.assertEqual(args[-1], 'https://repo.maven.apache.org/maven2/example/public-fixture/1/public-fixture-1.jar')
            # Preserve this edition's existing bounded primary/mirror downloader.
            for flag, value in [('--retry', '2'), ('--retry-max-time', '45'), ('--max-time', '30'),
                                ('--max-filesize', str(len(self.public_bytes)))]:
                self.assertEqual(args[args.index(flag) + 1], value)
            Path(args[args.index('--output') + 1]).write_bytes(self.public_bytes)

        with self.settings(), patch.object(prepare.subprocess, 'run', side_effect=download) as fetch:
            prepare.main()
        self.assertEqual(fetch.call_count, 1)
        self.assertEqual({p.name for p in self.cache.iterdir()}, {dependencies.filename(self.public)})
        self.assertTrue(dependencies.verify(self.cache / dependencies.filename(self.public), self.public))
        self.assertTrue(dependencies.verify(self.destination / dependencies.filename(self.compiler), self.compiler))

    def test_cold_download_failure_or_tamper_never_publishes_cache_or_classpath(self):
        def corrupt(args, **kwargs):
            Path(args[args.index('--output') + 1]).write_bytes(b'x' * len(self.public_bytes))

        for effect in (subprocess.CalledProcessError(22, 'curl'), corrupt):
            with self.subTest(effect=type(effect).__name__):
                with self.settings(), patch.object(prepare.subprocess, 'run', side_effect=effect):
                    with self.assertRaises((SystemExit, subprocess.CalledProcessError)):
                        prepare.main()
                self.assertFalse(self.cache.exists())
                self.assert_unpublished()

    def test_valid_public_cache_does_not_bypass_compiler_verification(self):
        self.fill_cache()
        self.compiler_path.write_bytes(b'x' * len(self.compiler_bytes))
        with self.settings(), patch.object(prepare.subprocess, 'run') as download:
            with self.assertRaises(SystemExit):
                prepare.main()
        download.assert_not_called()
        self.assert_unpublished()

    def test_stage_copy_is_reverified_before_publication(self):
        self.fill_cache()
        copy = prepare.shutil.copyfile

        def corrupt_copy(src, dest):
            copy(src, dest)
            if Path(src).parent == self.cache:
                Path(dest).write_bytes(b'x' * len(self.public_bytes))

        with self.settings(), patch.object(prepare.subprocess, 'run') as download, \
                patch.object(prepare.shutil, 'copyfile', side_effect=corrupt_copy):
            with self.assertRaises(SystemExit):
                prepare.main()
        download.assert_not_called()
        self.assert_unpublished()

    def test_bad_copy_into_new_cache_never_publishes_either_directory(self):
        copy = prepare.shutil.copyfile

        def corrupt_copy(src, dest):
            copy(src, dest)
            if Path(dest).parent.name.startswith('native-workspace-cache-stage-'):
                Path(dest).write_bytes(b'x' * len(self.public_bytes))

        def download(args, **kwargs):
            Path(args[args.index('--output') + 1]).write_bytes(self.public_bytes)

        with self.settings(), patch.object(prepare.subprocess, 'run', side_effect=download), \
                patch.object(prepare.shutil, 'copyfile', side_effect=corrupt_copy):
            with self.assertRaises(SystemExit):
                prepare.main()
        self.assertFalse(self.cache.exists())
        self.assert_unpublished()

    def test_workflow_caches_only_dedicated_public_path_with_exact_pins_and_scripts(self):
        root = Path(__file__).resolve().parents[2]
        workflow = (root / '.github/workflows/ci.yml').read_text()
        candidate = workflow.split('  native-workspace-candidate:', 1)[1].split('\n  core:', 1)[0]
        self.assertEqual(candidate.count('path: ${{ runner.temp }}/native-workspace-public-cache'), 2)
        self.assertIn("hashFiles('tools/native-workspace-test/dependencies.json', 'tools/native-workspace-test/dependencies.py', 'tools/native-workspace-test/prepare-ci.py')", candidate)
        self.assertNotIn('restore-keys:', candidate)
        self.assertIn("if: ${{ success() && steps.candidate-dependencies-cache.outputs.cache-hit != 'true' }}", candidate)
        self.assertIn('key: ${{ steps.candidate-dependencies-cache.outputs.cache-primary-key }}', candidate)
        self.assertIn('CANDIDATE_PUBLIC_CACHE_HIT: ${{ steps.candidate-dependencies-cache.outputs.cache-hit }}', candidate)
        self.assertLess(candidate.index('Restore pinned public'), candidate.index('Prepare pinned candidate'))
        self.assertGreater(candidate.index('Save verified public'), candidate.index('Disabled entry and synthetic signed profile'))
        for action in ('restore', 'save'):
            self.assertIn(f'actions/cache/{action}@caa296126883cff596d87d8935842f9db880ef25', candidate)


if __name__ == '__main__':
    unittest.main()
