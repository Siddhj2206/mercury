# Mercury kuiper preinstall declarations.
#
# Files in /usr/share/kuiper/preinstall.d/ are consumed by `kuiper preinstall` via
# mercury-kuiper-preinstall.{service,timer}.
#
# system/overlay-shared.bst owns the mercury-kuiper-preinstall.{service,timer}
# units; this element only drops the descriptor list.
kind: manual

sources:
- kind: local
  path: files/oci/mercury-kuiper
  directory: mercury-kuiper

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
    for preinstall in mercury-kuiper/preinstall.d/*.toml; do
      install -Dm644 "$preinstall" "%{install-root}/usr/share/kuiper/preinstall.d/$(basename "$preinstall")"
    done
