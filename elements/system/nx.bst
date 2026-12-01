# nx: the user's package manager (github.com/Siddhj2206/nx, Rust workspace
# with an nxd root daemon behind polkit).
#
# Installed from the upstream release tarball, not built from source:
# crates/nx-librpm and nx-solv link the *system* librpm and libsolv
# (docs/adr 0007/0008), which neither freedesktop-sdk nor gnome-build-meta
# provide headers for inside the BST sandbox, and the published release is
# already hash-verified per Fedora release + arch. The tarball is a sealed
# tree (bin, nxd, units+presets, sysusers, tmpfiles, polkit, shell hooks,
# completions, man pages) unpacked at /.
#
# TODO: the tarball is an fc45 build. Confirm the mercury base ships a
# compatible librpm/libsolv ABI (or publish an fcNN matching build) before
# shipping; `nx add` also assumes a Fedora RPM host tier, which needs a
# decision on a non-Fedora base.
# TODO: to build from source instead, source git_repo
# github:Siddhj2206/nx.git and run
# `python3 files/scripts/generate_cargo_sources.py Cargo.lock`; local
# checkout for reference: ../nx.
kind: manual

sources:
- kind: tar
  url: github_files:Siddhj2206/nx/releases/download/v1.1.1/nx-v1.1.1-fc45-x86_64.tar.gz
  ref: 6ecb6129f68addd1aeea30111cc7a4ef30a2a02acd70a8e0cc9125b5204d361d

build-depends:
- build-tools/sandbox-tools.bst
- freedesktop-sdk.bst:public-stacks/runtime-minimal.bst

depends:
- freedesktop-sdk.bst:public-stacks/runtime-minimal.bst

variables:
  strip-binaries: ""

config:
  install-commands:
  # The tarball is a rootfs tree (usr/, etc/); copy contents, not the tree root.
  - cp -rT . "%{install-root}"
  # Enable what neptuno enabled in build/packages/base.toml. The tarball's
  # 90-nx.preset only applies on first boot; wants-symlinks also cover
  # existing installs on upgrade.
  - |
    sysdir="%{install-root}%{indep-libdir}/systemd/system"
    install -d "${sysdir}/sockets.target.wants" "${sysdir}/timers.target.wants" \
               "${sysdir}/multi-user.target.wants"
    ln -sf ../nxd.socket "${sysdir}/sockets.target.wants/nxd.socket"
    for timer in nx-refresh nx-upgrade; do
      ln -sf "../${timer}.timer" "${sysdir}/timers.target.wants/${timer}.timer"
    done
    for svc in nx-select nx-settle nx-sync; do
      ln -sf "../${svc}.service" "${sysdir}/multi-user.target.wants/${svc}.service"
    done
  - |
    userdir="%{install-root}%{indep-libdir}/systemd/user"
    install -d "${userdir}/default.target.wants"
    ln -sf ../nx-notify.path "${userdir}/default.target.wants/nx-notify.path"
    ln -sf ../nx-notify.service "${userdir}/default.target.wants/nx-notify.service"
  - "%{install-extra}"
