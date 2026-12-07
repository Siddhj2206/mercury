"""Unit tests for Mercury's systemd-homed, OOBE plumbing, PAM, and polkit rules."""

from __future__ import annotations

import importlib.machinery
import importlib.util
import json
import os
import socket
import struct
import subprocess
import tempfile
import threading
import unittest
import xml.etree.ElementTree as ET
from pathlib import Path
from unittest import mock

REPO_ROOT = Path(__file__).resolve().parent.parent
LIBEXEC = REPO_ROOT / "files/system/shared/usr/libexec/mercury"
POLKIT_ACTIONS = REPO_ROOT / "files/system/shared/usr/share/polkit-1/actions"
POLKIT_RULES = REPO_ROOT / "files/system/shared/usr/share/polkit-1/rules.d"


def _load_script(name: str):
    path = LIBEXEC / name
    loader = importlib.machinery.SourceFileLoader(name.replace("-", "_"), str(path))
    spec = importlib.util.spec_from_loader(loader.name, loader)
    assert spec is not None
    mod = importlib.util.module_from_spec(spec)
    loader.exec_module(mod)
    return mod


oobe_state = _load_script("oobe-state")
oobe_finish = _load_script("mercury-oobe-finish")
oobe_tui = _load_script("mercury-oobe-tui")


class TestOobeState(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.root = Path(self._tmp.name)
        self.cmdline = self.root / "cmdline"
        self.state_dir = self.root / "state"
        self.run_dir = self.root / "run"
        self.homed_dir = self.root / "homed"
        self.passwd = self.root / "passwd"
        self.cmdline.write_text("quiet splash\n", encoding="utf-8")
        self.passwd.write_text(
            "root:x:0:0:root:/root:/bin/bash\n"
            "greeter:x:998:998:Greeter:/var/lib/greeter:/bin/bash\n"
            "nobody:x:65534:65534:Nobody:/:/usr/sbin/nologin\n",
            encoding="utf-8",
        )

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def test_fresh_install_activates_oobe(self) -> None:
        mode = oobe_state.determine_mode(
            cmdline_path=self.cmdline,
            state_dir=self.state_dir,
            run_dir=self.run_dir,
            homed_dir=self.homed_dir,
            passwd_path=self.passwd,
        )
        self.assertEqual(mode, "oobe")
        self.assertTrue((self.run_dir / "oobe-active").is_file())
        self.assertFalse((self.run_dir / "live-mode").exists())
        self.assertFalse((self.state_dir / "oobe-complete").exists())

    def test_live_cmdline_sets_live_mode_and_clears_oobe(self) -> None:
        self.run_dir.mkdir(parents=True)
        (self.run_dir / "oobe-active").write_text("", encoding="utf-8")
        self.cmdline.write_text("mercury.live=1 quiet\n", encoding="utf-8")
        mode = oobe_state.determine_mode(
            cmdline_path=self.cmdline,
            state_dir=self.state_dir,
            run_dir=self.run_dir,
            homed_dir=self.homed_dir,
            passwd_path=self.passwd,
        )
        self.assertEqual(mode, "live")
        self.assertTrue((self.run_dir / "live-mode").is_file())
        self.assertFalse((self.run_dir / "oobe-active").exists())

    def test_oobe_disabled_by_karg(self) -> None:
        self.cmdline.write_text("quiet mercury.oobe=0\n", encoding="utf-8")
        mode = oobe_state.determine_mode(
            cmdline_path=self.cmdline,
            state_dir=self.state_dir,
            run_dir=self.run_dir,
            homed_dir=self.homed_dir,
            passwd_path=self.passwd,
        )
        self.assertEqual(mode, "greeter")
        self.assertFalse((self.run_dir / "oobe-active").exists())

    def test_existing_homed_user_auto_completes_oobe(self) -> None:
        self.homed_dir.mkdir(parents=True)
        (self.homed_dir / "sid.identity").write_text("{}", encoding="utf-8")
        mode = oobe_state.determine_mode(
            cmdline_path=self.cmdline,
            state_dir=self.state_dir,
            run_dir=self.run_dir,
            homed_dir=self.homed_dir,
            passwd_path=self.passwd,
        )
        self.assertEqual(mode, "greeter")
        self.assertTrue((self.state_dir / "oobe-complete").is_file())
        self.assertFalse((self.run_dir / "oobe-active").exists())

    def test_existing_passwd_human_user_auto_completes_oobe(self) -> None:
        with self.passwd.open("a", encoding="utf-8") as fh:
            fh.write("sid:x:1000:1000:Sid:/home/sid:/bin/bash\n")
        mode = oobe_state.determine_mode(
            cmdline_path=self.cmdline,
            state_dir=self.state_dir,
            run_dir=self.run_dir,
            homed_dir=self.homed_dir,
            passwd_path=self.passwd,
        )
        self.assertEqual(mode, "greeter")
        self.assertTrue((self.state_dir / "oobe-complete").is_file())

    def test_nologin_uid_1000_does_not_skip_oobe(self) -> None:
        with self.passwd.open("a", encoding="utf-8") as fh:
            fh.write("svc:x:1000:1000:Svc:/nonexistent:/usr/sbin/nologin\n")
        mode = oobe_state.determine_mode(
            cmdline_path=self.cmdline,
            state_dir=self.state_dir,
            run_dir=self.run_dir,
            homed_dir=self.homed_dir,
            passwd_path=self.passwd,
        )
        self.assertEqual(mode, "oobe")


class TestOobeFinish(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.root = Path(self._tmp.name)
        self.state_dir = self.root / "state"
        self.run_dir = self.root / "run"
        self.homed_dir = self.root / "homed"
        self.passwd = self.root / "passwd"
        self.run_dir.mkdir(parents=True)
        self.homed_dir.mkdir(parents=True)
        self.passwd.write_text("root:x:0:0:root:/root:/bin/bash\n", encoding="utf-8")

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def test_fails_closed_when_oobe_not_active(self) -> None:
        (self.homed_dir / "sid.identity").write_text("{}", encoding="utf-8")
        with self.assertRaises(oobe_finish.OobeFinishError):
            oobe_finish.finish_oobe(
                state_dir=self.state_dir,
                run_dir=self.run_dir,
                homed_dir=self.homed_dir,
                passwd_path=self.passwd,
                require_root=False,
            )

    def test_fails_closed_when_no_user_created(self) -> None:
        (self.run_dir / "oobe-active").write_text("", encoding="utf-8")
        with self.assertRaises(oobe_finish.OobeFinishError):
            oobe_finish.finish_oobe(
                state_dir=self.state_dir,
                run_dir=self.run_dir,
                homed_dir=self.homed_dir,
                passwd_path=self.passwd,
                require_root=False,
            )
        self.assertFalse((self.state_dir / "oobe-complete").exists())

    def test_completes_oobe_and_clears_active_marker(self) -> None:
        (self.run_dir / "oobe-active").write_text("", encoding="utf-8")
        (self.homed_dir / "sid.identity").write_text("{}", encoding="utf-8")
        res = oobe_finish.finish_oobe(
            state_dir=self.state_dir,
            run_dir=self.run_dir,
            homed_dir=self.homed_dir,
            passwd_path=self.passwd,
            require_root=False,
        )
        self.assertEqual(res["status"], "complete")
        self.assertTrue((self.state_dir / "oobe-complete").is_file())
        self.assertFalse((self.run_dir / "oobe-active").exists())

    def test_optional_tpm2_and_secure_boot_enrollment(self) -> None:
        (self.run_dir / "oobe-active").write_text("", encoding="utf-8")
        (self.homed_dir / "sid.identity").write_text("{}", encoding="utf-8")
        fake_tpm = self.root / "tpmrm0"
        fake_tpm.write_text("", encoding="utf-8")
        fake_sb = self.root / "mercury-secure-boot"
        fake_sb.write_text("#!/bin/sh\n", encoding="utf-8")

        calls: list[list[str]] = []

        def fake_run(cmd, **kwargs):
            calls.append(cmd)
            if cmd[0] == "lsblk":
                return subprocess.CompletedProcess(
                    cmd, 0, stdout="/dev/vda1 vfat\n/dev/vda2 crypto_LUKS\n", stderr=""
                )
            if cmd[0] == "systemd-cryptenroll":
                self.assertEqual(kwargs["env"]["PASSWORD"], "secret-pass")
            return subprocess.CompletedProcess(cmd, 0, stdout="", stderr="")

        res = oobe_finish.finish_oobe(
            state_dir=self.state_dir,
            run_dir=self.run_dir,
            homed_dir=self.homed_dir,
            passwd_path=self.passwd,
            enroll_tpm=True,
            passphrase=b"secret-pass",
            enroll_sb=True,
            require_root=False,
            runner=fake_run,
            tpm_path=fake_tpm,
            sb_helper=fake_sb,
        )
        self.assertEqual(res["tpm2_enrolled_devices"], ["/dev/vda2"])
        self.assertTrue(res["secure_boot_enrolled"])
        self.assertIn(
            ["systemd-cryptenroll", "--tpm2-device=auto", "--tpm2-pcrs=7", "/dev/vda2"],
            calls,
        )
        self.assertIn([str(fake_sb), "enroll"], calls)


class TestGreetdIpcAndRouting(unittest.TestCase):
    def test_greetd_login_ipc_handshake(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            sock_path = os.path.join(td, "greetd.sock")
            seen: list[dict[str, object]] = []

            def server() -> None:
                with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as srv:
                    srv.bind(sock_path)
                    srv.listen(1)
                    conn, _ = srv.accept()
                    with conn:
                        for reply in (
                            {"type": "auth_message", "auth_message_type": "secret", "auth_message": "Password:"},
                            {"type": "success"},
                            {"type": "success"},
                        ):
                            hdr = oobe_tui._recv_exact(conn, 4)
                            (length,) = struct.unpack("=I", hdr)
                            req = json.loads(oobe_tui._recv_exact(conn, length).decode())
                            seen.append(req)
                            body = json.dumps(reply).encode()
                            conn.sendall(struct.pack("=I", len(body)) + body)

            t = threading.Thread(target=server, daemon=True)
            t.start()
            # Wait briefly for socket bind
            for _ in range(50):
                if os.path.exists(sock_path):
                    break
                t.join(0.01)

            oobe_tui.greetd_login("sid", "hunter2", sock_path=sock_path)
            t.join(timeout=2)
            self.assertEqual(seen[0], {"type": "create_session", "username": "sid"})
            self.assertEqual(
                seen[1],
                {"type": "post_auth_message_response", "response": "hunter2"},
            )
            self.assertEqual(
                seen[2],
                {"type": "start_session", "cmd": ["/usr/bin/niri-session"], "env": []},
            )

    def test_greetd_session_routes_by_markers(self) -> None:
        dispatcher = LIBEXEC / "greetd-session"
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            run_dir = root / "run"
            run_dir.mkdir()
            fake_bin = root / "bin"
            fake_bin.mkdir()
            for name in ("mercury-install-tui", "mercury-oobe-tui"):
                p = fake_bin / name
                p.write_text(f"#!/bin/sh\necho RAN:{name}\n", encoding="utf-8")
                p.chmod(0o755)

            env = os.environ.copy()
            env["MERCURY_RUN_DIR"] = str(run_dir)
            env["MERCURY_LIBEXEC_DIR"] = str(fake_bin)
            env["MERCURY_GREETD_SHARE"] = str(root / "empty-share")
            env["PATH"] = "/usr/bin:/bin"

            (run_dir / "live-mode").write_text("", encoding="utf-8")
            proc = subprocess.run(
                ["bash", str(dispatcher)],
                env=env,
                capture_output=True,
                text=True,
                check=True,
            )
            self.assertEqual(proc.stdout.strip(), "RAN:mercury-install-tui")

            (run_dir / "live-mode").unlink()
            (run_dir / "oobe-active").write_text("", encoding="utf-8")
            proc = subprocess.run(
                ["bash", str(dispatcher)],
                env=env,
                capture_output=True,
                text=True,
                check=True,
            )
            self.assertEqual(proc.stdout.strip(), "RAN:mercury-oobe-tui")


class TestStaticConfigInvariants(unittest.TestCase):
    def test_homed_conf_uses_subvolume(self) -> None:
        conf = (
            REPO_ROOT
            / "files/system/shared/usr/lib/systemd/homed.conf.d/10-mercury.conf"
        ).read_text(encoding="utf-8")
        self.assertIn("DefaultStorage=subvolume", conf)

    def test_greetd_pam_wires_homed_and_oo7_in_order(self) -> None:
        greetd_bst = (REPO_ROOT / "elements/desktop/greetd.bst").read_text(
            encoding="utf-8"
        )
        self.assertIn("command = \"/usr/libexec/mercury/greetd-session\"", greetd_bst)
        # Auth jump-rule ensures pam_oo7.so always runs after homed/unix auth
        self.assertIn("success=2", greetd_bst)
        self.assertIn("pam_systemd_home.so", greetd_bst)
        idx_homed_sess = greetd_bst.index("-session   optional   pam_systemd_home.so")
        idx_systemd_sess = greetd_bst.index("session    optional   pam_systemd.so")
        idx_oo7_sess = greetd_bst.index("session    optional   pam_oo7.so")
        self.assertLess(idx_homed_sess, idx_systemd_sess)
        self.assertLess(idx_systemd_sess, idx_oo7_sess)

    def test_polkit_policies_are_valid_xml_and_auth_admin(self) -> None:
        for name, expected_id in (
            ("io.mercury.install.policy", "io.mercury.install"),
            ("io.mercury.oobe.policy", "io.mercury.oobe.finish"),
        ):
            tree = ET.parse(POLKIT_ACTIONS / name)
            action = tree.find(".//action")
            self.assertIsNotNone(action)
            assert action is not None
            self.assertEqual(action.attrib["id"], expected_id)
            for tag in ("allow_any", "allow_inactive", "allow_active"):
                el = action.find(f"./defaults/{tag}")
                self.assertIsNotNone(el)
                assert el is not None
                self.assertEqual(el.text, "auth_admin")

    def test_polkit_rules_are_scoped_and_fail_closed(self) -> None:
        oobe_rules = (POLKIT_RULES / "40-mercury-oobe.rules").read_text(encoding="utf-8")
        self.assertIn('subject.user !== "greeter"', oobe_rules)
        self.assertIn("/run/mercury/oobe-active", oobe_rules)
        for required_action in (
            "io.mercury.oobe.finish",
            "org.freedesktop.home1.create-home",
            "org.freedesktop.locale1.set-locale",
            "org.freedesktop.timedate1.set-timezone",
            "org.freedesktop.NetworkManager.settings.modify.system",
            "net.reactivated.fprint.device.enroll",
        ):
            self.assertIn(required_action, oobe_rules)

        live_rules = (POLKIT_RULES / "40-mercury-live.rules").read_text(encoding="utf-8")
        self.assertIn('subject.user !== "greeter"', live_rules)
        self.assertIn("/run/mercury/live-mode", live_rules)
        self.assertIn("io.mercury.install", live_rules)

    def test_greetd_niri_configs_avoid_portal_hang(self) -> None:
        greetd_dir = REPO_ROOT / "files/system/shared/usr/share/mercury/greetd"
        for name in ("live-niri.kdl", "oobe-niri.kdl"):
            text = (greetd_dir / name).read_text(encoding="utf-8")
            self.assertIn("DBUS_SESSION_BUS_ADDRESS=disabled:", text)
            self.assertIn("ADW_DISABLE_PORTAL=1", text)
            self.assertIn("GTK_USE_PORTAL=0", text)
            self.assertIn("--gtk-single-instance=false", text)

    def test_ensure_homes_workaround_removed(self) -> None:
        self.assertFalse(
            (REPO_ROOT / "files/system/shared/usr/libexec/mercury/ensure-homes").exists()
        )
        self.assertFalse(
            (
                REPO_ROOT
                / "files/system/shared/usr/lib/systemd/system/mercury-ensure-homes.service"
            ).exists()
        )


if __name__ == "__main__":
    unittest.main()
