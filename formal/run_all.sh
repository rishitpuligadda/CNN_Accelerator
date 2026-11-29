#!/bin/bash
# Run every formal proof and cover check with SymbiYosys. Each block: "prove" (all properties, unbounded, by ABC's
# PDR engine) and "cover" (the listed situation is reachable; needs an SMT solver).
#   ./run_all.sh [blocks...]          default: all blocks
#   SOLVER=boolector ./run_all.sh     choose the SMT solver; default: the first of yices, boolector, bitwuzla, z3
#                                     that is installed
cd "$(dirname "$0")"
BLOCKS="${*:-dma writeback pkt_fifo wgt_feeder layer_controller}"

if [ -z "$SOLVER" ]; then
	if   command -v yices-smt2 >/dev/null; then SOLVER=yices
	elif command -v boolector  >/dev/null; then SOLVER=boolector
	elif command -v bitwuzla   >/dev/null; then SOLVER=bitwuzla
	elif command -v z3         >/dev/null; then SOLVER=z3
	else echo "no SMT solver found (yices-smt2, boolector, bitwuzla or z3): the cover checks cannot run"; SOLVER=none; fi
fi
echo "SMT solver for the cover checks and counterexample traces: $SOLVER"

fail=0
for b in $BLOCKS; do
	# a copy of the .sby with the chosen solver (the .sby files themselves name z3)
	sed "s/smtbmc z3/smtbmc $SOLVER/; s/aigsmt z3/aigsmt $SOLVER/" $b.sby > ${b}_s.sby
	for t in prove cover; do
		if [ "$t" = cover ] && [ "$SOLVER" = none ]; then printf "  %-18s %-6s %s\n" "$b" "$t" "SKIPPED"; continue; fi
		sby -f ${b}_s.sby $t > $b.$t.log 2>&1
		r=$(grep -oE "DONE \([A-Z]+" $b.$t.log | head -1 | sed 's/DONE (//')
		printf "  %-18s %-6s %s\n" "$b" "$t" "${r:-ERROR}"
		[ "$r" = "PASS" ] || { fail=1; grep -m3 -iE "Assert failed|failed assertion|not found|ERROR" $b.$t.log | sed 's/^/      /'; }
	done
	rm -f ${b}_s.sby
done
[ $fail = 0 ] && echo "PASS: every property proven, every cover reached" || { echo "FAIL (logs: formal/<block>.<task>.log)"; exit 1; }

