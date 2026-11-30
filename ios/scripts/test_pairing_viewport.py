"""Exercise pairing's actual Swift viewport helper with recorded SE geometry."""
from pathlib import Path
import subprocess
import tempfile
import unittest


class PairingViewportTests(unittest.TestCase):
    def test_recorded_partial_field_and_visible_boundaries(self):
        source = Path(__file__).resolve().parents[1] / "Tests/WoowAssistantUITests/PairingViewport.swift"
        swift = '''import Foundation
let app = CGRect(x: 0, y: 0, width: 375, height: 667)
let scroll = CGRect(x: 0, y: 108, width: 375, height: 559)
precondition(!pairingFieldFullyVisible(CGRect(x: 16, y: 653.5, width: 343, height: 43), scrollFrame: scroll, appFrame: app))
precondition(pairingFieldFullyVisible(CGRect(x: 16, y: 550, width: 343, height: 43), scrollFrame: scroll, appFrame: app))
precondition(!pairingFieldFullyVisible(CGRect(x: 16, y: 90, width: 343, height: 43), scrollFrame: scroll, appFrame: app))
precondition(!pairingFieldFullyVisible(.zero, scrollFrame: scroll, appFrame: app))
precondition(!pairingFieldFullyVisible(CGRect(x: 16, y: 550, width: 343, height: 43), scrollFrame: .zero, appFrame: app))
precondition(!pairingFieldFullyVisible(CGRect(x: 16, y: 550, width: 343, height: 43), scrollFrame: scroll, appFrame: .zero))
'''
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            main = root / "main.swift"
            main.write_text(swift)
            executable = root / "pairing-viewport-check"
            subprocess.run(["swiftc", str(source), str(main), "-o", str(executable)], check=True)
            subprocess.run([str(executable)], check=True)


if __name__ == "__main__":
    unittest.main()
