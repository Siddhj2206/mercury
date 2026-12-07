"""Regression tests for Mercury system defaults, services, and packaging."""
from __future__ import annotations

import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


class SystemDefaultsTests(unittest.TestCase):
    def test_nix_mount_avoids_local_fs_ordering_cycle(self):
        text = (ROOT / "files/bindmounts/nix.mount").read_text()
        self.assertIn("DefaultDependencies=no", text)
        self.assertIn("After=systemd-tmpfiles-setup.service", text)
        self.assertIn("Before=systemd-user-sessions.service umount.target", text)
        self.assertIn("Conflicts=umount.target", text)

    def test_flatpak_preinstall_adds_flathub_before_preinstall(self):
        text = (ROOT / "files/system/shared/usr/libexec/mercury/flatpak-preinstall").read_text()
        add_idx = text.index("flatpak remote-add --system --if-not-exists flathub")
        preinstall_idx = text.index("flatpak preinstall --system -y --noninteractive")
        self.assertLess(add_idx, preinstall_idx)

    def test_oo7_daemon_enabled_in_user_default_target(self):
        text = (ROOT / "elements/system/overlay-shared.bst").read_text()
        self.assertIn("default.target.wants/oo7-daemon.service", text)

    def test_flatpak_notify_path_enabled_in_user_default_target(self):
        text = (ROOT / "elements/system/overlay-shared.bst").read_text()
        self.assertIn("default.target.wants/mercury-flatpak-notify.path", text)

    def test_zram_setup_avoids_external_awk(self):
        text = (ROOT / "files/system/shared/usr/libexec/mercury/zram-setup").read_text()
        self.assertNotIn("awk", text)
        self.assertIn("MemTotal:", text)

    def test_seatd_disabled_by_preset(self):
        text = (ROOT / "files/system/shared/usr/lib/systemd/system-preset/80-mercury-seatd.preset").read_text()
        self.assertEqual(text.strip(), "disable seatd.service")

    def test_ydotool_udev_rule_runs_before_73_seat_late(self):
        text = (ROOT / "elements/apps/ydotool.bst").read_text()
        self.assertIn("70-ydotool.rules", text)
        self.assertNotIn("80-ydotool.rules", text)

    def test_adwaita_fonts_and_nerd_fonts_fallback(self):
        desktop_deps = (ROOT / "elements/desktop/deps.bst").read_text()
        self.assertIn("gnome-build-meta.bst:sdk/adwaita-fonts.bst", desktop_deps)
        nerd_fonts = (ROOT / "elements/fonts/nerd-fonts-symbols.bst").read_text()
        self.assertIn("65-nerd-font-symbols.conf", nerd_fonts)
        self.assertIn("<accept>", nerd_fonts)
        self.assertIn("</accept>", nerd_fonts)
        self.assertNotRegex(nerd_fonts, r"\bsed\b")

    def test_greetd_pam_oo7_auto_start_and_triton_greeter_dir(self):
        greetd = (ROOT / "elements/desktop/greetd.bst").read_text()
        self.assertIn("session    optional   pam_oo7.so auto_start", greetd)
        self.assertIn("d /var/lib/triton-greeter 2775 root wheel -", greetd)

    def test_ghostty_and_flatpak_dynamic_theme_defaults(self):
        ghostty = (ROOT / "files/system/desktop/usr/share/mercury/ghostty/base.conf").read_text()
        self.assertIn("config-file = ?~/.config/ghostty/themes/triton", ghostty)
        flatpak = (ROOT / "files/system/desktop/usr/share/mercury/flatpak-overrides/global").read_text()
        self.assertIn("xdg-config/kdeglobals:ro", flatpak)

    def test_etc_shells_includes_usr_bin_bash(self):
        stack = (ROOT / "elements/oci/layers/mercury-stack.bst").read_text()
        self.assertIn("/usr/bin/bash", stack)
        self.assertIn("/etc/shells", stack)

    def test_default_adwaita_cursor_theme(self):
        index = (ROOT / "files/system/desktop/usr/share/icons/default/index.theme").read_text()
        self.assertIn("Inherits=Adwaita", index)
        gtk3 = (ROOT / "files/system/desktop/etc/gtk-3.0/settings.ini").read_text()
        self.assertIn("gtk-cursor-theme-name=Adwaita", gtk3)
        gschema = (
            ROOT / "files/system/desktop/usr/share/glib-2.0/schemas/zz0-mercury-theme.gschema.override"
        ).read_text()
        self.assertIn("cursor-theme='Adwaita'", gschema)


if __name__ == "__main__":
    unittest.main()
