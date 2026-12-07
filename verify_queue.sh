#!/bin/bash
########################################################################
# Brother DCP-130C - Print queue verification (read-only + 2 test jobs)
#
# Proves a second print is correctly queued behind the first:
#   1. captures both CUPS job IDs via `lp` (lpr gives no ID)
#   2. snapshots `lpstat -o`, `lpq`, `lpstat -p` with timestamps
#   3. diffs CUPS access_log / error_log around the two submissions
#   4. waits for drain and shows completion order via `lpstat -W completed`
#
# Does NOT install, reconfigure, or restart anything.
# Safe to run on the Pi. Run: ./verify_queue.sh [-p PRINTER] [--yes]
#
# Recovery note (ErrorPolicy retry-job is intentional): if a job stalls on
# "Sending data to printer", check paper/jam first and WAIT - retry-job keeps
# it queued through paper-out and it completes alone (proven 2026-12-07).
# Only `cancel -a <printer>` a job wedged with no printer-side cause, then
# `sudo cupsenable <printer>` to re-enable the queue. See README
# "Print job stuck in queue".
########################################################################

set -e

PRINTER_NAME="${PRINTER_NAME:-Brother_DCP_130C}"
AUTO_YES=0
for arg in "$@"; do
    case "$arg" in
        -p) shift; PRINTER_NAME="${1:-$PRINTER_NAME}" ;;
        -p*) PRINTER_NAME="${arg#-p}" ;;
        --printer=*) PRINTER_NAME="${arg#--printer=}" ;;
        --yes|-y) AUTO_YES=1 ;;
        --debug) DEBUG=1 ;;
    esac
done

LOG_DIR="/tmp/brother_queue_verify"
mkdir -p "$LOG_DIR"
RUN_ID="$(date +%Y%m%d_%H%M%S)"
LOG_FILE="$LOG_DIR/verify_${RUN_ID}.log"

log()  { echo "[$(date '+%H:%M:%S')] $*" | tee -a "$LOG_FILE"; }
sep()  { echo "----- $* -----" | tee -a "$LOG_FILE"; }

log "Printer: $PRINTER_NAME"
log "Log file: $LOG_FILE"
log "Host: $(hostname 2>/dev/null || echo unknown) Date: $(date -Is)"

# 0. Preconditions (read-only)
sep "precondition lpstat -p"
lpstat -p "$PRINTER_NAME" 2>&1 | tee -a "$LOG_FILE" || { log "FATAL: printer not found"; exit 1; }
sep "precondition lpstat -o (should be empty)"
lpstat -o "$PRINTER_NAME" 2>&1 | tee -a "$LOG_FILE" || true
sep "precondition lpq"
lpq -P "$PRINTER_NAME" 2>&1 | tee -a "$LOG_FILE" || true

if [[ "$AUTO_YES" != "1" ]]; then
    read -p "Submit 2 test jobs to $PRINTER_NAME? (y/n): " -n 1 -r
    echo
    [[ $REPLY =~ ^[Yy]$ ]] || { log "Aborted."; exit 0; }
fi

# Record CUPS log positions so we can diff afterwards
ACCESS_LINES_BEFORE=0
ERROR_LINES_BEFORE=0
[[ -f /var/log/cups/access_log ]] && ACCESS_LINES_BEFORE=$(wc -l < /var/log/cups/access_log 2>/dev/null || echo 0)
[[ -f /var/log/cups/error_log ]] && ERROR_LINES_BEFORE=$(wc -l < /var/log/cups/error_log 2>/dev/null || echo 0)
log "access_log lines before: $ACCESS_LINES_BEFORE"
log "error_log lines before: $ERROR_LINES_BEFORE"

# 1. Create two distinct payloads
F1="$LOG_DIR/job1_${RUN_ID}.txt"
F2="$LOG_DIR/job2_${RUN_ID}.txt"
echo "QUEUE-VERIFY job1 $RUN_ID $(date -Is) hostname=$(hostname)" > "$F1"
echo "QUEUE-VERIFY job2 $RUN_ID $(date -Is) hostname=$(hostname)" > "$F2"

# 2. Submit job1 via `lp` (captures job ID; `lpr` does not)
sep "submit job1"
LP1_OUT=$(lp -d "$PRINTER_NAME" "$F1" 2>&1 | tee -a "$LOG_FILE")
JOB1_ID=$(echo "$LP1_OUT" | grep -oE "${PRINTER_NAME}-[0-9]+" | head -n 1 || true)
JOB1_NUM=$(echo "$JOB1_ID" | grep -oE "[0-9]+$" || true)
log "job1 raw: $LP1_OUT"
log "job1 id: ${JOB1_ID:-UNKNOWN} num: ${JOB1_NUM:-UNKNOWN}"
[[ -n "$JOB1_ID" ]] || { log "FATAL: could not parse job1 ID"; exit 1; }
TS1=$(date +%s.%N)

# 3. Immediately submit job2 (this is the queuing proof: job1 should be active, job2 pending)
sep "submit job2 (immediately after job1)"
LP2_OUT=$(lp -d "$PRINTER_NAME" "$F2" 2>&1 | tee -a "$LOG_FILE")
JOB2_ID=$(echo "$LP2_OUT" | grep -oE "${PRINTER_NAME}-[0-9]+" | head -n 1 || true)
JOB2_NUM=$(echo "$JOB2_ID" | grep -oE "[0-9]+$" || true)
log "job2 raw: $LP2_OUT"
log "job2 id: ${JOB2_ID:-UNKNOWN} num: ${JOB2_NUM:-UNKNOWN}"
[[ -n "$JOB2_ID" ]] || { log "FATAL: could not parse job2 ID"; exit 1; }
TS2=$(date +%s.%N)
log "submit delta: job1 @ $TS1 job2 @ $TS2"

# 4. Snapshot queue state - this is the core "second print queued" evidence
sep "queue snapshot lpstat -o (expect BOTH jobs)"
lpstat -o "$PRINTER_NAME" 2>&1 | tee -a "$LOG_FILE" || true
sep "queue snapshot lpstat -o (all destinations)"
lpstat -o 2>&1 | tee -a "$LOG_FILE" || true
sep "queue snapshot lpq"
lpq -P "$PRINTER_NAME" 2>&1 | tee -a "$LOG_FILE" || true
sep "queue snapshot lpstat -p"
lpstat -p "$PRINTER_NAME" 2>&1 | tee -a "$LOG_FILE" || true

# 5. Verify ordering invariant: job2 number = job1 number + 1, and both visible
if [[ -n "$JOB1_NUM" && -n "$JOB2_NUM" ]]; then
    if [[ "$JOB2_NUM" -eq "$((JOB1_NUM + 1))" ]]; then
        log "PASS: job IDs sequential ($JOB1_ID -> $JOB2_ID)"
    else
        log "WARN: job IDs not sequential ($JOB1_ID -> $JOB2_ID) - queue may have interleaved jobs"
    fi
fi
if lpstat -o "$PRINTER_NAME" 2>/dev/null | grep -q "$JOB1_ID" && \
   lpstat -o "$PRINTER_NAME" 2>/dev/null | grep -q "$JOB2_ID"; then
    log "PASS: both jobs visible in queue simultaneously (2nd correctly queued)"
else
    log "INFO: jobs drained fast (printer idle) - check access_log diff below for both Print-Job entries"
fi

# 6. Wait for drain (read-only polling)
sep "waiting for drain (max 90s)"
WAIT=0
while lpq -P "$PRINTER_NAME" 2>/dev/null | grep -qE "active|pending" && [[ $WAIT -lt 45 ]]; do
    sleep 2
    WAIT=$((WAIT + 1))
done
log "drain wait loops: $WAIT"
sep "post-drain lpstat -o"
lpstat -o "$PRINTER_NAME" 2>&1 | tee -a "$LOG_FILE" || true
sep "post-drain lpstat -W completed -o (completion order)"
lpstat -W completed -o "$PRINTER_NAME" 2>&1 | head -n 10 | tee -a "$LOG_FILE" || true

# 7. CUPS log diffs - independent server-side proof
sep "access_log diff (expect 2x Print-Job: $JOB1_NUM and $JOB2_NUM)"
if [[ -f /var/log/cups/access_log ]]; then
    tail -n +"$((ACCESS_LINES_BEFORE + 1))" /var/log/cups/access_log 2>/dev/null | tee -a "$LOG_FILE" || true
    if tail -n +"$((ACCESS_LINES_BEFORE + 1))" /var/log/cups/access_log 2>/dev/null | grep -q "Print-Job.*successful-ok"; then
        log "PASS: access_log shows Print-Job entries for this run"
    else
        log "WARN: no Print-Job in access_log diff (check permissions)"
    fi
else
    log "WARN: /var/log/cups/access_log not readable"
fi
sep "error_log diff (expect [Job $JOB1_NUM] and [Job $JOB2_NUM] lines, no filter errors)"
if [[ -f /var/log/cups/error_log ]]; then
    tail -n +"$((ERROR_LINES_BEFORE + 1))" /var/log/cups/error_log 2>&1 | tee -a "$LOG_FILE" || true
else
    log "WARN: /var/log/cups/error_log not readable"
fi

log "Done. Full evidence in $LOG_FILE"
log "To prove 2nd queued: need (a) sequential IDs, (b) both in lpstat -o snapshot OR 2x Print-Job in access_log diff."
