# Summarize completed samples from raw.csv. Keep failed attempts in the counts.
function stats(k, metric, count,    i, j, x, tmp, median) {
	for (i = 1; i <= count; i++) {
		x = values[k, metric, i]
		for (j = i - 1; j >= 1 && tmp[j] > x; j--)
			tmp[j + 1] = tmp[j]
		tmp[j + 1] = x
	}
	median = (count % 2) ? tmp[(count + 1) / 2] : (tmp[count / 2] + tmp[count / 2 + 1]) / 2
	if (metric == "mibs")
		return sprintf("%.1f (%.1f-%.1f)", median, tmp[1], tmp[count])
	return sprintf("%.4f", median)
}
NR > 1 {
	grp = $1 SUBSEP $2
	if (!(grp in seen_group)) { seen_group[grp] = 1; groups[++ng] = grp }
	fs = $3
	if (!((grp, fs) in seen_fs)) { seen_fs[grp, fs] = 1; order[grp, ++nf[grp]] = fs }
	k = grp SUBSEP fs SUBSEP $4
	attempts[k]++
	if ($12 != "ok") next
	sample = ++valid[k]
	values[k, "mibs", sample] = $7 / $8 / 1048576
	values[k, "user", sample] = $10 + 0
	values[k, "sys", sample] = $11 + 0
	files[grp] = $6
	bytes[grp] = $7
}
END {
	for (g = 1; g <= ng; g++) {
		grp = groups[g]
		split(grp, board, SUBSEP)
		printf "\n### Board %s, %s", board[1], board[2]
		if (grp in files) printf " (%d files, %.1f MiB)", files[grp], bytes[grp] / 1048576
		printf "\n\n"
		print "| Variant | Pass | MiB/s median (min-max) | User s median | Sys s median | Valid / attempted |"
		print "|---|---|---:|---:|---:|---:|"
		for (i = 1; i <= nf[grp]; i++) {
			fs = order[grp, i]
			for (s = 1; s <= 2; s++) {
				k = grp SUBSEP fs SUBSEP (s == 1 ? "cold" : "warm")
				c = valid[k] + 0
				printf "| %s | %s |", fs, (s == 1 ? "first" : "repeat")
				if (c) printf " %s | %s | %s |", stats(k, "mibs", c), stats(k, "user", c), stats(k, "sys", c)
				else printf " n/a | n/a | n/a |"
				printf " %d / %d |\n", c, attempts[k]
			}
		}
	}
}
