# The devel tree: the image's stack and the toolchain, devel domain kept.
# Compared against oci/layers/mercury.bst by devel/layer.bst.
kind: compose

build-depends:
- devel/deps.bst

config:
  exclude:
  - debug
  - static-blocklist
