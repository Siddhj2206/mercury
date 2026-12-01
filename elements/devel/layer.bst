# mercury-devel's tree: what devel/filesystem.bst has that the image
# (oci/layers/mercury.bst) lacks or has differently, as an overlay layer.
# Caches the compose's integration commands regenerated with more inputs
# (ld.so.cache, gschemas, mime) differ from the image's, so they are
# included and supersede the image's while the extension is merged.
#
# extension-release carries VERSION_ID=0 like the unstamped os-release;
# CI stamps both with the image version in the same step, so systemd
# merges an extension only on the image it was built with.
kind: script

build-depends:
- build-tools/sandbox-tools.bst
- gnome-build-meta.bst:gnomeos/make-layer.bst
- filename: oci/layers/mercury.bst
  config:
    location: /sysroot
- filename: devel/filesystem.bst
  config:
    location: /sysroot-devel

variables:
  install-root: /output

config:
  commands:
  - |
    mkdir -p /sysroot-devel/usr/lib/extension-release.d
    cat >/sysroot-devel/usr/lib/extension-release.d/extension-release.mercury-devel <<EOF
    ID=mercury
    VERSION_ID=0
    EOF
  - mkdir -p /output
  - make-layer /sysroot/usr /sysroot-devel/usr /output/usr
