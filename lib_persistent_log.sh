#!/bin/bash
# Helper: persistent print logging for Brother DCP-130C.
# Sourced by install_printer.sh tests. Real installer embeds the same
# function (kept here as single source of truth for bats tests).
# The persistent log is /var/log/brother_dcp130c_prints.log - one START/END
# pair per user print, surviving CUPS rotation and reboots.

PERSIST_LOG_PATH="/var/log/brother_dcp130c_prints.log"
SHIM_MARKER="persistent logging shim"

# Build the filter wrapper script text (printed to stdout).
# Args: none. The wrapper logs job-id/user/title/copies/options then execs .real.
build_filter_wrapper() {
    cat << 'WRAPPER'
#!/bin/sh
# Brother DCP-130C persistent logging shim (installed by install_printer.sh).
# Logs every user print, then runs the real Brother filter.
PERSIST_LOG="/var/log/brother_dcp130c_prints.log"
REAL="$(dirname "$0")/brlpdwrapperdcp130c.real"
TS=$(date -Is 2>/dev/null || date)
# CUPS filter args: job-id user title copies options [file]
echo "$TS START job-id=$1 user=$2 title=$3 copies=$4 options=$5" >> "$PERSIST_LOG" 2>/dev/null || true
"$REAL" "$@"
RC=$?
echo "$(date -Is 2>/dev/null || date) END job-id=$1 exit=$RC" >> "$PERSIST_LOG" 2>/dev/null || true
exit $RC
WRAPPER
}

# Parse a CUPS `lp` success line into a job ID.
# Echoes e.g. Brother_DCP_130C-101 or empty on failure.
parse_lp_job_id() {
    echo "$1" | grep -oE 'Brother_DCP_130C-[0-9]+' | head -n 1 || true
}
