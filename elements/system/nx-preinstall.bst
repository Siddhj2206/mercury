# Mercury nx preinstall declarations.
#
# Files in /usr/share/nx/preinstall.d/ are consumed by `nx preinstall` via
# mercury-nx-preinstall.{service,timer}.
#
# system/overlay-shared.bst owns the mercury-nx-preinstall.{service,timer}
# units; this element only drops the descriptor list.
kind: manual

sources:
- kind: local
  path: files/oci/mercury-nx
  directory: mercury-nx

build-depends:
- build-tools/sandbox-tools.bst
- freedesktop-sdk.bst:public-stacks/runtime-minimal.bst

depends:
- freedesktop-sdk.bst:public-stacks/runtime-minimal.bst

variables:
  strip-binaries: ''

config:
  install-commands:
  - |
    for preinstall in mercury-nx/preinstall.d/*.toml; do
      install -Dm644 "$preinstall" "%{install-root}/usr/share/nx/preinstall.d/$(basename "$preinstall")"
    done
