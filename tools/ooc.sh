#!/bin/bash
# Out-of-context synthesis, optimization and placement of one module with
# Vivado, and a summary of its size and timing.
#
#   VIVADO_CMD=<wrapper or vivado> [PART=...] [PERIOD=5.000] [OUT=<dir>] \
#   [PLACE=1] [FLATTEN=rebuilt] tools/ooc.sh TOP [PARAM=VALUE ...]
#
# SPDX-License-Identifier: Zlib
set -eu
trap 'sync' EXIT
[ $# -ge 1 ] || { echo "usage: ooc.sh TOP [PARAM=VALUE ...]" >&2; exit 2; }
root=$(cd "$(dirname -- "$0")/.." && pwd)
top=$1
shift
out=${OUT:-$root/build/ooc/$top}
mkdir -p "$out"
export VIVADO_SLOTS=${VIVADO_SLOTS:-3}
rc=0
(cd "$out" && timeout "${VIVADO_TIMEOUT:-7200}" "${VIVADO_CMD:-vivado}" \
	-mode batch -nojournal -log "$out/vivado.log" -source "$root/tools/ooc.tcl" \
	-tclargs "$root" "$out" "${PART:-xcku5p-ffvb676-2-i}" "$top" \
	"${PERIOD:-5.000}" "${PLACE:-1}" "${FLATTEN:-rebuilt}" "$@" \
	</dev/null >"$out/stdout.log" 2>&1) || rc=$?
if [ $rc -ne 0 ] || [ ! -f "$out/summary.txt" ]; then
	grep -E '^ERROR' "$out/vivado.log" | head -20 >&2 || true
	echo "ooc: FAILED rc=$rc ($out/vivado.log)" >&2
	exit 1
fi
cat "$out/summary.txt"
