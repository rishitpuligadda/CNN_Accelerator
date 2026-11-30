#!/bin/bash
# Place and route the chip with LibreLane (sky130A), from this folder:
#   ./run_pd.sh [run tag, default run3] [clock period in ns, default 10] [step to resume from]
# e.g. resume a run that was stopped during detailed routing, keeping everything before it:
#   ./run_pd.sh run1 10 OpenROAD.DetailedRouting
# Detailed routing uses DRT_THREADS threads (default 2; each one costs memory), e.g.  DRT_THREADS=4 ./run_pd.sh ...
# Writes config.json from the installed PDK (make_config.py), then runs LibreLane with a memory watchdog: if the
# machine's free memory drops below 1.5 GB (it once crashed during synthesis), the run is stopped instead of the
# computer. Everything LibreLane prints also goes to <tag>.log; the results are in runs/<tag>/.
cd "$(dirname "$0")"
TAG="${1:-run3}"
export CLOCK_PERIOD="${2:-10}"
FROM="${3:-}"
DRT_THREADS="${DRT_THREADS:-2}"
# IIC-OSIC-TOOLS sets PDK / STD_CELL_LIBRARY for whichever PDK the container last selected (e.g. IHP's
# sg13g2_stdcell); LibreLane would pick that cell library up, so pin sky130 explicitly here.
export PDK=sky130A
export STD_CELL_LIBRARY=sky130_fd_sc_hd
python3 make_config.py || exit 1

watchdog() {
	while sleep 20; do
		free_kb=$(awk '/MemAvailable/ {print $2}' /proc/meminfo)
		if [ "$free_kb" -lt 1500000 ]; then
			echo "WATCHDOG $(date +%H:%M:%S): only $((free_kb / 1024)) MB free - stopping LibreLane" | tee -a "$TAG.log"
			pkill -f librelane; pkill -f yosys; pkill -f openroad
			exit 0
		fi
	done
}
watchdog &
WD=$!

EXTRA=()
if [ -n "$FROM" ]; then
	EXTRA=(--from "$FROM")
	echo "LibreLane run '$TAG' resumed from $FROM $(date)" | tee -a "$TAG.log"
else
	echo "LibreLane run '$TAG' started $(date)" | tee "$TAG.log"
fi
librelane --manual-pdk --pdk sky130A --scl sky130_fd_sc_hd --run-tag "$TAG" "${EXTRA[@]}" \
	-c DRT_THREADS="$DRT_THREADS" config.json 2>&1 | tee -a "$TAG.log"
rc=${PIPESTATUS[0]}
kill $WD 2>/dev/null
echo "LibreLane run '$TAG' finished $(date), exit code $rc" | tee -a "$TAG.log"
exit $rc
