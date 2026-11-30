#!/bin/bash
# Copy the reports worth keeping from a LibreLane run into reports/<tag>/ (small text files and the layout picture),
# so they can be committed. The GDS, DEF and ODB stay out: too big for GitHub (100 MB per file).
#   ./collect_reports.sh [tag, default run1]
cd "$(dirname "$0")"
TAG="${1:-run1}"
R="runs/$TAG"
[ -d "$R" ] || { echo "no $R"; exit 1; }
OUT="reports/$TAG"
mkdir -p "$OUT"
MAX=$((5 * 1024 * 1024))        # files larger than 5 MB: keep the first 2000 lines only

# the latest step folder whose name ends in $1 (step numbers change between runs)
step() { ls -d "$R"/*-"$1" 2>/dev/null | sort -V | tail -1; }

put() {     # put <source file> <name in reports/>
	[ -f "$1" ] || return
	if [ "$(stat -c %s "$1")" -gt $MAX ]; then
		{ echo "# first 2000 lines of $1 ($(du -h "$1" | cut -f1))"; head -2000 "$1"; } > "$OUT/$2"
	else
		cp "$1" "$OUT/$2"
	fi
	echo "  $2"
}

echo "collecting $R -> $OUT"
put "$R/final/metrics.csv"                                     metrics.csv
put "$R/final/metrics.json"                                    metrics.json
put "$R/resolved.json"                                         config_resolved.json
put "$R/warning.log"                                           warning.log
put "$R/error.log"                                             error.log
put "$R/flow.log"                                              flow.log

d=$(step misc-reportmanufacturability); put "$d/manufacturability.rpt"  manufacturability.rpt

# timing after routing: the summary of all corners, and the full reports of the typical and slow corners
d=$(step openroad-stapostpnr)
put "$d/summary.rpt" timing_summary.rpt
for c in nom_tt_025C_1v80 nom_ss_100C_1v60 nom_ff_n40C_1v95; do
	[ -d "$d/$c" ] || continue
	for f in "$d/$c"/*.rpt; do put "$f" "timing_${c}_$(basename "$f")"; done
done

d=$(step netgen-lvs);           for f in "$d"/reports/*;  do put "$f" "lvs_$(basename "$f")"; done
d=$(step magic-drc);            for f in "$d"/reports/*;  do put "$f" "drc_magic_$(basename "$f")"; done
d=$(step klayout-drc);          for f in "$d"/reports/*;  do put "$f" "drc_klayout_$(basename "$f")"; done
d=$(ls -d "$R"/*-openroad-checkantennas* 2>/dev/null | sort -V | tail -1)
for f in "$d"/reports/*; do put "$f" "antenna_$(basename "$f")"; done
d=$(step openroad-irdropreport); for f in "$d"/*.rpt;     do put "$f" "irdrop_$(basename "$f")"; done
d=$(step klayout-render);       put "$d/accel_top.png"                  layout.png

echo "done: $(du -sh "$OUT" | cut -f1) in $OUT  (commit it with: git add physical_design/reports/$TAG)"
