# EROFS FreeBSD Benchmark

Read benchmark for erofs on FreeBSD against the other on-disk file systems
(UFS, ZFS, ext2fs/ext4). Everything is driven by `scripts/bench`.

## Boards

| # | board | variants |
|---|-------|----------|
| 1 | large file sequential read (files >= 16 MiB) | erofs, ufs, zfs, ext4, all uncompressed |
| 2 | small files (< 64 KiB), sorted order | same |
| 3 | small files, seeded random order | same |
| 4 | golden image: walk and read the whole tree | same |
| 5 | erofs against itself: none, lz4, lz4hc, lzma, deflate, zstd | erofs only |

The golden image dataset is the one of `erofsstress-freebsd/genimage`: the
files of the Android 11 GSI `system.img`, enwik8, silesia and calgary.
Cross file system boards use only uncompressed images.

## How it works

1. The image workflow builds all six EROFS variants and ext4 on Linux, and
   UFS and ZFS with FreeBSD makefs. Every image uses the same golden corpus.
   Each compressed EROFS image has its own parts, for example
   `benchmark-erofs-lz4.img.01` and `.02`. The uncompressed images retain
   the `benchmark-images.tar.gz.NN` archive. The release also provides
   `benchmark-images.tsv` (image size, SHA-256 and mkfs flags) and
   `benchmark-manifest.txt` (regular file paths, sizes and hashes).
2. `bench run --mount` attaches selected image files read-only using
   `mdconfig`. `bench run -p` writes the selected images to the given
   devices, then mounts them read-only. Both use cached assets in `-i`
   or download the requested images. Each compression variant can run alone.
3. A run produces `raw.csv` with each attempt, `summary.md` with medians,
   ranges, valid counts and Board 5 image sizes, `env.txt` with the driver
   and its tunables, and `images.tsv` identifying the benchmark images.

## Measurement

- Board 5 runs the same four workloads as Boards 1–4 for each selected EROFS
  variant. LZ4 and LZ4HC use the same kernel decoder and different encoders.
- Selected images are checked against the same manifest before timing. For a
  destructive `-p` run, every source image is mounted and verified before any
  target device is overwritten; then the written partitions are verified too.
  A mismatch in the bundle therefore leaves the targets untouched. Legacy
  bundles generate the manifest from `erofs-none`. With `-R`, the catalog hash
  also identifies the prewritten image data on each device. The `-x` option
  skips the later content recheck, not the required pre-write check.
- Each round measures a first pass after a fresh mount and a repeat pass on
  that mount. The first pass can still hit host or storage caches. For VM
  measurements on physical storage, pass through the target block device
  with host caching disabled, for example `cache=none` on QEMU.
- Variant order rotates by round. Wall time covers the read loop, including
  directory traversal on the tree-walk workload. User and system times are
  for the reading process. Failed samples appear in the CSV and count against
  attempted runs, while statistics use valid samples.
- The Board 5 size ratio divides image bytes by logical bytes in the manifest.
  Capture the storage and cache configuration when comparing reports.

## erofs modes

`bench run -e module -s <erofs-freebsd tree>` builds `erofs.ko` from the tree
against the running system and loads it. The `__FreeBSD_version` of the tree
and the running kernel must match. If the kernel was built with custom
options, pass its build directory as `KERNBUILDDIR` so the module uses
the same generated headers. `-k <erofs.ko>` uses a prebuilt module.
`bench run` uses the erofs of the running kernel by default (`-e kernel`).
Zstd images require `ZSTDIO` support in the kernel and EROFS driver.

## Run benchmark

**It is highly recommended to run this on a dedicated machine, as the kernel will need to be upgraded to a test version.**

Download kernel bin from https://github.com/imrcpan/erofs-freebsd-releases/releases/latest

Then install the kernel:

```sh
git clone https://github.com/imrcpan/erofs-freebsd-benchmark.git benchmark
benchmark/scripts/dangerous-install-kernel.sh -f ./erofs_freebsd_kernel_amd64_*

reboot
```

Then start benchmark:

```sh
benchmark/scripts/bench run --mount <bench-target>
```

Targets are `erofs` (an alias for `erofs-none`), `erofs-lz4`, `erofs-lz4hc`,
`erofs-lzma`, `erofs-deflate`, `erofs-zstd`, `ufs`, `zfs`, and `ext4`.

Several targets can be given, comma separated or by repeating the option, and
boards can be picked at the end:

```sh
benchmark/scripts/bench run --mount ufs,zfs,erofs,ext4     # uncompressed comparisons
benchmark/scripts/bench run --mount ufs --mount erofs 1 4  # boards 1 and 4
```

Another choice is directly writing into partitions instead of using image files:

```sh
benchmark/scripts/bench run -p erofs=/dev/ada1p4 -p ufs=/dev/ada1p5 \
    -p zfs=/dev/ada1p6 -p ext4=/dev/ada1p7           # download, dd, measure
benchmark/scripts/bench run -R -p erofs=/dev/ada1p4 -p ufs=/dev/ada1p5   # already written
```

Run Board 5 on six dedicated devices with the same release bundle:

```sh
benchmark/scripts/bench run -i /path/to/bundle -n 5 \
    -p erofs-none=/dev/vtbd1 -p erofs-lz4=/dev/vtbd2 \
    -p erofs-lz4hc=/dev/vtbd3 -p erofs-lzma=/dev/vtbd4 \
    -p erofs-deflate=/dev/vtbd5 -p erofs-zstd=/dev/vtbd6 5
```

**Check the device names before running this command. Without `-R`, it
replaces the contents of the listed devices.** Add `-R` when the same images
are already on the devices. Keep the corresponding catalog and manifest in
`-i` for local or prewritten images. A published legacy bundle still works
for the original uncompressed targets.
