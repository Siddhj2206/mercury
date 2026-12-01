kind: cmake

sources:
- kind: git_repo
  url: github:rime/librime.git
  track: '[0-9]*'
  ref: 1.18.0-0-g1c0a468e7fff2b2763400abe1e892ed66d08b00e
- kind: git_repo
  url: github:hchunhui/librime-lua.git
  track: 'master'
  ref: lua-dev-build-17-230-g40a921789af817afbd8691a2f2a08b63812f1cc0
  directory: plugins/lua
# librime logs through spdlog and builds only its bundled copy (the
# deps/spdlog submodule) so the library links it statically. Keep this on
# the commit librime's submodule pins.
- kind: git_repo
  url: github:gabime/spdlog.git
  track: 'v1.*'
  ref: v1.17.0-0-g79524ddd08a4ec981b7fea76afd08ee05f83755d
  directory: deps/spdlog

build-depends:
- freedesktop-sdk.bst:public-stacks/buildsystem-cmake.bst
- input/boost.bst
- freedesktop-sdk.bst:components/xorg-proto-xorgproto.bst
- freedesktop-sdk.bst:components/lua.bst
- freedesktop-sdk.bst:components/sed.bst

depends:
- freedesktop-sdk.bst:public-stacks/runtime-minimal.bst
- input/leveldb.bst
- input/marisa-trie.bst
- input/yaml-cpp.bst
- input/opencc.bst

variables:
  cmake-local: >-
    -DBUILD_TEST=OFF
    -DBUILD_DATA=OFF
    -DENABLE_TIMESTAMP=OFF
    -DBUILD_MERGED_PLUGINS=ON

environment:
  PKG_CONFIG_PATH: '%{build-root}/pkgconfig'

config:
  configure-commands:
    (<):
    # The SDK Lua pkg-config file includes its installation staging prefix.
    - mkdir -p pkgconfig
    - sed 's|/buildstream-install||g' %{libdir}/pkgconfig/lua.pc > pkgconfig/lua.pc
  install-commands:
    (>):
    - install -Dm644 LICENSE %{install-root}%{datadir}/licenses/librime/LICENSE
    - install -Dm644 plugins/lua/LICENSE %{install-root}%{datadir}/licenses/librime-lua/LICENSE
    # The SDK provides static Lua; its header contains the full MIT notice.
    - install -Dm644 %{includedir}/lua.h %{install-root}%{datadir}/licenses/lua/lua.h
