#!/bin/sh
# Each first pass is cache-controlled or explicitly fresh-mount only.
run_cold_reset() {
	local variant=$1 metric=$2 round=$3 image=$4 device=$5 target_sha target_id
	local receipt_id receipt_file receipt_dir declared_scope expected_scope scope_file
	if [ "$IMAGE_MODE" = file ]; then
		target_id=$image
	else
		target_id=$device
	fi
	target_sha=$(awk -F '\t' -v fs="$variant" 'NR > 1 && $1 == fs { print $4; count++ } END { if (count != 1) exit 1 }' "$OUT/images.tsv") || return 1
	case $target_sha in *[!0-9a-f]*|"") return 1 ;; esac
	[ "${#target_sha}" -eq 64 ] || return 1
	[ -n "$target_id" ] || return 1
	receipt_dir=$OUT/cache-reset/$COLD_RESET_NONCE
	mkdir -p "$receipt_dir" || return 1
	receipt_file=$receipt_dir/$BOARD_ID-$metric-$variant-$round.tsv
	scope_file=$receipt_dir/scope
	[ ! -e "$receipt_file" ] || return 1
	if ! BENCHMARK_FS="$variant" BENCHMARK_METRIC="$metric" BENCHMARK_ROUND="$round" BENCHMARK_IMAGE="$image" BENCHMARK_DEVICE="$device" BENCHMARK_IMAGE_MODE="$IMAGE_MODE" BENCHMARK_MOUNTPOINT="$MNT" BENCHMARK_TARGET_ID="$target_id" BENCHMARK_EXPECTED_SHA256="$target_sha" BENCHMARK_RUN_NONCE="$COLD_RESET_NONCE" sh -c "$COLD_RESET_COMMAND" >"$receipt_file" 2>>"$OUT/cache-reset.log"; then
		printf 'HOOK_FAILED board=%s metric=%s fs=%s run=%s\n' "$BOARD_ID" "$metric" "$variant" "$round" >>"$OUT/cache-reset.log"
		return 1
	fi
	if ! awk -F = -v expected="$target_sha" -v variant="$variant" -v metric="$metric" -v round="$round" -v mode="$IMAGE_MODE" -v target="$target_id" -v nonce="$COLD_RESET_NONCE" '
		index($0, "=") == 0 { bad=1; next }
		{ key=$1; value=substr($0, index($0, "=") + 1); if (seen[key]++) bad=1; field[key]=value }
		END {
			n = split(field["scope"], parts, ",")
			last_order = 0
			for (i = 1; i <= n; i++) {
				token = parts[i]
				order = token == "guest" ? 1 : token == "backing-file" ? 2 : token == "host" ? 3 : token == "device" ? 4 : 0
				if (order == 0 || order <= last_order) bad=1
				last_order = order
			}
			if (n < 1 || field["scope"] ~ /,$/ || (mode == "part" && field["scope"] ~ /backing-file/) ||
			    field["format"] != "erofs-cache-reset-v2" || field["status"] != "reset" ||
			    field["target_sha256"] != expected || field["fs"] != variant || field["metric"] != metric ||
			    field["round"] != round || field["image_mode"] != mode || field["target_id"] != target ||
			    field["run_nonce"] != nonce ||
			    field["timestamp_utc"] !~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9]Z$/ ||
			    field["method"] == "" || field["host_id"] == "" || field["tool"] == "") bad=1
			exit bad
		}' "$receipt_file"; then
		printf 'INVALID_RECEIPT board=%s metric=%s fs=%s run=%s target=%s\n' "$BOARD_ID" "$metric" "$variant" "$round" "$target_id" >>"$OUT/cache-reset.log"
		return 1
	fi
	declared_scope=$(awk -F = '$1 == "scope" { print substr($0, index($0, "=") + 1); count++ } END { if (count != 1) exit 1 }' "$receipt_file") || return 1
	if [ -e "$scope_file" ]; then
		expected_scope=$(cat "$scope_file") || return 1
		[ "$expected_scope" = "$declared_scope" ] || {
			printf 'SCOPE_MISMATCH board=%s metric=%s fs=%s run=%s expected=%s got=%s\n' "$BOARD_ID" "$metric" "$variant" "$round" "$expected_scope" "$declared_scope" >>"$OUT/cache-reset.log"
			return 1
		}
	else
		printf '%s\n' "$declared_scope" >"$scope_file" || return 1
	fi
	receipt_id=$(cksum "$receipt_file" | awk '{print $1 ":" $2}')
	printf 'HOOK_RECEIPT board=%s metric=%s fs=%s run=%s target_id=%s target_sha256=%s scope=%s receipt_cksum=%s\n' "$BOARD_ID" "$metric" "$variant" "$round" "$target_id" "$target_sha" "$declared_scope" "$receipt_id" >>"$OUT/cache-reset.log"
	return 0
}
# A single iostat -I report contains totals since boot, not rates. Check
# the header and the exact device, rather than accepting a fallback disk.
device_read_kib() {
	local report
	report=$(LC_ALL=C iostat -Ix "$IO_DEVICE") || return 1
	printf '%s\n' "$report" | awk -v dev="$IO_DEVICE" '
	    $1 == "device" && $4 == "kr/i" { header=1 }
	    $1 == dev && $4 ~ /^[0-9]+([.][0-9]+)?$/ { count++; value=$4 }
	    END { if (!header || count != 1) exit 1; print value }'
}

parse_result() {
	printf '%s\n' "$1" | awk '
	    { for (i = 1; i <= NF; i++) {
	        split($i, a, "="); if (a[1] in v) bad=1; v[a[1]]=a[2]
	    } }
	    END {
	        if (NR != 1 || bad || index($0, ",")) { print ",,,,,"; exit }
	        printf "%s,%s,%s,%s,%s,%s\n", v["files"], v["bytes"],
	            v["secs"], v["errors"], v["user"], v["sys"]
	    }'
}

record() {
	local state=$1 status=ok line res before after
	shift
	if [ -n "$IO_DEVICE" ]; then
		before=$(device_read_kib) || die "cannot sample $IO_DEVICE before read"
	fi
	line=$("$RDBENCH" -r "$DATA_ROOT" "$@") || status=read_failed
	if [ -n "$IO_DEVICE" ]; then
		after=$(device_read_kib) || die "cannot sample $IO_DEVICE after read"
		printf '%s,%s,%s,%s,%s,%s,%s,%s\n' "$BOARD_ID" "$workload" "$variant" \
		    "$state" "$round" "$IO_DEVICE" "$before" "$after" >>"$IO_FILE" || die 'cannot write device.csv'
	fi
	res=$(parse_result "$line") || die 'cannot parse reader output'
	if [ "$status" = ok ]; then
		printf '%s\n' "$res" | awk -F, -v files="$expected_files" -v bytes="$expected_bytes" '
		    NF != 6 || $1 !~ /^[0-9]+$/ || $2 !~ /^[0-9]+$/ || $1 != files || $2 != bytes ||
		    $3 !~ /^[0-9]+([.][0-9]+)?$/ || $3 <= 0 || $4 != "0" ||
		    $5 !~ /^[0-9]+([.][0-9]+)?$/ || $6 !~ /^[0-9]+([.][0-9]+)?$/ {exit 1}' || status=invalid
	fi
	printf '%s,%s,%s,%s,%s,%s,%s\n' "$BOARD_ID" "$workload" "$variant" "$state" "$round" "$res" "$status" >>"$OUT/raw.csv" || die "cannot write raw.csv"
	log "board $BOARD_ID $workload $variant $state run $round: $status $line"
	[ "$status" = ok ]
}

missing_sample() {
	printf '%s,%s,%s,%s,%s,,,,,,,%s\n' "$BOARD_ID" "$workload" "$variant" "$1" "$round" "$2" >>"$OUT/raw.csv"
}

run_matrix() {
	local fslist=$1 workload=$2 variant selected= round offset schedule n first_state
	local expected_files expected_bytes counts reset_image reset_device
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
	[ "$expected_files" -gt 0 ] && [ "$expected_bytes" -gt 0 ] || die "board $BOARD_ID $workload has no readable bytes"
	n=$(printf '%s\n' $selected | wc -l)
	round=1
	while [ "$round" -le "$RUNS" ]; do
		offset=$(((round - 1) % n))
		schedule=$(printf '%s\n' $selected | awk -v offset="$offset" '
		    {a[NR]=$0} END {for (i=0; i<NR; i++) print a[(i+offset)%NR+1]}')
		for variant in $schedule; do
			first_state=fresh-mount
			if [ -n "$COLD_RESET_COMMAND" ]; then
				reset_image=
				reset_device=
				if [ "$IMAGE_MODE" = file ]; then
					reset_image=$(image_file "$variant") || die "no image path for $variant"
				else
					reset_device=$(part_dev "$variant")
				fi
				run_cold_reset "$variant" "$workload" "$round" "$reset_image" "$reset_device" || die "cache-reset hook failed for $variant/$workload/run $round"
				first_state=cold-hook
			fi
			if ! fs_mount "$variant"; then
				missing_sample "$first_state" mount_failed
				missing_sample warm mount_failed
				continue
			fi
			if record "$first_state" "$@"; then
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
