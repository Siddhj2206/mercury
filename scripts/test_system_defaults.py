"""Regression tests for Mercury system defaults, services, and packaging."""
from __future__ import annotations

import os
import shutil
import subprocess
import tempfile
import tomllib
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

    def test_etc_shells_includes_usr_bin_bash_and_fish(self):
        stack = (ROOT / "elements/oci/layers/mercury-stack.bst").read_text()
        self.assertIn("/usr/bin/bash", stack)
        self.assertIn("/usr/bin/fish", stack)
        self.assertIn("/etc/shells", stack)
        self.assertIn("freedesktop-sdk.bst:components/shadow.bst", stack)
        self.assertNotIn("freedesktop-sdk.bst:vm/config/useradd-default.bst", stack)

    def test_fish_is_packaged_and_default_user_shell(self):
        deps = (ROOT / "elements/deps.bst").read_text()
        self.assertIn("gnome-build-meta.bst:freedesktop-sdk-extra.bst:components/fish.bst", deps)
        useradd = (ROOT / "files/system/shared/etc/default/useradd").read_text()
        self.assertIn("SHELL=/usr/bin/fish", useradd)

    def test_space_wallpapers_and_triton_default_wiring(self):
        bg_dir = ROOT / "files/system/desktop/usr/share/backgrounds/mercury"
        img = bg_dir / "cosmic-cliffs.jpg"
        self.assertTrue(img.is_file(), f"missing wallpaper {img}")
        data = img.read_bytes()
        self.assertGreater(len(data), 10_000)
        self.assertEqual(data[:2], b"\xff\xd8", "cosmic-cliffs.jpg is not a JPEG")
        self.assertFalse((bg_dir / "saturn-eclipse.jpg").exists())

        license_text = (
            ROOT / "files/system/desktop/usr/share/licenses/mercury-wallpapers/LICENSE.txt"
        ).read_text()
        self.assertIn("cosmic-cliffs.jpg", license_text)
        self.assertNotIn("saturn-eclipse.jpg", license_text)
        self.assertIn("Public Domain", license_text)

        expected_path = "/usr/share/backgrounds/mercury/cosmic-cliffs.jpg"
        self.assertEqual(
            (ROOT / "files/system/desktop/usr/share/mercury/triton/default-wallpaper").read_text().strip(),
            expected_path,
        )
        overlay = (ROOT / "elements/system/overlay-desktop.bst").read_text()
        self.assertIn("/usr/share/mercury/triton/default-wallpaper", overlay)
        self.assertIn("/etc/skel/.local/state/triton/wallpaper", overlay)
        self.assertIn("L /var/lib/triton-greeter/wallpaper - - - - %s", overlay)

        user_tmpfiles = (
            ROOT / "files/system/desktop/usr/share/user-tmpfiles.d/mercury-wallpaper.conf"
        ).read_text()
        self.assertIn("C %S/triton/wallpaper", user_tmpfiles)
        self.assertIn("/usr/share/mercury/triton/default-wallpaper", user_tmpfiles)

    def test_shell_configs_syntax_and_tool_hooks(self):
        bash_files = [
            ROOT / "files/system/shared/etc/profile",
            ROOT / "files/system/shared/etc/bashrc",
            ROOT / "files/system/shared/usr/share/mercury/shell/path.sh",
            ROOT / "files/system/shared/usr/share/mercury/shell/interactive.sh",
            ROOT / "files/system/shared/usr/share/mercury/shell/bashrc",
            ROOT / "files/system/shared/etc/skel/.profile",
            ROOT / "files/system/shared/etc/skel/.bashrc",
            ROOT / "files/system/shared/usr/libexec/mercury/kuiper-preinstall",
        ]
        for path in bash_files:
            with self.subTest(path=path):
                subprocess.run(["bash", "-n", str(path)], check=True)

        for posix_path in (
            ROOT / "files/system/shared/etc/profile",
            ROOT / "files/system/shared/etc/skel/.profile",
            ROOT / "files/system/shared/usr/share/mercury/shell/path.sh",
            ROOT / "files/system/shared/usr/share/mercury/shell/interactive.sh",
        ):
            subprocess.run(["sh", "-n", str(posix_path)], check=True)

        fish_files = [
            ROOT / "files/system/shared/usr/share/fish/vendor_conf.d/zz-mercury.fish",
            ROOT / "files/system/shared/etc/skel/.config/fish/config.fish",
        ]
        if shutil.which("fish"):
            for path in fish_files:
                with self.subTest(path=path):
                    subprocess.run(["fish", "-n", str(path)], check=True)

        fish_conf = fish_files[0].read_text()
        shared_interactive = (
            ROOT / "files/system/shared/usr/share/mercury/shell/interactive.sh"
        ).read_text()
        bash_conf = (ROOT / "files/system/shared/usr/share/mercury/shell/bashrc").read_text()
        zsh_conf = (ROOT / "files/system/shared/usr/share/mercury/shell/zshrc").read_text()

        for tool in ("starship", "zoxide", "atuin", "eza", "mise"):
            self.assertIn(tool, fish_conf)
            self.assertIn(tool, shared_interactive)

        self.assertLess(
            shared_interactive.index("starship init"),
            shared_interactive.index("atuin init"),
        )
        self.assertLess(
            shared_interactive.index("zoxide init"),
            shared_interactive.index("atuin init"),
        )
        self.assertIn("/usr/share/mercury/shell/interactive.sh bash", bash_conf)
        self.assertIn("/usr/share/mercury/shell/interactive.sh zsh", zsh_conf)

        # Ensure skel, /etc, and user-tmpfiles.d wire shared configs cleanly
        profile = (ROOT / "files/system/shared/etc/profile").read_text()
        self.assertIn("/usr/share/mercury/shell/path.sh", profile)
        self.assertIn(". /etc/bashrc", profile)
        self.assertIn("/usr/share/mercury/shell/bashrc", (ROOT / "files/system/shared/etc/bashrc").read_text())
        self.assertIn("/etc/bashrc", (ROOT / "files/system/shared/etc/skel/.bashrc").read_text())
        self.assertIn("/usr/share/mercury/shell/zshrc", (ROOT / "files/system/shared/etc/zshrc").read_text())
        self.assertIn("/usr/share/mercury/shell/zshrc", (ROOT / "files/system/shared/etc/skel/.zshrc").read_text())
        self.assertIn("/etc/profile.d/kuiper.sh", (ROOT / "files/system/shared/etc/zprofile").read_text())

        shell_tmpfiles = (
            ROOT / "files/system/shared/usr/share/user-tmpfiles.d/mercury-shell.conf"
        ).read_text()
        for entry in (
            "C %h/.profile 0644 - - - /etc/skel/.profile",
            "C %h/.bashrc 0644 - - - /etc/skel/.bashrc",
            "C %h/.zshrc 0644 - - - /etc/skel/.zshrc",
            "C %h/.config/fish/config.fish 0644 - - - /etc/skel/.config/fish/config.fish",
        ):
            self.assertIn(entry, shell_tmpfiles)

        # kuiper.fish must keep $KUIPER_CURRENT/bin on PATH even before first preinstall creates it
        kuiper_bst = (ROOT / "elements/system/kuiper.bst").read_text()
        self.assertIn('set -gx --append PATH "$KUIPER_CURRENT/bin"', kuiper_bst)
        self.assertIn('set -g --append fish_complete_path "$KUIPER_CURRENT/share/fish/vendor_completions.d"', kuiper_bst)
        self.assertNotIn("fish_add_path", kuiper_bst)

    def test_kuiper_preinstall_manifest_units_and_overlay(self):
        manifest = tomllib.loads(
            (ROOT / "files/oci/mercury-kuiper/preinstall.d/mercury.toml").read_text()
        )
        self.assertEqual(manifest.get("packages"), ["starship", "atuin", "zoxide", "eza"])

        kuiper_preinstall_bst = (ROOT / "elements/system/kuiper-preinstall.bst").read_text()
        self.assertIn("build-tools/sandbox-tools.bst", kuiper_preinstall_bst)

        system_deps = (ROOT / "elements/system/deps.bst").read_text()
        self.assertIn("- system/kuiper-preinstall.bst", system_deps)

        overlay = (ROOT / "elements/system/overlay-shared.bst").read_text()
        self.assertIn("timers.target.wants/mercury-kuiper-preinstall.timer", overlay)
        self.assertIn("kuiper-preinstall", overlay)

        service = (
            ROOT / "files/system/shared/usr/lib/systemd/user/mercury-kuiper-preinstall.service"
        ).read_text()
        timer = (
            ROOT / "files/system/shared/usr/lib/systemd/user/mercury-kuiper-preinstall.timer"
        ).read_text()
        for unit in (service, timer):
            self.assertIn("ConditionUser=!@system", unit)
            self.assertIn("ConditionKernelCommandLine=!mercury.live=1", unit)

    def test_kuiper_preinstall_helper_behavior(self):
        helper = ROOT / "files/system/shared/usr/libexec/mercury/kuiper-preinstall"
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            fake_bin = root / "bin"
            store = root / "store"
            data = root / "kuiper-data"
            fake_bin.mkdir()
            store.mkdir()
            data.mkdir()

            kuiper_log = root / "kuiper.log"
            notify_log = root / "notify.log"

            fake_kuiper = fake_bin / "kuiper"
            fake_kuiper.write_text(
                """#!/bin/sh
if [ "$1" = "preinstall" ] && [ "$2" = "--help" ]; then
    [ "${KUIPER_HAS_PREINSTALL:-1}" = 1 ] && exit 0 || exit 2
fi
printf '%s\\n' "$*" >> "$KUIPER_LOG"
if [ "${KUIPER_CREATE_GEN:-0}" != 0 ]; then
    ln -sfn "generations/${KUIPER_CREATE_GEN}" "${KUIPER_DATA_DIR}/current"
fi
""",
                encoding="utf-8",
            )
            fake_kuiper.chmod(0o755)

            fake_notify = fake_bin / "notify-send"
            fake_notify.write_text(
                """#!/bin/sh
printf '%s\\n' "$*" >> "$NOTIFY_LOG"
[ "${NOTIFY_FAILS:-0}" = 1 ] && exit 1
exit 0
""",
                encoding="utf-8",
            )
            fake_notify.chmod(0o755)

            base_env = {
                "PATH": f"{fake_bin}:/usr/bin:/bin",
                "HOME": str(root / "home"),
                "KUIPER_STORE": str(store),
                "KUIPER_DATA_DIR": str(data),
                "KUIPER_LOG": str(kuiper_log),
                "NOTIFY_LOG": str(notify_log),
            }

            # 1. Older kuiper without `kuiper preinstall` skips cleanly.
            env = {**base_env, "KUIPER_HAS_PREINSTALL": "0", "KUIPER_CREATE_GEN": "1"}
            subprocess.run(["bash", str(helper)], env=env, check=True)
            self.assertFalse(kuiper_log.exists())
            self.assertFalse(notify_log.exists())

            # 2. First real preinstall updates `current` and sends notification.
            env = {**base_env, "KUIPER_HAS_PREINSTALL": "1", "KUIPER_CREATE_GEN": "1"}
            subprocess.run(["bash", str(helper)], env=env, check=True)
            self.assertEqual(kuiper_log.read_text().splitlines(), ["preinstall"])
            self.assertEqual(len(notify_log.read_text().splitlines()), 1)
            self.assertIn("Shell tools ready", notify_log.read_text())

            # 3. No-op run leaves `current` unchanged and sends no extra notification.
            subprocess.run(["bash", str(helper)], env=env, check=True)
            self.assertEqual(len(kuiper_log.read_text().splitlines()), 2)
            self.assertEqual(len(notify_log.read_text().splitlines()), 1)

            # 4. Failing notify-send never fails the unit.
            env = {
                **base_env,
                "KUIPER_HAS_PREINSTALL": "1",
                "KUIPER_CREATE_GEN": "2",
                "NOTIFY_FAILS": "1",
            }
            subprocess.run(["bash", str(helper)], env=env, check=True)
            self.assertEqual(len(notify_log.read_text().splitlines()), 2)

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
