"""Offline coverage for the source updater and its policy (updates.toml)."""

import contextlib
import io
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import textwrap
import unittest
from unittest import mock

from scripts import update_sources as updater

REPOSITORY = Path(__file__).resolve().parents[1]
OLD = "a" * 40
NEW = "b" * 40
SUM_A = "1" * 64
SUM_B = "2" * 64


def git_element(ref: str, extra: str = "") -> str:
    return textwrap.dedent(f"""\
        kind: manual
        sources:
        - kind: git_repo
          url: github:owner/project.git
          track: 'v*'
          ref: {ref}
        """) + extra


def tar_element(url: str, ref: str) -> str:
    return f"kind: manual\nsources:\n- kind: tar\n  url: {url}\n  ref: {ref}\n"


class PolicyTests(unittest.TestCase):
    def test_repository_policy_loads(self):
        policy = updater.load_policy()
        self.assertEqual(set(policy.groups), {"routine", "core", "junctions"})
        self.assertTrue(policy.groups["routine"].automerge)
        self.assertFalse(policy.groups["core"].automerge)
        self.assertFalse(policy.groups["junctions"].automerge)

    def test_every_listed_element_exists(self):
        for element in updater.load_policy().elements:
            self.assertTrue((REPOSITORY / "elements" / element).is_file(), element)

    def test_every_network_source_has_a_policy(self):
        # Every kind is a network source unless it is local content or a
        # dependency list that moves with the element owning it.
        network = re.compile(r"^\s*- kind:\s*(?!(?:local|patch|patch_queue|cargo2|registry|go_module"
                             r"|gen_cargo_lock)\s*$)\S+\s*$", re.MULTILINE)
        policy = updater.load_policy()
        missing = [str(p.relative_to(REPOSITORY / "elements"))
                   for p in sorted((REPOSITORY / "elements").rglob("*.bst"))
                   if network.search(p.read_text())
                   and str(p.relative_to(REPOSITORY / "elements")) not in policy.elements]
        self.assertEqual(missing, [], "add each element to updates.toml (group, follows or pinned)")

    def test_kernel_and_boot_chain_never_merge_themselves(self):
        policy = updater.load_policy()
        for element in ("kernel/linux-fdsdk.bst", "overrides/bootc.bst", "auth/sudo-rs.bst",
                        "gnome-build-meta.bst", "desktop/niri.bst"):
            self.assertFalse(policy.groups[policy.elements[element].group].automerge, element)
        self.assertTrue(policy.elements["boot/fedora-shim.bst"].pinned)

    def test_hyperv_daemons_tracks_the_kernel_source(self):
        # Hyper-V daemons build from the kernel's tools/hv. Sharing url, track
        # and exclude, in the same group, moves both to the same tag each run.
        def git_source(element):
            text = (REPOSITORY / "elements" / element).read_text()
            block = re.search(r"^- kind: git_repo\n((?:  [^\n]*\n)+)", text, re.MULTILINE)
            self.assertIsNotNone(block, element)
            return [line for line in block[1].splitlines()
                    if not line.lstrip().startswith("#") and not line.startswith("  ref:")]
        self.assertEqual(git_source("virt/hyperv-daemons.bst"), git_source("kernel/linux-fdsdk.bst"))
        policy = updater.load_policy()
        self.assertEqual(policy.elements["virt/hyperv-daemons.bst"].group,
                         policy.elements["kernel/linux-fdsdk.bst"].group)

    def test_releases_match_their_elements(self):
        policy = updater.load_policy()
        for element, entry in policy.elements.items():
            if entry.release and not entry.release.generator:
                text = (REPOSITORY / "elements" / element).read_text()
                updater.pinned_version(text, entry.release)
                for follower in policy.followers(element):
                    ftext = (REPOSITORY / "elements" / follower).read_text()
                    self.assertEqual(updater.pinned_version(ftext, entry.release),
                                     updater.pinned_version(text, entry.release), follower)

    def test_invalid_policies_are_rejected(self):
        bad = [
            '[groups.g]\n["a.bst"]\ngroup = "g"\npinned = "x"\n',
            '[groups.g]\n["a.bst"]\ngroup = "nope"\n',
            '[groups.g]\n["a.bst"]\ngroup = "g"\n["b.bst"]\nfollows = "a.bst"\n',
            '[groups.g]\n["a.bst"]\nfollows = "missing.bst"\n',
            '[groups.g]\n["a.bst"]\ngroup = "g"\nhook = "other"\n',
        ]
        with tempfile.TemporaryDirectory() as tmp:
            for text in bad:
                path = Path(tmp) / "updates.toml"
                path.write_text(text)
                with self.assertRaises(ValueError, msg=text):
                    updater.load_policy(path)


class SelectionTests(unittest.TestCase):
    def test_list_is_offline(self):
        out = io.StringIO()
        with mock.patch.object(updater, "run") as run, contextlib.redirect_stdout(out):
            self.assertEqual(updater.main(["--list"]), 0)
        run.assert_not_called()
        groups = {line.split("\t")[0] for line in out.getvalue().splitlines()}
        self.assertEqual(groups, {"routine", "core", "junctions"})

    def test_followers_pinned_and_unknown_cannot_be_selected(self):
        for args in (["--element", "apps/zig.bst"], ["--element", "boot/fedora-shim.bst"],
                     ["--element", "../../oops"], ["--group", "nope"]):
            with mock.patch.object(updater, "update_group") as update, \
                    contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
                updater.main(args)
            update.assert_not_called()

    def test_skip_holds_owners_back(self):
        with mock.patch.object(updater, "update_group",
                               return_value=updater.Report("routine")) as update, \
                contextlib.redirect_stdout(io.StringIO()):
            updater.main(["--group", "routine", "--skip", "apps/gum.bst apps/brew.bst"])
        owners = update.call_args.args[2]
        self.assertNotIn("apps/gum.bst", owners)
        self.assertIn("apps/fastfetch.bst", owners)


class PinTests(unittest.TestCase):
    def test_tag_bump_is_accepted(self):
        updater.check_pins("x", git_element(f"v1.0-0-g{OLD}"), git_element(f"v1.1-0-g{NEW}"))

    def test_moved_tag_is_rejected(self):
        with self.assertRaisesRegex(updater.UpdateError, "moved"):
            updater.check_pins("x", git_element(f"v1.0-0-g{OLD}"), git_element(f"v1.0-0-g{NEW}"))

    def test_older_tag_for_the_same_commit_is_rejected(self):
        with self.assertRaisesRegex(updater.UpdateError, "older"):
            updater.check_pins("x", git_element(f"v1.1-0-g{OLD}"), git_element(f"v1.0-0-g{OLD}"))

    def test_rerolled_tarball_is_rejected(self):
        url = "https://example.org/foo-1.0.tar.gz"
        with self.assertRaisesRegex(updater.UpdateError, "different content"):
            updater.check_pins("x", tar_element(url, SUM_A), tar_element(url, SUM_B))
        updater.check_pins("x", tar_element(url, SUM_A),
                           tar_element(url.replace("1.0", "1.1"), SUM_B))

    def test_docker_tags_may_move(self):
        def docker(digest):
            return f"sources:\n- kind: docker\n  url: ghcr:o/i\n  track: latest\n  ref: {digest}\n"
        updater.check_pins("x", docker(SUM_A), docker(SUM_B))

    def test_major_versions(self):
        self.assertTrue(updater.is_major("1.5.1", "3.3.2"))
        self.assertTrue(updater.is_major("v1.9", "v2.0"))
        self.assertFalse(updater.is_major("v1.12.0", "v1.13.0"))
        self.assertFalse(updater.is_major("33e781402501", "1.18.0"))
        self.assertFalse(updater.is_major("1.1.1+72 (3ded00c9985a)", "1.1.1+89 (78a75a31a6c0)"))

    def test_anitya_checksums_belong_to_their_version(self):
        def anitya(version, digest):
            return ("sources:\n- kind: anitya\n  project-id: 1\n"
                    "  url: https://example.org/foo-{version}.tar.xz\n"
                    f"  ref:\n    version: {version}\n    sha256sum: {digest}\n")
        updater.check_pins("x", anitya("1.0", SUM_A), anitya("1.1", SUM_B))
        with self.assertRaisesRegex(updater.UpdateError, "different content"):
            updater.check_pins("x", anitya("1.0", SUM_A), anitya("1.0", SUM_B))

    def test_cargo_crates_are_not_pins(self):
        cargo = textwrap.dedent(f"""\
            - kind: cargo2
              url: crates:crates
              ref:
              - kind: registry
                name: serde
                version: '1.0'
                sha: {SUM_A}
            """)
        self.assertEqual(updater.pins(git_element(f"v1-0-g{OLD}", cargo)),
                         [updater.Pin("git_repo", "github:owner/project.git", "ref",
                                      f"v1-0-g{OLD}", "")])

    def test_arch_conditionals_give_one_pin_per_url(self):
        text = textwrap.dedent(f"""\
            sources:
            - kind: remote
              (?):
              - arch == "x86_64":
                  url: https://example.org/v1/a-amd64.gz
                  ref: {SUM_A}
              - arch == "aarch64":
                  url: https://example.org/v1/a-arm64.gz
                  ref: {SUM_B}
            """)
        self.assertEqual([p.url for p in updater.pins(text)],
                         ["https://example.org/v1/a-amd64.gz", "https://example.org/v1/a-arm64.gz"])

    def test_reformatted_ref_is_not_substantive(self):
        old = git_element(f"v1.0-0-g{OLD} # v1.0")
        self.assertFalse(updater.substantive(old, git_element(f"v1.0-0-g{OLD}")))
        self.assertTrue(updater.substantive(old, git_element(f"v1.1-0-g{NEW}")))

    def test_requoted_cargo_versions_are_not_substantive(self):
        self.assertFalse(updater.substantive('    version: "0.7.0"\n', "    version: 0.7.0\n"))

    def test_change_summary(self):
        old, new, links = updater.change_summary(git_element(f"v1.0-0-g{OLD}"),
                                                 git_element(f"v1.1-0-g{NEW}"))
        self.assertEqual((old, new), ("v1.0", "v1.1"))
        self.assertIn("releases/tag/v1.1", links)
        self.assertIn("compare/v1.0...v1.1", links)
        old, new, links = updater.change_summary(git_element(f"v1.0-0-g{OLD}"),
                                                 git_element(f"v1.0-3-g{NEW}"))
        self.assertEqual(new, f"v1.0+3 ({NEW[:12]})")
        self.assertIn(f"compare/v1.0...{NEW}", links)
        old, new, _ = updater.change_summary(
            tar_element("https://e.org/d/1.0/foo.tar", SUM_A),
            tar_element("https://e.org/d/1.1/foo.tar", SUM_B))
        self.assertEqual((old, new), ("1.0", "1.1"))


class ReleaseRewriteTests(unittest.TestCase):
    RELEASE = updater.Release(repo="o/r", pattern=r"download/(?P<version>v[0-9.]+)/",
                              replacement="download/{tag}/", urls=2,
                              tag_pattern=r"v[0-9.]+")

    def test_rewrites_source_urls_only(self):
        text = ("  url: https://x/download/v1.0/a-amd64.gz\n"
                "  url: https://x/download/v1.0/completion.bash\n"
                "  # https://x/download/v1.0/comment\n")
        out = updater.rewrite_release(text, self.RELEASE, "v1.1")
        self.assertIn("v1.1/a-amd64", out)
        self.assertIn("v1.1/completion.bash", out)
        self.assertIn("v1.0/comment", out)

    def test_wrong_url_count_fails(self):
        with self.assertRaises(updater.UpdateError):
            updater.rewrite_release("  url: https://x/download/v1.0/a\n", self.RELEASE, "v1.1")

    def test_unexpected_tag_fails(self):
        with self.assertRaises(updater.UpdateError):
            updater.rewrite_release("", self.RELEASE, "nightly")


class GroupTests(unittest.TestCase):
    """update_group against a scratch repository with a fake `bst source track`."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        (self.root / "elements").mkdir()
        self.policy = updater.Policy(
            {"g": updater.Group(automerge=True, title="g")},
            {"a.bst": updater.Entry(group="g", note="note a"),
             "b.bst": updater.Entry(group="g"),
             "c.bst": updater.Entry(group="g")})
        for name in ("a", "b", "c"):
            (self.root / "elements" / f"{name}.bst").write_text(git_element(f"v1.0-0-g{OLD}"))
        self.moves: dict[str, str] = {}
        self.broken: set[str] = set()
        self.calls: list[tuple[str, ...]] = []
        patches = [mock.patch.object(updater, "ROOT", self.root),
                   mock.patch.object(updater, "track", side_effect=self.fake_track),
                   mock.patch.object(updater, "check_patches")]
        for p in patches:
            p.start()
            self.addCleanup(p.stop)
        self.addCleanup(self.tmp.cleanup)

    def fake_track(self, *elements):
        self.calls.append(elements)
        for element in elements:
            if element in self.broken:
                continue
            if element in self.moves:
                (self.root / "elements" / element).write_text(self.moves[element])
        if self.broken & set(elements):
            raise subprocess.CalledProcessError(255, ["just", "bst"])

    def run_group(self):
        with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
            return updater.update_group(self.policy, "g", ["a.bst", "b.bst", "c.bst"])

    def test_batch_tracks_once_and_reports_updates(self):
        self.moves = {"a.bst": git_element(f"v1.1-0-g{NEW}")}
        report = self.run_group()
        self.assertEqual(self.calls, [("a.bst", "b.bst", "c.bst")])
        self.assertEqual([(u.element, u.old, u.new, u.note) for u in report.updates],
                         [("a.bst", "v1.0", "v1.1", "note a")])
        self.assertEqual(report.updates[0].files, ["elements/a.bst"])
        self.assertEqual(report.failures, [])

    def test_failure_is_attributed_and_others_kept(self):
        self.moves = {"a.bst": git_element(f"v1.1-0-g{NEW}")}
        self.broken = {"b.bst"}
        report = self.run_group()
        # a moved in the batch; b and c were retried alone to find the culprit.
        self.assertEqual(self.calls[1:], [("b.bst",), ("c.bst",)])
        self.assertEqual([u.element for u in report.updates], ["a.bst"])
        self.assertEqual([f["element"] for f in report.failures], ["b.bst"])

    def test_only_reported_failures_are_retried(self):
        self.broken = {"b.bst"}
        real = self.fake_track

        def reporting(*elements):
            try:
                real(*elements)
            except subprocess.CalledProcessError:
                error = updater.TrackError(255, ["just", "bst"])
                error.failed = {"b.bst"}
                raise error
        updater.track.side_effect = reporting
        report = self.run_group()
        self.assertEqual(self.calls[1:], [("b.bst",)])
        self.assertEqual([f["element"] for f in report.failures], ["b.bst"])

    def test_rejected_update_is_restored(self):
        self.moves = {"a.bst": git_element(f"v1.0-0-g{NEW}")}  # tag moved
        report = self.run_group()
        self.assertEqual(report.updates, [])
        self.assertIn("moved", report.failures[0]["error"])
        self.assertEqual((self.root / "elements/a.bst").read_text(), git_element(f"v1.0-0-g{OLD}"))

    def test_normalisation_only_is_dropped(self):
        original = git_element(f"v1.0-0-g{OLD} # v1.0")
        (self.root / "elements/a.bst").write_text(original)
        self.moves = {"a.bst": git_element(f"v1.0-0-g{OLD}")}
        report = self.run_group()
        self.assertEqual(report.updates, [])
        self.assertEqual((self.root / "elements/a.bst").read_text(), original)

    def test_release_moves_its_followers(self):
        release = updater.Release(repo="o/r", pattern=r"(?<=/)(?P<version>[0-9]+\.[0-9]+)(?=/)",
                                  replacement="{version}", tag_pattern=r"[0-9.]+")
        self.policy = updater.Policy(
            {"g": updater.Group(automerge=False, title="g")},
            {"base.bst": updater.Entry(group="g", release=release),
             "mod.bst": updater.Entry(follows="base.bst")})
        (self.root / "elements/base.bst").write_text(tar_element("https://q/6.1/base.tar", SUM_A))
        (self.root / "elements/mod.bst").write_text(tar_element("https://q/6.1/mod.tar", SUM_A))
        with mock.patch.object(updater, "latest_release", return_value=("6.2", "")), \
                contextlib.redirect_stdout(io.StringIO()):
            report = updater.update_group(self.policy, "g", ["base.bst"])
        self.assertEqual(self.calls, [(), ("base.bst", "mod.bst")])
        self.assertEqual(report.updates[0].files, ["elements/base.bst", "elements/mod.bst"])
        self.assertEqual((report.updates[0].old, report.updates[0].new), ("6.1", "6.2"))
        self.assertIn("/6.2/mod.tar", (self.root / "elements/mod.bst").read_text())

    def test_release_never_moves_backwards(self):
        release = updater.Release(repo="o/r", pattern=r"/(?P<version>v[0-9.]+)/",
                                  replacement="/{tag}/")
        self.policy = updater.Policy({"g": updater.Group(automerge=True, title="g")},
                                     {"r.bst": updater.Entry(group="g", release=release)})
        text = tar_element("https://q/v2.0.0/r.tar", SUM_A)
        (self.root / "elements/r.bst").write_text(text)
        with mock.patch.object(updater, "latest_release", return_value=("v1.9.0", "")), \
                contextlib.redirect_stdout(io.StringIO()):
            report = updater.update_group(self.policy, "g", ["r.bst"])
        self.assertEqual((report.updates, report.failures), ([], []))
        self.assertEqual((self.root / "elements/r.bst").read_text(), text)


class SnapshotTests(unittest.TestCase):
    def test_directories_round_trip(self):
        with tempfile.TemporaryDirectory() as tmp, mock.patch.object(updater, "ROOT", Path(tmp)):
            queue = Path(tmp) / "patches/q"
            queue.mkdir(parents=True)
            (queue / "0001.patch").write_text("one")
            saved = updater.snapshot(["patches/q", "missing.txt"])
            (queue / "0001.patch").unlink()
            (queue / "0002.patch").write_text("two")
            (Path(tmp) / "missing.txt").write_text("new")
            self.assertEqual(updater.changed(saved), ["patches/q", "missing.txt"])
            updater.restore(saved)
            self.assertEqual(sorted(p.name for p in queue.iterdir()), ["0001.patch"])
            self.assertFalse((Path(tmp) / "missing.txt").exists())


class WorkflowTests(unittest.TestCase):
    def test_workflow_matrix_matches_policy_groups(self):
        text = (REPOSITORY / ".github/workflows/update-sources.yml").read_text()
        matrix = re.search(r"group: \[([^\]]+)\]\n", text)[1]
        self.assertEqual([g.strip() for g in matrix.split(",")], list(updater.load_policy().groups))

    def test_automerge_requires_the_boot_tested_image_and_validate(self):
        text = (REPOSITORY / ".github/workflows/update-automerge.yml").read_text()
        self.assertIn('select(.name == "image")', text)
        self.assertIn("check_name=validate", text)
        self.assertIn("--match-head-commit", text)
        self.assertIn("any(.labels[]; .name == \"automerge\")", text)


if __name__ == "__main__":
    unittest.main()
