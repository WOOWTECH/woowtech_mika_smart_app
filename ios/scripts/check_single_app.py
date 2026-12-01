#!/usr/bin/env python3
"""Verify both XcodeGen entry points resolve to one app without sharing retired credentials."""
import argparse
import json
from pathlib import Path
import plistlib
import subprocess

ROOT = Path(__file__).resolve().parents[1]
BUNDLE = 'io.woowtech.assistant'


def verify(xcodegen):
    def resolved(spec):
        value = json.loads(subprocess.check_output(
            [xcodegen, 'dump', '--no-env', '--spec', str(ROOT / spec), '--type', 'json'], text=True))
        value.pop('include', None)
        return value

    canonical = resolved('project.yml')
    if resolved('project-woowtechbot.yml') != canonical:
        raise ValueError('Retired build entry must resolve to the same app')
    apps = [target for target in canonical['targets'].values() if target['type'] == 'application']
    if len(apps) != 1:
        raise ValueError('Exactly one application target is required')
    app = apps[0]['settings']['base']
    extension = canonical['targets']['BotNotificationService']['settings']['base']
    if (app['PRODUCT_BUNDLE_IDENTIFIER'] != BUNDLE
            or extension['PRODUCT_BUNDLE_IDENTIFIER'] != BUNDLE + '.NotificationService'
            or app['INFOPLIST_KEY_CFBundleDisplayName'] != '渥屋助理'
            or 'WOOWTECHBOT' not in app['SWIFT_ACTIVE_COMPILATION_CONDITIONS'].split()):
        raise ValueError('The unified identity must include bot service features')
    if canonical['settings']['base']['WOOW_PUSH_PREVIEW_GROUP'] != BUNDLE + '.push-preview':
        raise ValueError('Retired credentials must not be shared with the unified app')
    entitlements = plistlib.loads((ROOT / app['CODE_SIGN_ENTITLEMENTS']).read_bytes())
    if entitlements['keychain-access-groups'] != [
            '$(AppIdentifierPrefix)' + BUNDLE, '$(AppIdentifierPrefix)$(WOOW_PUSH_PREVIEW_GROUP)']:
        raise ValueError('Preserve existing app credentials and its own preview group')
    return {'bundle_id': BUNDLE, 'extension_bundle_id': extension['PRODUCT_BUNDLE_IDENTIFIER'],
            'version': canonical['settings']['base']['MARKETING_VERSION'],
            'build': canonical['settings']['base']['CURRENT_PROJECT_VERSION'],
            'application_count': 1, 'legacy_entry_matches': True,
            'scope': 'resolved build settings; not compilation, installation or submission'}


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--xcodegen', default='xcodegen')
    args = parser.parse_args()
    print(json.dumps(verify(args.xcodegen), ensure_ascii=False, indent=2))
