#!/bin/sh
# Release image names and mkfs flags shared by the Linux builder and packager.
# The UFS and ZFS flags must also match scripts/freebsd/build-images.sh.

image_release_name() {
	case $1 in
	erofs-none) printf '%s\n' benchmark.erofs ;;
	ufs|zfs|ext4) printf 'benchmark.%s\n' "$1" ;;
	erofs-*) printf '%s.img\n' "$1" ;;
	*) return 1 ;;
	esac
}

# Only the flags and their settings go in the TSV. Source and output paths are
# supplied separately. For ZFS, $2 is the size passed to makefs -s.
image_mkfs_options() {
	case $1 in
	erofs-none)    printf '%s\n' '-T0 --quiet' ;;
	erofs-lz4)     printf '%s\n' '-T0 --quiet -zlz4' ;;
	erofs-lz4hc)   printf '%s\n' '-T0 --quiet -zlz4hc,level=9' ;;
	erofs-lzma)    printf '%s\n' '-T0 --quiet -zlzma,level=6' ;;
	erofs-deflate) printf '%s\n' '-T0 --quiet -zdeflate,level=1' ;;
	erofs-zstd)    printf '%s\n' '-T0 --quiet -zzstd,level=3' ;;
	ufs)           printf '%s\n' '-t ffs -o version=2,bsize=32768,fsize=4096,label=ufs -b 3% -f 5%' ;;
	zfs)           printf '%s\n' "-t zfs -s $2 -o poolname=$BENCH_POOL,rootpath=/,ashift=12" ;;
	ext4)          printf '%s\n' '-F -q -t ext4 -b 4096 -m 0 -O none,ext_attr,dir_index,filetype,extent,sparse_super,large_file,dir_nlink -E root_owner=0:0 -d' ;;
	*) return 1 ;;
	esac
}
