#!/bin/sh
# Each pair measures a first pass after a fresh mount, then a repeat.
parse_result() {
	printf '%s\n' "$1" | awk '{
		for (i = 1; i <= NF; i++) {
			split($i, a, "=")
			v[a[1]] = a[2]
		}
		printf "%s,%s,%s,%s,%s,%s\n", v["files"], v["bytes"],
		    v["secs"], v["errors"], v["user"], v["sys"]
	}'
}

record() {
	local state=$1 status=ok line res
	shift
	if line=$("$RDBENCH" -r "$DATA_ROOT" "$@"); then
		res=$(parse_result "$line")
		printf '%s\n' "$res" | awk -F, -v files="$expected_files" -v bytes="$expected_bytes" '
		    NF != 6 || $1 != files || $2 != bytes || $3 <= 0 || $4 != "0" ||
		    $5 !~ /^[0-9]+[.][0-9]+$/ || $6 !~ /^[0-9]+[.][0-9]+$/ {exit 1}' || status=invalid
	else
		res=$(parse_result "$line")
		status=read_failed
	fi
	printf '%s,%s,%s,%s,%s,%s,%s\n' "$BOARD_ID" "$workload" "$variant" "$state" "$round" "$res" "$status" >>"$OUT/raw.csv"
	log "board $BOARD_ID $workload $variant $state run $round: $status $line"
	[ "$status" = ok ]
}

missing_sample() {
	printf '%s,%s,%s,%s,%s,,,,,,,%s\n' "$BOARD_ID" "$workload" "$variant" "$1" "$round" "$2" >>"$OUT/raw.csv"
}

run_matrix() {
	local fslist=$1 workload=$2 variant selected= round offset schedule n
	local expected_files expected_bytes counts
	shift 2
	for variant in $fslist; do
		if fs_present "$variant"; then selected="$selected $variant"; fi
	done
	[ -n "$selected" ] || { log "board $BOARD_ID $workload skipped: no selected target"; return 0; }
	case " $* " in
	*' -w '*) counts=$(awk -F '\t' '{bytes += $1} END {printf "%d %.0f\n", NR, bytes}' "$META/manifest.txt") ;;
	*) counts=$("$RDBENCH" -n -r /nonexistent "$@") || die "cannot size $workload"
	   counts=$(printf '%s\n' "$counts" | awk '{split($1, a, "="); split($2, b, "="); print a[2], b[2]}') ;;
	esac
	expected_files=${counts%% *}
	expected_bytes=${counts#* }
	[ "$expected_files" -gt 0 ] || { log "board $BOARD_ID $workload skipped: no matching files"; return 0; }
	n=$(printf '%s\n' $selected | wc -l)
	round=1
	while [ "$round" -le "$RUNS" ]; do
		offset=$(((round - 1) % n))
		schedule=$(printf '%s\n' $selected | awk -v offset="$offset" '
		    {a[NR]=$0} END {for (i=0; i<NR; i++) print a[(i+offset)%NR+1]}')
		for variant in $schedule; do
			if ! fs_mount "$variant"; then
				missing_sample cold mount_failed
				missing_sample warm mount_failed
				continue
			fi
			if record cold "$@"; then
				record warm "$@" || true
			else
				missing_sample warm first_pass_failed
			fi
			fs_umount "$variant" || die "$variant: cannot unmount"
		done
		round=$((round + 1))
	done
}

# Verify the corpus before any timed runs. The path, byte count and hash for
# each regular file must match, and extra regular files are rejected as well.
verify_all() {
	local variant bad=0
	if [ "$verify" -eq 1 ]; then
		LC_ALL=C sort "$META/manifest.txt" >"$META/expected"
	fi
	for variant in $MEASURE; do
		if ! fs_mount "$variant"; then
			log "$variant: could not mount for preflight"
			[ "$variant" != erofs-zstd ] || log 'erofs-zstd requires kernel ZSTDIO support'
			bad=1
			continue
		fi
		if [ "$verify" -eq 1 ]; then
			log "verifying $variant"
			if ! "$RDBENCH" -G "$DATA_ROOT" >"$META/observed" ||
			    ! LC_ALL=C sort "$META/observed" >"$META/observed.sorted" ||
			    ! cmp -s "$META/expected" "$META/observed.sorted"; then
				log "$variant: CONTENT MISMATCH"
				bad=1
			fi
		fi
		fs_umount "$variant" || die "$variant: cannot unmount"
	done
	return "$bad"
}
