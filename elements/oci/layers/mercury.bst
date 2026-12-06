kind: compose

build-depends:
  - oci/layers/mercury-stack.bst

config:
  exclude:
    - devel
    - debug
    - static-blocklist
