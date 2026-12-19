# Metric-first summary for raw.csv. All statistics include status=ok rows only.
# Preserve exact input schema: board,workload,fs,state,run,files,bytes,secs,
# errors,user_secs,sys_secs,status.
function quantile(k, column, count, p,    i, j, x, pos, lo, hi, fraction, sorted) {
    for (i = 1; i <= count; i++) {
        x = values[k, column, i]
        for (j = i - 1; j >= 1 && sorted[j] > x; j--)
            sorted[j + 1] = sorted[j]
        sorted[j + 1] = x
    }
    pos = 1 + (count - 1) * p
    lo = int(pos)
    hi = (pos == lo ? lo : lo + 1)
    fraction = pos - lo
    return sorted[lo] * (1 - fraction) + sorted[hi] * fraction
}

function metric_title(metric) {
    if (metric == "large") return "Large Files: Sequential Read"
    if (metric == "small-seq") return "Small Files: Sequential Read"
    if (metric == "small-rand") return "Small Files: Random Order"
    if (metric == "golden-walk") return "Tree Walk and Read"
    return metric
}

function fs_title(fs) {
    if (fs == "erofs-none") return "EROFS none"
    if (fs == "erofs-lz4") return "EROFS LZ4"
    if (fs == "erofs-lz4hc") return "EROFS LZ4HC"
    if (fs == "erofs-lzma") return "EROFS LZMA"
    if (fs == "erofs-deflate") return "EROFS deflate"
    if (fs == "erofs-zstd") return "EROFS Zstandard"
    if (fs == "ufs") return "UFS"
    if (fs == "zfs") return "ZFS"
    if (fs == "ext4") return "ext4"
    return fs
}

function fail(reason) {
    print reason > "/dev/stderr"
    invalid_input = 1
    exit 1
}

# Keep the raw timing schema independent of optional FreeBSD device samples.
function load_counters(    line, cols, key, count, previous, rc) {
    if ((getline line < io_file) != 1 || line != "board,workload,fs,state,run,device,before_kib,after_kib")
        fail("Invalid device.csv header")
    while ((rc = (getline line < io_file)) > 0) {
        if (split(line, cols, ",") != 8 || cols[6] != io_device ||
            cols[7] !~ /^[0-9]+([.][0-9]+)?$/ || cols[8] !~ /^[0-9]+([.][0-9]+)?$/ ||
            cols[7] + 0 < previous || cols[8] + 0 < cols[7] + 0)
            fail("Invalid or decreasing device counters: " line)
        previous = cols[8] + 0
        key = cols[1] SUBSEP cols[2] SUBSEP cols[3] SUBSEP cols[4] SUBSEP cols[5]
        if (key in read_mib) fail("Duplicate device sample: " line)
        read_mib[key] = (cols[8] - cols[7]) / 1024
    }
    close(io_file)
    if (rc < 0) fail("Cannot read device counters")
}

function print_table(metric, state, title,    i, fs, k, n, pairs, rel, extra, reason) {
    printf "\n### %s\n\n", title
    extra = io_file != "" ? " Guest Read MiB |" : ""
    print "| Filesystem | Median MiB/s (P25-P75) | Min-Max MiB/s | Files/s |" extra " Wall s | User s | Sys s | vs. UFS (P25-P75) |"
    print "|---|---:|---:|---:|" (io_file != "" ? "---:|" : "") "---:|---:|---:|---:|"
    for (i = 1; i <= nfs; i++) {
        fs = all_fs[i]
        k = metric SUBSEP fs SUBSEP state
        n = valid[k] + 0
        printf "| %s |", fs_title(fs)
        if (!n) {
            reason = fs in selected ? "n/a" : "Not selected"
            printf " %s | - | - |%s - | - | - | - |\n", reason, (io_file != "" ? " - |" : "")
            continue
        }
        pairs = pair_count[k]
        rel = "n/a"
        if (pairs > 0)
            rel = sprintf("%.2fx (%.2f-%.2f)", quantile(k, "ratio", pairs, 0.50), quantile(k, "ratio", pairs, 0.25), quantile(k, "ratio", pairs, 0.75))
        printf " %.1f (%.1f-%.1f) | %.1f-%.1f | %.0f |", \
            quantile(k, "mibs", n, 0.50), quantile(k, "mibs", n, 0.25), quantile(k, "mibs", n, 0.75), \
            quantile(k, "mibs", n, 0), quantile(k, "mibs", n, 1), quantile(k, "fps", n, 0.50)
        if (io_file != "") printf " %.3f |", quantile(k, "io", n, 0.50)
        printf " %.4f | %.4f | %.4f | %s |\n", \
            quantile(k, "secs", n, 0.50), quantile(k, "user", n, 0.50), quantile(k, "sys", n, 0.50), \
            rel
    }
}

BEGIN {
    FS = ","
    nmetrics = split("large small-seq small-rand golden-walk", metrics, " ")
    nfs = split(fs_all, all_fs, " ")
    nselected = split(selected_fs, selected_items, " ")
    if (cold_reset_scope == "") cold_reset_scope = "none"
    first_state = cold_reset_configured ? "cold-hook" : "fresh-mount"
    for (i = 1; i <= nfs; i++) allowed[all_fs[i]] = 1
    for (i = 1; i <= nselected; i++) {
        if (!(selected_items[i] in allowed)) fail("Unknown target: " selected_items[i])
        selected[selected_items[i]] = 1
    }
    if (!nselected) fail("No selected filesystems")
    if (io_file != "") load_counters()
}

NR == 1 {
    if ($0 != "board,workload,fs,state,run,files,bytes,secs,errors,user_secs,sys_secs,status") fail("Invalid raw.csv header")
    next
}

{
    metric = $2
    fs = $3
    state = $4
    if ($1 !~ /^[1-4]$/ || metrics[$1] != metric || !(fs in selected) ||
        (boards != "" && !index(" " boards " ", " " $1 " ")))
        fail("Unexpected board, workload or filesystem at raw row " NR)
    if ((state != first_state && state != "warm") || (state == "cold-hook" && cold_reset_scope == "none"))
        fail("Inconsistent cache state or missing scope at raw row " NR)
    if ($5 !~ /^[1-9][0-9]*$/ || (runs && $5 + 0 > runs + 0)) fail("Invalid round at raw row " NR)
    k = metric SUBSEP fs SUBSEP state
    key = k SUBSEP $5
    if (key in seen) fail("Duplicate sample at raw row " NR)
    seen[key] = 1
    known_metric[metric] = 1
    attempts[k]++
    io_key = $1 SUBSEP key
    status = $12
    if (NF != 12 || status !~ /^[a-z][a-z0-9_]*$/) status = "malformed_row"
    if (status == "ok" && ($6 !~ /^[1-9][0-9]*$/ || $7 !~ /^[1-9][0-9]*$/ ||
        $8 !~ /^[0-9]+([.][0-9]+)?$/ || $8 <= 0 || $9 != "0" ||
        $10 !~ /^[0-9]+([.][0-9]+)?$/ || $11 !~ /^[0-9]+([.][0-9]+)?$/)) status = "invalid_sample"
    if (status != "ok") next
    if (metric in metric_files && (metric_files[metric] != $6 || metric_bytes[metric] != $7))
        fail("Inconsistent file or byte count for " metric " at raw row " NR)
    metric_files[metric] = $6 + 0
    metric_bytes[metric] = $7 + 0
    sample = ++valid[k]
    if (io_file != "") {
        if (!(io_key in read_mib)) fail("Missing device data at raw row " NR)
        values[k, "io", sample] = read_mib[io_key]
    }
    values[k, "mibs", sample] = $7 / $8 / 1048576
    values[k, "fps", sample] = $6 / $8
    values[k, "secs", sample] = $8 + 0
    values[k, "user", sample] = $10 + 0
    values[k, "sys", sample] = $11 + 0
    throughput[key] = values[k, "mibs", sample]
    baseline[key] = metric SUBSEP "ufs" SUBSEP state SUBSEP $5
    series[key] = k
}

END {
    if (invalid_input) exit 1
    if (NR == 0) fail("Empty raw input")
    if (runs && boards != "") {
        for (m = 1; m <= nmetrics; m++) {
            if (!index(" " boards " ", " " m " ")) continue
            for (fs in selected) {
                k = metrics[m] SUBSEP fs SUBSEP
                if (attempts[k first_state] != runs || attempts[k "warm"] != runs)
                    fail("Incomplete matrix: " metrics[m] "/" fs)
            }
        }
    }
    for (key in throughput) {
        if (!(baseline[key] in throughput)) continue
        k = series[key]
        values[k, "ratio", ++pair_count[k]] = throughput[key] / throughput[baseline[key]]
    }
    print "# Summary"
    if (NR == 1) exit
    for (m = 1; m <= nmetrics; m++) {
        metric = metrics[m]
        if (!(metric in known_metric)) continue
        if (printed++) print ""
        print "## " metric_title(metric)
        print_table(metric, first_state, cold_reset_configured ? "Cold Read" : "Fresh Mount")
        print_table(metric, "warm", "Warm Read")
    }
    if (printed && index(" " boards " ", " 5 ")) print ""
}
