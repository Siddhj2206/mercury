# List available commands
[group('info')]
[doc('List available recipes')]
default:
    @just --list

# ── Configuration ─────────────────────────────────────────────────────
export image_name := env("BUILD_IMAGE_NAME", "mercury")
export image_tag := env("BUILD_IMAGE_TAG", "latest")

# Secure Boot signing, with the key in files/boot-keys/private/.
export secure_boot_signing := env("BUILD_SECURE_BOOT_SIGNING", "false")
export base_dir := env("BUILD_BASE_DIR", ".")
export filesystem := env("BUILD_FILESYSTEM", "btrfs")

# BuildStream container image used by local runs and CI, pinned by digest.
# Renovate proposes bumps (.github/renovate.json5); a new BuildStream can
# change cache keys, so a bump runs the full build before it lands.
export bst2_image := env("BST2_IMAGE", "registry.gitlab.com/freedesktop-sdk/infrastructure/freedesktop-sdk-docker-images/bst2:latest@sha256:1fd500d753dc87d74bfd53c10d6bd45be1ecfe078952db6c576f5534a44185db")

# Rootful podman storage needs sudo for any user other than root.
export SUDO_CMD := if `id -u` == "0" { "" } else { "sudo" }

# VM settings
export vm_ram := env("VM_RAM", "8192")
export vm_cpus := env("VM_CPUS", "4")

# OCI metadata (dynamic labels)
export OCI_IMAGE_CREATED := env("OCI_IMAGE_CREATED", "")
export OCI_IMAGE_REVISION := env("OCI_IMAGE_REVISION", "")
# Empty means the export date, the same value written to os-release.
export OCI_IMAGE_VERSION := env("OCI_IMAGE_VERSION", "")

# ── BuildStream wrapper ──────────────────────────────────────────────
# Runs any bst command inside the bst2 container via podman.
# CPU baseline comes from project.conf: baseline x86_64 (matches upstream caches).
# For an uncached x86_64-v3 build, set BST_FLAGS="-o x86_64_v3 true".
# Set BST_FLAGS to append flags (e.g. --config ...).
# Set BST_FLAGS_OVERRIDE to replace all default/appended flags.
# BST_RUNNER may name an executable alternate runner (also used by isolated tests).
# It receives the recipe arguments unchanged and handles its own flags/environment.
# Usage: just bst build oci/mercury.bst
#        just bst show oci/mercury.bst
#        BST_FLAGS="--config /src/buildstream-ci.conf" just bst build oci/mercury.bst
[group('build')]
[doc('Run bst inside the pinned bst2 container')]
[positional-arguments]
bst *ARGS:
    #!/usr/bin/env bash
    set -euo pipefail
    if [ -n "${BST_RUNNER:-}" ]; then
        exec "$BST_RUNNER" "$@"
    fi
    mkdir -p "${HOME}/.cache/buildstream"
    if [ -n "${BST_FLAGS_OVERRIDE:-}" ]; then
        EFFECTIVE_BST_FLAGS="${BST_FLAGS_OVERRIDE}"
    else
        EFFECTIVE_BST_FLAGS="${BST_FLAGS:-}"
        if [[ ! " ${EFFECTIVE_BST_FLAGS} " =~ [[:space:]]--no-interactive([[:space:]]|$) ]]; then
            EFFECTIVE_BST_FLAGS="${EFFECTIVE_BST_FLAGS} --no-interactive"
        fi
        if [[ ! " ${EFFECTIVE_BST_FLAGS} " =~ [[:space:]]-o[[:space:]]+secure_boot_signing[[:space:]]+(true|false)([[:space:]]|$) ]]; then
            EFFECTIVE_BST_FLAGS="${EFFECTIVE_BST_FLAGS} -o secure_boot_signing {{secure_boot_signing}}"
        fi
    fi

    # BST_FLAGS allows appending --no-interactive, --config, etc.
    # BST_PODMAN_EXTRA_ARGS allows extra podman flags (e.g. CI mounts a
    # hotfixed BST module over the image copy). Word-splitting is
    # intentional here (flags are space-separated).
    # --pids-limit=-1: podman's default cap (2048) counts threads, and
    # buildbox-casd plus parallel builders exceed it (posix_spawn EAGAIN).
    # shellcheck disable=SC2086
    podman run --rm \
        --privileged \
        --pids-limit=-1 \
        --device /dev/fuse \
        --network=host \
        ${BST_PODMAN_EXTRA_ARGS:-} \
        -v "{{justfile_directory()}}:/src:rw" \
        -v "${HOME}/.cache/buildstream:/root/.cache/buildstream:rw" \
        -w /src \
        "{{bst2_image}}" \
        bash -c 'bst --colors "$@"' -- ${EFFECTIVE_BST_FLAGS} "$@"

# Mercury's artifact cache: a localhost BuildStream remote (Remote Asset +
# CAS) that stores one pack per artifact in ghcr. It pulls lazily, banks each
# artifact as it is pushed, refuses source pushes, and skips artifacts the
# public caches already serve. Add `- url: http://127.0.0.1:50051` to a
# BuildStream config's artifact servers to use it.
# Env: CACHE_REPO, CACHE_PUSH=1 (needs REGISTRY_USER/REGISTRY_TOKEN),
#      CACHE_PROXY_STORE (pack scratch dir), CACHE_PROXY_LOG (stop: log copy).
[group('build')]
[doc('Start or stop the ghcr-backed BuildStream artifact cache proxy')]
cache-proxy action="start":
    #!/usr/bin/env bash
    set -euo pipefail
    name=bst-cache-proxy
    running() { [ -n "$(podman ps -q --filter "name=^${name}$" --filter status=running)" ]; }
    case "{{action}}" in
        start) ;;
        stop)
            if [ -n "${CACHE_PROXY_LOG:-}" ]; then podman logs "$name" > "$CACHE_PROXY_LOG" 2>&1 || true; fi
            podman rm -f "$name" >/dev/null 2>&1 || true
            exit 0 ;;
        *) echo "usage: just cache-proxy [start|stop]" >&2; exit 2 ;;
    esac
    store="${CACHE_PROXY_STORE:-${HOME}/.cache/mercury-bst-cache-proxy}"
    mkdir -p "$store" "${HOME}/.cache/buildstream"
    podman rm -f "$name" >/dev/null 2>&1 || true
    # label=disable: the proxy reads casd's object store from the bind mount.
    podman run -d --name "$name" --security-opt label=disable --network=host \
        -v "${HOME}/.cache/buildstream:/bstcache:ro" \
        -v "${store}:/store" \
        -v "{{justfile_directory()}}/scripts:/scripts:ro" \
        -e CACHE_REPO="${CACHE_REPO:-ghcr.io/projectsolstice/mercury-bst-cache}" \
        -e CACHE_PUSH="${CACHE_PUSH:-0}" \
        -e REGISTRY_USER -e REGISTRY_TOKEN -e CACHE_SOURCE \
        -e UPSTREAMS="https://gbm.gnome.org:11003,https://cache.freedesktop-sdk.io:11001" \
        -e USED_LOG=/store/used.log \
        "{{bst2_image}}" python3 /scripts/bst_ghcr_cache.py >/dev/null
    for _ in $(seq 120); do
        if podman logs "$name" 2>&1 | grep -q "serving on"; then podman logs "$name"; exit 0; fi
        running || { podman logs "$name" >&2; echo "cache proxy exited" >&2; exit 1; }
        sleep 1
    done
    podman logs "$name" >&2
    echo "cache proxy did not start within 120 s" >&2
    exit 1

# Runs in the bst2 container, which has grpcio and BuildStream's protos.
[group('check')]
[doc('Test the artifact cache proxy against a fake registry')]
test-cache-proxy:
    podman run --rm --security-opt label=disable --network=none \
        -v "{{justfile_directory()}}/scripts:/scripts:ro" \
        -e PYTHONDONTWRITEBYTECODE=1 \
        "{{bst2_image}}" python3 -m unittest /scripts/test_bst_ghcr_cache.py

# Generate the Mercury Secure Boot key pair. The certificate is public and
# committed; the kernel trusts it for modules, and users enroll it as a MOK.
# The private key stays in the gitignored files/boot-keys/private/ and goes
# into the publish CI secret. `just secure-boot-keygen test` makes a
# throwaway pair for local signing builds; never commit a test certificate.
[group('maintain')]
[doc('Generate a Secure Boot key pair (release or test)')]
secure-boot-keygen kind="release":
    #!/usr/bin/env bash
    set -euo pipefail
    key=files/boot-keys/private/secure-boot.key
    cert=files/boot-keys/modules/linux-module-cert.crt
    if [ -e "$key" ] || [ -e "$cert" ]; then
        echo "Refusing to overwrite $key or $cert; move them aside first." >&2
        exit 1
    fi
    case "{{kind}}" in
        release) cn="Mercury Secure Boot Signing Key" ;;
        test) cn="TEST Mercury Secure Boot Signing Key - do not ship" ;;
        *) echo "kind must be release or test" >&2; exit 1 ;;
    esac
    conf="$(mktemp)"
    trap 'rm -f "$conf"' EXIT
    cat > "$conf" <<EOF
    [req]
    distinguished_name = dn
    prompt = no
    x509_extensions = ext
    [dn]
    O = Project Solstice
    OU = Mercury
    CN = $cn
    [ext]
    basicConstraints = critical,CA:FALSE
    keyUsage = digitalSignature
    extendedKeyUsage = codeSigning
    subjectKeyIdentifier = hash
    authorityKeyIdentifier = keyid
    EOF
    (umask 077 && openssl req -x509 -new -quiet -config "$conf" -newkey rsa:4096 \
        -sha256 -nodes -days 36500 -keyout "$key" -out "$cert")
    chmod 644 "$cert"
    openssl x509 -in "$cert" -noout -subject -enddate -fingerprint -sha256
    echo "Private key: $key (never commit; store it as the MERCURY_SECURE_BOOT_KEY secret)"

# Update CI-managed source pins locally; never commit, push, or open a PR.
[group('maintain')]
[doc('Update CI-managed source pins locally (never commits)')]
[positional-arguments]
update-sources *FLAGS:
    python3 scripts/update_sources.py "$@"

# The Python test suites Validate (.github/workflows/validate.yml) runs.
# Register a new suite here or CI never runs it.
[group('check')]
[doc('Run the Python test suites CI enforces')]
test:
    python3 -m unittest scripts.test_ownership_metadata scripts.test_ownership_oci scripts.test_ownership_overlay scripts.test_ownership_recipes scripts.test_oci_append_layer
    python3 -m unittest scripts.test_update_sources scripts.test_update_pr
    python3 -m unittest scripts.test_libvirt_packaging scripts.test_bst_wrapper scripts.test_prune_bst_cache
    python3 -m unittest scripts.test_mercury_install scripts.test_build_iso scripts.test_oobe scripts.test_system_defaults

# Local stand-in for Validate: the test suites plus a graph check. CI runs
# its own steps, so register CI-facing checks in `test` or validate.yml.
[group('check')]
[doc('Run the CI test suites plus bst show of the full graph')]
validate:
    just test
    just bst show --deps all oci/mercury.bst

# ── Build ─────────────────────────────────────────────────────────────
# Build the OCI image and load it into podman.
#
# Usage: just build   # builds oci/mercury.bst and exports {{image_name}}:{{image_tag}}
[group('build')]
[doc('Build oci/mercury.bst and load it into podman')]
build:
    #!/usr/bin/env bash
    set -euo pipefail

    ELEMENT="oci/mercury.bst"
    echo "==> Building $ELEMENT with BuildStream (inside bst2 container)..."
    just bst build "$ELEMENT"

    just export

# ── Export ─────────────────────────────────────────────────────────────
# Check out the built OCI image from BuildStream and load it into podman.
# Assumes the matching `just bst build` has already completed.
# Used by: `just build` (after building) and CI (as a separate step).
[group('build')]
[doc('Check out the built OCI image from BuildStream into podman')]
export:
    #!/usr/bin/env bash
    set -euo pipefail

    ELEMENT="oci/mercury.bst"
    FINAL_NAME="{{image_name}}"
    FINAL_TAG="{{image_tag}}"

    echo "==> Exporting OCI image ($ELEMENT → ${FINAL_NAME}:${FINAL_TAG})..."
    rm -rf .build-out .build-ownership-source
    just bst artifact checkout "$ELEMENT" --directory /src/.build-out
    SIDECAR=.build-out/.mercury/ownership-final.json
    if [ ! -f "$SIDECAR" ] || [ -L "$SIDECAR" ]; then
        echo "ERROR: $ELEMENT did not produce a regular ownership sidecar" >&2
        exit 1
    fi
    mkdir -p .build-ownership-source
    cp --no-dereference "$SIDECAR" .build-ownership-source/ownership-final.json

    # Load the two-layer OCI image (base + boot layer) and squash it; chunkify
    # splits the squashed root into content-addressed layers afterwards.
    echo "==> Loading and squashing OCI image..."
    IMAGE_ID=$($SUDO_CMD podman pull -q oci:.build-out)
    IMAGE_ID=${IMAGE_ID#sha256:}
    if [[ ! "$IMAGE_ID" =~ ^[0-9a-f]{64}$ ]]; then
        echo "ERROR: Podman returned an invalid loaded image ID: $IMAGE_ID" >&2
        exit 1
    fi
    mv .build-ownership-source/ownership-final.json ".build-ownership-source/${IMAGE_ID}.json"
    rm -rf .build-out .build-ownership-source/ownership-final.json

    # One build date for both the version label and os-release, so
    # `bootc status` and /usr/lib/os-release always agree.
    DATE_TAG="$(date -u +%Y%m%d)"

    # Build label arguments for dynamic OCI metadata
    LABEL_ARGS=""
    if [ -n "${OCI_IMAGE_CREATED}" ]; then
        LABEL_ARGS="${LABEL_ARGS} --label org.opencontainers.image.created=${OCI_IMAGE_CREATED}"
    fi
    if [ -n "${OCI_IMAGE_REVISION}" ]; then
        LABEL_ARGS="${LABEL_ARGS} --label org.opencontainers.image.revision=${OCI_IMAGE_REVISION}"
    fi
    LABEL_ARGS="${LABEL_ARGS} --label org.opencontainers.image.version=${OCI_IMAGE_VERSION:-$DATE_TAG}"

    # Squash, inject the build-date VERSION_ID, and apply dynamic labels.
    # BST has no string option type, so os-release.bst sets VERSION_ID to "0"
    # and export replaces it, after the BST cache key is fixed.
    # Preserve the deterministic source mtimes. sed -i changes the parent
    # directory mtime, which otherwise invalidates every Chunkah layer that
    # carries /usr/lib metadata even when its component files are unchanged.
    # shellcheck disable=SC2016,SC2086
    printf 'FROM %s\nRUN OS_RELEASE_MTIME="$(stat -c %%y /usr/lib/os-release)" \\\n    && USR_LIB_MTIME="$(stat -c %%y /usr/lib)" \\\n    && sed -i "s/^VERSION_ID=.*/VERSION_ID=\\"%s\\"/" /usr/lib/os-release \\\n    && sed -i "s/^IMAGE_VERSION=.*/IMAGE_VERSION=\\"%s\\"/" /usr/lib/os-release \\\n    && touch -d "$OS_RELEASE_MTIME" /usr/lib/os-release \\\n    && touch -d "$USR_LIB_MTIME" /usr/lib\n' "$IMAGE_ID" "$DATE_TAG" "$DATE_TAG" \
        | $SUDO_CMD podman build --pull=never --security-opt label=type:unconfined_t --squash-all ${LABEL_ARGS} --iidfile .build-ownership-source/final-image-id -t "${FINAL_NAME}:${FINAL_TAG}" -f - .
    $SUDO_CMD podman rmi "$IMAGE_ID" || true

    # Validate the actual squashed root once and bind its generated TSV to the
    # immutable final image ID. Chunkify refuses any tag-only/stale manifest.
    FINAL_IMAGE_ID=$(cat .build-ownership-source/final-image-id)
    FINAL_IMAGE_ID=${FINAL_IMAGE_ID#sha256:}
    if [[ ! "$FINAL_IMAGE_ID" =~ ^[0-9a-f]{64}$ ]]; then
        echo "ERROR: Podman returned an invalid final image ID: $FINAL_IMAGE_ID" >&2
        exit 1
    fi
    OWNERSHIP_DIR=".build-ownership/${FINAL_IMAGE_ID}"
    rm -rf "$OWNERSHIP_DIR"
    mkdir -p "$OWNERSHIP_DIR"
    cp ".build-ownership-source/${IMAGE_ID}.json" "$OWNERSHIP_DIR/ownership-source.json"
    MOUNT=$($SUDO_CMD podman image mount "$FINAL_IMAGE_ID")
    cleanup_ownership() { $SUDO_CMD podman image umount "$FINAL_IMAGE_ID" >/dev/null 2>&1 || true; }
    trap cleanup_ownership EXIT
    OWNERSHIP_ARCH=$($SUDO_CMD podman image inspect --format '{{"{{"}}.Architecture{{"}}"}}' "$FINAL_IMAGE_ID")
    # The mounted root belongs to the same privileged store as Podman. Hashing
    # root-only files must use that privilege too, not the invoking user's UID.
    $SUDO_CMD python3 scripts/ownership_metadata.py rebind-exported \
        --root "$MOUNT" --sidecar "$OWNERSHIP_DIR/ownership-source.json" \
        --image-id "$FINAL_IMAGE_ID" --arch "$OWNERSHIP_ARCH" \
        --output "$OWNERSHIP_DIR/ownership-final.json" \
        --manifest "$OWNERSHIP_DIR/fakecap-manifest.tsv"
    if [ -n "$SUDO_CMD" ]; then
        $SUDO_CMD chown --reference="$OWNERSHIP_DIR" \
            "$OWNERSHIP_DIR/ownership-final.json" "$OWNERSHIP_DIR/fakecap-manifest.tsv"
    fi
    printf '%s\n' "$FINAL_IMAGE_ID" > "$OWNERSHIP_DIR/image-id"
    cleanup_ownership
    trap - EXIT
    rm -rf .build-ownership-source

    echo "==> Export complete. Image loaded as ${FINAL_NAME}:${FINAL_TAG}"
    $SUDO_CMD podman images | grep -E "{{image_name}}|REPOSITORY" || true

# Push exported image to a local zot registry for lab testing.
[group('build')]
[doc('Push the exported image to a local zot registry')]
push-local registry="localhost:5000":
    #!/usr/bin/env bash
    set -euo pipefail

    SOURCE_REF="{{image_name}}:{{image_tag}}"
    TARGET_REF="{{registry}}/{{image_name}}:{{image_tag}}"

    if ! $SUDO_CMD podman image exists "$SOURCE_REF"; then
        echo "ERROR: Image '$SOURCE_REF' not found in podman." >&2
        echo "Run 'just export' first." >&2
        exit 1
    fi

    trap '$SUDO_CMD podman rmi "$TARGET_REF" >/dev/null 2>&1 || true' EXIT

    echo "==> Tagging $SOURCE_REF as $TARGET_REF"
    $SUDO_CMD podman tag "$SOURCE_REF" "$TARGET_REF"
    echo "==> Pushing $TARGET_REF"
    $SUDO_CMD podman push "$TARGET_REF"

# ── Clean ─────────────────────────────────────────────────────────────
# Remove generated artifacts (disk image, ISO, OVMF vars, build output).
[group('build')]
[doc('Remove generated disk images, ISO, OVMF vars and build output')]
clean:
    rm -f bootable.raw .ovmf-vars.fd mercury-live.iso install-test.raw install-test-luks.raw install-test-serial.log install-test-vars.fd
    rm -rf .build-out .build-ownership .build-ownership-source logs/boot-test

# ── Offline Live ISO ──────────────────────────────────────────────────
# Build an offline UEFI live installer ISO (mercury-live.iso) from a local
# OCI image (built via `just export` or pulled from GHCR). Runs
# mksquashfs/xorriso/mtools/dosfstools inside a cached Alpine tools container
# automatically when not installed on the host.
[group('build')]
[doc('Build the offline UEFI live installer ISO from a local OCI image')]
iso output="mercury-live.iso" image=("localhost/" + image_name + ":" + image_tag):
    #!/usr/bin/env bash
    set -euo pipefail
    if podman image exists "{{image}}" 2>/dev/null || [[ "{{image}}" != localhost/* ]]; then
        python3 scripts/build_iso.py --no-sudo --image "{{image}}" --output "{{output}}"
    else
        $SUDO_CMD python3 scripts/build_iso.py --image "{{image}}" --output "{{output}}"
    fi

# -it only with a terminal: CI has none, and podman refuses -t without one.
[group('build')]
[doc('Run a bootc command from the built image (privileged)')]
bootc *ARGS:
    sudo podman run \
        --rm --privileged --pid=host \
        $([ -t 0 ] && echo -it) \
        -v /var/lib/containers:/var/lib/containers \
        -v /dev:/dev \
        -v "{{base_dir}}:/data" \
        --security-opt label=type:unconfined_t \
        "{{image_name}}:{{image_tag}}" bootc {{ARGS}}

# ── Generate bootable disk image ─────────────────────────────────────
# Installs the loaded {{image_name}}:{{image_tag}} image to a disk image.
[group('vm')]
[doc('Install the built image to a raw disk image')]
generate-bootable-image $base_dir=base_dir $filesystem=filesystem:
    #!/usr/bin/env bash
    set -euo pipefail

    FINAL_NAME="{{image_name}}"

    REF="${FINAL_NAME}:{{image_tag}}"
    if ! sudo podman image exists "$REF"; then
        echo "ERROR: Image '$REF' not found in podman." >&2
        echo "Run 'just build' first to build and export the OCI image." >&2
        exit 1
    fi

    if [ ! -e "${base_dir}/bootable.raw" ] ; then
        echo "==> Creating 30G sparse disk image..."
        fallocate -l 30G "${base_dir}/bootable.raw"
    fi

    echo "==> Installing $REF to disk image via bootc..."
    BUILD_IMAGE_NAME="$FINAL_NAME" just bootc install to-disk \
        --via-loopback /data/bootable.raw \
        --filesystem "${filesystem}" \
        --wipe \
        --bootloader systemd \
        --karg systemd.firstboot=no

    echo "==> Bootable disk image ready: ${base_dir}/bootable.raw"
    sync

# ── Boot VM ──────────────────────────────────────────────────────────
# Boot the raw disk image under UEFI with the host's QEMU and OVMF.
[group('vm')]
[doc('Boot the raw disk image in QEMU')]
boot-vm $base_dir=base_dir:
    #!/usr/bin/env bash
    set -euo pipefail

    DISK=$(realpath "{{base_dir}}/bootable.raw")
    if [ ! -e "$DISK" ]; then
        echo "ERROR: ${DISK} not found. Run 'just generate-bootable-image' first." >&2
        exit 1
    fi
    command -v qemu-system-x86_64 &>/dev/null || { echo "ERROR: qemu-system-x86_64 not installed" >&2; exit 1; }

    OVMF_CODE=""
    for candidate in \
        /usr/share/edk2/ovmf/OVMF_CODE.fd \
        /usr/share/OVMF/OVMF_CODE.fd \
        /usr/share/OVMF/OVMF_CODE_4M.fd \
        /usr/share/edk2/x64/OVMF_CODE.4m.fd \
        /usr/share/qemu/OVMF_CODE.fd; do
        if [ -f "$candidate" ]; then
            OVMF_CODE="$candidate"
            break
        fi
    done
    if [ -z "$OVMF_CODE" ]; then
        echo "ERROR: OVMF firmware not found. Install edk2-ovmf (Fedora) or ovmf (Debian/Ubuntu)." >&2
        exit 1
    fi

    # OVMF_VARS must be writable: use a local copy.
    OVMF_VARS="{{base_dir}}/.ovmf-vars.fd"
    if [ ! -e "$OVMF_VARS" ]; then
        OVMF_VARS_SRC=""
        for candidate in \
            /usr/share/edk2/ovmf/OVMF_VARS.fd \
            /usr/share/OVMF/OVMF_VARS.fd \
            /usr/share/OVMF/OVMF_VARS_4M.fd \
            /usr/share/edk2/x64/OVMF_VARS.4m.fd \
            /usr/share/qemu/OVMF_VARS.fd; do
            if [ -f "$candidate" ]; then
                OVMF_VARS_SRC="$candidate"
                break
            fi
        done
        if [ -z "$OVMF_VARS_SRC" ]; then
            echo "ERROR: OVMF_VARS not found alongside OVMF_CODE." >&2
            exit 1
        fi
        cp "$OVMF_VARS_SRC" "$OVMF_VARS"
    fi

    echo "==> Booting ${DISK} in QEMU (UEFI, KVM)..."
    echo "    Firmware: ${OVMF_CODE}"
    echo "    RAM: {{vm_ram}}M, CPUs: {{vm_cpus}}"
    echo ""

    qemu-system-x86_64 \
        -enable-kvm \
        -m "{{vm_ram}}" \
        -cpu host \
        -smp "{{vm_cpus}}" \
        -drive file="${DISK}",format=raw,if=virtio \
        -drive if=pflash,format=raw,readonly=on,file="${OVMF_CODE}" \
        -drive if=pflash,format=raw,file="${OVMF_VARS}" \
        -device virtio-vga \
        -display gtk \
        -device virtio-keyboard \
        -device virtio-mouse \
        -device virtio-net-pci,netdev=net0 \
        -netdev user,id=net0,hostfwd=tcp:127.0.0.1:2222-:22 \
        -chardev stdio,id=char0,mux=on,signal=off \
        -serial chardev:char0 \
        -serial chardev:char0 \
        -mon chardev=char0

[group('vm')]
[doc('Install the image via mercury-install (unencrypted + LUKS2), boot in QEMU, check composefs + OOBE + graphical.target')]
install-test $base_dir=base_dir:
    #!/usr/bin/env bash
    # The real install path: exercises mercury-install (GPT + ESP + btrfs +
    # bootc install to-filesystem) for both unencrypted and LUKS2 installs,
    # and boots the unencrypted disk under UEFI to verify composefs,
    # graphical.target, and first-boot OOBE activation. Needs
    # qemu-system-x86_64, OVMF and KVM. INSTALL_TEST_TIMEOUT is in seconds.
    set -euo pipefail
    REF="{{image_name}}:{{image_tag}}"
    sudo podman image exists "$REF" || { echo "ERROR: $REF not in podman; run 'just build'" >&2; exit 1; }
    disk="${base_dir}/install-test.raw"
    luks_disk="${base_dir}/install-test-luks.raw"
    log="${base_dir}/install-test-serial.log"
    vars="${base_dir}/install-test-vars.fd"
    rm -f "$disk" "$luks_disk" "$log" "$vars"
    fallocate -l 30G "$disk"

    lo=""
    lo_luks=""
    qpid=""
    verify_script=""
    verify_unit=""
    cleanup_install_test() {
        [ -n "$qpid" ] && $SUDO_CMD kill "$qpid" 2>/dev/null || true
        [ -n "$lo" ] && sudo losetup -d "$lo" 2>/dev/null || true
        [ -n "$lo_luks" ] && sudo losetup -d "$lo_luks" 2>/dev/null || true
        rm -f "$luks_disk" "$verify_script" "$verify_unit"
    }
    trap cleanup_install_test EXIT

    lo=$(sudo losetup -f --show -P "$disk")
    echo "==> Installing $REF via mercury-install (unencrypted) to $lo..."
    sudo podman run --rm --privileged --pid=host --ipc=host \
        -v /dev:/dev \
        -v /var/lib/containers:/var/lib/containers \
        --security-opt label=type:unconfined_t \
        "$REF" \
        /usr/libexec/mercury/mercury-install run \
            --disk "$lo" \
            --allow-loop \
            --generic-image \
            --source-imgref "containers-storage:localhost/${REF}" \
            --target-imgref ghcr.io/projectsolstice/mercury:latest \
            --no-wifi-handoff \
            --extra-karg console=ttyS0 \
            --extra-karg ignore_loglevel \
            --extra-karg systemd.show_status=true \
            --extra-karg systemd.log_target=console \
            --json
    sudo losetup -d "$lo"; lo=""

    # Verify LUKS2 whole-disk install path (formatting, cryptsetup open/close,
    # rd.luks.name karg in BLS entry on ESP).
    fallocate -l 30G "$luks_disk"
    lo_luks=$(sudo losetup -f --show -P "$luks_disk")
    echo "==> Installing $REF via mercury-install (LUKS2) to $lo_luks..."
    passfile="$(mktemp)"
    chmod 0600 "$passfile"
    printf 'mercury-test-passphrase\n' > "$passfile"
    sudo podman run --rm --privileged --pid=host --ipc=host \
        -v /dev:/dev \
        -v /var/lib/containers:/var/lib/containers \
        -v "${passfile}:/run/passphrase:ro" \
        --security-opt label=type:unconfined_t \
        --entrypoint /bin/bash "$REF" -c '
            exec 3</run/passphrase
            /usr/libexec/mercury/mercury-install run \
                --disk "'"$lo_luks"'" \
                --allow-loop \
                --generic-image \
                --encrypt \
                --passphrase-fd 3 \
                --source-imgref "containers-storage:localhost/'"$REF"'" \
                --target-imgref ghcr.io/projectsolstice/mercury:latest \
                --no-wifi-handoff \
                --json
        '
    rm -f "$passfile"
    sudo podman run --rm --privileged -v /dev:/dev "$REF" cryptsetup isLuks "${lo_luks}p2"
    esp_mnt=$(mktemp -d)
    sudo mount -o ro "${lo_luks}p1" "$esp_mnt"
    if ! sudo grep -rqs "rd.luks.name=" "$esp_mnt/loader/entries"; then
        sudo umount "$esp_mnt"; rmdir "$esp_mnt"
        echo "FAIL: LUKS2 install did not write rd.luks.name= to ESP loader entries" >&2
        exit 1
    fi
    sudo umount "$esp_mnt"; rmdir "$esp_mnt"
    echo "PASS: mercury-install LUKS2 volume and rd.luks.name= BLS entry verified"
    sudo losetup -d "$lo_luks"; lo_luks=""
    rm -f "$luks_disk"

    # Read every composefs object on the host before booting: fs-verity
    # turns a corrupted block into EIO, which separates install-time damage
    # from damage the installed system does at runtime.
    echo "==> Verifying composefs objects on the installed disk..."
    lo=$(sudo losetup -f --show -P -r "$disk")
    mnt=$(mktemp -d)
    if sudo mount -o ro "${lo}p2" "$mnt"; then
        total=$(sudo find "$mnt" -path '*/composefs/objects/*' -type f | wc -l)
        bad=$(sudo find "$mnt" -path '*/composefs/objects/*' -type f -print0 \
            | sudo xargs -0 -r -n 256 cat 2>&1 >/dev/null | grep -c 'Input/output error' || true)
        echo "    ${total} objects, ${bad} unreadable"
        sudo umount "$mnt"
    else
        echo "    could not mount ${lo}p2" >&2
    fi
    rmdir "$mnt"
    sudo losetup -d "$lo"; lo=""

    # Inject a temporary oneshot verification unit into the throwaway installed
    # disk's writable /etc via `bootc install mount` (composefs-native has no
    # /ostree/deploy) so a single UEFI boot exercises both the real install
    # (composefs + OOBE) and all runtime service/config/homed assertions.
    echo "==> Staging runtime verification unit on installed disk..."
    verify_script=$(mktemp)
    verify_unit=$(mktemp)
    cat > "$verify_script" <<'VERIFY_EOF'
    #!/usr/bin/env bash
    set -u
    echo "=== MERCURY_INSTALL_VERIFY_START ==="
    # Wait briefly for greetd to launch triton under graphical.target.
    for _ in $(seq 1 15); do
        pgrep -u greeter -x triton >/dev/null 2>&1 && break
        sleep 1
    done
    CHECKS=(
        "graphical.target:systemctl is-active graphical.target"
        "greetd:systemctl is-active greetd.service"
        "plymouth:command -v plymouth plymouthd"
        "plymouth-theme:test -r /usr/share/plymouth/themes/spinner/spinner.plymouth -a -r /usr/share/plymouth/themes/spinner/watermark.png"
        "core-apps:command -v nautilus gnome-disks baobab gnome-text-editor"
        "boot-kargs:grep -qw quiet /proc/cmdline && grep -qw splash /proc/cmdline && grep -qw loglevel=3 /proc/cmdline && grep -qw rd.udev.log_level=3 /proc/cmdline"
        "bootc:bootc status"
        "zram:test -e /sys/block/zram0"
        "systemd-oomd:systemctl is-active systemd-oomd.service"
        "systemd-homed:systemctl is-active systemd-homed.service"
        "triton-greeter:pgrep -u greeter -x triton"
        "triton-session:systemctl --global is-enabled triton.service"
        "niri-defaults:niri validate --config /etc/skel/.config/niri/config.kdl"
        "niri-greeter-config:niri validate --config /etc/greetd/triton-niri.kdl"
        "niri-live-config:niri validate --config /usr/share/mercury/greetd/live-niri.kdl"
        "niri-oobe-config:niri validate --config /usr/share/mercury/greetd/oobe-niri.kdl"
        "oobe-helpers:test -x /usr/libexec/mercury/oobe-state -a -x /usr/libexec/mercury/mercury-oobe-finish -a -x /usr/bin/mercury-install"
        "pam-homed-greetd:grep -Fq pam_systemd_home.so /etc/pam.d/greetd"
        "pam-oo7-greetd:grep -Fq pam_oo7.so /etc/pam.d/greetd"
        "pam-homed-lock:grep -Fq pam_systemd_home.so /etc/pam.d/triton-lock"
        "homed-config:grep -Fq DefaultStorage=subvolume /usr/lib/systemd/homed.conf.d/10-mercury.conf"
        "triton-tools:command -v pactl rfkill curl gsettings gapplication passwd ddcutil xdg-open pkill"
        "triton-theming:test -r /usr/share/themes/adw-gtk3/gtk-3.0/gtk.css -a -r /usr/share/themes/adw-gtk3-dark/gtk-3.0/gtk.css"
        "script-tools:command -v jq zstd"
    )
    PASS=0
    FAIL=0
    for check in "${CHECKS[@]}"; do
        NAME="${check%%:*}"
        CMD="${check#*:}"
        if bash -c "$CMD" >/dev/null 2>&1; then
            echo "  PASS ${NAME}"
            PASS=$((PASS + 1))
        else
            echo "  FAIL ${NAME}"
            if [ "$NAME" = triton-greeter ]; then
                journalctl -b -t triton-greeter -t mercury-oobe --no-pager || true
            fi
            FAIL=$((FAIL + 1))
        fi
    done
    if mercury-install list-disks --json | python3 -c 'import json, sys; assert isinstance(json.load(sys.stdin)["disks"], list)' >/dev/null 2>&1; then
        echo "  PASS mercury-install-json"
        PASS=$((PASS + 1))
    else
        echo "  FAIL mercury-install-json"
        FAIL=$((FAIL + 1))
    fi
    if NEWPASSWORD=mercury-smoke-pass homectl create --storage=directory --shell=/usr/bin/bash mercurytest >/dev/null 2>&1 \
        && id mercurytest >/dev/null 2>&1 \
        && test -f /var/lib/systemd/home/mercurytest.identity \
        && homectl remove mercurytest >/dev/null 2>&1; then
        echo "  PASS homed-lifecycle"
        PASS=$((PASS + 1))
    else
        echo "  FAIL homed-lifecycle"
        FAIL=$((FAIL + 1))
    fi
    if [ "$FAIL" -eq 0 ]; then
        echo "MERCURY_INSTALL_VERIFY_PASS (${PASS} checks)"
    else
        echo "MERCURY_INSTALL_VERIFY_FAIL (${FAIL} failed, ${PASS} passed)"
    fi
    VERIFY_EOF
    cat > "$verify_unit" <<'UNIT_EOF'
    [Unit]
    Description=Mercury install-test runtime verification
    After=graphical.target greetd.service systemd-homed.service systemd-oomd.service

    [Service]
    Type=oneshot
    ExecStart=/bin/bash /etc/mercury-install-verify.sh
    StandardOutput=journal+console
    StandardError=journal+console

    [Install]
    WantedBy=graphical.target
    UNIT_EOF
    lo=$(sudo losetup -f --show -P "$disk")
    sudo podman run --rm --privileged --pid=host --ipc=host \
        -v /dev:/dev \
        -v "${verify_script}:/run/mercury-install-verify.sh:ro" \
        -v "${verify_unit}:/run/mercury-install-verify.service:ro" \
        --security-opt label=type:unconfined_t \
        --entrypoint /bin/bash "$REF" -euo pipefail -c '
            sysroot=/run/mercury-verify-sysroot
            deploy=/run/mercury-verify-deploy
            mkdir -p "$sysroot" "$deploy"
            cleanup() {
                umount -R "$deploy" 2>/dev/null || true
                umount "$sysroot/boot/efi" 2>/dev/null || true
                umount "$sysroot" 2>/dev/null || true
                rmdir "$deploy" "$sysroot" 2>/dev/null || true
            }
            trap cleanup EXIT
            mount -t btrfs "'"${lo}p2"'" "$sysroot"
            mkdir -p "$sysroot/boot/efi"
            mount -t vfat "'"${lo}p1"'" "$sysroot/boot/efi"
            bootc install mount --sysroot "$sysroot" --latest "$deploy"
            mkdir -p "$deploy/etc/systemd/system/graphical.target.wants"
            install -m 0755 /run/mercury-install-verify.sh "$deploy/etc/mercury-install-verify.sh"
            install -m 0644 /run/mercury-install-verify.service "$deploy/etc/systemd/system/mercury-install-verify.service"
            ln -sf ../mercury-install-verify.service "$deploy/etc/systemd/system/graphical.target.wants/mercury-install-verify.service"
            sync
        '
    rm -f "$verify_script" "$verify_unit"; verify_script=""; verify_unit=""
    sudo losetup -d "$lo"; lo=""

    code=""; vsrc=""
    for c in /usr/share/OVMF/OVMF_CODE_4M.fd /usr/share/edk2/ovmf/OVMF_CODE.fd /usr/share/OVMF/OVMF_CODE.fd /usr/share/edk2/x64/OVMF_CODE.4m.fd "${HOME}/.nix-profile/share/qemu/edk2-x86_64-code.fd"; do
        [ -e "$c" ] && { code="$c"; break; }
    done
    for v in /usr/share/OVMF/OVMF_VARS_4M.fd /usr/share/edk2/ovmf/OVMF_VARS.fd /usr/share/OVMF/OVMF_VARS.fd /usr/share/edk2/x64/OVMF_VARS.4m.fd "${HOME}/.nix-profile/share/qemu/edk2-i386-vars.fd"; do
        [ -e "$v" ] && { vsrc="$v"; break; }
    done
    [ -n "$code" ] && [ -n "$vsrc" ] || { echo "ERROR: OVMF firmware not found" >&2; exit 1; }
    cp "$vsrc" "$vars"

    echo "==> Booting the installed disk (serial log: $log)..."
    $SUDO_CMD qemu-system-x86_64 -enable-kvm -machine q35 -cpu host -m 4096 -smp 2 \
        -drive if=pflash,format=raw,readonly=on,file="$code" \
        -drive if=pflash,format=raw,file="$vars" \
        -drive file="$disk",format=raw,if=virtio \
        -display none -serial file:"$log" -monitor none &
    qpid=$!

    deadline=$(( $(date +%s) + ${INSTALL_TEST_TIMEOUT:-600} ))
    while ! sed 's/\x1b\[[0-9;?]*[ -\/]*[@-~]//g' "$log" 2>/dev/null | grep -Eaq "MERCURY_INSTALL_VERIFY_PASS|MERCURY_INSTALL_VERIFY_FAIL"; do
        if ! $SUDO_CMD kill -0 "$qpid" 2>/dev/null; then echo "FAIL: VM exited before verification completed" >&2; tail -80 "$log" >&2; exit 1; fi
        if [ "$(date +%s)" -ge "$deadline" ]; then echo "FAIL: verification did not finish in time" >&2; tail -80 "$log" >&2; exit 1; fi
        sleep 5
    done
    sed 's/\x1b\[[0-9;?]*[ -\/]*[@-~]//g' "$log" | awk '/MERCURY_INSTALL_VERIFY_START/,/MERCURY_INSTALL_VERIFY_(PASS|FAIL)/'
    if grep -aq "MERCURY_INSTALL_VERIFY_FAIL" "$log"; then
        echo "FAIL: runtime verification checks failed on installed image" >&2
        exit 1
    fi
    if ! grep -aq "Queued start job for default target graphical.target" "$log"; then
        echo "FAIL: the default target is not graphical.target" >&2
        exit 1
    fi
    if ! grep -m1 "Kernel command line:" "$log" | grep -q "composefs"; then
        echo "FAIL: booted without a composefs= digest; not the composefs backend" >&2
        grep -m1 "Kernel command line:" "$log" >&2 || true
        exit 1
    fi
    if ! grep -aq "mercury-oobe-state: mode=oobe" "$log"; then
        echo "FAIL: fresh install did not activate OOBE mode" >&2
        tail -50 "$log" >&2
        exit 1
    fi
    if grep -a "fs-verity.*FILE CORRUPTED" "$log" >&2; then
        echo "FAIL: composefs objects failed fs-verity checks" >&2
        exit 1
    fi
    echo "PASS: installed image boots to graphical.target + OOBE on composefs and passes all runtime checks"

# ── End to end ───────────────────────────────────────────────────────
[group('vm')]
[doc('Build, install to disk and boot in QEMU, end to end')]
show-me-the-future: build generate-bootable-image boot-vm

# ── Chunkah component ownership metadata ─────────────────────────────
# Offline tests never pull images. The real BuildStream fixture is opt-in and
# intentionally has its own recipe so CI's unit gate has no Podman/network need.
[group('ownership')]
[doc('Run the real-BuildStream ownership fixture test')]
test-ownership-buildstream:
    MERCURY_OWNERSHIP_REAL_BST=1 python3 -m unittest scripts.test_ownership_buildstream -v

# Real non-root/sudo export in a disposable container; never changes host sudo.
[group('ownership')]
[doc('Test non-root export in a disposable container')]
test-ownership-export:
    MERCURY_OWNERSHIP_EXPORT_TEST=1 python3 -m unittest scripts.test_ownership_export -v

# ── Chunkah ──────────────────────────────────────────────────────────
# Chunkah reads xattrs with raw syscalls that bypass fakecap's LD_PRELOAD, so
# the component xattrs it groups by are written physically onto a writable
# overlay of the image first (fakecap-restore).
[group('build')]
[doc('Rechunk an image into content-addressed layers with chunkah')]
chunkify image_ref:
    #!/usr/bin/env bash
    set -euo pipefail

    if [ "${BUILD_SKIP_CHUNKIFY:-}" = "1" ]; then
        echo "==> Skipping chunkify (BUILD_SKIP_CHUNKIFY=1)"
        exit 0
    fi

    echo "==> Chunkifying {{image_ref}}..."

    # Resolve the mutable tag only once; config, metadata and mount use that ID.
    IMAGE_ID=$($SUDO_CMD podman image inspect --format '{{"{{"}}.Id{{"}}"}}' "{{image_ref}}")
    IMAGE_ID=${IMAGE_ID#sha256:}
    if [[ ! "$IMAGE_ID" =~ ^[0-9a-f]{64}$ ]]; then
        echo "ERROR: invalid image ID: $IMAGE_ID" >&2
        exit 1
    fi
    CONFIG=$($SUDO_CMD podman inspect "$IMAGE_ID")
    EXPORT_MANIFEST=".build-ownership/${IMAGE_ID}/fakecap-manifest.tsv"
    if [ ! -f "$EXPORT_MANIFEST" ] || [ -L "$EXPORT_MANIFEST" ] || [ "$(cat ".build-ownership/${IMAGE_ID}/image-id" 2>/dev/null || true)" != "$IMAGE_ID" ]; then
        echo "ERROR: no validated ownership manifest bound to immutable image ID $IMAGE_ID" >&2
        exit 1
    fi

    # Compile fakecap-restore from source if not already built. CI chunkifies
    # two images in parallel, so build privately and rename into place: a
    # concurrent run must never execute a partially written binary.
    FAKECAP_RESTORE="{{justfile_directory()}}/files/fakecap/fakecap-restore"
    if [ ! -x "$FAKECAP_RESTORE" ]; then
        echo "==> Compiling fakecap-restore..."
        FAKECAP_BUILD=$(mktemp "${FAKECAP_RESTORE}.XXXXXX")
        gcc -O2 -o "$FAKECAP_BUILD" "{{justfile_directory()}}/files/fakecap/fakecap-restore.c"
        mv -f "$FAKECAP_BUILD" "$FAKECAP_RESTORE"
    fi

    # Install cleanup before allocating anything, including partial mktemp failures.
    LOWER=""; UPPER=""; WORK=""; MERGED=""; MANIFEST_DIR=""; OUTPUT_DIR=""
    cleanup() {
        status=$?
        trap - EXIT
        set +e
        mounted=false
        if [ -n "$MERGED" ] && $SUDO_CMD mountpoint -q "$MERGED"; then
            if ! $SUDO_CMD umount "$MERGED"; then
                echo "ERROR: overlay still mounted at $MERGED; preserving overlay and lower mount" >&2
                mounted=true
                [ "$status" -ne 0 ] || status=1
            fi
        fi
        if [ "$mounted" = false ]; then
            for directory in "$UPPER" "$WORK" "$MERGED"; do
                if [ -n "$directory" ]; then
                    $SUDO_CMD rm -rf -- "$directory" || { [ "$status" -ne 0 ] || status=1; }
                fi
            done
            if [ -n "$LOWER" ]; then
                $SUDO_CMD podman image umount "$IMAGE_ID" >/dev/null || { [ "$status" -ne 0 ] || status=1; }
            fi
        fi
        for directory in "$MANIFEST_DIR" "$OUTPUT_DIR"; do
            if [ -n "$directory" ]; then
                $SUDO_CMD rm -rf -- "$directory" || { [ "$status" -ne 0 ] || status=1; }
            fi
        done
        exit "$status"
    }
    trap cleanup EXIT

    # Check exact TSV bytes against the final-image sidecar, then consume a
    # private copy so a concurrent export cannot change them after validation.
    MANIFEST_DIR=$(mktemp -d)
    MANIFEST="$MANIFEST_DIR/manifest.tsv"
    $SUDO_CMD python3 scripts/ownership_metadata.py prepare-chunkify \
        --sidecar ".build-ownership/${IMAGE_ID}/ownership-final.json" \
        --image-id "$IMAGE_ID" --manifest "$EXPORT_MANIFEST" --output "$MANIFEST"

    # Chunkah's raw xattr syscalls require a physical writable overlay.
    LOWER=$($SUDO_CMD podman image mount "$IMAGE_ID")

    # Pick disk-backed scratch with room for both overlay copy-ups and the
    # uncompressed OCI directory (roughly another image-sized allocation).
    # Do not put the layer output in /tmp: runner tmpfs can be smaller than
    # one image. Keep the existing largest-free-filesystem selection.
    _OVERLAY_TMPDIR="/var/tmp"
    for _candidate in /var/lib/containers /var/tmp; do
        if [ -d "$_candidate" ]; then
            _free=$(df --output=avail "$_candidate" 2>/dev/null | tail -1 || echo 0)
            _best=$(df --output=avail "$_OVERLAY_TMPDIR" 2>/dev/null | tail -1 || echo 0)
            if (( _free > _best )); then _OVERLAY_TMPDIR="$_candidate"; fi
        fi
    done
    echo "==> overlay tmpdir: ${_OVERLAY_TMPDIR} ($(df -h --output=avail "${_OVERLAY_TMPDIR}" | tail -1 | tr -d ' ') free)"
    # Allocate as root: the candidates can be root-owned (/var/lib/containers),
    # and only root uses these directories (overlay mount, chunkah, podman pull).
    UPPER=$($SUDO_CMD mktemp -d -p "$_OVERLAY_TMPDIR"); WORK=$($SUDO_CMD mktemp -d -p "$_OVERLAY_TMPDIR"); MERGED=$($SUDO_CMD mktemp -d -p "$_OVERLAY_TMPDIR")
    OUTPUT_DIR=$($SUDO_CMD mktemp -d -p "$_OVERLAY_TMPDIR")
    $SUDO_CMD chmod 755 "$UPPER" "$WORK" "$MERGED"
    $SUDO_CMD mount -t overlay overlay \
        -o "lowerdir=${LOWER},upperdir=${UPPER},workdir=${WORK}" \
        "$MERGED"

    echo "==> Applying user.component xattrs via fakecap-restore..."
    $SUDO_CMD "$FAKECAP_RESTORE" "$MANIFEST" "$MERGED"

    # Podman's squash RUN creates /sys with the build time as its mtime, which
    # would change the unclaimed layer on every export. Pin it to /usr's
    # deterministic BuildStream mtime; the write lands in the overlay upper.
    if [ -d "$MERGED/sys" ]; then
        $SUDO_CMD touch -r "$MERGED/usr" "$MERGED/sys"
    fi

    # Run chunkah against the overlay (bind-mounted read-only).
    # --max-layers 120 balances layer granularity with registry storage space.
    # CHUNKAH_CONFIG_STR preserves OCI labels (containers.bootc=1).
    # chunkah image pinned by tag+digest for reproducibility.
    # Pre-pull with retries so transient registry 5xx errors don't abort the run.
    CHUNKAH_REF="quay.io/coreos/chunkah:v0.6.0@sha256:ff8b8b466a942ec6000445d4001fc661e2fc5a952ad9ee29b4de9ab09d1d1708"
    for attempt in 1 2 3; do
        $SUDO_CMD podman pull "$CHUNKAH_REF" && break
        echo "==> chunkah pull attempt $attempt failed, retrying in 10s..."
        [ "$attempt" -lt 3 ] && sleep 10
    done
    # Write the existing layer blobs directly, rather than wrapping them in
    # an archive and streaming it through podman load (coreos/chunkah#137).
    $SUDO_CMD podman run --rm \
        --pull never \
        --security-opt label=type:unconfined_t \
        -v "${MERGED}:/chunkah:ro" \
        -v "${OUTPUT_DIR}:/chunkah-output:rw" \
        -e "CHUNKAH_ROOTFS=/chunkah" \
        -e "CHUNKAH_CONFIG_STR=$CONFIG" \
        "$CHUNKAH_REF" build --max-layers 120 --prune /sysroot/ \
        --label ostree.commit- --label ostree.final-diffid- \
        --output oci:/chunkah-output/image

    NEW_ID=$($SUDO_CMD podman pull --quiet "oci:${OUTPUT_DIR}/image")
    NEW_ID=${NEW_ID#sha256:}
    if [[ ! "$NEW_ID" =~ ^[0-9a-f]{64}$ ]]; then
        echo "ERROR: invalid imported Chunkah image ID: $NEW_ID" >&2
        exit 1
    fi
    echo "==> Retagging chunked image to {{image_ref}}..."
    $SUDO_CMD podman tag "$NEW_ID" "{{image_ref}}"

    # Lint, audits and publication already use the rootful store. Local users
    # can explicitly request a second copy for rootless tools that need it.
    if [ "${BUILD_CHUNKIFY_COPY_TO_USER:-0}" = "1" ] && [ -n "$SUDO_CMD" ]; then
        $SUDO_CMD podman save "$NEW_ID" | podman load
        podman tag "$NEW_ID" "{{image_ref}}"
    fi

# ── bcvk (fast VM testing) ───────────────────────────────────────────

# bcvk is a host tool; CI installs a pinned release (build.yml).
_ensure-bcvk:
    #!/usr/bin/env bash
    if ! command -v bcvk &>/dev/null; then
        echo "ERROR: bcvk is not installed (https://github.com/bootc-dev/bcvk/releases)." >&2
        echo "It also needs qemu-kvm and virtiofsd on the host." >&2
        exit 1
    fi

# Boot the built image instantly in an ephemeral VM via bcvk.
# No disk image needed -- boots directly from the container via virtiofs.
# Requires: bcvk, qemu-kvm, virtiofsd (sudo dnf install bcvk qemu-kvm virtiofsd)
[group('vm')]
[doc('Boot the built image in an ephemeral bcvk VM')]
boot-fast: _ensure-bcvk
    #!/usr/bin/env bash
    set -euo pipefail

    if ! $SUDO_CMD podman image exists "{{image_name}}:{{image_tag}}"; then
        echo "ERROR: Image '{{image_name}}:{{image_tag}}' not found in podman." >&2
        echo "Run 'just build' first to build and export the OCI image." >&2
        exit 1
    fi

    echo "==> Booting {{image_name}}:{{image_tag}} in ephemeral VM (bcvk)..."
    echo "    RAM: {{vm_ram}}M, CPUs: {{vm_cpus}}"
    echo "    No disk image -- boots directly via virtiofs"
    echo ""
    $SUDO_CMD bcvk ephemeral run-ssh \
        --memory "{{vm_ram}}M" \
        --vcpus "{{vm_cpus}}" \
        "localhost/{{image_name}}:{{image_tag}}"

# Automated boot smoke test — boots the image, verifies graphical.target is reached, exits 0/1.
# Non-interactive. Intended for CI and agent verification loops.
# Requires: bcvk, qemu-kvm, virtiofsd
[group('vm')]
[doc('Boot the image headless and check graphical.target (CI smoke test)')]
boot-test: _ensure-bcvk
    #!/usr/bin/env bash
    set -euo pipefail

    VM_NAME="mercury-boot-test-$$"
    TIMEOUT="${BOOT_TEST_TIMEOUT:-120}"
    LOG_DIR="$(realpath -m "${BOOT_TEST_LOG_DIR:-logs/boot-test}")"
    STATUS=1
    mkdir -p "$LOG_DIR"

    if ! $SUDO_CMD podman image exists "{{image_name}}:{{image_tag}}"; then
        echo "ERROR: Image '{{image_name}}:{{image_tag}}' not found in podman." >&2
        echo "Run 'just build' first to build and export the OCI image." >&2
        exit 1
    fi

    # On failure, show why: the end of the serial console and the errors the
    # journal logged. Full logs stay in LOG_DIR.
    report() {
        [ "$STATUS" -eq 0 ] && return
        $SUDO_CMD chmod -R a+rX "$LOG_DIR" 2>/dev/null || true
        # The VM runs inside a podman container; if that dies before QEMU
        # starts (bcvk's entrypoint runs in the image's userspace), only its
        # own log says why.
        echo "==> VM container state:"
        $SUDO_CMD podman ps -a --filter "name=${VM_NAME}" --format '{{"{{"}}.Names{{"}}"}} {{"{{"}}.Status{{"}}"}}' || true
        echo "==> VM container log (last 100 lines):"
        $SUDO_CMD podman logs "$VM_NAME" 2>&1 | tail -n 100 | tee "$LOG_DIR/container.log" || true
        if [ -n "${BOOT_TEST_DIAGNOSE:-}" ]; then
            echo "==> Host kernel log (last 40 lines):"
            $SUDO_CMD dmesg 2>&1 | tail -n 40 || true
            # Re-run the first mounts of bcvk's entrypoint in the image, with
            # the same podman options bcvk uses, and libmount's debug output.
            echo "==> bcvk entrypoint mounts, reproduced in the image:"
            $SUDO_CMD podman run --rm --cap-add=all \
                --security-opt=label=disable --security-opt=seccomp=unconfined \
                "--security-opt=unmask=/proc/*" \
                --mount=type=tmpfs,target=/run \
                -v /usr:/run/tmproot/usr:ro \
                --entrypoint /bin/bash \
                "localhost/{{image_name}}:{{image_tag}}" -c '
                    ls -ld /run /var /var/tmp /tmp /dev
                    grep -E " /run| /dev | / " /proc/self/mountinfo
                    mkdir -p /run/tmproot/run
                    LIBMOUNT_DEBUG=all mount --rbind /run /run/tmproot/run 2>&1 | tail -n 60
                    echo "rc=${PIPESTATUS[0]}"
                    LIBMOUNT_FORCE_MOUNT2=always mount --rbind /run /run/tmproot/run
                    echo "rc with mount(2)=$?"
                ' 2>&1 | tee "$LOG_DIR/mount-repro.log" || true
        fi
        if [ -s "$LOG_DIR/console.txt" ]; then
            echo "==> Last 150 lines of the VM console:"
            tail -n 150 "$LOG_DIR/console.txt"
        fi
        if [ -s "$LOG_DIR/journal.json" ]; then
            echo "==> Journal errors (priority <= 3):"
            jq -r 'select((.PRIORITY // "6" | tonumber) <= 3) | "\(.SYSLOG_IDENTIFIER // ._COMM // "?"): \(.MESSAGE)"' \
                "$LOG_DIR/journal.json" 2>/dev/null | tail -n 80 || true
        fi
        echo "==> Full logs: $LOG_DIR"
    }
    cleanup() {
        report
        echo "==> Tearing down VM ${VM_NAME}..."
        $SUDO_CMD bcvk ephemeral rm -f "$VM_NAME" 2>/dev/null || true
    }
    trap cleanup EXIT

    echo "==> boot-test: launching ephemeral VM (timeout: ${TIMEOUT}s)..."
    # No --rm: cleanup removes the container after report has read its log.
    $SUDO_CMD bcvk ephemeral run -d -K \
        --memory "{{vm_ram}}M" \
        --vcpus "{{vm_cpus}}" \
        --name "$VM_NAME" \
        --log-dir "journal,console=${LOG_DIR}/" \
        --karg systemd.ssh_listen=22 \
        --karg mercury.oobe=0 \
        --karg vga=791 \
        --systemd-units "$(realpath files/boot-test)" \
        "localhost/{{image_name}}:{{image_tag}}"
    # Test VM only, never the image: Mercury enables no network sshd and
    # ships no host keys. systemd.ssh_listen=22 makes systemd-ssh-generator
    # listen on TCP 22 (bcvk's port; by default it uses only AF_VSOCK and
    # AF_UNIX), and files/boot-test injects a unit that runs ssh-keygen -A.

    # Wait for SSH to become available. Each attempt gets its own time limit:
    # an attempt against a half-up guest can otherwise block forever.
    vm_ssh() { $SUDO_CMD timeout 30 bcvk ephemeral ssh "$VM_NAME" -- "$@"; }
    echo "==> Waiting for SSH..."
    START=$SECONDS
    until vm_ssh true 2>/dev/null; do
        if [ $((SECONDS - START)) -ge "$TIMEOUT" ]; then
            echo "FAIL: SSH did not become available within ${TIMEOUT}s" >&2
            exit 1
        fi
        sleep 5
    done
    echo "==> SSH up after ~$((SECONDS - START))s"

    # SSH comes up at ssh-access.target, before the boot transaction finishes,
    # so wait for systemd to leave "starting" before checking targets. Match the
    # finished states explicitly: bcvk passes ssh's own warnings through on
    # stdout and its pty can end lines with CR, so a "starting\r" must not
    # count as finished.
    STATE=
    while :; do
        case "$STATE" in running|degraded|maintenance) break ;; esac
        if [ $((SECONDS - START)) -ge "$TIMEOUT" ]; then
            echo "FAIL: boot did not finish within ${TIMEOUT}s (last state: ${STATE:-unknown})" >&2
            vm_ssh systemctl list-jobs --no-pager || true
            exit 1
        fi
        sleep 5
        STATE=$(vm_ssh systemctl is-system-running 2>/dev/null | tr -d '\r' | tail -n1 | tr -d '[:space:]' || true)
    done
    echo "==> Boot finished after ~$((SECONDS - START))s: ${STATE}"
    vm_ssh systemctl --failed --no-pager --no-legend || true
    # greetd's greeter writes its pre-compositor errors to tty1, which the
    # logs never see; dump that screen from the VT's text buffer.
    if vm_ssh systemctl is-failed --quiet greetd.service; then
        echo "==> greetd failed; tty1 shows:"
        vm_ssh 'cols=$(stty -F /dev/tty1 size | cut -d" " -f2); fold -w "$cols" /dev/vcs1 | sed "s/ *$//" | grep -v "^$"' || true
    fi

    # Check services
    echo "==> Checking critical services..."
    CHECKS=(
        "graphical.target:systemctl is-active graphical.target"
        "greetd:systemctl is-active greetd.service"
        "plymouth:command -v plymouth plymouthd"
        "plymouth-theme:test -r /usr/share/plymouth/themes/spinner/spinner.plymouth -a -r /usr/share/plymouth/themes/spinner/watermark.png"
        "core-apps:command -v nautilus gnome-disks baobab gnome-text-editor"
        "bootc:bootc status"
        "zram:test -e /sys/block/zram0"
        "systemd-oomd:systemctl is-active systemd-oomd.service"
        "systemd-homed:systemctl is-active systemd-homed.service"
        "triton-greeter:pgrep -u greeter -x triton"
        "triton-session:systemctl --global is-enabled triton.service"
        "niri-defaults:niri validate --config /etc/skel/.config/niri/config.kdl"
        "niri-greeter-config:niri validate --config /etc/greetd/triton-niri.kdl"
        "niri-live-config:niri validate --config /usr/share/mercury/greetd/live-niri.kdl"
        "niri-oobe-config:niri validate --config /usr/share/mercury/greetd/oobe-niri.kdl"
        "oobe-helpers:test -x /usr/libexec/mercury/oobe-state -a -x /usr/libexec/mercury/mercury-oobe-finish -a -x /usr/bin/mercury-install"
        "pam-homed-greetd:grep -Fq pam_systemd_home.so /etc/pam.d/greetd"
        "pam-oo7-greetd:grep -Fq pam_oo7.so /etc/pam.d/greetd"
        "pam-homed-lock:grep -Fq pam_systemd_home.so /etc/pam.d/triton-lock"
        "homed-config:grep -Fq DefaultStorage=subvolume /usr/lib/systemd/homed.conf.d/10-mercury.conf"
        "triton-tools:command -v pactl rfkill curl gsettings gapplication passwd ddcutil xdg-open pkill"
        "triton-theming:test -r /usr/share/themes/adw-gtk3/gtk-3.0/gtk.css -a -r /usr/share/themes/adw-gtk3-dark/gtk-3.0/gtk.css"
        # Tools Mercury's own scripts call (mercury CLI).
        "script-tools:command -v jq zstd"
    )

    PASS=0
    FAIL=0
    for check in "${CHECKS[@]}"; do
        NAME="${check%%:*}"
        CMD="${check#*:}"
        if vm_ssh $CMD &>/dev/null; then
            echo "  ✓ ${NAME}"
            PASS=$((PASS + 1))
        else
            echo "  ✗ ${NAME}" >&2
            if [ "$NAME" = triton-greeter ]; then
                vm_ssh journalctl -b -t triton-greeter --no-pager || true
            fi
            FAIL=$((FAIL + 1))
        fi
    done

    if vm_ssh 'mercury-install list-disks --json | python3 -c "import json, sys; assert isinstance(json.load(sys.stdin)[\"disks\"], list)"' &>/dev/null; then
        echo "  ✓ mercury-install-json"
        PASS=$((PASS + 1))
    else
        echo "  ✗ mercury-install-json" >&2
        FAIL=$((FAIL + 1))
    fi

    if vm_ssh 'NEWPASSWORD=mercury-smoke-pass homectl create --storage=directory --shell=/usr/bin/bash mercurytest && id mercurytest >/dev/null && test -f /var/lib/systemd/home/mercurytest.identity && homectl remove mercurytest' &>/dev/null; then
        echo "  ✓ homed-lifecycle"
        PASS=$((PASS + 1))
    else
        echo "  ✗ homed-lifecycle" >&2
        FAIL=$((FAIL + 1))
    fi

    echo ""
    if [ $FAIL -eq 0 ]; then
        echo "PASS: all ${PASS} checks passed"
        STATUS=0
    else
        echo "FAIL: ${FAIL} check(s) failed" >&2
    fi
    exit $STATUS

# ── SBOM ─────────────────────────────────────────────────────────────
# Generate a BST-native SBOM (SPDX 2.3) using buildstream-sbom.
# Reads directly from BST element metadata — captures all ~1100+ elements
# including GNOME/GTK/systemd from junctions (unlike syft which can only
# fingerprint binaries in the rootfs and misses source-built packages).
# Does NOT require a pre-built image — just the BST project files.
# Output: mercury.spdx.json in repo root.
#
# Local testing:
#   just sbom                                 # generate SBOM
#   jq '.spdxVersion' mercury.spdx.json       # verify SPDX-2.3
#   jq '.packages | length' mercury.spdx.json  # expect ~1100+
#   jq -r '.packages[].name' mercury.spdx.json | grep -i "gtk\|systemd"
[group('check')]
[doc('Generate an SPDX SBOM for the built image')]
sbom:
    #!/usr/bin/env bash
    set -euo pipefail

    ELEMENT="oci/mercury.bst"
    SPDX_NAME="mercury"
    OUTFILE="mercury.spdx.json"

    # Persist host-side caches before bind-mounting them into podman.
    # actions/cache restores archives but does not create missing directories on a cold miss.
    mkdir -p "${HOME}/.cache/buildstream"
    mkdir -p "${HOME}/.config/buildstream-generate"
    GIT_SHA="$(git rev-parse HEAD 2>/dev/null || echo unknown)"
    # Prime the generated source plugin cache (snakeoil secureboot keys).
    # The gnome-build-meta generated.py plugin runs `make` on first use and
    # caches the result. If the cache is cold, the make output pollutes stdout
    # and breaks buildstream-sbom's bst show pipe. Priming here ensures the
    # cache is warm before buildstream-sbom runs.
    echo "==> Priming BST generated source cache (${ELEMENT})..."
    podman run --rm \
        --privileged \
        --device /dev/fuse \
        --network=host \
        -v "{{justfile_directory()}}:/src:rw" \
        -v "${HOME}/.cache/buildstream:/root/.cache/buildstream:rw" \
        -v "${HOME}/.config/buildstream-generate:/root/.config/buildstream-generate:rw" \
        -w /src \
        "{{bst2_image}}" \
        bash -c "bst --no-colors -o secure_boot_signing true show --deps none --format '%{name}' ${ELEMENT}" \
        2>/dev/null || true

    # Published images are always signed, so the SBOM resolves the signed
    # graph. The private key is a local source; `show` only needs its absence
    # to change cache keys, so this works without the key present.
    echo "==> Generating BST-native SBOM with buildstream-sbom (${ELEMENT} → ${OUTFILE})..."
    # Ensure pip cache directory exists before podman bind-mount.
    # actions/cache does not create the path on a cold cache miss; podman
    # refuses to start (exit 125) if the host-side directory is absent.
    mkdir -p "${HOME}/.cache/pip"
    # Pinned to commit 0706fec3 (2026-04-01) — latest main, includes element
    # names in SPDX output (issue #9 fix). Switch to a versioned PyPI release
    # once the project publishes one.
    podman run --rm \
        --privileged \
        --device /dev/fuse \
        --network=host \
        -v "{{justfile_directory()}}:/src:rw" \
        -v "${HOME}/.cache/buildstream:/root/.cache/buildstream:rw" \
        -v "${HOME}/.config/buildstream-generate:/root/.config/buildstream-generate:rw" \
        -v "${HOME}/.cache/pip:/root/.cache/pip:rw" \
        -w /src \
        -e ELEMENT="${ELEMENT}" \
        -e SPDX_NAME="${SPDX_NAME}" \
        -e OUTFILE="${OUTFILE}" \
        -e GIT_SHA="${GIT_SHA}" \
        "{{bst2_image}}" \
        bash -c '
            for attempt in 1 2 3; do
                pip install --quiet \
                    git+https://gitlab.com/BuildStream/buildstream-sbom.git@0706fec3bedf6f73bd9d2fed32c2aed585feef8d \
                    && break
                echo "buildstream-sbom install failed (attempt ${attempt}/3); retrying in 5s..."
                [ "${attempt}" -lt 3 ] && sleep 5
            done
            buildstream-sbom "${ELEMENT}" \
                --spdx-name "${SPDX_NAME}" \
                --spdx-namespace "https://github.com/projectsolstice/mercury/sbom/${GIT_SHA}" \
                --spdx-creator "Tool: buildstream-sbom" \
                --spdx-creator "Organization: Project Solstice" \
                --deps all \
                --option secure_boot_signing true \
                --output "/src/${OUTFILE}"
        '
    echo ""
    echo "==> SBOM written to: $(pwd)/${OUTFILE}"
    du -sh "${OUTFILE}"
    echo ""
    echo "==> Package count:"
    jq '.packages | length' "${OUTFILE}"

# ── Verify supply-chain signature ──────────────────────────────────
# Verify the cosign keyless signature for a pushed image — same check CI
# runs after signing. Requires: cosign.
# Usage: just verify                            (defaults to :latest)
#        just verify ghcr.io/projectsolstice/mercury:2026.11.22
[group('check')]
[doc('Verify the cosign signature of a published image')]
verify image_ref="":
    #!/usr/bin/env bash
    set -euo pipefail

    IMAGE="{{image_ref}}"
    [ -z "$IMAGE" ] && IMAGE="ghcr.io/projectsolstice/mercury:latest"

    echo "==> Verifying cosign signature for: ${IMAGE}"
    # Exact identity: only build.yml on main may have signed. GitHub keeps
    # owner capitalisation in the cert; match case-insensitively.
    cosign verify \
        --certificate-identity-regexp \
            '(?i)^https://github\.com/projectsolstice/mercury/\.github/workflows/build\.yml@refs/heads/main$' \
        --certificate-oidc-issuer https://token.actions.githubusercontent.com \
        "${IMAGE}" && echo "PASS: signature valid"

[group('check')]
[doc('Run bootc container lint on the built image')]
lint:
    #!/usr/bin/env bash
    set -euo pipefail

    echo "==> Linting {{image_name}}:{{image_tag}} with bootc container lint..."
    $SUDO_CMD podman run --rm --privileged --pull=never \
        "{{image_name}}:{{image_tag}}" \
        bootc container lint

    # The image, not an install flag, selects bootc's composefs backend
    # (docs/adr/0001): setup-root-conf.toml present, no ostree prepare-root.conf.
    $SUDO_CMD podman run --rm --pull=never "{{image_name}}:{{image_tag}}" sh -c '
        [ -e /usr/lib/composefs/setup-root-conf.toml ] || { echo "FAIL: no setup-root-conf.toml" >&2; exit 1; }
        for f in /usr/lib/ostree/prepare-root.conf /etc/ostree/prepare-root.conf; do
            [ ! -e "$f" ] || { echo "FAIL: $f selects the ostree backend" >&2; exit 1; }
        done
        echo "PASS: image selects the composefs backend"'

# ── Swap audit ───────────────────────────────────────────────────────
# Assert the image's memory architecture: zram enabled, GNOME OS zswap-generator
# absent, and systemd-oomd policy wired on every slice except session.slice.
[group('check')]
[doc('Assert memory setup: zram on, zswap-generator off, systemd-oomd policy')]
swap-audit:
    #!/usr/bin/env bash
    set -euo pipefail

    echo "==> Auditing swap/zram configuration in {{image_name}}:{{image_tag}}..."
    $SUDO_CMD podman run --rm --pull=never \
        "{{image_name}}:{{image_tag}}" \
        bash -c '
        set -uo pipefail
        STATUS=0
        fail() { echo "FAIL: $1" >&2; STATUS=1; }

        SD=/usr/lib/systemd
        [ -f "$SD/system/mercury-zram.service" ] || fail "mercury-zram.service not shipped"
        [ -x /usr/libexec/mercury/zram-setup ] || fail "/usr/libexec/mercury/zram-setup missing or not executable"
        [ -L "$SD/system/swap.target.wants/mercury-zram.service" ] || fail "mercury-zram.service not enabled in swap.target"

        # GNOME OS zswap-generator would add a loop-backed swap on the read-only root.
        if [ -e /usr/lib/systemd/system-generators/zswap-generator ] || [ -e /usr/lib/zswap-generator ]; then
            fail "GNOME OS zswap-generator still shipped"
        fi
        [ -e /usr/lib/sysctl.d/50-zswap.conf ] && fail "GNOME OS 50-zswap.conf sysctl still shipped"

        # systemd-oomd: shipped, enabled, and policy on every slice but session.slice.
        for unit in systemd-oomd.service systemd-oomd.socket; do
            [ -f "$SD/system/$unit" ] || fail "$unit not shipped (systemd built without oomd?)"
        done
        [ -x "$SD/systemd-oomd" ] || fail "systemd-oomd binary missing"
        [ -L "$SD/system/multi-user.target.wants/systemd-oomd.service" ] \
            || fail "systemd-oomd.service not enabled"
        [ -L "$SD/system/sockets.target.wants/systemd-oomd.socket" ] \
            || fail "systemd-oomd.socket not enabled"
        for d in system/system.slice.d user/app.slice.d user/background.slice.d; do
            grep -qx "ManagedOOMMemoryPressure=kill" "$SD/$d/10-mercury-oomd.conf" 2>/dev/null \
                || fail "$d has no ManagedOOMMemoryPressure=kill"
        done
        if grep -rqs "ManagedOOM" "$SD/user/session.slice.d" "$SD/user/slice.d"; then
            fail "oomd policy reaches session.slice: it would kill niri or Triton"
        fi

        [ "$STATUS" -eq 0 ] && echo "PASS: swap/zram/oomd configuration OK"
        exit "$STATUS"
        '
