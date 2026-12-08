#!/bin/bash
# usage: package-images.sh <image dir> <output dir> [<host manifest>]
# The two-argument form writes the legacy base archive only. Pass the host
# builder's meta/manifest.txt to also package the five compressed EROFS images
# and publish the catalog and dataset manifest. Each part is at most 1 GB.
set -euo pipefail
export LC_ALL=C

here=$(cd "$(dirname "$0")/.." && pwd)
. "$here/lib/common.sh"
. "$here/lib/image-catalog.sh"

PART_BYTES=1000000000
ARCHIVE=benchmark-images.tar.gz
CATALOG=benchmark-images.tsv
MANIFEST=benchmark-manifest.txt

[[ $# == 2 || $# == 3 ]] || die "usage: package-images.sh <image dir> <output dir> [<host manifest>]"
imgdir=$(cd "$1" && pwd)
manifest=${3:-}
if [[ $# == 3 && ! -s "$manifest" ]]; then
	die "missing or empty host manifest: $manifest"
fi
mkdir -p "$2"
out=$(cd "$2" && pwd)

variants=$FS_CROSS
[[ -z "$manifest" ]] || variants=$FS_ALL
for fs in $variants; do
	[[ -s "$imgdir/$fs.img" ]] || die "missing image: $imgdir/$fs.img"
done

stage=$(mktemp -d "$out/stage.XXXXXX")
trap 'rm -rf -- "$stage"' EXIT
trap 'exit 1' HUP INT TERM
mkdir "$stage/base"
shopt -s nullglob

split_asset() {
	split -b "$PART_BYTES" -a 2 --numeric-suffixes=1 -- "$1" "$stage/$2."
}

check_parts() {
	local asset=$1 part size
	local parts=("$stage/$asset".[0-9][0-9])
	(( ${#parts[@]} > 0 )) || die "no parts produced for $asset"
	for part in "${parts[@]}"; do
		size=$(stat -c %s -- "$part")
		(( size > 0 && size <= PART_BYTES )) || die "invalid part size: $part ($size bytes)"
		log "${part##*/} $size bytes"
	done
}

names=()
for fs in $FS_CROSS; do
	name=$(image_release_name "$fs")
	ln -s -- "$imgdir/$fs.img" "$stage/base/$name"
	names+=("$name")
done
log "packing ${names[*]}"
# Follow the links and preserve holes in the legacy tar archive.
tar -C "$stage/base" -h --sparse -cf - -- "${names[@]}" | gzip -6 -c | split_asset - "$ARCHIVE"
check_parts "$ARCHIVE"
# Read through the end of the stream, including the gzip trailer.
got=$(cat -- "$stage/$ARCHIVE".[0-9][0-9] | tar -itzf - | sort)
want=$(printf '%s\n' "${names[@]}" | sort)
[[ "$got" == "$want" ]] || die "archive members differ: got '$got', want '$want'"

if [[ -n "$manifest" ]]; then
	cp -- "$manifest" "$stage/$MANIFEST"
	printf 'variant\timage_name\timage_bytes\tsha256\tmkfs_options\n' >"$stage/$CATALOG"
	for fs in $FS_ALL; do
		src=$imgdir/$fs.img
		name=$(image_release_name "$fs")
		bytes=$(stat -c %s -- "$src")
		checksum=$(sha256sum <"$src")
		sha=${checksum%% *}
		# makefs -s sets the exact logical size of the aligned ZFS image.
		opts=$(image_mkfs_options "$fs" "$bytes")
		printf '%s\t%s\t%s\t%s\t%s\n' "$fs" "$name" "$bytes" "$sha" "$opts" >>"$stage/$CATALOG"
		case $fs in
		erofs-none) ;;
		erofs-*)
			asset=benchmark-$name
			split_asset "$src" "$asset"
			check_parts "$asset"
			checksum=$(cat -- "$stage/$asset".[0-9][0-9] | sha256sum)
			[[ "${checksum%% *}" == "$sha" ]] || die "split image differs from $src"
			;;
		esac
	done
fi

# Serialize updates to the destination. Keep existing assets until all new
# assets have been staged and verified.
exec 9<"$out"
flock -x 9
rm -f -- "$out/$ARCHIVE".[0-9][0-9]
mv -- "$stage/$ARCHIVE".[0-9][0-9] "$out/"
if [[ -n "$manifest" ]]; then
	for fs in $FS_EROFS; do
		[[ "$fs" != erofs-none ]] || continue
		asset=benchmark-$(image_release_name "$fs")
		rm -f -- "$out/$asset".[0-9][0-9]
		mv -- "$stage/$asset".[0-9][0-9] "$out/"
	done
	mv -- "$stage/$MANIFEST" "$stage/$CATALOG" "$out/"
fi
log "done: $out"
