#!/usr/bin/env python3
"""Keep the share-in simulator preview in step with the App Store app (stage A, 12/27).

The preview app entitlements are a hand copy of WoowAssistant.entitlements plus the app group; this fails as soon as
the two drift apart. It also pins that the App Store spec does not embed the share extension yet (owner 12/25, iOS
question 4). Stage B (Play has share-in) changes project.yml on purpose: update this test then.
"""
from pathlib import Path
import plistlib
import unittest

ROOT = Path(__file__).resolve().parents[1]
GROUPS = 'com.apple.security.application-groups'


def entitlements(name):
    return plistlib.loads((ROOT / 'Configuration' / name).read_bytes())


class SharePreviewEntitlementsTests(unittest.TestCase):
    def test_preview_app_matches_release_app_except_the_group(self):
        release = entitlements('WoowAssistant.entitlements')
        preview = entitlements('WoowAssistant-SharePreview.entitlements')
        self.assertEqual(preview.pop(GROUPS), ['$(WOOW_SHARE_APP_GROUP)'])
        self.assertEqual(preview, release)

    def test_extension_only_has_the_group(self):
        self.assertEqual(entitlements('ShareExtension.entitlements'), {GROUPS: ['$(WOOW_SHARE_APP_GROUP)']})

    def test_release_spec_and_entitlements_do_not_carry_share_in(self):
        self.assertNotIn(GROUPS, entitlements('WoowAssistant.entitlements'))
        spec = (ROOT / 'project.yml').read_text(encoding='utf-8')
        for marker in ('ShareExtension', 'WOOW_SHARE_APP_GROUP', 'SharePreview'):
            self.assertNotIn(marker, spec)

    def test_preview_project_does_not_reuse_the_release_project_name(self):
        lines = (ROOT / 'project-share-preview.yml').read_text(encoding='utf-8').splitlines()
        self.assertIn('name: WoowAssistantSharePreview', lines)
        self.assertNotIn('name: WoowAssistant', lines)


if __name__ == '__main__':
    unittest.main()
