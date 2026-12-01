#!/bin/bash
# Runs inside a container of the Mercury image, with devel/layer.bst's
# checkout mounted at /devel: overlays it onto /usr as systemd-sysext
# would, then builds native code against the image's libraries.
set -uo pipefail
fail=0
step() { echo; echo "== $*"; }
check() { echo "\$ $*"; if bash -c "$*" 2>&1 | tail -n "${N:-8}"; [ "${PIPESTATUS[0]}" -eq 0 ]; then echo "  ok"; else echo "  FAILED"; fail=1; fi; }

step "image"; grep -E '^(NAME|IMAGE_VERSION|VERSION_ID)=' /usr/lib/os-release
step "before the extension"; check '! command -v gcc || gcc --version | head -1'; check '! pkg-config --exists gtk4'
step "merge (copy, standing in for systemd-sysext)"
cp -a --remove-destination /devel/usr/. /usr/ && echo "  layer copied"
cat /usr/lib/extension-release.d/extension-release.mercury-devel
export TMPDIR=/root/tmp HOME=/root; mkdir -p "$TMPDIR"; cd /root

step "toolchain"
check 'gcc --version | head -1; g++ --version | head -1; ld --version | head -1'
check 'rustc --version; cargo --version'
check 'meson --version; ninja --version; cmake --version | head -1; pkg-config --version'
check 'gdb --version | head -1; strace -V | head -1; perf --version'

step "pkg-config sees the image's libraries"
for m in gtk4 glib-2.0 gio-2.0 wayland-client xkbcommon libsystemd libadwaita-1 alsa libpipewire-0.3 vulkan egl openssl libcurl zlib; do
  printf '  %-16s %s\n' "$m" "$(pkg-config --modversion "$m" 2>&1)"
  pkg-config --exists "$m" || fail=1
done

step "C: GTK4 + GLib, linked against the image"
cat > hello.c <<'C'
#include <gtk/gtk.h>
int main(void) {
  g_print("glib %u.%u.%u, gtk %u.%u.%u\n", glib_major_version, glib_minor_version, glib_micro_version,
          gtk_get_major_version(), gtk_get_minor_version(), gtk_get_micro_version());
  return 0;
}
C
check 'gcc -o hello hello.c $(pkg-config --cflags --libs gtk4) && ./hello && ldd ./hello | grep -E "gtk|glib" '

step "meson"
mkdir -p mproj && cp hello.c mproj/ && cat > mproj/meson.build <<'M'
project('hello', 'c')
executable('hello', 'hello.c', dependencies: [dependency('gtk4'), dependency('libadwaita-1')])
M
N=25 check 'cd mproj && { meson setup build || { tail -30 build/meson-logs/meson-log.txt; false; }; } && ninja -C build && ./build/hello'

step "cargo: gtk4-rs against the image's GTK"
check 'cargo new -q gtkrs && cd gtkrs && cargo add -q gtk4 && printf "fn main() { println!(\"gtk {}.{}\", gtk4::major_version(), gtk4::minor_version()); }\n" > src/main.rs && cargo build -q 2>&1 | tail -5 && ./target/debug/gtkrs'

step "result"; [ $fail = 0 ] && echo "all passed" || echo "SOME CHECKS FAILED"
exit $fail
