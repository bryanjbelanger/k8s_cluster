#!/usr/bin/env bash
#
# Block until a node answers on its final static address.
#
# Run after the machine config is applied, when the node should have dropped its
# maintenance-mode DHCP address and come back on the address its config pins.
# The API is authenticated by this point, so reachability is tested at the TCP
# layer rather than with an API call.

set -euo pipefail

: "${NODE_NAME:?}" "${NODE_IP:?}" "${TIMEOUT_SECONDS:?}"

readonly TALOS_API_PORT=50000
readonly POLL_INTERVAL=5

printf '==> waiting for %s on its static address (%s:%s), timeout %ss\n' \
    "$NODE_NAME" "$NODE_IP" "$TALOS_API_PORT" "$TIMEOUT_SECONDS"

elapsed=0
while (( elapsed < TIMEOUT_SECONDS )); do
    if nc -z -G 2 -w 2 "$NODE_IP" "$TALOS_API_PORT" 2>/dev/null; then
        printf '==> %s is up on %s after %ss\n' "$NODE_NAME" "$NODE_IP" "$elapsed"
        exit 0
    fi
    sleep "$POLL_INTERVAL"
    elapsed=$(( elapsed + POLL_INTERVAL ))
done

printf 'error: %s never answered on %s:%s within %ss\n' \
    "$NODE_NAME" "$NODE_IP" "$TALOS_API_PORT" "$TIMEOUT_SECONDS" >&2

if ! VBoxManage list runningvms | grep -q "\"${NODE_NAME}\""; then
    printf '  The VM is not running — check `VBoxManage startvm %s --type headless`.\n' \
        "$NODE_NAME" >&2
else
    printf '  The VM is running, so the machine config most likely did not take
  effect. Look for the node on its old maintenance address:

    arp -an | grep -i "08:00:27"

  and check what address it believes it has:

    talosctl get addresses --insecure -n <address>\n' >&2
fi

exit 1
