#!/bin/bash
# measure_speed.sh - offline per-stage print pipeline timing (no paper, no CUPS restart).
# Usage: ./measure_speed.sh [-p PRINTER] [--pdf FILE] [--txt FILE] [--out DIR]
# Times: texttopdf, pdftopdf, pdftops (gs/poppler), psconvertij2, brdcp130cfilter
# plus byte counts at every handoff. Safe to run on Pi (writes /tmp only).
set -e
PRINTER="${PRINTER_NAME:-Brother_DCP_130C}"
PDF_IN="/tmp/color_test.pdf"
TXT_IN=""
OUT_DIR="/tmp/speed_measure_$(date +%Y%m%d_%H%M%S)"
mkdir -p "$OUT_DIR"
for arg in "$@"; do
  case "$arg" in
    --pdf=*) PDF_IN="${arg#--pdf=}" ;;
    --txt=*) TXT_IN="${arg#--txt=}" ;;
    --out=*) OUT_DIR="${arg#--out=}" ;;
  esac
done
PAPER_INF="/usr/local/Brother/Printer/dcp130c/inf/paperinfij2"
RC_FILE="/usr/local/Brother/Printer/dcp130c/inf/brdcp130crc"
LOG="$OUT_DIR/measure.log"
exec > >(tee "$LOG") 2>&1
ts() { date +%s.%N; }
sz() { stat -c%s "$1" 2>/dev/null || echo 0; }
echo "printer=$PRINTER pdf=$PDF_IN out=$OUT_DIR host=$(hostname) date=$(date -Is)"
echo "paperinf=$PAPER_INF rc=$RC_FILE"
echo "--- stage: texttopdf (if txt given) ---"
if [[ -n "$TXT_IN" && -f "$TXT_IN" ]]; then
  T0=$(ts); /usr/lib/cups/filter/texttopdf 1 chris speedtest 1 "" "$TXT_IN" > "$OUT_DIR/01_texttopdf.pdf" 2>"$OUT_DIR/01_texttopdf.err" || true; T1=$(ts)
  echo "texttopdf dt=$(echo "$T1 $T0" | awk '{printf "%.3f",$1-$2}')s bytes=$(sz "$OUT_DIR/01_texttopdf.pdf")"
  PDF_SRC="$OUT_DIR/01_texttopdf.pdf"
else
  PDF_SRC="$PDF_IN"
  echo "skip texttopdf (no --txt); pdf_src=$PDF_SRC bytes=$(sz "$PDF_SRC")"
fi
echo "--- stage: pdftopdf ---"
T0=$(ts); /usr/lib/cups/filter/pdftopdf 1 chris speedtest 1 "pdftops-renderer=gs print-color-mode=color PageSize=Letter" "$PDF_SRC" > "$OUT_DIR/02_pdftopdf.pdf" 2>"$OUT_DIR/02_pdftopdf.err" || true; T1=$(ts)
echo "pdftopdf dt=$(echo "$T1 $T0" | awk '{printf "%.3f",$1-$2}')s bytes=$(sz "$OUT_DIR/02_pdftopdf.pdf")"
for RENDER in gs pdftops; do
  echo "--- stage: pdftops renderer=$RENDER ---"
  T0=$(ts); /usr/lib/cups/filter/pdftops 1 chris speedtest 1 "pdftops-renderer=$RENDER print-color-mode=color PageSize=Letter" "$OUT_DIR/02_pdftopdf.pdf" > "$OUT_DIR/03_pdftops_$RENDER.ps" 2>"$OUT_DIR/03_pdftops_$RENDER.err" || true; T1=$(ts)
  echo "pdftops[$RENDER] dt=$(echo "$T1 $T0" | awk '{printf "%.3f",$1-$2}')s bytes=$(sz "$OUT_DIR/03_pdftops_$RENDER.ps")"
done
echo "--- stage: psconvertij2 (PPM render) 150/300/600 ---"
for RES in 150 300 600; do
  cp "$RC_FILE" "$OUT_DIR/rc_$RES" 2>/dev/null || cp /usr/local/Brother/Printer/dcp130c/inf/brdcp130crc "$OUT_DIR/rc_$RES"
  sed -i "s/^Resolution=.*/Resolution=$RES/" "$OUT_DIR/rc_$RES"
  case "$RES" in 150) RR=Draft;; 300) RR=Fast;; 600) RR=Normal;; esac
  sed -i "s/^RResolution=.*/RResolution=$RR/" "$OUT_DIR/rc_$RES"
  T0=$(ts); cat "$OUT_DIR/03_pdftops_gs.ps" | /usr/local/Brother/Printer/dcp130c/lpd/psconvertij2 "$PAPER_INF" "$OUT_DIR/rc_$RES" > "$OUT_DIR/04_ppm_$RES.raw" 2>"$OUT_DIR/04_psconvert_$RES.err" || true; T1=$(ts)
  echo "psconvert[$RES/$RR] dt=$(echo "$T1 $T0" | awk '{printf "%.3f",$1-$2}')s bytes=$(sz "$OUT_DIR/04_ppm_$RES.raw")"
done
echo "--- stage: brdcp130cfilter (PPM->raster, qemu) ---"
for RES in 150 300 600; do
  T0=$(ts); timeout 90 /usr/local/Brother/Printer/dcp130c/lpd/brdcp130cfilter -pi "$PAPER_INF" -rc "$OUT_DIR/rc_$RES" < "$OUT_DIR/04_ppm_$RES.raw" > "$OUT_DIR/05_raster_$RES.bin" 2>"$OUT_DIR/05_brfilter_$RES.err" || echo "brfilter $RES exit=$?"; T1=$(ts)
  echo "brfilter[$RES] dt=$(echo "$T1 $T0" | awk '{printf "%.3f",$1-$2}')s bytes=$(sz "$OUT_DIR/05_raster_$RES.bin") err=$(tr '\n' '|' < "$OUT_DIR/05_brfilter_$RES.err" | cut -c1-120)"
done
echo "--- stage: brcupsconfpt1 (qemu fixed cost) ---"
T0=$(ts); /usr/local/Brother/Printer/dcp130c/cupswrapper/brcupsconfpt1 DCP130C /etc/cups/ppd/Brother_DCP_130C.ppd 0 "media=Letter Resolution=600dpi ColorOrMono=Color" "dcp130c" >/dev/null 2>&1 || true; T1=$(ts)
echo "brcupsconfpt1 dt=$(echo "$T1 $T0" | awk '{printf "%.3f",$1-$2}')s"
echo "--- summary (bytes) ---"
ls -l "$OUT_DIR" | awk '{print $5, $9}'
echo "done. log=$LOG"
