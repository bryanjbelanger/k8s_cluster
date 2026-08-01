#!/usr/bin/env bash
#
# Install the cluster's host prerequisites on Linux: OpenTofu >= 1.8 and
# VirtualBox 7.x, from their vendors' apt repositories.
#
# Debian/Ubuntu-family only (anything with apt-get, including Mint). Oracle
# ships VirtualBox for Linux hosts as amd64 only, so other architectures are
# refused up front.
#
# Idempotent: each tool is skipped if a suitable version is already installed.
#
#   VBOX_VERSION=7.2 bin/install-tofu-virtualbox.sh    # override the 7.1 default

set -euo pipefail

VBOX_VERSION="${VBOX_VERSION:-7.1}"
MIN_TOFU_VERSION="1.8"
KEYRING_DIR="/etc/apt/keyrings"

log() { printf '==> %s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

command -v apt-get >/dev/null 2>&1 \
    || die "apt-get not found — this script only supports Debian/Ubuntu-family distros.
For others, see https://opentofu.org/docs/intro/install/ and
https://www.virtualbox.org/wiki/Linux_Downloads"

[[ "$(uname -m)" == "x86_64" ]] \
    || die "unsupported architecture $(uname -m) — Oracle only ships VirtualBox for x86_64 Linux hosts"

for tool in curl gpg; do
    command -v "$tool" >/dev/null 2>&1 || die "$tool not found on PATH"
done

# Everything below writes to /etc or installs packages.
SUDO=""
if [[ "$(id -u)" -ne 0 ]]; then
    command -v sudo >/dev/null 2>&1 || die "not root and sudo not found"
    SUDO="sudo"
fi

# Oracle's repo is keyed by the *Ubuntu* codename, so on derivatives like Mint
# the base codename must be used, not the distro's own.
. /etc/os-release
codename="${UBUNTU_CODENAME:-${VERSION_CODENAME:-}}"
[[ -n "$codename" ]] || die "cannot determine distro codename from /etc/os-release"

$SUDO install -m 0755 -d "$KEYRING_DIR"

apt_updated=""
apt_update_once() {
    [[ -n "$apt_updated" ]] && return 0
    $SUDO apt-get update
    apt_updated=1
}

# ---------------------------------------------------------------------------
# OpenTofu
# ---------------------------------------------------------------------------
tofu_version() { tofu version -json 2>/dev/null | grep -o '"[0-9][0-9.]*"' | head -1 | tr -d '"'; }

if command -v tofu >/dev/null 2>&1; then
    current="$(tofu_version || true)"
    if [[ -n "$current" && "$(printf '%s\n' "$MIN_TOFU_VERSION" "$current" | sort -V | head -1)" == "$MIN_TOFU_VERSION" ]]; then
        log "OpenTofu $current already installed, skipping"
    else
        log "OpenTofu ${current:-unknown} is older than $MIN_TOFU_VERSION, upgrading"
        apt_update_once
        $SUDO apt-get install -y tofu
    fi
else
    log "installing OpenTofu apt repository"
    curl -fsSL https://get.opentofu.org/opentofu.gpg \
        | $SUDO tee "$KEYRING_DIR/opentofu.gpg" >/dev/null
    curl -fsSL https://packages.opentofu.org/opentofu/tofu/gpgkey \
        | $SUDO gpg --no-tty --batch --dearmor --yes -o "$KEYRING_DIR/opentofu-repo.gpg"
    $SUDO chmod a+r "$KEYRING_DIR/opentofu.gpg" "$KEYRING_DIR/opentofu-repo.gpg"

    echo "deb [signed-by=$KEYRING_DIR/opentofu.gpg,$KEYRING_DIR/opentofu-repo.gpg] https://packages.opentofu.org/opentofu/tofu/any/ any main" \
        | $SUDO tee /etc/apt/sources.list.d/opentofu.list >/dev/null

    log "installing OpenTofu"
    apt_update_once
    $SUDO apt-get install -y tofu
    log "OpenTofu $(tofu_version) installed"
fi

# ---------------------------------------------------------------------------
# VirtualBox
# ---------------------------------------------------------------------------
if command -v VBoxManage >/dev/null 2>&1; then
    log "VirtualBox $(VBoxManage --version) already installed, skipping"
else
    log "installing VirtualBox apt repository (codename: $codename)"
    curl -fsSL https://www.virtualbox.org/download/oracle_vbox_2016.asc \
        | $SUDO gpg --no-tty --batch --dearmor --yes -o "$KEYRING_DIR/oracle-virtualbox-2016.gpg"
    $SUDO chmod a+r "$KEYRING_DIR/oracle-virtualbox-2016.gpg"

    echo "deb [arch=amd64 signed-by=$KEYRING_DIR/oracle-virtualbox-2016.gpg] https://download.virtualbox.org/virtualbox/debian $codename contrib" \
        | $SUDO tee /etc/apt/sources.list.d/virtualbox.list >/dev/null

    apt_updated=""  # a repo was just added, so the cache is stale again
    apt_update_once

    # The package builds its kernel modules on install, which needs the
    # running kernel's headers; -generic is the fallback for kernels whose
    # exact headers are no longer published.
    $SUDO apt-get install -y dkms "linux-headers-$(uname -r)" \
        || $SUDO apt-get install -y dkms linux-headers-generic

    log "installing virtualbox-$VBOX_VERSION"
    $SUDO apt-get install -y "virtualbox-$VBOX_VERSION"

    vbox_user="${SUDO_USER:-${USER:-}}"
    if [[ -n "$vbox_user" ]]; then
        $SUDO usermod -aG vboxusers "$vbox_user"
        log "added $vbox_user to vboxusers (takes effect on next login)"
    fi
    log "VirtualBox $(VBoxManage --version) installed"
fi

# The cluster's VMs need hardware virtualization; warn rather than fail so the
# install itself still completes on machines where it's merely disabled.
grep -qE 'vmx|svm' /proc/cpuinfo \
    || log "WARNING: no VT-x/AMD-V found in /proc/cpuinfo — enable it in firmware, or nested virtualization if this is a VM"

log "all prerequisites ready"
