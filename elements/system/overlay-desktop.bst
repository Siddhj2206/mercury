# Mercury desktop session overlay (files/system/desktop).
#
# Ported from neptuno/system_files/desktop with neptuno->mercury renames.
# Contents:
#
#   greetd config + PAM live in elements/desktop/greetd.bst (the element
#   ships /etc/greetd/config.toml -> Triton on VT1, a minimal pam.d
#   built for this base, the preset, and default.target -> graphical)
#   /etc/skel/.config              ghostty user defaults
#   /etc/skel/.local/state/triton  default wallpaper choice for new users
#   /etc/gtk-3.0                   GTK 3 settings
#   /usr/lib/environment.d         Wayland and input method environment
#   /usr/lib/systemd/user          mercury-live-installer.service (ConditionKernelCommandLine=mercury.live=1)
#   /usr/bin/xdg-open              GIO launcher for links and files
#   /usr/lib/tmpfiles.d            seeds Flatpak overrides and greeter wallpaper
#   /usr/share/user-tmpfiles.d     seeds default wallpaper once for existing users
#   /usr/share/applications        default mimeapps.list + live-only org.triton.Installer.desktop
#   /usr/share/backgrounds/mercury bundled space wallpapers
#   /usr/share/glib-2.0/schemas    theme gschema override
#   /usr/share/licenses/mercury-wallpapers  wallpaper provenance and licenses
#   /usr/share/mercury             ghostty base config, flatpak overrides, default wallpaper
#   /usr/share/xdg-terminal-exec   ghostty as the terminal
#
# Triton seeds the niri config and enables its own unit from desktop/triton.bst.
kind: manual

sources:
- kind: local
  path: files/system/desktop
  directory: overlay

build-depends:
- build-tools/sandbox-tools.bst
- freedesktop-sdk.bst:public-stacks/runtime-minimal.bst

variables:
  strip-binaries: ""

config:
  install-commands:
  - cp -rT overlay "%{install-root}"
  - find "%{install-root}" -type f -exec chmod 644 {} +
  - find "%{install-root}" -type d -exec chmod 755 {} +
  - chmod 0755 "%{install-root}%{bindir}/xdg-open"
  - |
    wallpaper="$(cat "%{install-root}/usr/share/mercury/triton/default-wallpaper")"
    test -f "%{install-root}${wallpaper}"
    install -Dm644 "%{install-root}/usr/share/mercury/triton/default-wallpaper" \
      "%{install-root}/etc/skel/.local/state/triton/wallpaper"
    printf '# Seed the Triton login screen fallback wallpaper once; `L` leaves existing files alone.\nL /var/lib/triton-greeter/wallpaper - - - - %s\n' "${wallpaper}" | \
      install -Dm644 /dev/stdin "%{install-root}%{indep-libdir}/tmpfiles.d/mercury-wallpaper.conf"
  - |
    userdir="%{install-root}%{indep-libdir}/systemd/user"
    install -d "${userdir}/niri.service.wants"
    ln -sf ../mercury-live-installer.service \
           "${userdir}/niri.service.wants/mercury-live-installer.service"
  - "%{install-extra}"
