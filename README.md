<p align="center"><picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/logo/mercury-wordmark-on-dark.svg">
  <source media="(prefers-color-scheme: light)" srcset="assets/logo/mercury-wordmark-on-light.svg">
  <img src="assets/logo/mercury-wordmark.svg" alt="mercury" width="480">
</picture></p>

# Mercury

A personal bootc OCI desktop: **niri** + **Triton**, assembled
entirely from source with [BuildStream 2](https://buildstream.build/) on a
GNOME-OS-style base (gnome-build-meta + freedesktop-sdk).

Mercury is a source-built fork (in the copy sense) of
[projectbluefin/dakota](https://github.com/projectbluefin/dakota) — the
Bluefin flagship re-imagined from source — itself descended from
[neptuno](https://github.com/projectbluefin/neptuno)-era experiments.
Credit for the build machinery, element layout, and patch discipline goes
to the dakota maintainers.

## What it is

- niri scrollable-tiling Wayland compositor with the Triton desktop shell. [Triton](https://github.com/projectsolstice/triton)
- System libraries and toolchain from freedesktop-sdk, desktop stack from
  gnome-build-meta — no RPMs, no Containerfile, no dnf
- Baseline x86-64 builds that reuse GNOME OS and freedesktop-sdk artifacts
- systemd-boot, Secure Boot signed, on bootc's composefs backend
- Atomic image updates via `bootc`, pinned or rolled back by tag

## Install / update

Mercury uses bootc's composefs backend, not ostree
([ADR 0001](docs/adr/0001-sealed-uki-boot.md)). bootc cannot move an
ostree-backed install to composefs, so `bootc switch` from another bootc
image does not work: install fresh, onto a btrfs root.

```bash
# Install to a disk from any machine with podman (wipes the disk):
sudo podman run --rm --privileged --pid=host \
    -v /dev:/dev -v /var/lib/containers:/var/lib/containers \
    --security-opt label=type:unconfined_t \
    ghcr.io/projectsolstice/mercury:latest \
    bootc install to-disk --wipe /dev/sdX

# Then, on the installed system:
bootc upgrade
```

Images publish as `:latest` plus an immutable `:VERSION.DATE` tag per build;
a `:<commit-sha>` tag is kept for exact reproduction. Roll back by switching
to a dated tag: the composefs backend has no automatic rollback yet.

## Secure Boot

CI signs the kernel, its modules, systemd-boot and fwupd's EFI loader with
Mercury's Secure Boot key, and boots through Fedora's shim. Enrolling the
key is opt-in on the installed system:
`sudo /usr/libexec/mercury-secure-boot enroll`.

## Verify

Images are signed keylessly with cosign. See [SECURITY.md](SECURITY.md) for
the exact `cosign verify` invocation.

## Building

```bash
just build                     # BST build of oci/mercury.bst
just export                    # export the OCI image into podman
just boot-test                 # boot smoke test in an ephemeral VM
just generate-bootable-image   # install to bootable.raw; boot it with just boot-vm
```

Requires podman, just, ~100 GB disk. See [AGENTS.md](AGENTS.md) for the full
workflow and [docs/build.md](docs/build.md) for details.

## Scope

Personal single-maintainer project. No aarch64, no NVIDIA variant, no
gaming spin, no stable/next streams — one rolling `:latest`.

## Known gaps

See the [open issues](https://github.com/projectsolstice/mercury/issues).
