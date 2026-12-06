kind: manual

build-depends:
- build-tools/sandbox-tools.bst
- freedesktop-sdk.bst:public-stacks/runtime-minimal.bst

variables:
  strip-binaries: ""

sources:
- kind: local
  path: files/bindmounts/home.mount
- kind: local
  path: files/bindmounts/root.mount
- kind: local
  path: files/bindmounts/nix.mount

config:
  install-commands:
  - |
    install -Dm644 -t '%{install-root}%{indep-libdir}/systemd/system' {home,root,nix}.mount
  - |
    install -Dm755 -d '%{install-root}%{indep-libdir}/systemd/system/local-fs.target.wants'
    install -Dm755 -d '%{install-root}%{indep-libdir}/systemd/system/multi-user.target.wants'
  - |
    ln -s ../{home,root}.mount '%{install-root}%{indep-libdir}/systemd/system/local-fs.target.wants/'
    ln -s ../nix.mount '%{install-root}%{indep-libdir}/systemd/system/multi-user.target.wants/'
