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
        -e CACHE_REPO="${CACHE_REPO:-ghcr.io/siddhj2206/mercury-bst-cache}" \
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
    O = siddhj2206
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

# The ONLY recipe CI runs directly (.github/workflows/validate.yml).
# New python test suites must be registered here to be enforced; anything
# added to `validate` below runs on developer machines only.
[group('check')]
[doc('Run the Python test suites CI enforces')]
check-publish-workflow:
    python3 -m unittest scripts.test_ownership_metadata scripts.test_ownership_oci scripts.test_ownership_overlay scripts.test_compare_oci_layers scripts.test_ownership_recipes
    python3 -m unittest scripts.test_update_sources scripts.test_update_pr
    python3 -m unittest scripts.test_libvirt_packaging scripts.test_bst_wrapper scripts.test_prune_bst_cache

# Local convenience wrapper. CI does NOT run this recipe; it runs
# `check-publish-workflow` plus its own bst show steps. Do not register
# CI-facing checks here.
[group('check')]
[doc('Run the CI test suites plus bst show of the full graph')]
validate:
    just check-publish-workflow
    just bst show --deps all oci/mercury.bst

# Verify the local freedesktop-sdk patch queue matches its committed
# manifest, offline. The manifest is written by `just patch-sync` (the only
# step that contacts gitlab.gnome.org), so validate never depends on
# upstream uptime.
[group('maintain')]
[doc('Check the fdsdk patch queue matches its manifest (offline)')]
patch-drift-check:
    #!/usr/bin/env bash
    set -euo pipefail

    gbm_ref=$(awk '/^[[:space:]]*ref: / { print $2; exit }' elements/gnome-build-meta.bst)
    if [[ ! "$gbm_ref" =~ -g([0-9a-f]{40})$ ]]; then
        echo "ERROR: could not extract GBM commit SHA from elements/gnome-build-meta.bst ref: ${gbm_ref}" >&2
        exit 1
    fi
    export gbm_sha="${BASH_REMATCH[1]}"
    python3 - <<'EOF'
    import hashlib, json, os, sys

    manifest_path = "patches/freedesktop-sdk.manifest.json"
    local_dir = "patches/freedesktop-sdk"
    gbm_sha = os.environ["gbm_sha"]

    if not os.path.exists(manifest_path):
        sys.exit(f"ERROR: {manifest_path} missing - run `just patch-sync`")
    m = json.load(open(manifest_path))

    if m["gnome-build-meta-sha"] != gbm_sha:
        sys.exit(
            "ERROR: junction pins GBM %s but patches were synced for %s - run `just patch-sync`"
            % (gbm_sha, m["gnome-build-meta-sha"])
        )

    local = {
        f: hashlib.sha256(open(os.path.join(local_dir, f), "rb").read()).hexdigest()
        for f in sorted(os.listdir(local_dir))
        if os.path.isfile(os.path.join(local_dir, f))
    }
    status = 0
    for f in sorted(set(m["files"]) - set(local)):
        print(f"ERROR: {f} listed in manifest but missing locally", file=sys.stderr); status = 1
    for f in sorted(set(local) - set(m["files"])):
        print(f"ERROR: {f} present locally but not in manifest", file=sys.stderr); status = 1
    for f in sorted(set(local) & set(m["files"])):
        if local[f] != m["files"][f]:
            print(f"ERROR: {f} differs from manifest", file=sys.stderr); status = 1
    if status:
        sys.exit("ERROR: patch queue drifted from manifest - run `just patch-sync` after junction bumps")
    print(f"OK: patches/freedesktop-sdk matches manifest for GBM {gbm_sha} ({len(local)} files)")
    EOF

# Re-sync patches/freedesktop-sdk (and its manifest) from gnome-build-meta
# at the pinned junction sha. The one place upstream is contacted; run it
# after every gnome-build-meta junction bump.
[group('maintain')]
[doc('Re-sync patches/freedesktop-sdk from gnome-build-meta')]
patch-sync:
    #!/usr/bin/env bash
    set -euo pipefail

    gbm_ref=$(awk '/^[[:space:]]*ref: / { print $2; exit }' elements/gnome-build-meta.bst)
    if [[ ! "$gbm_ref" =~ -g([0-9a-f]{40})$ ]]; then
        echo "ERROR: could not extract GBM commit SHA from elements/gnome-build-meta.bst ref: ${gbm_ref}" >&2
        exit 1
    fi
    export gbm_sha="${BASH_REMATCH[1]}"

    files_api="https://gitlab.gnome.org/api/v4/projects/GNOME%2Fgnome-build-meta/repository/files"
    tree_api="https://gitlab.gnome.org/api/v4/projects/GNOME%2Fgnome-build-meta/repository/tree?path=patches/freedesktop-sdk&ref=${gbm_sha}&per_page=100"
    mapfile -t patch_files < <(curl -fsSL "$tree_api" \
        | python3 -c 'import json, sys; [print(i["name"]) for i in json.load(sys.stdin) if i["type"] == "blob"]')
    if [ "${#patch_files[@]}" -eq 0 ]; then
        echo "ERROR: empty patches/freedesktop-sdk listing at gnome-build-meta @ ${gbm_sha}" >&2
        exit 1
    fi
    rm -f patches/freedesktop-sdk/*
    for f in "${patch_files[@]}"; do
        encoded=$(python3 -c 'import sys, urllib.parse; print(urllib.parse.quote(sys.argv[1], safe=""))' "$f")
        curl -fsSL "${files_api}/patches%2Ffreedesktop-sdk%2F${encoded}/raw?ref=${gbm_sha}" \
            -o "patches/freedesktop-sdk/${f}"
    done

    python3 - <<'EOF'
    import hashlib, json, os

    d = "patches/freedesktop-sdk"
    files = {
        f: hashlib.sha256(open(os.path.join(d, f), "rb").read()).hexdigest()
        for f in sorted(os.listdir(d))
        if os.path.isfile(os.path.join(d, f))
    }
    manifest = {
        "comment": "Written by `just patch-sync`; verified offline by `just patch-drift-check`.",
        "gnome-build-meta-sha": os.environ["gbm_sha"],
        "files": files,
    }
    with open("patches/freedesktop-sdk.manifest.json", "w") as fh:
        json.dump(manifest, fh, indent=2, sort_keys=True)
        fh.write("\n")
    print(f"Synced {len(files)} patches and manifest for GBM {os.environ['gbm_sha']}")
    EOF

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
# Checkout the built OCI image from BuildStream and load it into podman.
# Assumes the matching `just bst build` has already completed.
# Used by: `just build` (after building) and CI (as a separate step).
#
# Uses SUDO_CMD to handle root vs non-root: podman's rootful
# containers-storage needs sudo for any user other than root.
[group('build')]
[doc('Check out the built OCI image from BuildStream into podman')]
export:
    #!/usr/bin/env bash
    set -euo pipefail

    ELEMENT="oci/mercury.bst"
    FINAL_NAME="{{image_name}}"
    FINAL_TAG="{{image_tag}}"

    # Use sudo unless already root.
    SUDO_CMD=""
    if [ "$(id -u)" -ne 0 ]; then
        SUDO_CMD="sudo"
    fi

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

    # Load the multi-layer OCI image and squash into a single layer.
    # BuildStream produces separate layers (platform + gnomeos + mercury);
    # bootc and registry distribution work better with one squashed layer.
    # Using podman (not skopeo) ensures the squashed view is preserved on push.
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

    # Squash, inject build-date VERSION_ID, and apply dynamic labels.
    # BST has no string option type, so VERSION_ID is set to "0" in os-release.bst
    # and replaced here at export time — after the BST cache key is already fixed.
    # Reverts the buildah mount+commit approach from f8b80d4: buildah is not
    # available in quay.io/podman/stable (breaks local builds and Argo pipeline)
    # and the multi-layer output breaks composefs xattr injection in chunka.
    # Fixes: projectbluefin/dakota#841 (boot failure on :testing 2026-06-13)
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
    OWNERSHIP_VARIANT="default"
    OWNERSHIP_ARCH=$($SUDO_CMD podman image inspect --format '{{"{{"}}.Architecture{{"}}"}}' "$FINAL_IMAGE_ID")
    # The mounted root belongs to the same privileged store as Podman. Hashing
    # root-only files must use that privilege too, not the invoking user's UID.
    $SUDO_CMD python3 scripts/ownership_metadata.py rebind-exported \
        --root "$MOUNT" --sidecar "$OWNERSHIP_DIR/ownership-source.json" \
        --image-id "$FINAL_IMAGE_ID" --arch "$OWNERSHIP_ARCH" \
        --variant "$OWNERSHIP_VARIANT" \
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

    SUDO_CMD=""
    if [ "$(id -u)" -ne 0 ]; then
        SUDO_CMD="sudo"
    fi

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
# Remove generated artifacts (disk image, OVMF vars, build output).
[group('build')]
[doc('Remove generated disk images, OVMF vars and build output')]
clean:
    rm -f bootable.raw .ovmf-vars.fd
    rm -rf .build-out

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
        --karg systemd.firstboot=no \
        --karg splash \
        --karg quiet

    echo "==> Bootable disk image ready: ${base_dir}/bootable.raw"
    sync

    # Remove stale qcow2 so boot-vm uses the fresh raw image
    rm -f "${base_dir}/bootable.qcow2"

# ── Boot VM ──────────────────────────────────────────────────────────
# Boot the raw disk image.
# If qemu-system-x86_64 is installed, runs natively (UEFI/OVMF).
# Otherwise, falls back to running via docker.io/qemux/qemu-docker.
[group('vm')]
[doc('Boot the raw disk image in QEMU')]
boot-vm $base_dir=base_dir:
    #!/usr/bin/env bash
    set -euo pipefail

    # Resolve absolute path for Docker volume mount
    DISK=$(realpath "{{base_dir}}/bootable.raw")
    if [ ! -e "$DISK" ]; then
        echo "ERROR: ${DISK} not found. Run 'just generate-bootable-image' first." >&2
        exit 1
    fi

    # Check for native QEMU
    if command -v qemu-system-x86_64 &>/dev/null; then
        echo "==> Using native qemu-system-x86_64..."

        # Auto-detect OVMF firmware paths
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

        # OVMF_VARS must be writable -- use a local copy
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
        echo "    Serial debug shell on ttyS1 available via QEMU monitor"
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

    else
        echo "==> qemu-system-x86_64 not found, falling back to docker.io/qemux/qemu-docker..."

        # Check for qcow2 image, prefer it if exists
        BOOT_MOUNT="/boot.img"
        if [ -e "{{base_dir}}/bootable.qcow2" ]; then
            DISK=$(realpath "{{base_dir}}/bootable.qcow2")
            BOOT_MOUNT="/boot.qcow2"
        fi

        # Determine which port to use (adapted from user snippet)
        port=8006
        while grep -q :${port} <<< $(ss -tunalp); do
            port=$(( port + 1 ))
        done
        echo "==> Web/VNC accessible at http://localhost:${port}"

        # Try to open browser
        xdg-open "http://localhost:${port}" &>/dev/null || true

        # Run via podman
        # Per docs: mounting to /boot.img or /boot.qcow2 bypasses BOOT and uses the local file directly
        podman run \
            --rm --privileged \
            --device /dev/kvm \
            --pull=always \
            --publish "127.0.0.1:${port}:8006" \
            --publish "127.0.0.1:2222:22" \
            --env "USER_PORTS=22" \
            --env "NETWORK=user" \
            --env "CPU_CORES={{vm_cpus}}" \
            --env "RAM_SIZE={{vm_ram}}" \
            --env "TPM=y" \
            --env "BOOT_MODE=${BOOT_MODE:-uefi}" \
            --env "ARGUMENTS=-snapshot" \
            --volume "${DISK}:${BOOT_MOUNT}" \
            ghcr.io/qemus/qemu:latest
    fi

[group('vm')]
[doc('Install the image to a disk with bootc, boot it in QEMU, check composefs + graphical.target')]
install-test $base_dir=base_dir:
    #!/usr/bin/env bash
    # The real install path: unlike boot-test (bcvk ephemeral, no install),
    # this runs `bootc install to-disk` with the image's own defaults
    # (filesystem, storage backend) and boots the result under UEFI. Needs
    # qemu-system-x86_64, OVMF and KVM. INSTALL_TEST_TIMEOUT is in seconds.
    set -euo pipefail
    REF="{{image_name}}:{{image_tag}}"
    sudo podman image exists "$REF" || { echo "ERROR: $REF not in podman; run 'just build'" >&2; exit 1; }
    disk="${base_dir}/install-test.raw"
    log="${base_dir}/install-test-serial.log"
    vars="${base_dir}/install-test-vars.fd"
    rm -f "$disk" "$log" "$vars"
    fallocate -l 30G "$disk"

    # systemd.log_target=console: PID 1 logs to the serial console; its
    # status output stops partway through boot.
    echo "==> Installing $REF with bootc's image defaults..."
    if ! BUILD_IMAGE_NAME="{{image_name}}" just bootc install to-disk \
        --via-loopback /data/install-test.raw \
        --wipe \
        --karg console=ttyS0 \
        --karg ignore_loglevel \
        --karg systemd.show_status=true \
        --karg systemd.log_target=console \
        --karg systemd.firstboot=no; then
        # Show how the image's lsblk and blkid see a freshly partitioned,
        # still-empty loop disk: that is what bootc reads partition types from.
        echo "==> install failed; probing a scratch disk with the image's tools:" >&2
        ls -d /run/udev/data >&2 || true
        sudo podman run --rm --privileged -v /dev:/dev \
            $([ -d /run/udev/data ] && echo -v /run/udev:/run/udev:ro) \
            --entrypoint /bin/bash "$REF" -c '
                set -x
                ldd "$(command -v lsblk)" | grep -E "udev|blkid"
                truncate -s 300M /tmp/probe.img
                printf "label: gpt\n,10M,21686148-6449-6E6F-744E-656564454649\n,,4f68bce3-e8cd-4db1-96e7-fbcaf984b709\n" | sfdisk -q /tmp/probe.img
                dev=$(losetup -f --show -P /tmp/probe.img)
                sleep 2
                lsblk -J -b -o NAME,PARTN,PARTTYPE,PTTYPE "$dev"
                blkid -p -o export "${dev}p2"; echo "blkid exit=$?"
                blkid -p -o export "$dev"; echo "blkid disk exit=$?"
                losetup -d "$dev"
            ' >&2 || true
        exit 1
    fi

    # Read every composefs object on the host before booting: fs-verity
    # turns a corrupted block into EIO, which separates install-time damage
    # from damage the installed system does at runtime.
    echo "==> Verifying composefs objects on the installed disk..."
    lo=$(sudo losetup -f --show -P -r "$disk")
    mnt=$(mktemp -d)
    if sudo mount -o ro "${lo}p3" "$mnt"; then
        total=$(sudo find "$mnt" -path '*/composefs/objects/*' -type f | wc -l)
        bad=$(sudo find "$mnt" -path '*/composefs/objects/*' -type f -print0 \
            | sudo xargs -0 -r -n 256 cat 2>&1 >/dev/null | grep -c 'Input/output error' || true)
        echo "    ${total} objects, ${bad} unreadable"
        sudo umount "$mnt"
    else
        echo "    could not mount ${lo}p3" >&2
    fi
    sudo losetup -d "$lo"; rmdir "$mnt"

    code=""; vsrc=""
    for c in /usr/share/OVMF/OVMF_CODE_4M.fd /usr/share/edk2/ovmf/OVMF_CODE.fd /usr/share/OVMF/OVMF_CODE.fd /usr/share/edk2/x64/OVMF_CODE.4m.fd; do
        [ -e "$c" ] && { code="$c"; break; }
    done
    for v in /usr/share/OVMF/OVMF_VARS_4M.fd /usr/share/edk2/ovmf/OVMF_VARS.fd /usr/share/OVMF/OVMF_VARS.fd /usr/share/edk2/x64/OVMF_VARS.4m.fd; do
        [ -e "$v" ] && { vsrc="$v"; break; }
    done
    [ -n "$code" ] && [ -n "$vsrc" ] || { echo "ERROR: OVMF firmware not found" >&2; exit 1; }
    cp "$vsrc" "$vars"
    SUDO_CMD=""; [ "$(id -u)" -eq 0 ] || SUDO_CMD="sudo"

    echo "==> Booting the installed disk (serial log: $log)..."
    $SUDO_CMD qemu-system-x86_64 -enable-kvm -machine q35 -cpu host -m 4096 -smp 2 \
        -drive if=pflash,format=raw,readonly=on,file="$code" \
        -drive if=pflash,format=raw,file="$vars" \
        -drive file="$disk",format=raw,if=virtio \
        -display none -serial file:"$log" -monitor none &
    qpid=$!
    trap '$SUDO_CMD kill "$qpid" 2>/dev/null || true' EXIT

    deadline=$(( $(date +%s) + ${INSTALL_TEST_TIMEOUT:-600} ))
    # PID 1 logs "Startup finished ... (userspace)" once the default target is
    # reached; it logs no separate "Reached target" line for it.
    while ! grep -aq "Startup finished in .*(userspace)" "$log" 2>/dev/null; do
        if ! $SUDO_CMD kill -0 "$qpid" 2>/dev/null; then echo "FAIL: VM exited before graphical.target" >&2; tail -50 "$log" >&2; exit 1; fi
        if [ "$(date +%s)" -ge "$deadline" ]; then echo "FAIL: graphical.target not reached in time" >&2; tail -50 "$log" >&2; exit 1; fi
        sleep 5
    done
    if ! grep -aq "Queued start job for default target graphical.target" "$log"; then
        echo "FAIL: the default target is not graphical.target" >&2
        exit 1
    fi
    if ! grep -m1 "Kernel command line:" "$log" | grep -q "composefs"; then
        echo "FAIL: booted without a composefs= digest; not the composefs backend" >&2
        grep -m1 "Kernel command line:" "$log" >&2 || true
        exit 1
    fi
    if grep -a "fs-verity.*FILE CORRUPTED" "$log" >&2; then
        echo "FAIL: composefs objects failed fs-verity checks" >&2
        exit 1
    fi
    echo "PASS: installed image boots to graphical.target on the composefs backend"

# ── Convert to qcow2 ──────────────────────────────────────────────────
# Convert raw disk image to qcow2 format for better performance/compat.
[group('vm')]
[doc('Convert the raw disk image to qcow2')]
convert-to-qcow2 $base_dir=base_dir:
    #!/usr/bin/env bash
    set -euo pipefail

    RAW="{{base_dir}}/bootable.raw"
    QCOW2="{{base_dir}}/bootable.qcow2"

    if [ ! -e "$RAW" ]; then
        echo "ERROR: ${RAW} not found. Run 'just generate-bootable-image' first." >&2
        exit 1
    fi

    echo "==> Converting ${RAW} to ${QCOW2}..."

    if command -v qemu-img &>/dev/null; then
        qemu-img convert -f raw -O qcow2 "$RAW" "$QCOW2"
    else
        # Use the same container image to run qemu-img
        echo "    Using containerized qemu-img..."
        podman run --rm \
            -v "{{base_dir}}:/data" \
            --entrypoint qemu-img \
            ghcr.io/qemus/qemu:latest \
            convert -f raw -O qcow2 "/data/bootable.raw" "/data/bootable.qcow2"
    fi
    echo "==> Conversion complete: ${QCOW2}"

# ── Show me the future ────────────────────────────────────────────────
# The full end-to-end: build the OCI image, install it to a bootable
# disk, and launch it in a QEMU VM. One command to rule them all.
# Uses charm.sh gum for styled output when available.
[group('vm')]
[doc('Build, install to disk and boot in QEMU, end to end')]
show-me-the-future:
    #!/usr/bin/env bash
    set -euo pipefail

    # ── Helpers ───────────────────────────────────────────────────
    HAS_GUM=false
    command -v gum &>/dev/null && [[ -t 1 ]] && HAS_GUM=true

    OVERALL_START=$SECONDS

    format_time() {
        local secs=$1
        if (( secs >= 3600 )); then
            printf '%dh %02dm %02ds' $((secs / 3600)) $(((secs % 3600) / 60)) $((secs % 60))
        elif (( secs >= 60 )); then
            printf '%dm %02ds' $((secs / 60)) $((secs % 60))
        else
            printf '%ds' "$secs"
        fi
    }

    step_start() {
        local name=$1
        if $HAS_GUM; then
            gum style --foreground 212 --bold "◔ ${name}..."
        else
            echo "==> ${name}..."
        fi
    }

    step_done() {
        local name=$1 elapsed=$2
        if $HAS_GUM; then
            gum style --foreground 46 "● ${name} ($(format_time "$elapsed"))"
        else
            echo "==> ${name} done ($(format_time "$elapsed"))"
        fi
    }

    step_failed() {
        local name=$1 elapsed=$2
        if $HAS_GUM; then
            gum style --foreground 196 "◍ ${name} FAILED ($(format_time "$elapsed"))"
        else
            echo "==> ${name} FAILED ($(format_time "$elapsed"))"
        fi
    }

    run_step() {
        local name=$1; shift
        step_start "$name"
        local start=$SECONDS
        if "$@"; then
            step_done "$name" $((SECONDS - start))
        else
            step_failed "$name" $((SECONDS - start))
            echo ""
            if $HAS_GUM; then
                gum style --foreground 196 --border rounded --align center --padding "1 2" \
                    'BUILD FAILED' \
                    "Failed: ${name}" \
                    "Total elapsed: $(format_time $((SECONDS - OVERALL_START)))"
            else
                echo "BUILD FAILED: ${name}"
                echo "Total elapsed: $(format_time $((SECONDS - OVERALL_START)))"
            fi
            exit 1
        fi
    }

    # ── Banner ────────────────────────────────────────────────────
    if $HAS_GUM; then
        TERM_WIDTH=$(tput cols 2>/dev/null || echo 80)
        BANNER_WIDTH=$((TERM_WIDTH > 62 ? 60 : TERM_WIDTH - 4))
        gum style \
            --foreground 212 \
            --border-foreground 212 \
            --border double \
            --align center \
            --width $BANNER_WIDTH \
            --margin "1 2" \
            --padding "1 4" \
            'SHOW ME THE FUTURE' \
            'Building Mercury from source and booting it in a VM'
    else
        echo ""
        echo "=== SHOW ME THE FUTURE ==="
        echo "Building Mercury from source and booting it in a VM"
    fi
    echo ""

    # ── Steps ─────────────────────────────────────────────────────
    run_step "Build OCI image" just build
    echo ""
    run_step "Bootable disk" just generate-bootable-image
    echo ""

    # Step 3: VM is interactive -- just announce it
    step_start "Launch VM"
    just boot-vm
    echo ""

    # ── Completion ────────────────────────────────────────────────
    if $HAS_GUM; then
        gum style --foreground 46 "● Launch VM"
        echo ""
        gum style \
            --foreground 46 \
            --border-foreground 46 \
            --border rounded \
            --align center \
            --width 42 \
            --padding "1 2" \
            'ALL STEPS COMPLETE' \
            "Total: $(format_time $((SECONDS - OVERALL_START)))"
    else
        echo "==> All steps complete. Total: $(format_time $((SECONDS - OVERALL_START)))"
    fi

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

# Isolated local CAS transfer and publisher test; shared BST cache is read-only.
[group('ownership')]
[doc('Test cold-cache CAS transfer between two refs')]
test-ownership-cold-cache base_ref other_ref output:
    python3 scripts/test_ownership_cold_cache.py "{{base_ref}}" "{{other_ref}}" "{{output}}"

[group('ownership')]
[doc('Validate a rootfs against its ownership sidecar')]
ownership-validate root sidecar arch="" variant="" manifest="/tmp/mercury-ownership-manifest.tsv":
    #!/usr/bin/env bash
    set -euo pipefail
    args=(validate-exported --root "{{root}}" --sidecar "{{sidecar}}" --manifest "{{manifest}}")
    [ -z "{{arch}}" ] || args+=(--arch "{{arch}}")
    [ -z "{{variant}}" ] || args+=(--variant "{{variant}}")
    python3 scripts/ownership_metadata.py "${args[@]}"

[group('ownership')]
[doc('Compare legacy and manifest-based ownership output')]
ownership-compare legacy manifest output:
    python3 scripts/ownership_metadata.py compare --legacy "{{legacy}}" --manifest "{{manifest}}" --output "{{output}}"

# Compare equally compressed local OCI layouts, without registry publication.
[group('ownership')]
[doc('Compare two local OCI layouts layer by layer')]
ownership-layer-compare old new output:
    python3 -m scripts.compare_oci_layers "{{old}}" "{{new}}" "{{output}}"

# ── Chunkah ──────────────────────────────────────────────────────────
# Use the pre-built chunkah image from quay.io (v0.6.0).
# coreos/chunkah#113 is closed — the resolution is this physical overlay+xattr
# approach, not a libc fallback in chunkah. The overlay+fakecap-restore path
# remains required because chunkah's rustix xattr backend uses raw syscalls that
# bypass LD_PRELOAD, so xattrs must be physically applied to a writable overlay.
# See also: projectbluefin/dakota#231.
[group('build')]
[doc('Rechunk an image into content-addressed layers with chunkah')]
chunkify image_ref:
    #!/usr/bin/env bash
    set -euo pipefail

    if [ "${BUILD_SKIP_CHUNKIFY:-}" = "1" ]; then
        echo "==> Skipping chunkify (BUILD_SKIP_CHUNKIFY=1)"
        exit 0
    fi

    # Use sudo unless already root.
    SUDO_CMD=""
    if [ "$(id -u)" -ne 0 ]; then
        SUDO_CMD="sudo"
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
    # Note: coreos/chunkah#113 was closed — the resolution is this overlay+xattr approach,
    # not a libc fallback in chunkah. The overlay+fakecap path stays required.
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

# Ensure bcvk is installed (auto-installs via cargo if missing)
_ensure-bcvk:
    #!/usr/bin/env bash
    set -euo pipefail
    if command -v bcvk &>/dev/null; then
        exit 0
    fi
    echo "bcvk not found. Attempting to install via cargo..."
    if command -v cargo &>/dev/null; then
        cargo install --locked --git https://github.com/bootc-dev/bcvk bcvk
    else
        echo "ERROR: bcvk is not installed and cargo is not available for auto-install." >&2
        echo "" >&2
        echo "Install bcvk manually:" >&2
        echo "  Cargo:       cargo install --locked --git https://github.com/bootc-dev/bcvk bcvk" >&2
        echo "  Fedora 42+:  sudo dnf install bcvk" >&2
        echo "" >&2
        echo "Also ensure qemu-kvm and virtiofsd are installed on the host." >&2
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

    # Use sudo unless already root
    SUDO_CMD=""
    if [ "$(id -u)" -ne 0 ]; then
        SUDO_CMD="sudo"
    fi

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

# Interactive debug session — boots the image, captures serial console and systemd
# journal on exit. Artifacts are saved to ./debug-session/ for bug reports.
# Requires: bcvk, qemu-kvm, virtiofsd
[group('vm')]
[doc('Boot interactively and save console + journal to ./debug-session')]
debug-session: _ensure-bcvk
    #!/usr/bin/env bash
    set -euo pipefail

    VM_NAME="mercury-debug-$$"
    SESSION_DIR="./debug-session"
    START_TS=$(date +%s)

    # Use sudo unless already root
    SUDO_CMD=""
    if [ "$(id -u)" -ne 0 ]; then
        SUDO_CMD="sudo"
    fi

    if ! $SUDO_CMD podman image exists "{{image_name}}:{{image_tag}}"; then
        echo "ERROR: Image '{{image_name}}:{{image_tag}}' not found in podman." >&2
        echo "Run 'just build' first to build and export the OCI image." >&2
        exit 1
    fi

    cleanup() {
        set +e
        END_TS=$(date +%s)
        DURATION=$((END_TS - START_TS))

        # Capture console log via podman logs (works even if guest hung/crashed)
        $SUDO_CMD podman logs "$VM_NAME" > "${SESSION_DIR}/serial.log" 2>/dev/null || true

        # Capture journal and summary via SSH if VM is still reachable
        KERNEL="unknown"
        FAILED_DISPLAY="none"
        if $SUDO_CMD bcvk ephemeral ssh "$VM_NAME" -- true 2>/dev/null; then
            echo "==> Capturing systemd journal..."
            $SUDO_CMD bcvk ephemeral ssh "$VM_NAME" -- journalctl -b --no-pager > "${SESSION_DIR}/journal.log" 2>/dev/null || true

            KERNEL=$($SUDO_CMD bcvk ephemeral ssh "$VM_NAME" -- uname -r 2>/dev/null || echo "unknown")
            FAILED=$($SUDO_CMD bcvk ephemeral ssh "$VM_NAME" -- systemctl list-units --state=failed --no-legend --plain 2>/dev/null | awk '{print $1}' | head -10 | paste -sd ',' 2>/dev/null || true)
            if [ -n "$FAILED" ]; then FAILED_DISPLAY="$FAILED"; fi
        fi

        {
            echo "Debug session: {{image_name}}:{{image_tag}}"
            echo "Duration: ${DURATION}s"
            echo "Kernel: ${KERNEL}"
            echo "Failed units: ${FAILED_DISPLAY}"
            echo ""
            echo "Artifacts:"
            echo "  serial.log   — full serial console from boot"
            echo "  journal.log  — systemd journal from this boot"
            echo "  summary.txt  — this file"
            echo ""
            echo "Include these artifacts when filing an issue at:"
            echo "  https://github.com/siddhj2206/mercury/issues"
        } > "${SESSION_DIR}/summary.txt"

        echo ""
        echo "==> Debug session artifacts in ${SESSION_DIR}/"
        if [[ -f "${SESSION_DIR}/serial.log" ]]; then
            echo "    serial.log   ($(du -sh "${SESSION_DIR}/serial.log" | cut -f1)) — full serial console from boot"
        fi
        if [[ -f "${SESSION_DIR}/journal.log" ]]; then
            echo "    journal.log  ($(du -sh "${SESSION_DIR}/journal.log" | cut -f1)) — systemd journal from this boot"
        fi
        if [[ -f "${SESSION_DIR}/summary.txt" ]]; then
            echo "    summary.txt  — session summary"
        fi
        echo ""
        echo "File an issue with the artifacts above:"
        echo "  https://github.com/siddhj2206/mercury/issues"

        echo "==> Tearing down VM ${VM_NAME}..."
        $SUDO_CMD bcvk ephemeral rm -f "$VM_NAME" 2>/dev/null || true
    }
    trap cleanup EXIT

    mkdir -p "${SESSION_DIR}"

    echo "==> debug-session: booting {{image_name}}:{{image_tag}} with serial capture..."
    echo "    RAM: {{vm_ram}}M, CPUs: {{vm_cpus}}"
    echo "    Artifacts will be saved to ${SESSION_DIR}/"
    echo ""

    # Launch VM detached; -K enables bcvk ephemeral ssh, --console routes guest
    # serial output to podman logs for reliable capture even when guest is hung
    $SUDO_CMD bcvk ephemeral run -d --rm -K --console \
        --memory "{{vm_ram}}M" \
        --vcpus "{{vm_cpus}}" \
        --name "$VM_NAME" \
        "localhost/{{image_name}}:{{image_tag}}"

    # Wait for SSH to become available
    echo "==> Waiting for VM to boot..."
    ELAPSED=0
    TIMEOUT=120
    while [ $ELAPSED -lt "$TIMEOUT" ]; do
        if $SUDO_CMD bcvk ephemeral ssh "$VM_NAME" -- true 2>/dev/null; then
            break
        fi
        sleep 5
        ELAPSED=$((ELAPSED + 5))
        printf '.' >&2
    done
    echo ""

    if [ $ELAPSED -ge "$TIMEOUT" ]; then
        echo "FAIL: SSH did not become available within ${TIMEOUT}s" >&2
        exit 1
    fi
    echo "==> VM ready after ~${ELAPSED}s. Starting interactive session."
    echo "    Reproduce your bug here. Exit the shell when done (Ctrl+D)."
    echo ""

    # Drop user into interactive SSH session
    $SUDO_CMD bcvk ephemeral ssh "$VM_NAME"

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

    # Use sudo unless already root
    SUDO_CMD=""
    if [ "$(id -u)" -ne 0 ]; then
        SUDO_CMD="sudo"
    fi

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

    # SSH comes up at ssh-access.target, before the boot transaction
    # finishes (brew-setup alone holds multi-user.target for ~25s), so wait
    # for systemd to leave "starting" before checking targets. Match the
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
        "bootc:bootc status"
        "no-zram:test ! -e /sys/block/zram0"
        "systemd-oomd:systemctl is-active systemd-oomd.service"
        # -d follows the link: a dangling DCommon (a missing submodule) fails.
        "dms-dcommon:test -d /usr/share/quickshell/dms/DCommon"
        # Tools Mercury's own scripts call (mercury CLI, swapfile init).
        "script-tools:command -v jq zstd chattr mkswap"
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
            FAIL=$((FAIL + 1))
        fi
    done

    echo ""
    if [ $FAIL -eq 0 ]; then
        echo "PASS: all ${PASS} checks passed"
        STATUS=0
    else
        echo "FAIL: ${FAIL} check(s) failed" >&2
    fi
    exit $STATUS

# Inspect the built bootc image.
[group('info')]
[doc('Inspect the built bootc image')]
inspect: _ensure-bcvk
    #!/usr/bin/env bash
    set -euo pipefail

    # Use sudo unless already root
    SUDO_CMD=""
    if [ "$(id -u)" -ne 0 ]; then
        SUDO_CMD="sudo"
    fi

    $SUDO_CMD bcvk images list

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
        --runtime runc \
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
        --runtime runc \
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
                --spdx-namespace "https://github.com/siddhj2206/mercury/sbom/${GIT_SHA}" \
                --spdx-creator "Tool: buildstream-sbom" \
                --spdx-creator "Organization: siddhj2206" \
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
#        just verify ghcr.io/siddhj2206/mercury:2026.11.22
[group('check')]
[doc('Verify the cosign signature of a published image')]
verify image_ref="":
    #!/usr/bin/env bash
    set -euo pipefail

    IMAGE="{{image_ref}}"
    [ -z "$IMAGE" ] && IMAGE="ghcr.io/siddhj2206/mercury:latest"

    echo "==> Verifying cosign signature for: ${IMAGE}"
    # Exact identity: only build.yml on main may have signed. GitHub keeps
    # owner capitalisation in the cert; match case-insensitively.
    cosign verify \
        --certificate-identity-regexp \
            '(?i)^https://github\.com/siddhj2206/mercury/\.github/workflows/build\.yml@refs/heads/main$' \
        --certificate-oidc-issuer https://token.actions.githubusercontent.com \
        "${IMAGE}" && echo "PASS: signature valid"

[group('check')]
[doc('Run bootc container lint on the built image')]
lint:
    #!/usr/bin/env bash
    set -euo pipefail

    # Use sudo unless already root
    SUDO_CMD=""
    if [ "$(id -u)" -ne 0 ]; then
        SUDO_CMD="sudo"
    fi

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
# Assert the image's swap architecture: zram disabled, zswap kargs present,
# swapfile units wired. Guards against the #1131 overlap regression where the
# upstream zram-generator config silently won over the intended override.
[group('check')]
[doc('Assert memory setup: zram off, zswap + swapfile, systemd-oomd policy')]
swap-audit:
    #!/usr/bin/env bash
    set -euo pipefail

    # Use sudo unless already root
    SUDO_CMD=""
    if [ "$(id -u)" -ne 0 ]; then
        SUDO_CMD="sudo"
    fi

    echo "==> Auditing swap/zram configuration in {{image_name}}:{{image_tag}}..."
    $SUDO_CMD podman run --rm --pull=never \
        "{{image_name}}:{{image_tag}}" \
        bash -c '
        set -uo pipefail
        STATUS=0
        fail() { echo "FAIL: $1" >&2; STATUS=1; }

        if grep -q "^\[zram" /usr/lib/systemd/zram-generator.conf 2>/dev/null; then
            fail "/usr/lib/systemd/zram-generator.conf still defines a zram device"
        fi
        if compgen -G "/etc/systemd/zram-generator.conf*" > /dev/null; then
            fail "unexpected zram-generator config under /etc"
        fi

        # GNOME OS zswap-generator would add a loop-backed swap on the read-only root.
        if [ -e /usr/lib/systemd/system-generators/zswap-generator ] || [ -e /usr/lib/zswap-generator ]; then
            fail "GNOME OS zswap-generator still shipped"
        fi
        [ -e /usr/lib/sysctl.d/50-zswap.conf ] && fail "GNOME OS 50-zswap.conf sysctl still shipped"
        SYSCTL=/usr/lib/sysctl.d/60-zswap.conf
        for setting in "vm.swappiness = 100" "vm.watermark_scale_factor = 200" "vm.watermark_boost_factor = 0"; do
            grep -qxF "$setting" "$SYSCTL" 2>/dev/null || fail "$SYSCTL missing: $setting"
        done

        KARGS=/usr/lib/bootc/kargs.d/20-zswap.toml
        if [ ! -f "$KARGS" ]; then
            fail "$KARGS missing"
        else
            grep -q "zswap.enabled=1" "$KARGS" || fail "zswap.enabled=1 karg missing"
            # kernel 7.x removed the zswap.zpool parameter
            grep -q "zpool" "$KARGS" && fail "dead zswap.zpool karg present"
        fi

        [ -f /usr/lib/systemd/system/var-swap-swapfile.swap ] \
            || fail "var-swap-swapfile.swap unit missing"
        [ -L /usr/lib/systemd/system/swap.target.wants/var-swap-swapfile.swap ] \
            || fail "swap.target.wants/var-swap-swapfile.swap symlink missing"
        [ -x /usr/libexec/mercury-swapfile-init ] \
            || fail "/usr/libexec/mercury-swapfile-init missing or not executable"

        # Actually run it. The container overlayfs cannot back a swapfile so it
        # exits early, but only after sizing and the free-space arithmetic --
        # which is where a broken coreutils invocation would surface. Presence
        # checks alone shipped exactly such a bug once.
        /usr/libexec/mercury-swapfile-init \
            || fail "mercury-swapfile-init exited non-zero"

        # systemd-oomd: shipped, enabled, and policy on every slice but session.slice.
        SD=/usr/lib/systemd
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
            fail "oomd policy reaches session.slice: it would kill niri or DMS"
        fi

        [ "$STATUS" -eq 0 ] && echo "PASS: swap/zram/oomd configuration OK"
        exit "$STATUS"
        '
