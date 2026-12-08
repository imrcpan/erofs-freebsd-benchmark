#!/bin/sh
# Prepare release images and their common corpus manifest on FreeBSD.
IMAGES_REPO=imrcpan/erofs-freebsd-benchmark
IMAGES_PART=benchmark-images.tar.gz
. "$here/lib/image-catalog.sh"
MANIFEST_ASSET=benchmark-manifest.txt
CATALOG_ASSET=benchmark-images.tsv

image_file() {
	printf '%s/%s\n' "$IMAGES_DIR" "$(image_release_name "$1")"
}

# Resolve the release once per run. The asset URLs point to one release tag.
release_lookup() {
	[ -f "$META/assets" ] && return 0
	local json
	need_cmd fetch
	json=$(fetch -q -o - "https://api.github.com/repos/$IMAGES_REPO/releases/latest") ||
	    die "cannot query the latest image release"
	printf '%s\n' "$json" | tr ',' '\n' |
	    sed -n 's|.*"browser_download_url": *"\([^"]*\)".*|\1|p' |
	    LC_ALL=C sort >"$META/assets"
}

release_download() {
	local url=$1 output=$2 temp
	temp=$(mktemp "$output.part.XXXXXXXX") || die "cannot stage $output"
	log "downloading ${url##*/}"
	if ! fetch -q -o "$temp" "$url" || ! mv -f "$temp" "$output"; then
		rm -f "$temp"
		die "download failed: $url"
	fi
}

# Select the requested assets by filename, keeping lexical part order.
release_parts() {
	local prefix=$1
	release_lookup
	awk -F/ -v p="$prefix." 'substr($NF, 1, length(p)) == p &&
	    substr($NF, length(p) + 1) ~ /^[0-9]+$/ { print }' "$META/assets"
}

images_metadata() {
	local name url have_manifest=0 have_catalog=0
	[ ! -s "$IMAGES_DIR/$MANIFEST_ASSET" ] || have_manifest=1
	[ ! -s "$IMAGES_DIR/$CATALOG_ASSET" ] || have_catalog=1
	case " $MEASURE " in
	*' erofs-lz4 '*|*' erofs-lz4hc '*|*' erofs-lzma '*|*' erofs-deflate '*|*' erofs-zstd '*)
		# Never combine a cached half-bundle with files from the latest
		# release: its manifest may describe different image contents.
		[ "$have_manifest" = "$have_catalog" ] ||
		    die "incomplete compression metadata pair in $IMAGES_DIR; use files from one release"
		if [ "$have_manifest" -eq 0 ]; then
			release_lookup
			for name in "$MANIFEST_ASSET" "$CATALOG_ASSET"; do
				url=$(awk -F/ -v n="$name" '$NF == n {print}' "$META/assets")
				[ -n "$url" ] || die "image release lacks $name; supply a compression-enabled bundle with -i"
				release_download "$url" "$IMAGES_DIR/$name"
			done
		fi ;;
	esac
	if [ -s "$IMAGES_DIR/$CATALOG_ASSET" ]; then cp "$IMAGES_DIR/$CATALOG_ASSET" "$META/catalog.tsv"; fi
	if [ -s "$IMAGES_DIR/$MANIFEST_ASSET" ]; then cp "$IMAGES_DIR/$MANIFEST_ASSET" "$META/manifest.txt"; fi
}

# A row from the image catalog, with names, lengths and hashes checked before use.
image_catalog_row() {
	local variant=$1 name
	[ -f "$META/catalog.tsv" ] || return 1
	name=$(image_release_name "$variant")
	awk -F '\t' -v variant="$variant" -v name="$name" '
	    NR == 1 {
	        if ($0 != "variant\timage_name\timage_bytes\tsha256\tmkfs_options")
	            exit 1
	        next
	    }
	    $1 == variant {
	        if (NF != 5 || $2 != name || $3 !~ /^[1-9][0-9]*$/ ||
	            length($4) != 64 || $4 ~ /[^a-f0-9]/) exit 1
	        ++n
	        row = $0
	    }
	    END { if (n != 1) exit 1; print row }' "$META/catalog.tsv"
}

images_unpack_base() {
	local variant url urls part entries=
	for variant in "$@"; do
		case $variant in erofs-none|ufs|zfs|ext4) ;; *) continue ;; esac
		[ -s "$(image_file "$variant")" ] || entries="$entries $(image_release_name "$variant")"
	done
	set -- "$IMAGES_DIR"/"$IMAGES_PART".[0-9][0-9]
	if [ ! -f "$1" ]; then
		urls=$(release_parts "$IMAGES_PART")
		[ -n "$urls" ] || die "image release has no $IMAGES_PART parts"
		for url in $urls; do
			part=$IMAGES_DIR/${url##*/}
			release_download "$url" "$part"
		done
		set -- "$IMAGES_DIR"/"$IMAGES_PART".[0-9][0-9]
	fi
	mkdir -p "$IMAGE_STAGE/base"
	cat "$@" | tar -xzf - -C "$IMAGE_STAGE/base" $entries || die "cannot unpack $IMAGES_PART parts"
}

images_unpack_compressed() {
	local dest=$2 prefix=benchmark-$1.img urls url part
	set -- "$IMAGES_DIR"/"$prefix".[0-9][0-9]
	if [ ! -f "$1" ]; then
		urls=$(release_parts "$prefix")
		[ -n "$urls" ] || die "image release has no $prefix parts"
		for url in $urls; do
			part=$IMAGES_DIR/${url##*/}
			release_download "$url" "$part"
		done
		set -- "$IMAGES_DIR"/"$prefix".[0-9][0-9]
	fi
	cat "$@" >"$dest" || die "cannot join $prefix parts"
}

image_matches_catalog() {
	local file=$1 row=$2 bytes digest
	[ -s "$file" ] || return 1
	[ -z "$row" ] && return 0
	bytes=$(stat -f %z "$file") || return 1
	[ "$bytes" = "$(printf '%s\n' "$row" | cut -f3)" ] || return 1
	digest=$(sha256 -q "$file") || return 1
	[ "$digest" = "$(printf '%s\n' "$row" | cut -f4)" ]
}

images_prepare() {
	local variant file candidate row
	for variant in "$@"; do
		file=$(image_file "$variant")
		row=
		if [ -f "$META/catalog.tsv" ]; then
			row=$(image_catalog_row "$variant") || die "invalid catalog entry for $variant"
		fi
		if image_matches_catalog "$file" "$row"; then continue; fi
		if [ -e "$file" ]; then
			die "size or SHA-256 mismatch for $file; use a fresh -i directory for the bundle"
		fi
		if [ -z "$IMAGE_STAGE" ]; then IMAGE_STAGE=$(mktemp -d "$IMAGES_DIR/.unpack.XXXXXXXX"); fi
		case $variant in
		erofs-none|ufs|zfs|ext4)
			[ -d "$IMAGE_STAGE/base" ] || images_unpack_base "$@"
			candidate=$IMAGE_STAGE/base/${file##*/} ;;
		*)
			candidate=$IMAGE_STAGE/${file##*/}
			images_unpack_compressed "$variant" "$candidate" ;;
		esac
		image_matches_catalog "$candidate" "$row" ||
		    die "invalid or incomplete image for $variant; check the bundle in $IMAGES_DIR"
		# Publish the verified image with a rename on the cache filesystem.
		mv -f "$candidate" "$file" || die "cannot cache $variant in $IMAGES_DIR"
	done
}

part_dev() {
	local entry
	for entry in $PARTS; do
		[ "${entry%%=*}" = "$1" ] && { printf '%s\n' "${entry#*=}"; return 0; }
	done
	return 0
}

# Map GEOM labels (including gpt/ and gptid/) and device symlinks to providers.
canonical_device() {
	local dev label underlying
	dev=$(realpath "$1") || return 1
	case $dev in /dev/*) ;; *) return 1 ;; esac
	label=${dev#/dev/}
	underlying=$(glabel status -s 2>/dev/null | awk -v name="$label" '$1 == name { print $NF }')
	printf '/dev/%s\n' "${underlying:-$label}"
}

# Stream only the published image; the provider can be larger than the image.
# Read aligned blocks from GEOM, with a sector-aligned remainder if needed.
read_image_bytes() {
	local dev=$1 bytes=$2 sector=$3 chunk=1048576 whole rest
	whole=$((bytes / chunk))
	rest=$((bytes % chunk))
	if [ "$whole" -gt 0 ]; then
		dd if="$dev" bs="$chunk" count="$whole" status=none || return 1
	fi
	if [ "$rest" -gt 0 ]; then
		dd if="$dev" bs="$sector" skip=$((whole * chunk / sector)) \
		    count=$((rest / sector)) status=none || return 1
	fi
}

# Check every target before writing any image. A whole dedicated disk passed
# through to the VM is allowed if it has no partitions in the guest.
images_check_parts() {
	local entry variant dev actual file bytes capacity sector geometry used row digest expected
	local checked= providers= volumes=
	geometry=$(sysctl -n kern.geom.conftxt) || die "cannot inspect GEOM providers"
	used=$(mount -p | awk '$1 ~ /^\/dev\// {print $1}'; swapinfo -k | awk '$1 ~ /^\/dev\// {print $1}')
	volumes=$(zpool status -P 2>/dev/null | awk '$1 ~ /^\/dev\// {print $1}')
	for entry in $used $volumes; do
		actual=$(canonical_device "$entry" 2>/dev/null) || continue
		providers="$providers $actual"
	done
	for entry in $PARTS; do
		variant=${entry%%=*}
		dev=${entry#*=}
		actual=$(canonical_device "$dev") || die "$dev is not a disk device"
		[ -c "$actual" ] || die "$dev is not a disk device"
		case " $providers " in *" $actual "*) die "$dev is in use" ;; esac
		case " $checked " in *"=$actual "*) die "the same device is used twice: $actual" ;; esac
		printf '%s\n' "$geometry" | awk -v name="${actual#/dev/}" -v used="$providers " '
		    candidate && $1 <= depth { candidate=0 }
		    $3 == name && ($2 == "PART" || ($1 == 0 && $2 == "DISK")) {
		        candidate=1; depth=$1; found=1; next
		    }
		    candidate && ($2 == "PART" || index(used, " /dev/" $3 " ")) { busy=1 }
		    END { exit (!found || busy) }' || die "$dev is not an unused partition or unpartitioned disk"
		set -- $(diskinfo "$actual")
		[ "$#" -ge 3 ] || die "cannot determine the size of $dev"
		sector=$2 capacity=$3
		if [ "$reuse" -eq 0 ]; then
			file=$(image_file "$variant")
			bytes=$(stat -f %z "$file")
		elif [ -f "$META/catalog.tsv" ]; then
			row=$(image_catalog_row "$variant") || die "invalid catalog entry for $variant"
			bytes=$(printf '%s\n' "$row" | cut -f3)
		else
			bytes=0
		fi
		[ "$capacity" -ge "$bytes" ] || die "$dev is $capacity bytes; $variant needs $bytes bytes"
		[ $((bytes % sector)) -eq 0 ] || die "$variant image size is not aligned to $dev's sectors"
		if [ "$reuse" -eq 1 ] && [ -f "$META/catalog.tsv" ]; then
			expected=$(printf '%s\n' "$row" | cut -f4)
			log "$variant: checking the first $bytes bytes of $actual"
			digest=$(set -o pipefail; read_image_bytes "$actual" "$bytes" "$sector" | sha256 -q) ||
			    die "cannot hash $dev"
			[ "$digest" = "$expected" ] || die "$dev does not contain the published $variant image (SHA-256 mismatch)"
		fi
		checked="$checked $variant=$actual"
	done
	PARTS=$checked
}

images_write() {
	local entry variant file dev bytes capacity mib=1048576
	for entry in $PARTS; do
		variant=${entry%%=*}
		dev=${entry#*=}
		file=$(image_file "$variant")
		bytes=$(stat -f %z "$file")
		log "$variant: writing $bytes bytes to $dev, its contents are destroyed"
		dd if="$file" of="$dev" bs=1m || die "dd failed for $variant"
		# Remove leftover ZFS end labels when the new image leaves room.
		capacity=$(diskinfo "$dev" | awk '{print $3}')
		if [ $((capacity - bytes)) -ge $((2 * mib)) ] && [ $((capacity % mib)) -eq 0 ]; then
			dd if=/dev/zero of="$dev" bs=1m seek=$((capacity / mib - 2)) count=2 2>/dev/null ||
			    die "cannot clear the end of $dev"
		fi
	done
	sync
}

images_manifest() {
	local source_mode=$IMAGE_MODE
	[ $# -eq 0 ] || IMAGE_MODE=$1
	if [ ! -f "$META/manifest.txt" ]; then
		log "legacy bundle: generating the manifest from erofs-none"
		fs_mount erofs-none || die "cannot mount erofs-none to list the dataset"
		"$RDBENCH" -G "$DATA_ROOT" >"$META/manifest.txt" ||
		    { fs_umount erofs-none; die "listing the dataset failed"; }
		fs_umount erofs-none || die "cannot unmount erofs-none"
	fi
	IMAGE_MODE=$source_mode
	images_validate_manifest
}

images_validate_manifest() {
	local n
	n=$(awk -F '\t' 'NF != 3 || $1 !~ /^[0-9]+$/ || length($2) != 16 ||
	    $2 ~ /[^0-9a-f]/ || $3 == "" { exit 1 } END { print NR }' "$META/manifest.txt") ||
	    die "invalid dataset manifest"
	[ "$n" -gt 0 ] || die "the dataset is empty"
	log "dataset: $n files"
}

images_report() {
	local variant row file size digest
	printf 'variant\timage_name\timage_bytes\tsha256\tmkfs_options\n' >"$OUT/images.tsv"
	for variant in $MEASURE; do
		if row=$(image_catalog_row "$variant"); then
			printf '%s\n' "$row"
		elif [ "$reuse" -eq 0 ]; then
			file=$(image_file "$variant")
			size=$(stat -f %z "$file")
			digest=$(sha256 -q "$file")
			printf '%s\t%s\t%s\t%s\t\n' "$variant" "${file##*/}" "$size" "$digest"
		fi
	done >>"$OUT/images.tsv"
}
