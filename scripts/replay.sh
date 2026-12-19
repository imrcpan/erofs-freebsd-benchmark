#!/bin/sh
# Rebuild a report on FreeBSD/Linux without mounting images or executing hooks.
# Usage: sh scripts/replay.sh RESULT_DIR [benchmark-manifest.txt]
set -eu
export LC_ALL=C
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib/common.sh"
[ "$#" -ge 1 ] && [ "$#" -le 2 ] || die 'usage: replay.sh RESULT_DIR [benchmark-manifest.txt]'
result=$(cd "$1" && pwd)

# Parse the archived metadata as data, never as shell commands. Some lines
# contain several key=value pairs and others contain space-separated lists.
field() {
	awk -v key="$1" '
	    {
	        for (i=1; i<=NF; i++) {
	            if (index($i, key "=") != 1) continue
	            value=substr($i, length(key)+2)
	            if (key=="boards" || key=="targets")
	                for (j=i+1; j<=NF && !index($j,"="); j++) value=value " " $j
	            n++
	        }
	    }
	    END { if (n != 1 || value == "") exit 1; print value }' "$result/env.txt" ||
	    die "invalid or missing $1 in env.txt"
}
MEASURE=$(field targets)
boards=$(field boards)
runs=$(field runs)
mode=$(field image_mode)
verify=$(field verify_contents)
seed=$(field shuffle_seed)
disk=$(field io_device)
io_file=
[ "$disk" = none ] || io_file=$result/device.csv
case $runs in ''|*[!0-9]*|0) die 'invalid run count' ;; esac
case $mode in file|part) ;; *) die 'invalid image mode' ;; esac
case $verify in 0|1) ;; *) die 'invalid verification setting' ;; esac
case $boards in ''|*[!1-5\ ]*) die 'invalid board selection' ;; esac
cold=0
scope=none
policy=$(field cold_reset)
case $policy in
not-configured*) ;;
receipt-protocol-v2*)
	cold=1
	case " $boards " in
	*' 1 '*|*' 2 '*|*' 3 '*|*' 4 '*)
		scope=$(field cold_reset_scope)
		nonce=$(field cold_reset_run_nonce)
		case $nonce in *[!A-Fa-f0-9-]*) die 'invalid run id' ;; esac
		read -r saved <"$result/cache-reset/$nonce/scope"
		[ "$scope" = "$saved" ] || die 'inconsistent recorded scope' ;;
	esac ;;
*) die 'unknown cache policy' ;;
esac

# Board 5 uses the pinned logical corpus size, not successful timed bytes.
# Stage only its inputs in a private directory; leave the archive read-only.
case " $boards " in
*' 5 '*)
	[ "$#" -eq 2 ] || die 'board 5 requires the original benchmark-manifest.txt'
	if command -v sha256 >/dev/null 2>&1; then
		digest=$(sha256 -q <"$2")
	else
		digest=$(sha256sum <"$2" | awk '{print $1}')
	fi
	[ "$digest" = "$(field manifest_sha256)" ] || die 'manifest SHA-256 mismatch'
	mkdir -p ./.tmp
	OUT=$(mktemp -d "$PWD/.tmp/replay.XXXXXXXX")
	trap 'rm -f "$OUT/manifest.txt" "$OUT/images.tsv" "$OUT/extra.md"; rmdir "$OUT"' EXIT
	trap 'exit 1' INT TERM HUP
	META=$OUT
	cp "$2" "$META/manifest.txt"
	cp "$result/images.tsv" "$OUT/images.tsv"
	. "$here/tests/board5_erofs.sh"
	board_main ;;
esac

awk -F, -v fs_all="$REPORT_FS" -v selected_fs="$MEASURE" \
    -v runs="$runs" -v boards="$boards" -v mode="$mode" -v verify="$verify" \
    -v seed="$seed" -v io_file="$io_file" -v io_device="$disk" \
    -v cold_reset_configured="$cold" -v cold_reset_scope="$scope" \
    -f "$here/summary.awk" "$result/raw.csv"
case " $boards " in *' 5 '*) cat "$OUT/extra.md" ;; esac
