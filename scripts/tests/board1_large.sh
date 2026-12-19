#!/bin/sh
# Board 1: sequential read of large files (>= LARGE_MIN), all selected file-system
# variants.
BOARD_ID=1
board_main() {
	run_matrix "$FS_ALL" large \
	    -m "$META/manifest.txt" -l "$LARGE_MIN" -o seq -b "$BS_LARGE"
}
