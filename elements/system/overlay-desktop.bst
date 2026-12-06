# Mercury desktop session overlay (files/system/desktop).
#
# Ported from neptuno/system_files/desktop with neptuno->mercury renames.
# Contents:
#
#   greetd config + PAM live in elements/desktop/greetd.bst (the element
#   ships /etc/greetd/config.toml -> Triton on VT1, a minimal pam.d
#   built for this base, the preset, and default.target -> graphical)
#   /etc/skel/.config              ghostty and topgrade user defaults
#   /etc/gtk-3.0                   GTK 3 settings
#   /usr/lib/environment.d         Wayland and input method environment
#   /usr/lib/systemd/user          udiskie.service
#   /usr/bin/xdg-open              GIO launcher for links and files
#   /usr/lib/tmpfiles.d            seeds /var/lib/flatpak/overrides/global
#   /usr/share/applications        default mimeapps.list
#   /usr/share/glib-2.0/schemas    theme gschema override
#   /usr/share/mercury             ghostty base config, flatpak overrides
#   /usr/share/xdg-terminal-exec   ghostty as the terminal
#
# Start udiskie with the compositor. Triton seeds the niri config and enables
# its own unit from desktop/triton.bst.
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
  # Units that start with the compositor rather than with every user session.
  - |
    userdir="%{install-root}%{indep-libdir}/systemd/user"
    install -d "${userdir}/niri.service.wants"
    ln -sf ../udiskie.service "${userdir}/niri.service.wants/udiskie.service"
  - "%{install-extra}"
