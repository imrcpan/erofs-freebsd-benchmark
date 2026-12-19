#!/bin/sh
# Optional -C adapter for a *dedicated*, already read-only FreeBSD UFS
# volume. Never unmount an inferred path or a writable/system volume.
set -eu
export LC_ALL=C
fail() { printf 'reset-ufs-backing: %s\n' "$*" >&2; exit 1; }
[ "$(uname -s)" = FreeBSD ] && [ "$(id -u)" = 0 ] || fail 'requires FreeBSD root'
[ "$BENCHMARK_IMAGE_MODE" = file ] || fail 'requires --mount'
vol=$BENCHMARK_UFS_MOUNT
dev=$BENCHMARK_UFS_DEVICE
image=$BENCHMARK_IMAGE
case $vol in /mnt/?*) ;; *) fail 'specify a dedicated directory below /mnt' ;; esac
case $dev in /dev/?*) ;; *) fail 'specify the mounted UFS provider' ;; esac
case $vol$dev$image in *[!A-Za-z0-9_./-]*) fail 'unsupported path characters' ;; esac
case $image in "$vol"/*) ;; *) fail 'image must be inside the dedicated volume' ;; esac
[ "$image" = "$BENCHMARK_TARGET_ID" ] && [ -f "$image" ] && [ -c "$dev" ] &&
    [ "$(realpath "$vol")" = "$vol" ] && [ "$(realpath "$image")" = "$image" ] ||
    fail 'invalid, missing or aliased image or mount'

# Require the exact opt-in mount, not a parent, a nested mount, or UFS
# with other flags that a simple read-only remount would silently lose.
check_mount() {
	mount -p | awk -v v="$vol" -v d="$dev" '
	    $2 == v { n++; if ($1 != d || $3 != "ufs" || $4 != "ro") bad=1 }
	    index($2, v "/") == 1 || ($1 == d && $2 != v) { bad=1 }
	    END { exit (n != 1 || bad) }' || fail 'expected a dedicated ro UFS mount without submounts'
}
check_mount
identity=$(stat -f '%i:%z:%m' "$image")
# The caller has already torn down the measured FS, pool and vnode-md.
# A busy volume is an error. Do not force unmount or flush other filesystems.
umount "$vol" || fail 'normal unmount failed'
mount -t ufs -o ro "$dev" "$vol" || fail "cannot remount $dev read-only at $vol"
check_mount
[ "$(stat -f '%i:%z:%m' "$image")" = "$identity" ] || fail 'image identity changed'

# vmstat -o reports resident pages of visible VM objects. Absence of a
# pathname is recorded separately; it is not proof of no other caches.
objects=$(vmstat -o) || fail 'vmstat -o failed'
pages=$(printf '%s\n' "$objects" | awk -v path="$image" '
    $1 == "RES" && $NF == "PATH" { header=1 }
    $NF == path { seen++; res+=$1 }
    END { if (!header || res != 0) exit 1; print seen ? 0 : "not-listed" }') ||
    fail 'unexpected VM object data or resident backing pages'
printf '%s\n' \
    'format=erofs-cache-reset-v2' 'status=reset' \
    "fs=$BENCHMARK_FS" "metric=$BENCHMARK_METRIC" "round=$BENCHMARK_ROUND" \
    'image_mode=file' "target_id=$image" "run_nonce=$BENCHMARK_RUN_NONCE" \
    "target_sha256=$BENCHMARK_EXPECTED_SHA256" 'scope=backing-file' \
    'method=readonly-ufs-remount' "host_id=$(hostname)" \
    "tool=reset-ufs-backing/1 FreeBSD-$(uname -r)" "timestamp_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    "backing_provider=$dev" "backing_mount=$vol" "image_stat=$identity" \
    "visible_resident_pages=$pages"
