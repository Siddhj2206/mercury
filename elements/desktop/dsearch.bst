# dsearch (dux-search) — filesystem search engine for the DMS launcher.
# Upstream release binary + the user unit from the repo's assets/.
kind: manual

sources:
- kind: remote
  url: https://github.com/duxlabs-dev/dux-search/releases/download/v2.1.1/dsearch-linux-amd64.gz
  ref: fe4f510808a565660d0de73f4a66dffc3293178ee728ed0a0d37cc611d41c77f
  directory: bin

- kind: remote
  url: https://raw.githubusercontent.com/duxlabs-dev/dux-search/v2.1.1/assets/dsearch.service
  ref: 98c06c988bc39d2c2d089fd386bacd215be5968b2ae9c3b559ae49979657ca68
  directory: conf

build-depends:
- build-tools/sandbox-tools.bst
- freedesktop-sdk.bst:public-stacks/runtime-minimal.bst
- freedesktop-sdk.bst:components/gzip.bst
- freedesktop-sdk.bst:components/sed.bst
- freedesktop-sdk.bst:components/grep.bst

depends:
- freedesktop-sdk.bst:public-stacks/runtime-minimal.bst

variables:
  # Stages a prebuilt binary; the strip tool is not in this sandbox.
  strip-binaries: ""

config:
  install-commands:
  - gunzip -c bin/dsearch-linux-*.gz > dsearch
  - install -Dm755 dsearch "%{install-root}%{bindir}/dsearch"
  # Upstream's unit runs /usr/local/bin/dsearch; point it at %{bindir} and
  # fail the build if a new release changes the line.
  - |
    sed 's|^ExecStart=/usr/local/bin/dsearch |ExecStart=%{bindir}/dsearch |' conf/dsearch.service > dsearch.service
    grep -qx 'ExecStart=%{bindir}/dsearch serve' dsearch.service
    install -Dm644 dsearch.service "%{install-root}%{indep-libdir}/systemd/user/dsearch.service"
  - "%{install-extra}"
