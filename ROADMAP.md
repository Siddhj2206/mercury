# Mercury Architecture & Direction

> Live tasks and milestones are tracked on the **[Project Solstice](https://github.com/orgs/projectsolstice/projects/1)** GitHub Project and in [Issues](https://github.com/projectsolstice/mercury/issues).

Mercury is a personal, single-maintainer `x86_64` bootc desktop OS built around **niri** and **Triton**, assembled from source with BuildStream 2 on top of `gnome-build-meta` and `freedesktop-sdk`.

## Principles

- **Light, not bare, not bloated**: Keep what a daily-driver desktop and workstation needs; drop enterprise, homelab, and multi-user baggage.
- **Snappy and smooth (Solus-inspired)**: Fast boot, low-latency scheduling, memory, and I/O, lean daemons, and targeted hot-path optimizations without breaking upstream binary caches.
- **Seamless and quick (Omarchy-inspired, without fragile migrations)**: Cohesive defaults, simple install/update/rollback, and atomic `bootc` updates instead of shell migration scripts.
- **Low maintenance**: Maximize public BuildStream cache hits (`cache.freedesktop-sdk.io`, `gbm.gnome.org`), keep custom `.bst` elements and patches minimal, and automate routine updates.
- **The OS disappears**: Mercury, Triton, and `kuiper` are designed together so the OS stays out of the way.

## Stack Boundaries

- **`mercury`** — immutable base OS: kernel, drivers, boot/Secure Boot, `mercury-install`, offline live ISO, `systemd-homed` / OOBE plumbing, portals, and core desktop/container plumbing.
- **`triton`** — graphical desktop layer: shell, panel, launcher, notifications, greeter, lock screen, OOBE/installer UI, settings, and system monitor.
- **`kuiper`** — unprivileged `nixpkgs-unstable` package manager (`kpx`) for daily CLI tools and C/Rust/gamedev libraries.

## Roadmap Phases

Tracked on [Project Solstice](https://github.com/orgs/projectsolstice/projects/1):

1. **CI & Cache**: Fast warm builds, parallel slices, GHCR artifact cache, `mr-boxington` (`mbx`) in Rust repos.
2. **Lean Image**: Cut non-essential bloat, integrate `kuiper`, trim Flatpak preinstalls.
3. **Snappiness & OOBE**: Boot speed audit, responsiveness tuning, targeted `x86-64-v3` + LTO for `niri`/`triton`, offline live ISO + `systemd-homed` OOBE end-to-end verification.
4. **Daily-Drive & Polish**: Real-hardware daily-driving, Triton polish, direct Mercury ↔ Triton D-Bus/system integration.
5. **Maintenance**: Hands-off `update-sources`, cross-repo release dispatch, GitHub Organization migration, Chunkah evaluation.
