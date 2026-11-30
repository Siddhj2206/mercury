kind: manual

sources:
# The docker source pins the per-architecture manifest digest, not the
# multi-arch index digest, so each arch carries its own ref (tracked with
# `just bst -o arch <arch> source track apps/brew-tarball.bst`).
- kind: docker
  url: ghcr:ublue-os/brew
  track: latest
  ref: 2dfbc7797850609fe2abde9e5ade8f412ac8bf9001847cc29601af32c2c43dc4

build-depends:
- build-tools/sandbox-tools.bst
- freedesktop-sdk.bst:public-stacks/runtime-minimal.bst

runtime-depends:
- apps/brew.bst

variables:
  strip-binaries: ""

config:
  install-commands:
  - |
    install -Dm644 system_files/usr/share/homebrew.tar.zst \
      "%{install-root}%{datadir}/homebrew.tar.zst"
  - |
    %{install-extra}
