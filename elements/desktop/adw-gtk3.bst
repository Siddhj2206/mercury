# The upstream release contains the compiled CSS and artwork for both variants.
kind: manual

sources:
- kind: tar
  url: github_files:lassekongo83/adw-gtk3/releases/download/v6.5/adw-gtk3v6.5.tar.xz
  base-dir: ''
  ref: a81780fadfc432be0fc3d89c4ebb41aa28e4f032d42c36f9789c57dd10cfa41c
- kind: remote
  url: github-raw:lassekongo83/adw-gtk3/v6.5/LICENSE
  ref: 20c17d8b8c48a600800dfd14f95d5cb9ff47066a9641ddeab48dc54aec96e331

build-depends:
- build-tools/sandbox-tools.bst
- freedesktop-sdk.bst:public-stacks/runtime-minimal.bst

variables:
  strip-binaries: ""

config:
  install-commands:
  - |
    for theme in adw-gtk3 adw-gtk3-dark; do
      dir="%{install-root}%{datadir}/themes/$theme"
      install -Dm644 "$theme/index.theme" "$dir/index.theme"
      cp -a "$theme/gtk-3.0" "$dir/gtk-3.0"
    done
  - install -Dm644 LICENSE "%{install-root}%{datadir}/licenses/adw-gtk3/LICENSE"
  - "%{install-extra}"
