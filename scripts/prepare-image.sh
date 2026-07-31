#!/usr/bin/env bash
#
# Build the golden Talos VDI that every node's disk is cloned from.
#
# Downloads the prebuilt OVA from bryanjbelanger/talos-virtualbox-vm, converts
# its stream-optimized VMDK into a VDI, and grows it to the requested size.
# Talos expands its EPHEMERAL partition to fill the disk on first boot.
#
# Idempotent: exits early if the VDI already exists at the requested size.
# Driven entirely by environment variables set from image.tf.

set -euo pipefail

: "${IMAGE_DIR:?}" "${OVA_URL:?}" "${OVA_PATH:?}" "${VDI_PATH:?}" "${DISK_SIZE_MB:?}"
OVA_SHA256="${OVA_SHA256:-}"

log() { printf '==> %s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

for tool in curl tar VBoxManage; do
    command -v "$tool" >/dev/null 2>&1 || die "$tool not found on PATH"
done

mkdir -p "$IMAGE_DIR"

# VirtualBox reports capacity in bytes; compare against the requested MB.
vdi_capacity_mb() {
    VBoxManage showmediuminfo disk "$1" 2>/dev/null \
        | awk -F: '/^Capacity:/ { gsub(/[^0-9]/, "", $2); print $2; exit }'
}

# ---------------------------------------------------------------------------
# Already built?
# ---------------------------------------------------------------------------
if [[ -f "$VDI_PATH" ]]; then
    current_mb="$(vdi_capacity_mb "$VDI_PATH" || true)"

    if [[ -n "$current_mb" && "$current_mb" -lt "$DISK_SIZE_MB" ]]; then
        log "growing existing image ${current_mb}MB -> ${DISK_SIZE_MB}MB"
        VBoxManage modifymedium disk "$VDI_PATH" --resize "$DISK_SIZE_MB"
        VBoxManage closemedium disk "$VDI_PATH" >/dev/null 2>&1 || true
    elif [[ -n "$current_mb" && "$current_mb" -gt "$DISK_SIZE_MB" ]]; then
        # VirtualBox cannot shrink a VDI. Rebuilding would mean deleting an
        # image that node disks may already be cloned from, so refuse instead.
        die "existing image is ${current_mb}MB, larger than the requested ${DISK_SIZE_MB}MB.
VirtualBox cannot shrink a VDI. Either raise disk_size_mb back to ${current_mb},
or delete ${VDI_PATH} and re-apply to rebuild from scratch."
    fi

    log "golden image ready: $VDI_PATH"
    exit 0
fi

# ---------------------------------------------------------------------------
# Download
# ---------------------------------------------------------------------------
if [[ ! -f "$OVA_PATH" ]]; then
    log "downloading $OVA_URL"
    # Download to .part so an interrupted transfer is never mistaken for a
    # complete OVA on the next run.
    curl -fL --retry 3 --retry-delay 2 --progress-bar \
        -o "${OVA_PATH}.part" "$OVA_URL" \
        || die "download failed: $OVA_URL"
    mv "${OVA_PATH}.part" "$OVA_PATH"
else
    log "using cached OVA: $OVA_PATH"
fi

# The release publishes no .mf manifest and no sidecar checksum, so integrity is
# verified two ways: an optional caller-supplied SHA256, and a structural check
# that the archive really is a readable OVA containing a disk.
if [[ -n "$OVA_SHA256" ]]; then
    log "verifying SHA256"
    actual="$(shasum -a 256 "$OVA_PATH" | awk '{print $1}')"
    [[ "$actual" == "$OVA_SHA256" ]] \
        || die "checksum mismatch for $OVA_PATH
  expected $OVA_SHA256
  actual   $actual"
fi

# ---------------------------------------------------------------------------
# Locate the disk inside the OVA
#
# The VMDK carries a build number that is not derivable from the Talos version
# (e.g. talosbuild-v1.13.7-72339-disk001.vmdk), so it has to be discovered.
# ---------------------------------------------------------------------------
vmdk_member="$(tar -tf "$OVA_PATH" 2>/dev/null | grep -E '\.vmdk$' | head -1)" \
    || die "cannot read $OVA_PATH as a tar archive — the download may be corrupt; delete it and re-apply"
[[ -n "$vmdk_member" ]] || die "no .vmdk found inside $OVA_PATH"

# Build in a temp dir on the same filesystem so the final move is atomic.
workdir="$(mktemp -d "${IMAGE_DIR}/.build-XXXXXX")"
cleanup() {
    # Drop anything clonemedium registered before removing the files behind it,
    # otherwise VirtualBox's media registry keeps dangling entries.
    [[ -n "${src_vmdk:-}" ]] && VBoxManage closemedium disk "$src_vmdk" >/dev/null 2>&1
    [[ -n "${tmp_vdi:-}" ]] && VBoxManage closemedium disk "$tmp_vdi" >/dev/null 2>&1
    rm -rf "$workdir"
    return 0
}
trap cleanup EXIT

log "extracting $vmdk_member"
tar -xf "$OVA_PATH" -C "$workdir" "$vmdk_member"

src_vmdk="${workdir}/${vmdk_member}"
tmp_vdi="${workdir}/talos.vdi"

log "converting to VDI"
VBoxManage clonemedium disk "$src_vmdk" "$tmp_vdi" --format VDI

# Resize only works on VDI, never on the stream-optimized VMDK, so it has to
# happen after the conversion.
log "resizing to ${DISK_SIZE_MB}MB"
VBoxManage modifymedium disk "$tmp_vdi" --resize "$DISK_SIZE_MB"

# Unregister before moving: the golden image is a clone *source*, not a medium
# VirtualBox should track, and a registered parent at the old path would
# conflict with per-node clones.
VBoxManage closemedium disk "$tmp_vdi" >/dev/null 2>&1 || true
VBoxManage closemedium disk "$src_vmdk" >/dev/null 2>&1 || true

mv "${workdir}/talos.vdi" "$VDI_PATH"

# Both media are now unregistered and the VDI has moved out of the workdir, so
# the exit trap has nothing left to close.
src_vmdk="" tmp_vdi=""

log "golden image ready: $VDI_PATH"
