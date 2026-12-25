#!/usr/bin/env bash
# Fails if a saved plan deletes or replaces a VM or a Longhorn volume.
# prevent_destroy can't catch a resource block that was removed from the code; this can.
# usage: no-deletes.sh <plan file>
set -euo pipefail
deletes=$(tofu show -json "$1" |  jq -r '
  .resource_changes[]
  | select(.type == "incus_instance" or (.address | test("longhorn")))
  | select(.change.actions | index("delete"))
  | .address')
if [ -n "$deletes" ]; then
  echo "::error::This plan deletes or replaces: $deletes"
  exit 1
fi
