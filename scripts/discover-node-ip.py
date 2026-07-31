#!/usr/bin/env python3
"""Locate a node's current address on the host-only network by MAC.

A freshly booted Talos node has no machine config, so it comes up in
maintenance mode on whichever DHCP pool address it happens to get — VirtualBox's
`--fixed-address` reservations are written successfully but ignored by the vmnet
backend on macOS, so the address cannot be predicted. This finds it by MAC
instead.

Once a node's machine config has landed it holds its static address instead, so
that address is checked first and the pool is only swept as a fallback. That
keeps the lookup stable across repeat runs rather than flapping between the
maintenance and final addresses.

Reads a JSON object on stdin and writes {"ip": "..."} on stdout, per the
Terraform/OpenTofu external data source protocol.
"""

import ipaddress
import json
import re
import socket
import subprocess
import sys
import time
from concurrent.futures import ThreadPoolExecutor

TALOS_API_PORT = 50000
POLL_INTERVAL = 5

ARP_LINE = re.compile(r"\((\d+\.\d+\.\d+\.\d+)\) at ([0-9a-fA-F:]+)")


def fail(message):
    print(message, file=sys.stderr)
    sys.exit(1)


def canonical_mac(mac):
    """Normalise a MAC for comparison.

    The provider reports `080027FC8FFC` while `arp` prints `8:0:27:fc:8f:fc`,
    stripping leading zeros per octet — so compare numerically rather than
    textually.
    """
    text = mac.strip()
    parts = re.split(r"[:-]", text) if (":" in text or "-" in text) else [
        text[i:i + 2] for i in range(0, len(text), 2)
    ]
    try:
        octets = tuple(int(part, 16) for part in parts)
    except ValueError:
        fail(f"cannot parse MAC address: {mac!r}")
    if len(octets) != 6:
        fail(f"expected 6 octets in MAC address, got {len(octets)}: {mac!r}")
    return octets


def ping(address):
    # Populates the host ARP cache; the reply itself is irrelevant.
    subprocess.run(
        ["ping", "-c", "1", "-W", "300", address],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        check=False,
    )


def arp_table():
    try:
        output = subprocess.run(
            ["arp", "-an"], capture_output=True, text=True, check=False
        ).stdout
    except OSError as exc:
        fail(f"could not run arp: {exc}")

    table = {}
    for line in output.splitlines():
        match = ARP_LINE.search(line)
        if not match:
            continue
        address, mac = match.groups()
        if "incomplete" in mac:
            continue
        try:
            table[canonical_mac(mac)] = address
        except SystemExit:
            continue
    return table


def port_open(address, port, timeout=2):
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
        sock.settimeout(timeout)
        return sock.connect_ex((address, port)) == 0


def main():
    try:
        query = json.load(sys.stdin)
    except json.JSONDecodeError as exc:
        fail(f"invalid query JSON: {exc}")

    try:
        mac = canonical_mac(query["mac"])
        static_ip = query["static_ip"]
        pool_start = ipaddress.IPv4Address(query["pool_start"])
        pool_end = ipaddress.IPv4Address(query["pool_end"])
        timeout = int(query["timeout"])
        node_name = query.get("node_name", "node")
    except KeyError as exc:
        fail(f"missing required query key: {exc}")
    except ValueError as exc:
        fail(f"invalid query value: {exc}")

    pool = [
        str(ipaddress.IPv4Address(value))
        for value in range(int(pool_start), int(pool_end) + 1)
    ]

    deadline = time.time() + timeout
    while True:
        # The node's final address is checked first so that, once configured, the
        # answer stays put instead of alternating with a stale pool address.
        candidates = [static_ip] + pool
        with ThreadPoolExecutor(max_workers=64) as pool_executor:
            list(pool_executor.map(ping, candidates))

        found = arp_table().get(mac)
        if found and port_open(found, TALOS_API_PORT):
            json.dump({"ip": found}, sys.stdout)
            return

        if time.time() >= deadline:
            break
        time.sleep(POLL_INTERVAL)

    where = f"found at {found} but port {TALOS_API_PORT} closed" if found else (
        "not seen on the network at all"
    )
    fail(
        f"error: could not reach {node_name} (MAC {query['mac']}) within {timeout}s — {where}.\n"
        f"  Searched {static_ip} and {pool_start}-{pool_end}.\n"
        f"  If the VM is running, its host-only adapter may not have come up —\n"
        f"  try nic_type = \"82540EM\" instead of \"virtio\" in vms.tf."
    )


if __name__ == "__main__":
    main()
