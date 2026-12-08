#!/bin/sh
# Compare all selected EROFS image variants on the four corpus workloads.
BOARD_ID=5
board_main() {
	case " $MEASURE " in *' erofs-'*) ;; *) log 'board 5 skipped: no EROFS target'; return 0 ;; esac
	run_matrix "$FS_EROFS" large \
	    -m "$META/manifest.txt" -l "$LARGE_MIN" -o seq -b "$BS_LARGE"
	run_matrix "$FS_EROFS" small-seq \
	    -m "$META/manifest.txt" -u "$SMALL_MAX" -o seq -b "$BS_SMALL"
	run_matrix "$FS_EROFS" small-rand \
	    -m "$META/manifest.txt" -u "$SMALL_MAX" -o shuffle \
	    -R "$SHUFFLE_SEED" -b "$BS_SMALL"
	run_matrix "$FS_EROFS" golden-walk \
	    -w -m "$META/manifest.txt" -b "$BS_LARGE"
	awk -F '\t' 'FNR == NR { total += $1; next }
	    FNR == 1 {
	        printf "\n### Board 5 image sizes (%.0f logical bytes)\n\n", total
	        print "| Variant | Image bytes | Image / logical bytes |"
	        print "|---|---:|---:|"
	    }
	    $1 ~ /^erofs-/ {
	        ratio = total > 0 ? sprintf("%.1f%%", 100 * $3 / total) : "unavailable"
	        printf "| %s | %s | %s |\n", $1, $3, ratio
	        rows++
	    }
	    END { if (!rows) print "| unavailable | | |" }
	' "$META/manifest.txt" "$OUT/images.tsv" >>"$OUT/extra.md"
}
