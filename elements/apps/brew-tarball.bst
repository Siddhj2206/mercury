kind: manual

sources:
# The docker source pins the per-architecture manifest digest, not the
# multi-arch index digest, so each arch carries its own ref (tracked with
# `just bst -o arch <arch> source track apps/brew-tarball.bst`).
- kind: docker
  url: ghcr:ublue-os/brew
  track: latest
  ref: 130848582eed433e85af6fa8c829ddec12ddaa6b18bc037a610b4b8da3c97458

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
