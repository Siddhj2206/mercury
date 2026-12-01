# What `nx dev on` adds to a running Mercury: the image's own stack with
# its devel domain kept (headers, pkg-config files, unversioned .so links,
# static libraries the image's compose drops), plus a toolchain to build
# against it. Built from the same artifacts as the image, so the ABI matches
# exactly. nx 2.0 (github.com/Siddhj2206/nx, docs/plan-2.0.md) fetches the
# extension built with each image and merges it with systemd-sysext.
# Modelled on gnome-build-meta's gnomeos/devel.
kind: stack

depends:
- oci/layers/mercury-stack.bst

# Build systems and compilers.
- freedesktop-sdk.bst:public-stacks/buildsystems.bst
- freedesktop-sdk.bst:components/gcc.bst
- freedesktop-sdk.bst:components/rust.bst
- freedesktop-sdk.bst:components/pkg-config.bst
- freedesktop-sdk.bst:components/ccache.bst

# Debugging and profiling.
- freedesktop-sdk.bst:components/gdb.bst
- freedesktop-sdk.bst:components/strace.bst
- freedesktop-sdk.bst:components/perf.bst
