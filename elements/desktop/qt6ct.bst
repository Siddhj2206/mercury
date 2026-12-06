kind: cmake

sources:
- kind: git_repo
  url: opencode:trialuser/qt6ct.git
  track: '[0-9]*.[0-9]*'
  ref: 0.11-0-g00823e41aa60e8fe266d5aee328e82ad1ad94348

build-depends:
- freedesktop-sdk.bst:public-stacks/buildsystem-cmake.bst

depends:
- desktop/qt6-base.bst
- desktop/qt6-svg.bst

config:
  install-commands:
    (>):
    - install -Dm644 COPYING "%{install-root}%{datadir}/licenses/qt6ct/COPYING"
