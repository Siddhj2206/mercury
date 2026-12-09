# Mercury shared system overlay (files/system/shared).
#
# Ported from neptuno/system_files/shared with neptuno->mercury renames and
# the Nix integration dropped (kuiper owns the package-manager story). Contents:
#
#   /etc/default/useradd                    default user login shell (/usr/bin/fish)
#   /etc/{profile,bashrc,zprofile,zshrc}  shell startup defaults
#   /etc/skel/.{profile,bashrc,zshrc}     per-user shell skel
#   /etc/skel/.config/fish/config.fish    per-user fish skel
#   /etc/sudoers.d/mercury-bootc          wheel NOPASSWD for `bootc upgrade`
#   /usr/bin/mercury                      `just` front-end (system.just-style
#                                         recipes in /usr/share/mercury/justfile)
#   /usr/lib/bootc/kargs.d                fresh-install kernel args
#   /usr/lib/environment.d, sysctl.d, journald.conf.d
#   /usr/lib/systemd/oomd.conf.d, *.slice.d   systemd-oomd policy
#   /usr/libexec/mercury/*                flatpak-preinstall, kuiper-preinstall, update-notify
#   /usr/lib/systemd/system*              mercury-* units + drop-ins,
#                                       coreos-sulogin-force-generator
#   /usr/lib/systemd/user                 mercury-update-notify, mercury-kuiper-preinstall user units
#   /usr/share/fish/vendor_conf.d         interactive-shell defaults
#   /usr/share/mercury/shell              shared interactive bash/zsh defaults
#   /usr/share/mercury/justfile
#
# Enablement is done here as wants-symlinks (the dakota convention used by
# bindmounts.bst and swapfile.bst), mirroring the units neptuno enabled in
# build/packages/*.toml. The shipped unit files stay under /usr/lib.
kind: manual

sources:
- kind: local
  path: files/system/shared
  directory: overlay

build-depends:
- build-tools/sandbox-tools.bst
- freedesktop-sdk.bst:public-stacks/runtime-minimal.bst

variables:
  strip-binaries: ""

config:
  install-commands:
  - cp -rT overlay "%{install-root}"
  # Deterministic permissions: regular files 644, executables fixed below,
  # sudoers read-only.
  - find "%{install-root}" -type f -exec chmod 644 {} +
  - find "%{install-root}" -type d -exec chmod 755 {} +
  - chmod 0755 "%{install-root}/usr/bin/mercury"
  - chmod 0755 %{install-root}/usr/libexec/mercury/{flatpak-notify,flatpak-preinstall,greetd-session,kuiper-preinstall,mercury-install,mercury-install-tui,mercury-oobe-finish,mercury-oobe-tui,oobe-state,update-notify,zram-setup}
  - ln -sf ../libexec/mercury/mercury-install "%{install-root}/usr/bin/mercury-install"
  - chmod 0755 "%{install-root}/usr/lib/systemd/system-generators/coreos-sulogin-force-generator"
  - chmod 0755 "%{install-root}/usr/lib/NetworkManager/dispatcher.d/90-mercury-flatpak-preinstall"
  - chmod 0440 "%{install-root}/etc/sudoers.d/mercury-bootc"
  # System enablement, mirroring neptuno build/packages/base.toml.
  - |
    sysdir="%{install-root}%{indep-libdir}/systemd/system"
    install -d "${sysdir}/multi-user.target.wants" "${sysdir}/timers.target.wants" "${sysdir}/swap.target.wants"
    ln -sf ../mercury-oobe-state.service \
           "${sysdir}/multi-user.target.wants/mercury-oobe-state.service"
    ln -sf ../mercury-zram.service \
           "${sysdir}/swap.target.wants/mercury-zram.service"
    for timer in mercury-flatpak-preinstall mercury-flatpak-update mercury-appstream-refresh; do
      ln -sf "../${timer}.timer" "${sysdir}/timers.target.wants/${timer}.timer"
    done
  # systemd-oomd, which upstream's preset leaves off. Same links as
  # `systemctl enable` from its [Install] section; slice policy lives in
  # the *.slice.d drop-ins in this overlay.
  - |
    sysdir="%{install-root}%{indep-libdir}/systemd/system"
    install -d "${sysdir}/sockets.target.wants"
    ln -sf ../systemd-oomd.service "${sysdir}/multi-user.target.wants/systemd-oomd.service"
    ln -sf ../systemd-oomd.socket "${sysdir}/sockets.target.wants/systemd-oomd.socket"
    ln -sf systemd-oomd.service "${sysdir}/dbus-org.freedesktop.oom1.service"
  # User enablement, mirroring neptuno's [services].user list.
  - |
    userdir="%{install-root}%{indep-libdir}/systemd/user"
    install -d "${userdir}/default.target.wants" "${userdir}/timers.target.wants"
    ln -sf ../mercury-update-notify.path \
           "${userdir}/default.target.wants/mercury-update-notify.path"
    ln -sf ../mercury-flatpak-notify.path \
           "${userdir}/default.target.wants/mercury-flatpak-notify.path"
    ln -sf ../oo7-daemon.service \
           "${userdir}/default.target.wants/oo7-daemon.service"
    ln -sf ../mercury-update-notify.timer \
           "${userdir}/timers.target.wants/mercury-update-notify.timer"
    ln -sf ../mercury-kuiper-preinstall.timer \
           "${userdir}/timers.target.wants/mercury-kuiper-preinstall.timer"
  - "%{install-extra}"
