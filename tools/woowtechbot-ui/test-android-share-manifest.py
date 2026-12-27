#!/usr/bin/env python3
"""Source-level baseline guard; the merged installed manifest still needs device testing."""
from pathlib import Path
import unittest
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[2]
ANDROID = "{http://schemas.android.com/apk/res/android}"
MANIFESTS = [ROOT / "app/src" / source / "AndroidManifest.xml" for source in ("main", "woowtech", "devInstall")]
SEND_ACTIONS = {"android.intent.action.SEND", "android.intent.action.SEND_MULTIPLE"}
# Owner 2026-12-25 reversed the earlier "never a share target" rule: other apps can share into the direct edition,
# but only through this one entry, only in the woowtech flavor manifest, and only for SEND / SEND_MULTIPLE.
SHARE_ENTRY = ".woowbot.BotShareInActivity"
SHARE_ENTRY_MANIFEST = MANIFESTS[1]


def components(root):
    return root.findall("./application/activity") + root.findall("./application/activity-alias")


class AndroidShareManifestTest(unittest.TestCase):
    def test_only_share_in_activity_declares_send_target(self):
        for manifest in MANIFESTS:
            root = ET.parse(manifest).getroot()
            for component in components(root):
                name = component.get(ANDROID + "name")
                for action in component.findall("./intent-filter/action"):
                    if action.get(ANDROID + "name") not in SEND_ACTIONS:
                        continue
                    self.assertEqual(SHARE_ENTRY, name, f"{manifest}: {name} must not receive {action.get(ANDROID + 'name')}")
                    self.assertEqual(SHARE_ENTRY_MANIFEST, manifest, f"{manifest}: share entry belongs to the woowtech flavor")

    def test_share_in_activity_takes_send_and_send_multiple_only(self):
        root = ET.parse(SHARE_ENTRY_MANIFEST).getroot()
        entry = [c for c in components(root) if c.get(ANDROID + "name") == SHARE_ENTRY]
        self.assertEqual(1, len(entry))
        actions = {a.get(ANDROID + "name") for a in entry[0].findall("./intent-filter/action")}
        self.assertEqual(SEND_ACTIONS, actions)
        for data in entry[0].findall("./intent-filter/data"):
            for forbidden in ("scheme", "host", "path", "pathPrefix", "pathPattern"):
                self.assertIsNone(data.get(ANDROID + forbidden), forbidden)

    def test_service_activity_is_not_exported(self):
        root = ET.parse(MANIFESTS[1]).getroot()
        activity = next(a for a in root.findall("./application/activity")
                        if a.get(ANDROID + "name") == ".woowbot.BotServiceActivity")
        self.assertEqual("false", activity.get(ANDROID + "exported"))


if __name__ == "__main__":
    unittest.main(verbosity=2)
