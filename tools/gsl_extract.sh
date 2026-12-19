#!/bin/bash
# Extract the Silead GSL touch firmware tables from a stock Android kernel image.
# usage: gsl_extract.sh <kernel Image> <outdir>
# Result: <outdir>/fw/fw-<hash>.fw (one file per embedded firmware) and <outdir>/fw/fingerprint.json
set -euo pipefail
K=$1; OUT=$2; HERE=$(cd "$(dirname "$0")" && pwd)
mkdir -p "$OUT/cands" "$OUT/fw"
python3 "$HERE/gsl_fw_scan.py" "$K" "$OUT/cands" > "$OUT/scan.txt"; tail -1 "$OUT/scan.txt"
# keep only candidates that contain page-select entries; the rest are zero-filled noise
for n in $(grep -E "^cand[0-9]+:" "$OUT/scan.txt" | grep -v " 0 page selects" | sed -E 's/^cand([0-9]+):.*/\1/'); do
	python3 "$HERE/gsl_fw_trim.py" "$(ls "$OUT"/cands/cand${n}_*.fw)" "$OUT/fw/trimmed-$n.fw"
done
python3 "$HERE/gsl_fw_split.py" "$OUT/fw"
python3 "$HERE/gsl_fw_fingerprint.py" "$OUT/fw"
