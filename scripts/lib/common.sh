#!/bin/sh
# Common helpers shared by host (Linux) and target (FreeBSD) scripts.
# POSIX sh only, so that it runs unmodified on both systems.

# Keep filesystem variant order stable: build-images.sh uses FS_ALL to lay out
# image partitions, and external tools may rely on the existing order.
FS_CROSS="erofs-none ufs zfs ext4"
FS_EROFS="erofs-none erofs-lz4 erofs-lz4hc erofs-lzma erofs-deflate erofs-zstd"
FS_ALL="erofs-none erofs-lz4 erofs-lz4hc erofs-lzma erofs-deflate erofs-zstd ufs zfs ext4"
# Human-facing comparison order is independent of image/GPT layout order.
REPORT_FS="ufs zfs ext4 erofs-none erofs-lz4 erofs-lz4hc erofs-lzma erofs-deflate erofs-zstd"

log() {
	printf '[%s] %s\n' "$(date +%H:%M:%S)" "$*" >&2
}

die() {
	log "error: $*"
	exit 1
}

need_cmd() {
	command -v "$1" >/dev/null 2>&1 || die "missing command: $1"
}

# Directory containing the scripts, resolved from $0 of the entry point.
script_dir() {
	(cd "$(dirname "$1")" && pwd)
}

# Parameters shared by the host and the target.
BENCH_POOL=bench
LARGE_MIN=16777216	# files of at least 16 MiB are "large"
SMALL_MAX=65536		# files below 64 KiB are "small"
BS_LARGE=131072
BS_SMALL=131072
SHUFFLE_SEED=20240601

# Print the tool used to hash and list files, built from tools/rdbench.c.
build_rdbench() {
	# $1 = output path, $2 = scripts dir
	cc -O2 -o "$1" "$2/tools/rdbench.c" || die "cannot build rdbench"
}
