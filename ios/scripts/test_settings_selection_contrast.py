#!/usr/bin/env python3
"""Check the actual WOOWTECHBOT palette used by the settings selection mark.

Runs without Xcode; this checks source wiring and sRGB contrast, not rendered UI.
"""
import pathlib
import re
import unittest

APP = pathlib.Path(__file__).resolve().parents[1] / "Sources" / "App"
STYLE = (APP / "MikaSettingsStyle.swift").read_text()
SHELL = (APP / "ContentView.swift").read_text()


def rgb(values):
    return tuple(int(value.strip()) for value in values.split(","))


def luminance(color):
    channels = [c / 255 for c in color]
    linear = [c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4 for c in channels]
    return sum(c * weight for c, weight in zip(linear, (0.2126, 0.7152, 0.0722)))


def contrast(first, second):
    a, b = sorted((luminance(first), luminance(second)))
    return (b + 0.05) / (a + 0.05)


class SettingsSelectionContrastTests(unittest.TestCase):
    def test_radio_uses_the_palette_foreground(self):
        radio = STYLE.split("struct MikaSettingsRadioRow", 1)[1].split("extension MikaSettingsRadioRow", 1)[0]
        palette = STYLE.split("struct MikaSettingsPalette", 1)[1].split("#else", 1)[0]
        self.assertIn("Circle().fill(.tint)", radio)
        self.assertIn("Circle().fill(colors.onAccent)", radio)
        self.assertIn("var onAccent: Color { direct.onAccent }", palette)

    def test_selection_mark_contrasts_in_both_schemes(self):
        bot = SHELL.split("struct MikaVisualPalette", 1)[1].split("#else", 1)[0]
        accent = re.search(r"var accent: Color \{ dark \? rgb\(([^)]*)\) : rgb\(([^)]*)\)", bot)
        foreground = re.search(r"var onAccent: Color \{ dark \? rgb\(([^)]*)\) : \.white", bot)
        self.assertIsNotNone(accent)
        self.assertIsNotNone(foreground)
        dark_accent, light_accent = map(rgb, accent.groups())
        dark_foreground = rgb(foreground.group(1))
        # A visible state indicator needs at least 3:1 against its adjacent fill.
        self.assertGreaterEqual(contrast(dark_accent, dark_foreground), 3.0)
        self.assertGreaterEqual(contrast(light_accent, (255, 255, 255)), 3.0)
        # The former white-on-light-blue mark failed the same criterion.
        self.assertLess(contrast(dark_accent, (255, 255, 255)), 3.0)


if __name__ == "__main__":
    unittest.main()
