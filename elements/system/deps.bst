# Mercury system layer: the source-first replacement for neptuno's
# system_files/ overlay + package-overlay story. Another element wires this
# stack into the image's compose.
kind: stack

depends:
# Shared system overlay: mercury-* units, libexec helpers, kargs, sysctl,
# journald, sudoers, udev, fish defaults, `mercury` just front-end.
- system/overlay-shared.bst

# Desktop session overlay: Ghostty defaults, MIME associations and session environment.
- system/overlay-desktop.bst

# Default Flatpak set, consumed by mercury-flatpak-preinstall.timer.
- system/flatpaks.bst

# Unprivileged nixpkgs-unstable package manager (nx v2).
- system/nx.bst

# Default nx CLI tool list, consumed by mercury-nx-preinstall.timer.
- system/nx-preinstall.bst
