#!/bin/sh
# Fast, deterministic report/receipt fixtures. This does not mount or benchmark.
set -eu
export LC_ALL=C
here=$(cd "$(dirname "$0")" && pwd)
. "$here/../lib/common.sh"
tmpbase=$here/.tmp
mkdir -p "$tmpbase"
tmpbase=$(cd "$tmpbase" && pwd)
work=$(mktemp -d "$tmpbase/report-fixtures.XXXXXXXX")
cleanup() {
	case $work in
	"$tmpbase"/report-fixtures.*) rm -rf "$work" ;;
	*) printf 'refusing to remove unexpected fixture path: %s\n' "$work" >&2; exit 1 ;;
	esac
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

raw=$work/raw.csv
printf 'board,workload,fs,state,run,files,bytes,secs,errors,user_secs,sys_secs,status\n' >"$raw"
board=0
for metric in large small-seq small-rand golden-walk; do
	board=$((board + 1))
	i=0
	for fs in $FS_ALL; do
		i=$((i + 1))
		for run in 1 2 3; do
			for state in fresh-mount warm; do
				status=ok
				if [ "$metric" = large ] && [ "$fs" = zfs ] &&
				    [ "$run" -eq 2 ] && [ "$state" = fresh-mount ]; then
					status=mount_failed
				elif [ "$metric" = small-seq ] && [ "$fs" = erofs-lz4hc ] &&
				    [ "$run" -eq 3 ] && [ "$state" = warm ]; then
					status=invalid
				fi
				if [ "$status" != ok ]; then
					printf '%s,%s,%s,%s,%s,,,,,,,%s\n' \
					    "$board" "$metric" "$fs" "$state" "$run" "$status" >>"$raw"
				else
					centiseconds=$((100 + i * 2 + run))
					secs=$(printf '%d.%02d' "$((centiseconds / 100))" "$((centiseconds % 100))")
					printf '%s,%s,%s,%s,%s,1,1048576,%s,0,0.010000,0.005000,ok\n' \
					    "$board" "$metric" "$fs" "$state" "$run" "$secs" >>"$raw"
				fi
			done
		done
	done
done

awk -F, -v fs_all="$REPORT_FS" -v selected_fs="$FS_ALL" \
    -v cold_reset_configured=0 -f "$here/../summary.awk" "$raw" >"$work/fresh.md"
awk -F '[|]' '/^\|/ && NF != 10 { bad=1 } END { exit bad }' "$work/fresh.md"
test "$(grep -c '^## ' "$work/fresh.md")" -eq 4
test "$(grep -c '^| Filesystem' "$work/fresh.md")" -eq 8
test "$(grep -c '^| UFS' "$work/fresh.md")" -eq 8
test "$(grep -c '^### Fresh Mount$' "$work/fresh.md")" -eq 4
test "$(grep -c '^### Warm Read$' "$work/fresh.md")" -eq 4

# A missing ZFS round must also exclude its UFS counterpart from the ratio.
# The two paired ratios are 0.5 and 1.5; the unmatched UFS time is 9 s.
awk -F, 'BEGIN { OFS="," }
    NR == 1 { print; next }
    $2 == "large" && $4 == "fresh-mount" {
        if ($3 == "ufs") $8 = ($5 == 2 ? 9 : $5)
        else if ($3 == "zfs" && $12 == "ok") $8 = 2
        print
    }' "$raw" >"$work/paired.csv"
awk -v fs_all="$REPORT_FS" -v selected_fs="$FS_ALL" -f "$here/../summary.awk" "$work/paired.csv" >"$work/paired.md"
grep -E '^[|] ZFS [|].*[|] 1[.]00x [(]0[.]75-1[.]25[)] [|]$' "$work/paired.md" >/dev/null

# Join counters by exact sample identity; device totals are not rates.
awk -F, 'BEGIN { print "board,workload,fs,state,run,device,before_kib,after_kib" }
    NR > 1 { printf "%s,%s,%s,%s,%s,da9,%d,%d\n", $1,$2,$3,$4,$5,NR*1024,(NR+1)*1024 }' "$raw" >"$work/io.csv"
report() {
	awk -F, -v fs_all="$REPORT_FS" -v selected_fs="$FS_ALL" -v runs=3 -v boards='1 2 3 4' \
	    -v io_file="$work/io.csv" -v io_device=da9 -f "$here/../summary.awk" "$1"
}
report "$raw" >"$work/io.md"
awk -F '[|]' '/^[|]/ && NF != 11 {bad=1} END{exit bad}' "$work/io.md"
grep -F '| 1.000 |' "$work/io.md" >/dev/null
for corruption in truncate duplicate mismatch; do
	awk -v bad="$corruption" -F, 'BEGIN { OFS="," }
	    NR == 2 && bad=="truncate" { next }
	    NR == 2 && bad=="duplicate" { print }
	    NR == 2 && bad=="mismatch" { $7=99 }
	    { print }' "$raw" >"$work/bad.csv"
	if report "$work/bad.csv" >/dev/null 2>&1; then
		printf 'unexpectedly accepted %s\n' "$corruption" >&2
		exit 1
	fi
done
awk -F, 'BEGIN { OFS="," } NR == 1 { print; next } \
    { if ($4 == "fresh-mount") $4 = "cold-hook"; print }' "$raw" >"$work/hook.csv"
awk -F, -v fs_all="$REPORT_FS" -v selected_fs="$FS_ALL" \
    -v cold_reset_configured=1 -v cold_reset_scope=guest -f "$here/../summary.awk" "$work/hook.csv" >"$work/hook.md"
awk -F '[|]' '/^\|/ && NF != 10 { bad=1 } END { exit bad }' "$work/hook.md"
test "$(grep -c '^## ' "$work/hook.md")" -eq 4
test "$(grep -c '^| Filesystem' "$work/hook.md")" -eq 8
test "$(grep -c '^| UFS' "$work/hook.md")" -eq 8
grep -F '1.00x (1.00-1.00)' "$work/hook.md" >/dev/null

test "$(grep -c '^### Cold Read$' "$work/hook.md")" -eq 4
test "$(grep -c '^### Warm Read$' "$work/hook.md")" -eq 4
for report_file in fresh hook io; do
	awk '
	    NR == 1 { if ($0 != "# Summary") exit 1; next }
	    NR == 2 && $0 != "## Large Files: Sequential Read" { exit 1 }
	    index($0, "Valid/Attempts") || /Failures|; n=|mount_failed|invalid/ { exit 1 }
	    /^## / || /^### (Cold Read|Warm Read|Fresh Mount)$/ || /^[|]/ || /^$/ { next }
	    { exit 1 }' "$work/$report_file.md"
done
awk -F, 'NR == 1 || $3 == "ufs" || $3 == "zfs"' "$raw" >"$work/subset.csv"
awk -F, -v fs_all="$REPORT_FS" -v selected_fs="ufs zfs" \
    -v cold_reset_configured=0 -f "$here/../summary.awk" "$work/subset.csv" >"$work/subset.md"
grep -F '| EROFS LZ4 | Not selected' "$work/subset.md" >/dev/null
awk -F '[|]' '/^\|/ && NF != 10 { bad=1 } END { exit bad }' "$work/subset.md"

awk -F, 'BEGIN { OFS="," } NR == 1 { print; next } \
    { if ($4 == "fresh-mount") $4 = "cold"; print }' "$raw" >"$work/deprecated-state.csv"
if awk -F, -v fs_all="$REPORT_FS" -v selected_fs="$FS_ALL" \
    -v cold_reset_configured=0 -f "$here/../summary.awk" \
    "$work/deprecated-state.csv" >"$work/deprecated-state.md" 2>/dev/null; then
	printf 'deprecated cold state unexpectedly accepted\n' >&2
	exit 1
fi
# Verify the image footprint board with complete metadata and without a catalog.
printf '1048576\t0123456789abcdef\talpha.bin\n1048576\tfedcba9876543210\tbeta.bin\n' >"$work/manifest.txt"
printf 'variant\timage_name\timage_bytes\tsha256\tmkfs_options\n' >"$work/images.tsv"
i=0
for fs in $FS_ALL; do
	i=$((i + 1))
	printf '%s\t%s.img\t1048576\t%s\tfixture-option-%s\n' \
	    "$fs" "$fs" \
	    'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa' "$i" >>"$work/images.tsv"
done
META=$work
OUT=$work
MEASURE=$FS_ALL
. "$here/board5_erofs.sh"
: >"$work/extra.md"
board_main
awk -F '[|]' '/^\|/ && NF != 5 { bad=1 } END { exit bad }' "$work/extra.md"
test "$(grep -c '^| ' "$work/extra.md")" -eq 10
awk 'NR == 1 { if ($0 != "## Image Footprint") exit 1; next }
    !/^[|]/ && !/^$/ { exit 1 }' "$work/extra.md"
grep -Fx '| ufs | 1048576 | 50.0% |' "$work/extra.md" >/dev/null
: >"$work/images.tsv"
printf 'variant\timage_name\timage_bytes\tsha256\tmkfs_options\n' >"$work/images.tsv"
: >"$work/extra.md"
MEASURE='ufs zfs'
board_main
grep -F 'ufs | n/a' "$work/extra.md" >/dev/null
grep -F 'zfs | n/a' "$work/extra.md" >/dev/null
grep -F 'erofs-none | Not selected' "$work/extra.md" >/dev/null

# Restore a complete image catalog for per-image receipt hash matching.
printf 'variant\timage_name\timage_bytes\tsha256\toptions\n' >"$work/images.tsv"
for fs in $FS_ALL; do
	printf '%s\t%s.img\t1048576\t%s\tfixture-option\n' \
	    "$fs" "$fs" \
	    'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa' >>"$work/images.tsv"
done

# Exercise receipt matching and fail-closed behavior using a harmless fixture adapter.
cat >"$work/hook-good.sh" <<'HOOK'
#!/bin/sh
printf '%s\n' \
    'format=erofs-cache-reset-v2' \
    'status=reset' \
    "fs=$BENCHMARK_FS" \
    "metric=$BENCHMARK_METRIC" \
    "round=$BENCHMARK_ROUND" \
    "image_mode=$BENCHMARK_IMAGE_MODE" \
    "target_id=$BENCHMARK_TARGET_ID" \
    "run_nonce=$BENCHMARK_RUN_NONCE" \
    "target_sha256=$BENCHMARK_EXPECTED_SHA256" \
    "scope=${BENCHMARK_SCOPE:-backing-file}" \
    'method=fixture-simulated-reset' \
    'host_id=fixture' \
    'tool=report-fixtures-v1' \
    "timestamp_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
HOOK
cat >"$work/hook-bad.sh" <<'HOOK'
#!/bin/sh
printf '%s\n' \
    'format=erofs-cache-reset-v2' \
    'status=reset' \
    "fs=$BENCHMARK_FS" \
    "metric=$BENCHMARK_METRIC" \
    "round=$BENCHMARK_ROUND" \
    "image_mode=$BENCHMARK_IMAGE_MODE" \
    "target_id=$BENCHMARK_TARGET_ID" \
    "run_nonce=$BENCHMARK_RUN_NONCE" \
    'target_sha256=0000000000000000000000000000000000000000000000000000000000000000' \
    "scope=${BENCHMARK_SCOPE:-backing-file}" \
    'method=fixture-simulated-reset' \
    'host_id=fixture' \
    'tool=report-fixtures-v1' \
    "timestamp_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
HOOK
chmod +x "$work/hook-good.sh" "$work/hook-bad.sh"
. "$here/../lib/runner.sh"
BOARD_ID=1
IMAGE_MODE=file
MNT=/mnt/fixture
OUT=$work
COLD_RESET_NONCE=fixture-run-nonce
COLD_RESET_COMMAND=$work/hook-good.sh
run_cold_reset ufs large 1 "$work/ufs.img" ""
BOARD_ID=2
COLD_RESET_COMMAND=$work/hook-bad.sh
if run_cold_reset zfs large 1 "$work/zfs.img" ""; then
	printf 'invalid receipt unexpectedly accepted\n' >&2
	exit 1
fi

# A receipt copied from another run must not pass the run-nonce binding.
BOARD_ID=3
COLD_RESET_COMMAND="BENCHMARK_RUN_NONCE=stale-run-nonce; export BENCHMARK_RUN_NONCE; . \"$work/hook-good.sh\""
if run_cold_reset zfs small-rand 1 "$work/zfs.img" ""; then
	printf 'stale run nonce unexpectedly accepted\n' >&2
	exit 1
fi

# A receipt for another image/provider identity must not pass.
BOARD_ID=4
COLD_RESET_COMMAND="BENCHMARK_TARGET_ID=/stale/target; export BENCHMARK_TARGET_ID; . \"$work/hook-good.sh\""
if run_cold_reset erofs-none golden-walk 1 "$work/erofs-none.img" ""; then
	printf 'mismatched target_id unexpectedly accepted\n' >&2
	exit 1
fi

# A second valid receipt with a different scope must fail closed for this run.
cat >"$work/hook-mismatch.sh" <<'HOOK'
#!/bin/sh
printf '%s\n' \
    'format=erofs-cache-reset-v2' \
    'status=reset' \
    "fs=$BENCHMARK_FS" \
    "metric=$BENCHMARK_METRIC" \
    "round=$BENCHMARK_ROUND" \
    "image_mode=$BENCHMARK_IMAGE_MODE" \
    "target_id=$BENCHMARK_TARGET_ID" \
    "run_nonce=$BENCHMARK_RUN_NONCE" \
    "target_sha256=$BENCHMARK_EXPECTED_SHA256" \
    'scope=backing-file,host' \
    'method=fixture-simulated-reset' \
    'host_id=fixture' \
    'tool=report-fixtures-v1' \
    "timestamp_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
HOOK
chmod +x "$work/hook-mismatch.sh"
BOARD_ID=3
COLD_RESET_COMMAND=$work/hook-mismatch.sh
if run_cold_reset ext4 small-seq 1 "$work/ext4.img" ""; then
	printf 'scope mismatch unexpectedly accepted\n' >&2
	exit 1
fi

printf 'report-fixtures: PASS (metric matrix, metric-only tables, paired ratios, failures, footprint, and receipt validation)\n'
