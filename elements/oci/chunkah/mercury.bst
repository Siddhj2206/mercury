# Chunkah ownership for the exact default compose artifact, without replaying it.
kind: chunkah-ownership

build-depends:
  - oci/layers/mercury.bst
  - oci/layers/mercury-stack.bst

config:
  layer-dependency: oci/layers/mercury.bst
  provenance-dependencies:
    - oci/layers/mercury-stack.bst
