#!/bin/sh
# Board 5: report selected image footprints; timed read workloads live in Boards 1-4.
BOARD_ID=5
board_main() {
	[ -n "$MEASURE" ] || { log 'board 5 skipped: no selected target'; return 0; }
	awk -F '\t' -v fs_all="$REPORT_FS" -v selected_fs="$MEASURE" '
		FNR == NR { logical += $1; next }
		FNR == 1 { next }
		{
			seen[$1] = 1
			image_bytes[$1] = $3
		}
		END {
			count = split(fs_all, variants, " ")
			nselected = split(selected_fs, selected, " ")
			for (j = 1; j <= nselected; j++) selected_set[selected[j]] = 1
			print "## Image Footprint\n"
			print "| Filesystem | Image Bytes | Image / Logical Data |"
			print "|---|---:|---:|"
			for (i = 1; i <= count; i++) {
				v = variants[i]
				if (!(v in selected_set)) {
					printf "| %s | Not selected | - |\n", v
					continue
				}
				if (!(v in seen)) {
					printf "| %s | n/a | - |\n", v
					continue
				}
				ratio = logical > 0 ? sprintf("%.1f%%", 100 * image_bytes[v] / logical) : "n/a"
				printf "| %s | %.0f | %s |\n", v, image_bytes[v], ratio
			}
		}
	' "$META/manifest.txt" "$OUT/images.tsv" >>"$OUT/extra.md"
}
