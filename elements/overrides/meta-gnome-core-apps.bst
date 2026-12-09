# Core native GNOME desktop apps kept on the image rather than Flatpak
# (host/filesystem integration and up-to-date Nautilus/Files, Disks, Disk
# Usage Analyzer, and Text Editor, plus GVfs and video thumbnails for Files).

kind: stack
description: |
  Core native desktop applications kept on the Mercury image.

depends:
  - gnome-build-meta.bst:core/baobab.bst
  - gnome-build-meta.bst:core/gnome-disk-utility.bst
  - gnome-build-meta.bst:core/gnome-text-editor.bst
  - gnome-build-meta.bst:core/gst-thumbnailers.bst
  - gnome-build-meta.bst:core/gvfs-daemon.bst
  - gnome-build-meta.bst:core/nautilus.bst
