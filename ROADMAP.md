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
- [ ] **Switch to upstream `freedesktop-sdk` kernel (`components/linux.bst`)**: Drop `elements/kernel/linux-fdsdk.bst`, `patches/linux/*`, and the 2,365-line `files/linux/mercury-config.sh` (keeping `kernel/linux-module-cert.bst` so Secure Boot `MODULE_SIG` stays enabled) to cut kernel rebuilds dramatically and delete ~2,400 lines of vendored kernel config. Replace the `zswap.compressor=zstd` karg requirement with zram (or runtime sysfs zswap).
- [ ] **Audit upstream-cache-busting patches and overrides**: Evaluate `patches/freedesktop-sdk-mercury/0002-ffmpeg-enable-all-native-codecs.patch`, `elements/overrides/bootc.bst`, `elements/overrides/dnsmasq.bst`, and `elements/overrides/mesa-default.bst` with `just bst artifact show` and drop anything upstream already covers or that costs disproportionate rebuild time.
- [x] **Right-size CI test gates**: Keep `boot-test` on every build; run `install-test` (~3m) on `main` / `workflow_dispatch` before publishing.

## Phase 2 — Cut Image Bloat

- [ ] **Drop host Homebrew**: Remove `apps/brew.bst`, `apps/brew-tarball.bst`, `auth/sudo-linuxbrew-path.bst`, and `oci/layers/brew-toolchain*`.
- [ ] **Drop host Qt6 build**: Remove `desktop/qt6-base.bst`, `desktop/qt6-svg.bst`, and `desktop/qt6ct.bst`. Flatpak Qt apps run against their own KDE/Qt Flatpak runtime and pick up color-scheme via `xdg-desktop-portal`; Mercury ships no host Qt6 binaries.
- [ ] **Cut inherited Dakota/Bluefin baggage from `elements/deps.bst` and `desktop/deps.bst`**:
  - `input/ibus-rime.bst` + `boost`, `leveldb`, `librime`, `marisa-trie`, `opencc`, `yaml-cpp`
  - `virt/hyperv-daemons.bst`, `virt/open-vm-tools.bst` (+ GCC patch), `virt/qemu-guest-agent.bst`
  - Niche diagnostics: `nethogs` (+ mount hack), `nicstat` (+ patch), `tiptop`, `sysstat`, `trace-cmd`, `libtracefs`, `bpftop`, `numactl` (keep `powertop` if useful)
  - Niche hardware/network: `hardware/brlaser.bst`, `hardware/usbmuxd.bst`, `hardware/ifuse.bst`, `system/nfs-utils.bst`, `system/rpcbind.bst`
  - Audit `gnome-build-meta.bst:core/gnome-control-center.bst` (currently pulled in only for `GlobalShortcutsProvider`)
  - Defer/disable `system/nx.bst` until `nx` targets Mercury's non-RPM base cleanly
- [ ] **Keep core desktop & developer essentials**: `niri`, `triton`, `greetd`, `ghostty`, `distrobox`, `podman`, `skopeo`, `git`, `just`, `wl-clipboard`, `xwayland-satellite`, `oo7`, `fprintd`, `fwupd`, `PipeWire`, `NetworkManager`, `BlueZ`, `ddcutil`, `lm-sensors`, `alsa-utils`, `intel-media-driver`.
- [ ] **Trim preinstalled Flatpaks**: Cut `files/oci/mercury-flatpak/preinstall.d/mercury.preinstall` from 28 apps down to the core daily-driver set.

## Phase 3 — Snappiness & Seamlessness

- [ ] **Boot speed audit**: Capture `systemd-analyze blame` and `critical-chain` in `boot-test`; eliminate unnecessary boot waits, timers, and unused services.
- [ ] **Desktop responsiveness tuning (Solus-style)**: Tune sysctl, swap/zram, writeback throttling (`vm.dirty_bytes` / `dirty_background_bytes`), `fq_codel`, and `systemd-oomd` for smooth interactive desktop latency under load.
- [ ] **Targeted CPU/LTO optimization**: Keep base `freedesktop-sdk` / `gnome-build-meta` on baseline `x86-64` for 100% public cache hits, while building Mercury's own hot-path Rust binaries (`niri`, `triton`) with `x86-64-v3` + LTO.
- [ ] **Clean up on-system `mercury` CLI**: Trim `files/system/shared/usr/share/mercury/justfile` to fast, practical daily commands (`status`, `update`, `rollback`, `verify`, `clean`, etc.) and remove unused data-donation ceremony.
- [ ] **Seamless install & first boot (Omarchy-style)**: Keep fresh install to a single clean command and verify first-boot defaults (shell, terminal, portals, auth, audio, displays) work with zero manual tweaks.

## Phase 4 — Mercury ↔ Triton Tight Integration (Post-Daily-Drive)

- [ ] **Install and daily-drive Mercury** on real hardware to surface real papercuts.
- [ ] **Optimize Triton for Mercury and vice versa**: Direct integration with `bootc` update status, `systemd`, `NetworkManager`, `PipeWire`, `oo7`, power profiles, and `niri` without shell-script glue.
- [ ] **Revisit `nx`** once it is ready for a non-RPM base.

## Phase 5 — Hands-Off Maintenance

- [ ] **Keep `updates.toml` minimal**: Fewer custom elements means fewer broken daily update PRs.
- [ ] **Verify automated updates**: Ensure the updates GitHub App (`UPDATES_APP_CLIENT_ID` / `UPDATES_APP_PRIVATE_KEY`) is configured so routine updates test and auto-merge cleanly.
- [ ] **Evaluate Chunkah complexity**: Keep Chunkah if `bootc upgrade` delta savings justify its maintenance; revisit when upstream Chunkah adds a native manifest interface.
