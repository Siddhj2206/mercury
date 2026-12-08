# Mercury Architecture & Direction

> **Live roadmap & task tracking** live on the **[Project Solstice](https://github.com/orgs/projectsolstice/projects/1)** GitHub Project and repository [Issues](https://github.com/projectsolstice/mercury/issues). This document captures Mercury's enduring principles and stack boundaries rather than a duplicate checklist.

Mercury is a personal, single-maintainer `x86_64` bootc desktop OS built around **niri** and **Triton**, assembled from source with BuildStream 2 on top of `gnome-build-meta` + `freedesktop-sdk`.

## Principles

- **Light, not bare, not bloated**: Keep everything core to a daily-driver desktop and developer workstation; cut inherited enterprise, homelab, and multi-user baggage.
- **Snappy and smooth (Solus-inspired)**: Fast boot, low-latency interactive scheduling/memory/I/O, lean daemon footprint, and targeted optimization on hot-path components without breaking upstream binary caches.
- **Seamless and quick (Omarchy-inspired, without fragile migrations)**: Cohesive defaults out of the box, simple install/update/rollback, and atomic `bootc` image updates instead of brittle shell migration scripts.
- **Low maintenance**: Maximize public BuildStream cache hits (`cache.freedesktop-sdk.io`, `gbm.gnome.org`), minimize custom `.bst` elements and patches, and keep routine updates automated.
- **OS disappears**: Mercury, Triton, and `kuiper` are co-designed to work cleanly together so the OS stays out of the way.

## Stack Boundaries

- **`mercury`** — immutable base OS: kernel, drivers, boot/Secure Boot, `mercury-install`, offline live ISO, `systemd-homed` / OOBE plumbing, portals, and core desktop/container plumbing.
- **`triton`** — graphical desktop/UI layer: shell, panel, launcher, notifications, greeter, lock screen, OOBE/installer UI, settings, and system monitor.
- **`kuiper`** — unprivileged `nixpkgs-unstable` package manager (CLI shortcut `kpx`) for daily CLI tools and C/Rust/gamedev libraries.

## Roadmap Phases (Tracked on [Project Solstice](https://github.com/orgs/projectsolstice/projects/1))

1. **Phase 1 — CI & Cache**: Fast warm builds, parallel slices, GHCR artifact cache, `mr-boxington` (`mbx`) in Rust repos.
2. **Phase 2 — Lean Image**: Cut non-essential bloat, integrate `kuiper`, trim Flatpak preinstalls.
3. **Phase 3 — Snappiness & OOBE**: Boot speed audit, Solus-style responsiveness tuning, targeted `x86-64-v3` + LTO for `niri`/`triton`, offline live ISO + `systemd-homed` OOBE end-to-end verification.
4. **Phase 4 — Daily-Drive & Polish**: Real-hardware daily-driving, Triton polish, direct Mercury ↔ Triton D-Bus/system integration.
5. **Phase 5 — Maintenance**: Hands-off `update-sources`, cross-repo release dispatch, GitHub Organization migration, Chunkah evaluation.
