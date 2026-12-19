
# EROFS FreeBSD Benchmark

Compare UFS, ZFS, ext4 and EROFS (uncompressed, lz4, lz4hc, lzma, deflate, zstd).

## Kernel install

**It is highly recommended to run this on a dedicated machine, as the kernel will need to be upgraded to a test version.**

Download kernel bin from https://github.com/imrcpan/erofs-freebsd-releases/releases/latest

Then install the kernel:

```sh
git clone https://github.com/imrcpan/erofs-freebsd-benchmark.git benchmark
benchmark/scripts/dangerous-install-kernel.sh -f ./erofs_freebsd_kernel_amd64_*

reboot
```

## Run

```sh
scripts/bench run --mount all -i /path/to/bundle -n 9 -o results/full all
```

Use `-C command` for cold reads. Without it, the first pass is **Fresh Mount**.
The [UFS adapter](scripts/freebsd/reset-ufs-backing.sh) resets only the backing file cache.

**`-p` overwrites the target device unless used with `-R`.**

## Metrics

1. Large files: sequential, at least 16 MiB
2. Small files: sequential, under 64 KiB
3. Small files: random file order, seed 20240601
4. Tree walk and read
5. Image footprint

## Replay

```sh
sh scripts/replay.sh results/full /path/to/bundle/benchmark-manifest.txt > summary.md
```

