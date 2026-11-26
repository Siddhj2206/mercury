# Desktop stack elements (elements/desktop/)

Target session: **niri + DankMaterialShell (DMS) + greetd + GNOME/GTK
portals + oo7 Secret Service + gcr-ssh-agent**, on the
gnome-build-meta/freedesktop-sdk base. Ported from neptuno's Fedora
bootc niri/DMS setup (`neptuno/build/packages/desktop.toml`,
`neptuno/build/30-desktop.sh`). No GNOME Shell/mutter/gdm.

`desktop/deps.bst` (`kind: stack`) aggregates everything for the image
layer.

## Upstream naming note

AvengeMedia/DankMaterialShell was renamed to the **duxlabs-dev** org:
`dux-shell` (dms CLI + QML shell), `dux-gop` (dgop), `dux-search`
(dsearch), `dux-greeter` (dms-greeter), `dux-qt-base` (quickshell fork
built as a shared library), `dux-qml-common` (shared QML widgets,
vendored as a git submodule inside dux-shell and dux-greeter).
`git_repo` does not check out submodules (that takes a `git_module`
source per submodule), so `dms.bst` builds from the release's
`dms-source.tar.gz`, which includes them.

## Elements

### Qt 6 stack (built from source — fdsdk 26.08 ships no Qt 6)

| Element | Source |
|---|---|
| qt6-base | download.qt.io official qtbase-everywhere-src |
| qt6-shadertools | qtshadertools-everywhere-src |
| qt6-declarative | qtdeclarative-everywhere-src |
| qt6-svg | qtsvg-everywhere-src |
| qt6-wayland | qtwayland-everywhere-src |
| qt6-multimedia | qtmultimedia-everywhere-src |

All six stay on the same Qt release: the source updater moves the other
five with qt6-base, within the 6.10 series. quickshell and dux-qt-base use
Qt private headers, so they must rebuild for each Qt bump; BuildStream
does that because Qt is one of their dependencies.

Versions live in the elements; `scripts/update_sources.py` says how each
one is updated.

qt6-base uses bundled pcre2/double-conversion (fdsdk only has pcre2 as a
bootstrap element; glib vendors its own). icu is disabled. qt6-multimedia
is configured for the gstreamer backend (fdsdk has gstreamer, no ffmpeg).

### Wayland session

| Element | Source | Notes |
|---|---|---|
| niri | github:niri-wm/niri | cargo; Cargo.lock → cargo2 source via `files/scripts/generate_cargo_sources.py`. Pins smithay git rev `ff5fa7d` — the two `kind: git` cargo2 entries are hand-maintained. Ships `niri-session`, `niri.service`/`niri-shutdown.target` (systemd user units), `niri-portals.conf` **patched**: `Secret=gnome-keyring` → `oo7` (patches/desktop/niri-portals-oo7-secret.patch). |
| xwayland-satellite | github:Supreeeme/xwayland-satellite | cargo; spawned by niri for X11 clients |
| greetd | github:kennylevinsen/greetd | cargo; ships `greetd.service` + preset enabling it, `/etc/greetd/config.toml` (`user=greeter`, `command=dms-greeter --command niri`), `/etc/pam.d/greetd` (pam_unix + optional pam_oo7 auth+session), default.target → graphical.target |
| dms-greeter | github:duxlabs-dev/dux-greeter | **prebuilt release binary**; UI embedded; launches greeter under niri; installs upstream sysusers (`greeter` user) + tmpfiles (`/var/cache/dms-greeter`, `/var/lib/greeter`) |

### Shell

| Element | Source | Notes |
|---|---|---|
| quickshell | github:quickshell-mirror/quickshell (mirror of git.outfoxxed.me) | cmake; `-DCRASH_HANDLER=OFF` (no cpptrace in fdsdk), `-DUSE_JEMALLOC=OFF` (no jemalloc in fdsdk — upstream *recommends* it for memory fragmentation, open question), `-DX11=OFF` |
| dux-qt-base | github:duxlabs-dev/dux-qt-base | cmake; quickshell fork as `libdux-qt-base.so.0`. **Required by dms-greeter**; dms prefers it over `qs` when present. Built against our Qt — upstream's prebuilt bundle carries a second Qt (6.12) and was rejected |
| cli11 | github:CLIUtils/CLI11 | header-only, quickshell static dep |
| dms | duxlabs-dev/dux-shell releases | `dms-source.tar.gz` for QML (`quickshell/` → `/usr/share/quickshell/dms`) + assets (`dms.service`, desktop files, icon); the `dms` Go binary is the **upstream prebuilt `dms-distropkg`** — same artifact upstream's own Fedora spec downloads |
| dsearch | github:duxlabs-dev/dux-search | prebuilt binary + `assets/dsearch.service` user unit |
| dgop | github:duxlabs-dev/dux-gop | prebuilt binary; DMS telemetry widgets |
| matugen | github:InioX/matugen | cargo; DMS wallpaper theming |
| cava | github:karlstav/cava release tar | autotools; optional DMS extra, pipewire input |

### Why the Go binaries are prebuilt

`dms`, `dms-greeter`, `dsearch`, `dgop` are Go. Building them
source-first needs every dependency vendored as `go_module` sources —
`dms/core` alone has ~35 direct deps including tailscale.com (~hundreds
of modules transitively), and several need go ≥ 1.27 (fdsdk ships 1.25). The repo has no go-module generator
script and `modules.txt`/`git-ref` entries can't be hand-derived safely.
Upstream's own distro packages ship these same release binaries
(`apps/gum.bst` and `apps/tealdeer.bst` follow the same pattern). To move
source-first later: write a
`generate_go_sources.py` alongside `generate_cargo_sources.py` and a
private go ≥ 1.27 toolchain element (the removed `syncthing-go.bst` in git
history is a working template).

## From the junctions

freedesktop-sdk supplies the toolchains (Rust, Go, LLVM, CMake, Meson),
Wayland, libinput, libseat, libdisplay-info, Mesa, PipeWire and
GStreamer. gnome-build-meta supplies the portals (`xdg-desktop-portal`,
`-gnome`, `-gtk`), oo7 (`oo7-daemon`, `oo7-pam`, `oo7-portal`,
`oo7-cli`), gcr's ssh agent, `gnome-control-center` (niri's
GlobalShortcutsProvider) and pango. Everything else in the session is built
here; niri uses smithay, so there is no wlroots.

## Session wiring

- `greetd.service` is enabled by preset; `default.target` →
  `graphical.target` is shipped by desktop/greetd.bst.
- Boot chain: greetd → `dms-greeter --command niri` (as `greeter`
  user) → user session `niri-session` → `niri.service` (user) →
  `dms.service`, `dsearch.service` via `niri.service` wants/graphical-
  session. neptuno also wires `niri.service.wants/dms.service` —
  `dms.service` itself already has `WantedBy=graphical-session.target`,
  so systemd starts it when niri's unit reaches the session; confirm a
  wants link is still desired to match neptuno's ordering.
- User units to enable by default (neptuno): `gcr-ssh-agent.socket`,
  `oo7-daemon.service`. Their enablement lives in the image layer /
  presets, not these elements.
- `gnome-control-center` is only for niri global shortcuts
  (GlobalShortcutsProvider); neptuno hides its .desktop launcher entry
  (`NoDisplay=true`) at image build time.
- oo7 replaces gnome-keyring entirely; the niri-portals.conf patch
  points the Secret portal at `oo7`. Verify oo7-portal's registered
  portal name is `oo7` on the mercury pin.

## Open questions

1. **jemalloc.** quickshell builds without it (`-DUSE_JEMALLOC=OFF`);
   upstream warns that memory then looks like it leaks. freedesktop-sdk
   has no jemalloc element; add one if quickshell's RSS matters.
2. **greetd PAM.** `/etc/pam.d/greetd` is a minimal hand-written file;
   check `pam_oo7` unlock against gnome-build-meta's oo7-pam.
3. **dms-greeter and `libdux-qt-base.so.0`.** The greeter looks for the
   library embedded, next to its binary, then on the loader path. Whether
   the release binary embeds it is unverified; `desktop/dux-qt-base.bst`
   provides the loader-path copy.
