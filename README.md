# Talos Kubernetes cluster on VirtualBox

Stands up a Talos Linux Kubernetes cluster on local VirtualBox with a single
`tofu apply`, and hands back a working `kubeconfig`.

Default topology is 1 control plane + 2 workers at Talos'
[recommended sizing](https://docs.siderolabs.com/talos/v1.13/getting-started/system-requirements):

```text
192.168.56.0/24   host-only network "talos-net"

  talos-cp-1       192.168.56.11    4 vCPU / 4096 MB / 100 GiB
  talos-worker-1   192.168.56.21    2 vCPU / 2048 MB / 100 GiB
  talos-worker-2   192.168.56.22    2 vCPU / 2048 MB / 100 GiB

  endpoint: https://192.168.56.11:6443
```

## Requirements

| Tool | Notes |
| --- | --- |
| [OpenTofu](https://opentofu.org) ≥ 1.8 | `brew install opentofu`. Use `tofu`, not `terraform` — the VirtualBox provider's current release is published to the OpenTofu registry, while the Terraform registry lags behind. |
| VirtualBox 7.x | With VT-x/AMD-V enabled. `VBoxManage` must be on `PATH`. |
| `talosctl`, `kubectl` | Only for interacting with the cluster afterwards. |

[bin/install-tofu-virtualbox.sh](bin/install-tofu-virtualbox.sh) installs both
OpenTofu and VirtualBox on Debian/Ubuntu-family Linux from their vendors' apt
repositories; [bin/install-tofu-virtualbox.bat](bin/install-tofu-virtualbox.bat)
does the same on Windows 11 via winget.

Roughly 8 vCPU and 8 GB RAM are committed while the cluster runs. Disks are
sparse, so the 100 GiB nodes cost a few GB each in practice.

## Usage

```bash
tofu init
tofu apply

export TALOSCONFIG=$PWD/_out/talosconfig
export KUBECONFIG=$PWD/_out/kubeconfig

talosctl -n 192.168.56.11 health
kubectl get nodes -o wide
```

Teardown:

```bash
tofu destroy
```

The golden disk image in `~/.talos-images/` deliberately survives `destroy`, so
re-applying skips the ~205 MB download.

## How it works

**The image.** [scripts/prepare-image.sh](scripts/prepare-image.sh) downloads the
prebuilt OVA from
[talos-virtualbox-vm](https://github.com/bryanjbelanger/talos-virtualbox-vm),
extracts its stream-optimized VMDK, converts it to a VDI, and grows it to
`disk_size_mb`. That single golden image is then cloned per node by the
provider's `disk_image` argument, each clone getting a fresh medium UUID. The
VMDK inside the OVA carries an unpredictable build number, so the script
discovers it rather than constructing the filename.

**Networking.** Each node gets two adapters, and the order matters:

- **NIC1 — host-only.** The node's stable address. Carries the Talos API
  (50000), the Kubernetes API (6443), etcd, and pod traffic.
- **NIC2 — NAT.** Default route and DNS, so nodes can pull images. The host-only
  segment has no route off-host, which is the whole reason NIC2 exists.

Two consequences are handled explicitly in [talos.tf](talos.tf): the NAT address
is `10.0.3.15` on *every* node, so the kubelet and etcd are both pinned to the
host-only subnet (`nodeIP.validSubnets`, `etcd.advertisedSubnets`) — otherwise
every node would advertise the same address. And the host-only DHCP server
suppresses options 3 and 6 ([network.tf](network.tf)) so it cannot install a
competing default route or an unusable nameserver.

**Static addressing.** VirtualBox does not attach a usable DHCP server to a
host-only network automatically, so nothing would hand out addresses.
[network.tf](network.tf) adds one explicitly, bound to the network's internal
name — which differs per host OS (`hostonly-<name>` on macOS,
`HostInterfaceNetworking-vboxnetN` on Linux/Windows), so it comes from the
provider's computed `dhcp_network_name` attribute.

That DHCP server exists *only* to get nodes onto the network in maintenance
mode. It is not what gives them their addresses, because **VirtualBox's
`--fixed-address` reservations do not work on macOS.** They are accepted and
stored correctly — `VBoxManage list dhcpservers` shows them with the right MACs
— but the vmnet backend ignores them and hands out pool addresses in boot order
instead.

So addresses are assigned by Talos, not by DHCP:

```text
boot -> node lands on some pool address in maintenance mode
     -> located by MAC (scripts/discover-node-ip.py)
     -> machine config applied, pinning its address to that MAC
     -> node reappears on its static address
```

The machine config selects the interface by MAC rather than by name, since
interface names depend on PCI enumeration:

```yaml
machine:
  network:
    interfaces:
      - deviceSelector:
          hardwareAddr: "08:00:27:fc:8f:fc"
        addresses: ["192.168.56.11/24"]
        dhcp: false
```

Node addresses therefore sit *outside* the DHCP pool — a node holds a pool
address only briefly, before its config lands.

**Hostnames.** Talos 1.13 carries the hostname in its own `HostnameConfig`
document, defaulting to `auto: stable`. Setting `machine.network.hostname` in
v1alpha1 alongside it is rejected outright (`static hostname is already set in
v1alpha1 config`), so [talos.tf](talos.tf) emits a second document with
`auto: "off"` and an explicit name. That is what makes Kubernetes node names
match the VM names.

**Bootstrap.** Nodes boot an already-installed Talos with no machine config, so
they land in maintenance mode. [talos.tf](talos.tf) generates the machine
configs, applies them, bootstraps etcd on the first control-plane node, waits for
cluster health, and writes `_out/talosconfig` and `_out/kubeconfig` at mode 0600.

## Configuration

Everything is variable-driven — see [variables.tf](variables.tf). The most useful:

| Variable | Default | Notes |
| --- | --- | --- |
| `cluster_name` | `talos` | Also the VM name prefix. |
| `talos_version` | `v1.13.7` | Must match a release tag in `talos-virtualbox-vm`. |
| `control_plane_count` | `1` | Odd numbers only. `3` gives a real etcd quorum and automatically switches the endpoint to a shared VIP. |
| `worker_count` | `2` | `0` makes the control plane schedulable so a single node is still usable. |
| `network_cidr` | `192.168.56.0/24` | `.2` DHCP server, `.11+` control plane, `.21+` workers, `.100` host, `.101-.199` DHCP pool. |
| `disk_size_mb` | `102400` | Applied to the golden image, inherited by every node. |
| `ova_sha256` | `""` | Optional integrity pin — the release publishes no checksum, so this is the only way to fix the image. |

To drop from *recommended* to *minimum* sizing: `control_plane_cpus = 2`,
`control_plane_memory = 2048`, `worker_cpus = 1`, `worker_memory = 1024`,
`disk_size_mb = 10240`.

## Troubleshooting

**A node is never found, or times out on its static address.** Both scripts
print which case you're in. Find where the node actually landed with
`arp -an | grep -i 08:00:27`, and ask it what address it thinks it has:

```bash
talosctl get addresses --insecure -n <address>
```

If the node does not appear on the network at all, its host-only adapter may not
have come up — switch `nic_type` from `virtio` to `82540EM` in [vms.tf](vms.tf).

**Shrinking `disk_size_mb`.** VirtualBox cannot shrink a VDI. The image script
refuses rather than silently rebuilding an image that node disks are already
cloned from — delete `~/.talos-images/*.vdi` and re-apply if you really want to.

**`tofu init` cannot find the provider.** Confirm you're running `tofu` and not
`terraform`; the Terraform registry carries an older release of the VirtualBox
provider.
