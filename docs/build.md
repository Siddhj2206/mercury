# Build reference

## Requirements

| Tool | Why | Install |
|---|---|---|
| `podman` (rootful + rootless) | BST container + export/boot | Host package manager |
| `just` | All build/test commands | `brew install just` or package manager |
| `qemu` | VM boot | `brew install qemu` / package manager |
| `virtiofsd` | `just boot-fast` only | Host package manager |
| `bcvk` | Ephemeral VM from container (`boot-fast`, `boot-test`) | [Release binary](https://github.com/bootc-dev/bcvk/releases) or package manager |
| ~100 GB disk, ~16 GB RAM | BST cache + parallel builds | — |

### CPU baseline

The x86_64 image targets the **baseline x86-64** ISA. `project.conf` owns the
default (`x86_64_v3: false`) for both direct BuildStream use and `just`; CI
build, export, and validation use that same default.

Baseline is a cache constraint, not a preference: gnome-build-meta CI and
freedesktop-sdk publish only baseline x86_64 artifacts to
`gbm.gnome.org` and `cache.freedesktop-sdk.io`. The `x86_64_v3` option is
forwarded to both junctions, so enabling it changes every cache key and
rebuilds both stacks from bootstrap (LLVM alone takes hours), which cannot fit
in a hosted CI job without a private remote-execution cache.

The upstream caches also keep only recent artifacts. They hold what the
current `gnome-51` branch builds, not what an older commit built, so a
gnome-build-meta pin that falls a few weeks behind misses on nearly every
GNOME element even though Mercury's cache keys equal upstream's for that
commit. Keep `gnome-build-meta.bst` on the branch tip
(`just update-sources --group junctions`). When a junction patch stops
applying, the scheduled tracker fails and the pin goes stale; fix or drop the
patch rather than leaving the pin behind.

For a local v3 build, use `BST_FLAGS="-o x86_64_v3 true" just build` and keep
that option for subsequent export/checkout commands.

See [BuildStream project options](https://docs.buildstream.build/master/format_project.html#options).

## Repo layout

| Path | Purpose |
|---|---|
| `elements/freedesktop-sdk.bst` | fdsdk junction — pinned to a release tag |
| `elements/gnome-build-meta.bst` | GBM junction — tracks a `gnome-*` branch |
| `elements/deps.bst` | Top-level package stack, sectioned by directory |
| `elements/overrides/` | Replacements wired into the junctions' `overrides:` |
| `elements/kernel/`, `boot/` | Kernel, modules, Secure Boot chain, boot config |
| `elements/system/`, `auth/` | System services, swap, network, PAM/sudo |
| `elements/hardware/`, `virt/`, `diagnostics/` | Device support, VMs/containers, tracing tools |
| `elements/apps/`, `input/`, `fonts/` | User-facing tools, input methods, fonts |
| `elements/desktop/` | niri + DMS session stack |
| `elements/build-tools/` | Build-only helper stacks (`sandbox-tools`) |
| `elements/oci/` | OCI image assembly — layers + final image |
| `patches/linux/` | Kernel patches (via fdsdk linux element) |
| `files/` | Static files installed by elements |
| `.agents/skills/` | Agent skills — discovered and loaded on demand |
| `Justfile` | All local dev commands — run `just --list` first |

## Dev loop

```bash
just validate                  # graph check — always run first (~5 min, no build)

just build                     # build+export the image — warm: minutes; cold: hours

just lint                      # bootc container lint — must pass before PR

just boot-test                 # automated smoke test — exits 0 on success
just boot-fast                 # interactive ephemeral VM via virtiofs (requires virtiofsd)

just show-me-the-future        # full loop: build → export → disk image → QEMU VM
```

First run is slow (cold BST cache). Subsequent runs are fast — BST caches by content hash.

## Useful BST commands

```bash
just validate                                        # check element graph
just bst build apps/some-element.bst              # build one element
just bst shell --build apps/some-element.bst      # sandbox shell
just bst show --deps all oci/mercury.bst             # full dependency graph
```

## Updating source pins

`updates.toml` lists every element with a network source and says how it
moves: an owner in a `group`, a follower (`follows`) moved by its owner's
updater, or `pinned` with the decision that blocks it. The updater tests fail
on any network-sourced element missing from it. CI runs the same updater; run
it locally from a feature branch with a clean working tree:

```bash
just update-sources --list                    # owners per group, no network or writes
just update-sources --group routine           # one group
just update-sources --element apps/gum.bst    # one owner and its followers
just update-sources --group core --skip "kernel/linux-fdsdk.bst"

git diff
just validate
```

The updater needs Python 3, `just`, Podman, `gh` (authenticated, for release
lookups), and `curl` (junction and patch sync). BuildStream runs in the usual
container. It edits local files only: no commits, pushes or PRs.

| Group | Contents | Merged by |
|---|---|---|
| `routine` | apps, CLI tools, virt, input, diagnostics, leaf desktop libraries | itself, after Validate and the boot-tested build |
| `core` | kernel, boot chain, auth, compositor and shell stack, Qt | a person |
| `junctions` | gnome-build-meta, then freedesktop-sdk, plugins-community and alsa-utils derived from it | a person |

Prefer a source kind BuildStream tracks by itself: `git_repo` with a tag glob
(exclude pre-release tags such as `*-*`), or `anitya` for a release tarball
listed on release-monitoring.org. A `[release]` table is only for what a source
kind cannot express: several assets per release, asset names with a build
number, a `series` to stay on, or a version feed outside release-monitoring.org.
The updater rewrites those URLs and its followers' URLs, then tracks checksums.

All plain owners of a group are tracked in one BuildStream session; anything
BuildStream reports as failed is retried alone. Each owner is then checked:

- a tarball, zip or anitya source whose URL is unchanged must keep its checksum
  (a re-rolled release is rejected);
- a tag must not move to a different commit, and a commit must not move to an
  older tag;
- a change that only reformats refs (cargo2 re-quoting) is dropped;
- an element with local patches is staged to prove they still apply;
- a major version jump is reported so the PR waits for a person.

A failed check restores that owner's files and the run carries on; the exit
status is nonzero. The `junctions` group derives the freedesktop-sdk pin from
gnome-build-meta and runs `just patch-sync` plus `just patch-drift-check`; never
track the SDK on its own.

Source tracking is not compilation or hardware validation. For kernel updates,
review the source changes and downstream patches, build
`kernel/linux-fdsdk.bst`, and boot-test before merging. When the SDK junction
moves, compare its kernel recipe, `patches/linux/`, `files/linux/config-utils.sh`
and `files/linux/fdsdk-config.sh` with the vendored copies.

## What NOT to do

| Don't | Why |
|---|---|
| `rpm-ostree`, `pip install`, `apt-get` in elements | BST-only build; all deps from junctions |
| `$(date)`, `$(hostname)`, `$(curl ...)` in `install-commands` | Breaks reproducibility and BST caching |
| Patch junction files directly | Use `patch_queue` source in the junction `.bst` |
| Open a PR without running `just validate` | Wastes everyone's time |
