#!/usr/bin/env python3
"""Offline checks: fixed APK identity and no physical-device execution."""
import hashlib
import importlib.util
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

path = Path(__file__).with_name('web-process-provider-check.py')
spec = importlib.util.spec_from_file_location('provider_check', path)
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)


class FixedProviderTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.files = [self.root / 'app-debug.apk', self.root / 'app-debug-androidTest.apk']
        self.files[0].write_bytes(b'app')
        self.files[1].write_bytes(b'test')
        pins = {suffix: (len(data), hashlib.sha256(data).hexdigest()) for suffix, data in
                [('-debug.apk', b'app'), ('-androidTest.apk', b'test')]}
        p = patch.object(m, 'APK_PINS', pins)
        p.start()
        self.addCleanup(p.stop)

    def test_exact_pair(self):
        self.assertEqual(len(m.verify_apks(self.root)), 2)

    def test_same_length_tamper(self):
        self.files[1].write_bytes(b'evil')
        with self.assertRaisesRegex(RuntimeError, 'bytes differ'):
            m.verify_apks(self.root)

    def test_wrong_length(self):
        self.files[0].write_bytes(b'longer')
        with self.assertRaisesRegex(RuntimeError, 'bytes differ'):
            m.verify_apks(self.root)

    def test_extra_apk(self):
        (self.root / 'extra.apk').write_bytes(b'app')
        with self.assertRaisesRegex(RuntimeError, 'Exact fixed APK pair'):
            m.verify_apks(self.root)

    def test_missing_pair(self):
        self.files[1].unlink()
        with self.assertRaisesRegex(RuntimeError, 'Exact fixed APK pair'):
            m.verify_apks(self.root)

    def test_ambiguous_name(self):
        self.files[1].rename(self.root / 'another-debug.apk')
        with self.assertRaisesRegex(RuntimeError, 'identity'):
            m.verify_apks(self.root)

    def test_symlink(self):
        original = self.files[0].rename(self.root / 'outside.bin')
        self.files[0].symlink_to(original)
        with self.assertRaisesRegex(RuntimeError, 'symlink'):
            m.verify_apks(self.root)

    def test_local_execution_refused_before_receipt_or_command(self):
        with patch.dict(os.environ, {'GITHUB_ACTIONS': 'false'}), patch.object(m, 'adb') as adb:
            with self.assertRaisesRegex(RuntimeError, 'never POCO'):
                m.main('snapshot161')
            adb.assert_not_called()

    def test_physical_device_refused_before_any_mutation(self):
        commands = []
        def adb(*args, **kwargs):
            commands.append(args)
            return '0'
        with patch.dict(os.environ, {'GITHUB_ACTIONS': 'true', 'GITHUB_SHA': 'a'*40}), \
                patch.object(m, 'RECEIPT', self.root / 'receipt.json'), patch.object(m, 'adb', side_effect=adb):
            with self.assertRaisesRegex(RuntimeError, 'Refusing any device'):
                m.main('snapshot161')
        self.assertEqual(commands, [('shell', 'getprop', 'ro.kernel.qemu')])


if __name__ == '__main__':
    unittest.main()
