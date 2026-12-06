# Desktop stack

Mercury runs niri with Triton, greetd, GNOME and GTK portals, oo7 Secret
Service, and the gcr SSH agent. `desktop/deps.bst` groups the desktop
packages for the image layer. [Triton](https://github.com/Siddhj2206/triton)

| Element | Role |
|---|---|
| `desktop/niri.bst` | Compositor, `niri-session`, systemd user units, and the Wayland session entry. Mercury patches the Secret portal to use oo7. |
| `desktop/triton.bst` | Shell, greeter frontend, settings, system monitor, and lock screen. Built from a tagged commit with Cargo dependencies staged by BuildStream. |
| `desktop/greetd.bst` | Login daemon, greeter account, PAM services, and graphical boot preset. |
| `gnome-build-meta.bst:sdk/xwayland-satellite.bst` | X11 compatibility for niri using Xwayland from freedesktop-sdk. |

## Defaults and session startup

Triton's image setup command seeds the niri configuration under
`/etc/skel/.config` during the BuildStream
install phase. Use Triton's starter configuration and generated defaults as
shipped. The same command enables `triton.service` with `niri.service`.
Triton launches apps through niri so they get their own scopes. [Triton image setup](https://github.com/Siddhj2206/triton#images-and-packages)

On VT1, greetd starts Triton's greeter wrapper as the dedicated `greeter`
user. The wrapper starts a standalone compositor using Triton's greeter configuration.
If it fails, agreety provides a text login on the same VT. Successful login
runs the user's `niri-session` and its user services. [Triton greeter configuration](https://github.com/Siddhj2206/triton/blob/master/dist/greetd/niri.kdl)

Mercury's greetd PAM service handles password login and unlocks oo7. The lock
screen uses the password-only `triton-lock` service and the separate
`fingerprint-auth` service for fingerprint unlock. Greeter output is tagged
`triton-greeter` in the journal.

## Runtime support

Triton generates its palette and GTK 4 styles. Mercury ships Adw GTK3 for
native GTK 3 apps and qt6ct for native Qt apps. The platform theme is enabled at
login, and Triton writes the per-user colors. Qt Base supplies Wayland
support and Qt SVG supplies icon rendering.

GTK 4 and libadwaita are part of the image. Mercury's default Flatpak
override gives sandboxed apps read-only access to Triton's GTK CSS under
`$XDG_CONFIG_HOME/gtk-4.0`. [Flatpak desktop integration](https://docs.flatpak.org/en/latest/desktop-integration.html#theming)

GeoClue and Orca are optional integrations for location-based time zones
and screen reading.

Mercury supplies PipeWire and its PulseAudio command-line tools, NetworkManager,
BlueZ, UPower, UDisks, GNOME and GTK portals, and ddcutil. Triton uses
procps for Ghostty theme reloads and Mercury's GIO launcher for opening
links and files. [Triton runtime checks](https://github.com/Siddhj2206/triton/blob/master/crates/triton/src/doctor.rs)

## Verification

Run `just validate` locally and build the affected desktop elements in CI.
The image boot test validates both niri configurations,
checks that greetd starts Triton, and checks that the shell is enabled for users.
Exercise login and lock on a running system to verify authentication.
