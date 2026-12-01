import hashlib
import importlib.util
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import dependencies

spec = importlib.util.spec_from_file_location('prepare_ci', Path(__file__).with_name('prepare-ci.py'))
prepare_ci = importlib.util.module_from_spec(spec)
spec.loader.exec_module(prepare_ci)


class DependencyTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.data = b'verified jar'
        self.dep = dict(group='example', artifact='fixture', version='1', size=len(self.data),
                        sha256=hashlib.sha256(self.data).hexdigest())

    def test_explicit_dir_rejects_same_size_tamper_and_missing(self):
        path = self.root / dependencies.filename(self.dep)
        with patch.dict(os.environ, {'WORKSPACE_TEST_JARS': str(self.root)}):
            with self.assertRaises(SystemExit):
                dependencies.resolve(self.dep)
            path.write_bytes(self.data)
            self.assertEqual(dependencies.resolve(self.dep), str(path))
            path.write_bytes(b'x' * len(self.data))
            with self.assertRaises(SystemExit):
                dependencies.resolve(self.dep)

    def test_download_failure_never_publishes_or_sets_environment(self):
        env_file = self.root / 'env'
        env_file.touch()
        env = {'CI': 'true', 'GITHUB_ACTIONS': 'true', 'RUNNER_TEMP': str(self.root),
               'CI_VERIFIED_COMPILER_REPO': str(self.root), 'GITHUB_ENV': str(env_file)}
        def bad_download(args, **kwargs):
            Path(args[args.index('--output') + 1]).write_bytes(b'x' * len(self.data))
        with patch.dict(os.environ, env), patch.object(prepare_ci, 'DEPENDENCIES', [self.dep]), \
                patch.object(prepare_ci.subprocess, 'run', side_effect=bad_download):
            with self.assertRaises(SystemExit):
                prepare_ci.main()
        self.assertFalse((self.root / 'native-workspace-test-jars').exists())
        self.assertEqual(env_file.read_text(), '')

    def test_verified_download_is_published(self):
        env_file = self.root / 'env'
        env_file.touch()
        env = {'CI': 'true', 'GITHUB_ACTIONS': 'true', 'RUNNER_TEMP': str(self.root),
               'CI_VERIFIED_COMPILER_REPO': str(self.root), 'GITHUB_ENV': str(env_file)}
        def download(args, **kwargs):
            Path(args[args.index('--output') + 1]).write_bytes(self.data)
        with patch.dict(os.environ, env), patch.object(prepare_ci, 'DEPENDENCIES', [self.dep]), \
                patch.object(prepare_ci.subprocess, 'run', side_effect=download):
            prepare_ci.main()
        destination = self.root / 'native-workspace-test-jars'
        self.assertTrue(dependencies.verify(destination / dependencies.filename(self.dep), self.dep))
        self.assertEqual(env_file.read_text(), f'WORKSPACE_TEST_JARS={destination}\n')

    def test_gradle_cache_still_verifies_size_and_hash(self):
        cache = (self.root / 'caches/modules-2/files-2.1' / self.dep['group'] /
                 self.dep['artifact'] / self.dep['version'])
        invalid = cache / 'a' / dependencies.filename(self.dep)
        valid = cache / 'b' / dependencies.filename(self.dep)
        invalid.parent.mkdir(parents=True)
        valid.parent.mkdir(parents=True)
        invalid.write_bytes(b'x' * len(self.data))
        valid.write_bytes(self.data)
        with patch.dict(os.environ, {'GRADLE_USER_HOME': str(self.root)}, clear=True):
            self.assertEqual(dependencies.resolve(self.dep), str(valid))
            valid.write_bytes(self.data + b'x')
            with self.assertRaises(SystemExit):
                dependencies.resolve(self.dep)

    def test_compiler_repository_is_verified_again_before_publication(self):
        dep = dict(self.dep, group='org.jetbrains.kotlin', artifact='kotlin-compiler-embeddable')
        source = (self.root / 'org/jetbrains/kotlin' / dep['artifact'] / dep['version'] /
                  dependencies.filename(dep))
        source.parent.mkdir(parents=True)
        source.write_bytes(b'x' * len(self.data))
        env_file = self.root / 'env'
        env_file.touch()
        env = {'CI': 'true', 'GITHUB_ACTIONS': 'true', 'RUNNER_TEMP': str(self.root),
               'CI_VERIFIED_COMPILER_REPO': str(self.root), 'GITHUB_ENV': str(env_file)}
        with patch.dict(os.environ, env), patch.object(prepare_ci, 'DEPENDENCIES', [dep]), \
                patch.object(prepare_ci.subprocess, 'run') as run:
            with self.assertRaises(SystemExit):
                prepare_ci.main()
            run.assert_not_called()
        self.assertFalse((self.root / 'native-workspace-test-jars').exists())
        self.assertEqual(env_file.read_text(), '')

    def run_with_curl_stub(self, outcomes):
        """Exercise the actual subprocess and publication path without network access."""
        stub = self.root / 'curl'
        stub.write_text('''#!/usr/bin/env python3
import json, os, pathlib, sys
args = sys.argv[1:]
log = pathlib.Path(os.environ['STUB_LOG'])
calls = json.loads(log.read_text()) if log.exists() else []
target = pathlib.Path(args[args.index('--output') + 1])
calls.append({'args': args, 'target_existed': target.exists()})
log.write_text(json.dumps(calls))
outcome = json.loads(os.environ['STUB_OUTCOMES'])[len(calls) - 1]
target.write_bytes(bytes.fromhex(outcome['data']))
if outcome['exit']:
    print('curl: (22) The requested URL returned error: 429', file=sys.stderr)
sys.exit(outcome['exit'])
''')
        stub.chmod(0o755)
        env_file = self.root / 'env'
        env_file.touch()
        log = self.root / 'calls.json'
        env = {'CI': 'true', 'GITHUB_ACTIONS': 'true', 'RUNNER_TEMP': str(self.root),
               'CI_VERIFIED_COMPILER_REPO': str(self.root), 'GITHUB_ENV': str(env_file),
               'PATH': str(self.root) + os.pathsep + os.environ['PATH'],
               'STUB_LOG': str(log), 'STUB_OUTCOMES': json.dumps(outcomes)}
        with patch.dict(os.environ, env), patch.object(prepare_ci, 'DEPENDENCIES', [self.dep]):
            try:
                prepare_ci.main()
                error = None
            except SystemExit as exc:
                error = str(exc)
        return error, json.loads(log.read_text()), env_file.read_text()

    def test_429_falls_back_and_publishes_verified_bytes(self):
        error, calls, env = self.run_with_curl_stub([
            {'exit': 22, 'data': b'partial'.hex()}, {'exit': 0, 'data': self.data.hex()}])
        self.assertIsNone(error)
        self.assertEqual(len(calls), 2)
        for call, source in zip(calls, prepare_ci.MAVEN_SOURCES):
            args = call['args']
            self.assertEqual(args[-1], source + 'example/fixture/1/fixture-1.jar')
            self.assertFalse(call['target_existed'])
            for option, value in [('--proto', '=https'), ('--proto-redir', '=https'),
                                  ('--retry', '2'), ('--retry-max-time', '45'),
                                  ('--max-time', '30'), ('--max-filesize', str(len(self.data)))]:
                self.assertEqual(args[args.index(option) + 1], value)
            self.assertIn('--fail', args)
            self.assertNotIn('--location', args)
        destination = self.root / 'native-workspace-test-jars'
        self.assertTrue(dependencies.verify(destination / dependencies.filename(self.dep), self.dep))
        self.assertEqual(env, f'WORKSPACE_TEST_JARS={destination}\n')

    def test_mirror_hash_mismatch_fails_closed(self):
        error, calls, env = self.run_with_curl_stub([
            {'exit': 22, 'data': b'partial'.hex()}, {'exit': 0, 'data': (b'x' * len(self.data)).hex()}])
        self.assertIn('Verification failed', error)
        self.assertEqual(len(calls), 2)
        self.assertEqual(env, '')
        self.assertFalse((self.root / 'native-workspace-test-jars').exists())
        self.assertFalse(list(self.root.glob('native-workspace-stage-*')))

    def test_primary_hash_mismatch_does_not_try_mirror(self):
        error, calls, env = self.run_with_curl_stub([
            {'exit': 0, 'data': (b'x' * len(self.data)).hex()}])
        self.assertIn('Verification failed', error)
        self.assertEqual(len(calls), 1)
        self.assertEqual(env, '')
        self.assertFalse((self.root / 'native-workspace-test-jars').exists())

    def test_all_sources_fail_without_publication(self):
        error, calls, env = self.run_with_curl_stub([
            {'exit': 22, 'data': b'partial'.hex()}, {'exit': 22, 'data': b'partial'.hex()}])
        self.assertIn('All dependency sources failed', error)
        self.assertEqual(len(calls), 2)
        self.assertFalse(calls[1]['target_existed'])
        self.assertEqual(env, '')
        self.assertFalse((self.root / 'native-workspace-test-jars').exists())
        self.assertFalse(list(self.root.glob('native-workspace-stage-*')))


if __name__ == '__main__':
    unittest.main()
