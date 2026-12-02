#!/usr/bin/env python3
"""Source-level baseline guard; the merged installed manifest still needs device testing."""
from pathlib import Path
import unittest
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[2]
ANDROID = "{http://schemas.android.com/apk/res/android}"
MANIFESTS = [ROOT / "app/src" / source / "AndroidManifest.xml" for source in ("main", "woowtech", "devInstall")]


class AndroidShareManifestTest(unittest.TestCase):
    def test_source_manifests_declare_no_send_target(self):
        for manifest in MANIFESTS:
            root = ET.parse(manifest).getroot()
            for component in root.findall("./application/activity") + root.findall("./application/activity-alias"):
                for action in component.findall("./intent-filter/action"):
                    name = action.get(ANDROID + "name")
                    self.assertNotIn(name, {"android.intent.action.SEND", "android.intent.action.SEND_MULTIPLE"},
                                     f"{manifest}: {component.get(ANDROID + 'name')}")

    def test_service_activity_is_not_exported(self):
        root = ET.parse(MANIFESTS[1]).getroot()
        activity = next(a for a in root.findall("./application/activity")
                        if a.get(ANDROID + "name") == ".woowbot.BotServiceActivity")
        self.assertEqual("false", activity.get(ANDROID + "exported"))


if __name__ == "__main__":
    unittest.main(verbosity=2)
