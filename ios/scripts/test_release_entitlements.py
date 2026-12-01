"""Synthetic signed-claim checks; never uses real profiles or codesign assets."""
import hashlib
from pathlib import Path
import plistlib
import tempfile
import unittest
from unittest.mock import patch

import release_ios as release
from test_release_ios import (TEAM, CERT, DIGEST, PROFILE_ID, EXTENSION_PROFILE_ID,
                              MEDIA_PURPOSES, add_extension, copy_privacy_manifest, profile)


class SignedEntitlementsTests(unittest.TestCase):
    app = Path('/synthetic/App.app')
    extension = app / 'PlugIns/Notification.appex'

    def fixture(self, variant='store', method='app-store-connect'):
        bundle, ext_bundle, _ = release.VARIANTS[variant]
        prefix = 'OLDPREFIX1'  # Deliberately distinct from TEAM.
        app_profile = profile(bundle, PROFILE_ID)
        ext_profile = profile(ext_bundle, EXTENSION_PROFILE_ID)
        ext_profile['Entitlements'].pop('aps-environment')
        app_profile['Entitlements']['keychain-access-groups'] = [prefix + '.*']
        ext_profile['Entitlements']['keychain-access-groups'] = [prefix + '.' + bundle + '.push-preview']
        if method == 'release-testing':
            app_profile['ProvisionedDevices'] = ext_profile['ProvisionedDevices'] = ['synthetic-device']
        common = {'com.apple.developer.team-identifier': TEAM, 'get-task-allow': False}
        app_claims = {**common, 'application-identifier': prefix + '.' + bundle,
                      'aps-environment': 'production',
                      'keychain-access-groups': [prefix + '.' + bundle, prefix + '.' + bundle + '.push-preview']}
        ext_claims = {**common, 'application-identifier': prefix + '.' + ext_bundle,
                      'keychain-access-groups': [prefix + '.' + bundle + '.push-preview']}
        return {'app_profile': app_profile, 'ext_profile': ext_profile,
                'app_claims': app_claims, 'ext_claims': ext_claims,
                'signing': {'team': TEAM, 'identity': DIGEST, 'profile_id': PROFILE_ID,
                            'extension_profile_id': EXTENSION_PROFILE_ID,
                            'profile_sha256': hashlib.sha256(b'synthetic').hexdigest(),
                            'extension_profile_sha256': hashlib.sha256(b'synthetic').hexdigest()}}

    def verify(self, values, variant='store', method='app-store-connect'):
        def fake_run(args, label, **kwargs):
            is_extension = str(args[-1]).startswith(str(self.extension))
            if args[:3] == ['security', 'cms', '-D']:
                value = values['ext_profile' if is_extension else 'app_profile']
            elif args[:5] == ['codesign', '-d', '--entitlements', '-', '--xml']:
                value = values['ext_claims' if is_extension else 'app_claims']
            else:
                self.fail('unexpected tool invocation')
            return value if isinstance(value, bytes) else plistlib.dumps(value)
        with patch.object(Path, 'read_bytes', return_value=b'synthetic'), \
             patch.object(release, 'run', side_effect=fake_run) as run:
            release.verify_signed_entitlements(self.app, self.extension, values['signing'], method, variant)
        self.assertEqual(run.call_count, 4)

    def test_both_variants_and_export_methods_accept_legacy_prefix_and_no_extension_aps(self):
        for variant in release.VARIANTS:
            for method in ('app-store-connect', 'release-testing'):
                with self.subTest(variant=variant, method=method):
                    self.verify(self.fixture(variant, method), variant, method)

    def test_app_and_extension_signed_claims_fail_closed(self):
        changes = [
            ('app_claims', 'aps-environment', 'development'),
            ('app_claims', 'application-identifier', 'OLDPREFIX1.io.woowtech.assistant.bot'),
            ('ext_claims', 'application-identifier', 'OLDPREFIX1.io.woowtech.assistant'),
            ('app_claims', 'com.apple.developer.team-identifier', 'OTHERTEAM1'),
            ('ext_claims', 'com.apple.developer.team-identifier', 'OTHERTEAM1'),
            ('app_claims', 'get-task-allow', True),
            ('ext_claims', 'get-task-allow', True),
            ('app_claims', 'keychain-access-groups', ['OLDPREFIX1.io.woowtech.assistant']),
            ('app_claims', 'keychain-access-groups', ['OLDPREFIX1.io.woowtech.assistant', 'OLDPREFIX1.io.woowtech.assistant.bot.push-preview']),
            ('ext_claims', 'keychain-access-groups', ['OLDPREFIX1.io.woowtech.assistant', 'OLDPREFIX1.io.woowtech.assistant.push-preview']),
        ]
        for section, key, value in changes:
            with self.subTest(section=section, key=key, value=value):
                data = self.fixture()
                data[section][key] = value
                with self.assertRaises(release.ReleaseError):
                    self.verify(data)
        data = self.fixture()
        del data['app_claims']['aps-environment']
        with self.assertRaises(release.ReleaseError):
            self.verify(data)
        for section in ('app_claims', 'ext_claims'):
            data = self.fixture()
            data[section].pop('get-task-allow')  # Absence also disables debugging.
            self.verify(data)

    def test_actual_profiles_must_match_selected_and_authorize_claims(self):
        cases = []
        data = self.fixture(); data['app_profile']['UUID'] = EXTENSION_PROFILE_ID; cases.append(data)
        data = self.fixture(); data['ext_profile']['UUID'] = PROFILE_ID; cases.append(data)
        data = self.fixture(); data['ext_profile']['TeamIdentifier'] = ['OTHERTEAM1']; cases.append(data)
        data = self.fixture(); data['app_profile']['Entitlements']['keychain-access-groups'] = ['OLDPREFIX1.io.woowtech.assistant']; cases.append(data)
        data = self.fixture(); data['ext_profile']['Entitlements']['keychain-access-groups'] = ['OLDPREFIX1.io.woowtech.assistant.bot.push-preview']; cases.append(data)
        data = self.fixture(); data['signing']['identity'] = '0' * 40; cases.append(data)
        data = self.fixture(); data['signing']['profile_sha256'] = '0' * 64; cases.append(data)
        data = self.fixture(); data['signing']['extension_profile_sha256'] = '0' * 64; cases.append(data)
        data = self.fixture(); data['app_profile']['Entitlements']['get-task-allow'] = True; cases.append(data)
        for index, data in enumerate(cases):
            with self.subTest(case=index), self.assertRaises(release.ReleaseError):
                self.verify(data)

    def test_signed_verify_app_checks_both_targets_and_embedded_profiles(self):
        for variant in release.RELEASE_VARIANTS:
            bundle, extension_bundle, _ = release.VARIANTS[variant]
            with self.subTest(variant=variant), tempfile.TemporaryDirectory() as directory:
                app = Path(directory) / 'Example.app'
                app.mkdir()
                copy_privacy_manifest(app)
                info = {'CFBundleIdentifier': bundle, 'CFBundleExecutable': 'Example',
                        'MinimumOSVersion': '17.0', 'DTPlatformName': 'iphoneos',
                        'UIFileSharingEnabled': True, 'LSSupportsOpeningDocumentsInPlace': True,
                        'CFBundleShortVersionString': '0.3.0', 'CFBundleVersion': '296', **MEDIA_PURPOSES}
                (app / 'Info.plist').write_bytes(plistlib.dumps(info))
                (app / 'embedded.mobileprovision').write_bytes(b'synthetic')
                extension = add_extension(app, info)
                extension_info = plistlib.loads((extension / 'Info.plist').read_bytes())
                extension_info['CFBundleIdentifier'] = extension_bundle
                (extension / 'Info.plist').write_bytes(plistlib.dumps(extension_info))
                data = self.fixture(variant)

                def fake_run(args, label, **kwargs):
                    if 'lipo' in args: return b'arm64'
                    if 'otool' in args: return b'Load command 1\ncmd LC_BUILD_VERSION\nplatform IOS\nminos 17.0\nsdk 26.2\n'
                    if len(args) == 4 and args[2].startswith('--extract-certificates='):
                        Path(args[2].split('=', 1)[1] + '0').write_bytes(CERT)
                    if args[:3] == ['security', 'cms', '-D']:
                        return plistlib.dumps(data['ext_profile' if str(args[-1]).startswith(str(extension)) else 'app_profile'])
                    if args[:5] == ['codesign', '-d', '--entitlements', '-', '--xml']:
                        return plistlib.dumps(data['ext_claims' if str(args[-1]) == str(extension) else 'app_claims'])
                    return b''
                with patch.object(release, 'run', side_effect=fake_run) as runner:
                    result = release.verify_app(app, signed=True, identity=DIGEST, variant=variant,
                        signing=data['signing'], method='app-store-connect')
                    self.assertTrue(result['signature_verified'])
                    self.assertTrue(result['signed_entitlements_verified'])
                    self.assertTrue(result['production_apns_verified'])
                    entitlement_targets = [args.args[0][-1] for args in runner.call_args_list
                        if args.args[0][:5] == ['codesign', '-d', '--entitlements', '-', '--xml']]
                    self.assertEqual(entitlement_targets, [str(app), str(extension)])
                    self.assertIn(['codesign', '--verify', '--deep', '--strict', str(app)],
                                  [call.args[0] for call in runner.call_args_list])
                    self.assertIn(['codesign', '--verify', '--strict', str(extension)],
                                  [call.args[0] for call in runner.call_args_list])
                    def failing_extension_seal(args, label, **kwargs):
                        if args == ['codesign', '--verify', '--strict', str(extension)]:
                            raise release.ReleaseError('synthetic extension seal failure')
                        return fake_run(args, label, **kwargs)
                    with patch.object(release, 'run', side_effect=failing_extension_seal) as failing_run:
                        with self.assertRaisesRegex(release.ReleaseError, 'synthetic extension seal failure'):
                            release.verify_app(app, signed=True, identity=DIGEST, variant=variant,
                                signing=data['signing'], method='app-store-connect')
                        self.assertFalse(any(call.args[0][:5] == ['codesign', '-d', '--entitlements', '-', '--xml']
                                             for call in failing_run.call_args_list))
                    data['ext_claims']['get-task-allow'] = True
                    with self.assertRaises(release.ReleaseError):
                        release.verify_app(app, signed=True, identity=DIGEST, variant=variant,
                            signing=data['signing'], method='app-store-connect')
                    data['ext_claims']['get-task-allow'] = False
                    def other_extension_certificate(args, label, **kwargs):
                        if len(args) == 4 and args[2].startswith('--extract-certificates=') and args[-1] == str(extension):
                            Path(args[2].split('=', 1)[1] + '0').write_bytes(b'different-certificate')
                            return b''
                        return fake_run(args, label, **kwargs)
                    with patch.object(release, 'run', side_effect=other_extension_certificate):
                        with self.assertRaises(release.ReleaseError):
                            release.verify_app(app, signed=True, identity=DIGEST, variant=variant,
                                signing=data['signing'], method='app-store-connect')

    def test_malformed_plist_and_cross_variant_data_fail_without_disclosing_content(self):
        data = self.fixture()
        data['app_claims'] = b'synthetic-sensitive-marker'
        with self.assertRaises(release.ReleaseError) as failure:
            self.verify(data)
        self.assertNotIn('synthetic-sensitive-marker', str(failure.exception))
        data['app_claims'] = b'<?xml version="1.0"?><plist><dict>'
        with self.assertRaises(release.ReleaseError):
            self.verify(data)
        with self.assertRaises(release.ReleaseError):
            self.verify(self.fixture('store'), 'bot')
        data = self.fixture()
        data['signing'] = None
        with self.assertRaises(release.ReleaseError):
            self.verify(data)

    def test_mixed_legacy_prefixes_cannot_claim_a_shared_group(self):
        data = self.fixture()
        other = 'DIFFERENT1'
        data['ext_profile']['ApplicationIdentifierPrefix'] = [other]
        data['ext_profile']['Entitlements']['application-identifier'] = other + '.' + release.EXTENSION_BUNDLE_ID
        data['ext_profile']['Entitlements']['keychain-access-groups'] = [other + '.*']
        data['ext_claims']['application-identifier'] = other + '.' + release.EXTENSION_BUNDLE_ID
        data['ext_claims']['keychain-access-groups'] = [other + '.' + release.BUNDLE_ID + '.push-preview']
        with self.assertRaises(release.ReleaseError):
            self.verify(data)
