import hashlib
import importlib.util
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


if __name__ == '__main__':
    unittest.main()
