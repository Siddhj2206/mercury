# Mercury Roadmap

Mercury is a personal, single-maintainer `x86_64` bootc desktop OS built around **niri** and **Triton**.

## Principles

- **Light, not bare, not bloated**: Keep everything core to a daily-driver desktop and developer workstation; cut inherited enterprise, homelab, and multi-user baggage.
- **Snappy and smooth (Solus-inspired)**: Fast boot, low-latency interactive scheduling/memory/I/O, lean daemon footprint, and targeted optimization on hot-path components without breaking upstream binary caches.
- **Seamless and quick (Omarchy-inspired, without fragile migrations)**: Cohesive defaults out of the box, simple install/update/rollback, and atomic `bootc` image updates instead of brittle shell migration scripts.
- **Low maintenance**: Maximize public BuildStream cache hits (`cache.freedesktop-sdk.io`, `gbm.gnome.org`), minimize custom `.bst` elements and patches, and keep routine updates automated.
- **OS disappears**: Mercury and Triton are co-designed to work cleanly together so the OS stays out of the way.

---

## Phase 1 — CI Speed & Upstream Cache Reuse (Target: 45m → ~10–15m warm)

- [x] **Merge `build` and `image` jobs and enable slices + cache writes for same-repo PRs in `.github/workflows/build.yml`**: Stop pushing/re-pulling the multi-GB `oci/mercury.bst` pack between runners, eliminate PRs building the image twice, parallelize runner disk cleanup, and enable the `slice` matrix + GHCR cache writes on same-repo `build`-labeled PRs. Keep the Secure Boot key boundary intact by pushing unsigned artifacts first, switching the cache proxy to read-only, then signing and exporting on the same runner.
- [x] **Switch to upstream `freedesktop-sdk` kernel (`components/linux.bst`)**: Dropped `elements/kernel/linux-fdsdk.bst`, `patches/linux/*`, and the 2,365-line `files/linux/mercury-config.sh` (keeping `kernel/linux-module-cert.bst` so Secure Boot `MODULE_SIG` stays enabled) and switched to upstream zram.
- [x] **Audit upstream-cache-busting patches and overrides**: Dropped `patches/freedesktop-sdk-mercury/0002-ffmpeg-enable-all-native-codecs.patch` (restoring upstream fdsdk cache hits); kept `overrides/bootc.bst`, `overrides/dnsmasq.bst`, and `overrides/mesa-default.bst`.
- [x] **Right-size CI test gates**: Keep `boot-test` on every build; run `install-test` (~3m) on `main` / `workflow_dispatch` before publishing.

## Phase 2 — Cut Image Bloat

- [x] **Drop host Homebrew**: Removed `apps/brew.bst`, `apps/brew-tarball.bst`, `auth/sudo-linuxbrew-path.bst`, and `oci/layers/brew-toolchain*`.
- [x] **Drop host Qt6 build**: Removed `desktop/qt6-base.bst`, `desktop/qt6-svg.bst`, and `desktop/qt6ct.bst`. Flatpak Qt apps run against their own KDE/Qt Flatpak runtime and pick up color-scheme via `xdg-desktop-portal`.
- [x] **Cut inherited Dakota/Bluefin baggage from `elements/deps.bst` and `desktop/deps.bst`**:
  - Removed Rime IME + Boost stack (`elements/input/*`), VM guest agents (`hyperv-daemons`, `open-vm-tools`, `qemu-guest-agent`), niche diagnostics (`nethogs`, `nicstat`, `tiptop`, `sysstat`, `trace-cmd`, `bpftop`, `numactl`), niche hardware/network (`brlaser`, `nfs-utils`, `rpcbind`), orphan `iniparser`, standalone CLI tools (`fastfetch`, `gum`, `tealdeer`), and host build toolchains (`buildstream2`, `flatpak-builder`, `debuginfod`).
  - [ ] Audit `gnome-build-meta.bst:core/gnome-control-center.bst` (currently kept for `GlobalShortcutsProvider`).
- [x] **Integrate `nx` v2 (`elements/system/nx.bst`)**: Unprivileged `nixpkgs-unstable` package manager with `/var/nix` → `/nix` bind-mount and shell/fish/`environment.d` wiring (`PATH`, `PKG_CONFIG_PATH`, `CPATH`, `LD_RUN_PATH`, `XDG_DATA_DIRS`).
- [x] **Keep core desktop & developer essentials**: `niri`, `triton`, `greetd`, `ghostty`, `nx`, `distrobox`, `podman`, `skopeo`, `git`, `just`, `wl-clipboard`, `xwayland-satellite`, `oo7`, `fprintd`, `fwupd`, `PipeWire`, `NetworkManager`, `BlueZ`, `ddcutil`, `lm-sensors`, `alsa-utils`, `usbmuxd`, `ifuse`, `intel-media-driver`.
- [x] **Trim preinstalled Flatpaks**: Trimmed `files/oci/mercury-flatpak/preinstall.d/mercury.preinstall` from 28 apps down to 12 daily-driver apps.

## Phase 3 — Snappiness & Seamlessness

- [ ] **Boot speed audit**: Capture `systemd-analyze blame` and `critical-chain` in `boot-test`; eliminate unnecessary boot waits, timers, and unused services.
- [ ] **Desktop responsiveness tuning (Solus-style)**: Tune sysctl, swap/zram, writeback throttling (`vm.dirty_bytes` / `dirty_background_bytes`), `fq_codel`, and `systemd-oomd` for smooth interactive desktop latency under load.
- [ ] **Targeted CPU/LTO optimization**: Keep base `freedesktop-sdk` / `gnome-build-meta` on baseline `x86-64` for 100% public cache hits, while building Mercury's own hot-path Rust binaries (`niri`, `triton`) with `x86-64-v3` + LTO.
- [x] **Clean up on-system `mercury` CLI**: Trimmed `files/system/shared/usr/share/mercury/justfile` to practical daily commands (`info`, `upgrade`, `rollback`, `verify`, `config-diff`, `refresh-config`) and removed dead configs (`udiskie.service`, `topgrade.toml`, `snap.mount`).
- [ ] **Offline ISO, Installer & First Boot (Omarchy-speed, `bootc`-native)**:
  - [ ] **`mercury-install` backend + minimal TUI**: Privileged helper with a JSON stdout contract (`list-disks --json`, `run --disk <dev> [--encrypt --passphrase-fd <fd>] --json`) for whole-disk installs (v1: GPT → 1 GiB ESP + btrfs, optional LUKS2 off by default), offline `bootc install to-filesystem` targeting `ghcr.io/siddhj2206/mercury:latest`, and live Wi-Fi profile handoff into `/etc/NetworkManager/system-connections/`. Start with a small TUI on the live ISO so Mercury can be installed on real hardware immediately.
  - [ ] **Offline live ISO (`just iso`)**: Build `mercury-live.iso` (~2.5–3 GB) from the built `localhost/mercury:latest` OCI image (UEFI `systemd-boot` + Mercury kernel/dracut `dmsquash-live` squashfs + embedded local OCI image) for ~30–45s offline installs. Live boot runs `niri` + installer session when `mercury.live=1` is set.
  - [ ] **`systemd-homed` + OOBE plumbing**: Enable `systemd-homed` (`--storage=subvolume` on btrfs, avoiding double encryption when LUKS2 is enabled), verify `greetd` + `pam_systemd_home` + `oo7` keyring unlock, add the `greetd` OOBE-vs-greeter switch (`/var/lib/mercury/oobe-complete`), scoped OOBE polkit rules (`home1`, `locale1`, `timedate1`, `NetworkManager`, `fprintd`), and `mercury-oobe-finish` (writes completion marker, optional Secure Boot MOK/TPM2 enroll when encrypted, seamless handoff to the new user's session). Delete the Anaconda `ensure-homes` workaround once replaced.
  - [ ] **CI coverage**: Extend `install-test` to verify `mercury-install run` (unencrypted + LUKS2), OOBE boot, and `systemd-homed` + `oo7` login.
  - [ ] **Triton graphical installer on ISO**: Switch the live ISO session from the TUI to `triton --mode installer` driving `mercury-install --json` once Triton's installer UI lands.

## Phase 4 — Mercury ↔ Triton Tight Integration (Post-Daily-Drive)

- [ ] **Install and daily-drive Mercury** on real hardware to surface real papercuts.
- [ ] **Optimize Triton for Mercury and vice versa**: Direct integration with `bootc` update status, `systemd`, `NetworkManager`, `PipeWire`, `oo7`, power profiles, and `niri` without shell-script glue.

## Phase 5 — Hands-Off Maintenance

- [ ] **Keep `updates.toml` minimal**: Fewer custom elements means fewer broken daily update PRs.
- [ ] **Verify automated updates**: Ensure the updates GitHub App (`UPDATES_APP_CLIENT_ID` / `UPDATES_APP_PRIVATE_KEY`) is configured so routine updates test and auto-merge cleanly.
- [ ] **Evaluate Chunkah complexity**: Keep Chunkah if `bootc upgrade` delta savings justify its maintenance; revisit when upstream Chunkah adds a native manifest interface.
