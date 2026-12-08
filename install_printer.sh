#!/bin/bash
################################################################################
# Brother DCP-130C Printer Driver Installation Script for Raspberry Pi
# System: Linux armv7l (Raspberry Pi)
# Printer: Brother DCP-130C
################################################################################

set -e  # Exit on error

# Enable debug mode via --debug flag or DEBUG=1 environment variable
DEBUG="${DEBUG:-0}"
# IPP encryption mode: unencrypted (default, preserves current behavior) or
# self-signed (generate server.crt/key and enable IPPS). See
# PLAN_ENCRYPTION_IPP.md. Overridable via --encryption=<mode> flag.
ENCRYPTION_MODE="${ENCRYPTION_MODE:-unencrypted}"
# Optional overrides (used by tests and advanced setups):
#   CUPSD_CONF   - path to cupsd.conf (default /etc/cups/cupsd.conf)
#   CUPS_SSL_DIR - path to CUPS ssl dir (default /etc/cups/ssl)
#   ENCRYPTION_IP - LAN IPv4 to put in the self-signed cert SAN
#                  (default: auto-detected first non-loopback IPv4 from
#                  `hostname -I`; no static fallback - set ENCRYPTION_IP
#                  explicitly when auto-detection is impossible)
#   ENCRYPTION_HOST - DNS name for the cert CN/SAN
#                  (default: "<short-hostname>.local", e.g. what
#                  `hostname | cut -d. -f1` gives plus ".local")
for arg in "$@"; do
    if [[ "$arg" == "--debug" ]]; then
        DEBUG=1
    fi
    case "$arg" in
        --encryption=unencrypted|--encryption=self-signed)
            ENCRYPTION_MODE="${arg#--encryption=}"
            ;;
    esac
done
# Handle space-separated form: --encryption <mode>
_prev=""
for arg in "$@"; do
    if [[ "$_prev" == "--encryption" ]]; then
        case "$arg" in
            unencrypted|self-signed)
                ENCRYPTION_MODE="$arg"
                ;;
        esac
    fi
    _prev="$arg"
done
unset _prev

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
NC='\033[0m' # No Color

# Logging functions
log_info() {
    echo -e "${GREEN}[INFO]${NC} $1"
}

log_warn() {
    echo -e "${YELLOW}[WARN]${NC} $1"
}

log_error() {
    echo -e "${RED}[ERROR]${NC} $1"
}

log_debug() {
    if [[ "$DEBUG" == "1" ]]; then
        echo -e "${CYAN}[DEBUG]${NC} $1" >&2
    fi
}

# Variables
PRINTER_NAME="Brother_DCP_130C"
# Stable printer UUID, generated once at install time and persisted.
# CUPS generates a new random UUID every time a queue is deleted/re-created,
# and Android's FusedPrintersProvider caches every UUID it has ever seen as a
# separate RESTORED (offline) printer -> phantom duplicates in the print
# dialog. We generate one UUID per machine, persist it to PRINTER_UUID_STATE_FILE,
# preserve any existing printers.conf UUID, and pin it via ensure_stable_uuid()
# so the queue identity stays fixed across re-installs/reboots.
# (Never hardcoded: each Pi/installation gets its own UUID, avoiding
# collisions if two such print servers share one LAN.)
PRINTER_UUID=""
PRINTER_UUID_STATE_FILE="/etc/brother_dcp130c_printer_uuid"
TMP_DIR="/tmp/brother_dcp130c_install"
# Default ON so phones/tablets discover the queue via mDNS out of the box.
# An explicit "n" at the prompt still opts out to local-only.
PRINTER_SHARED=true

# Patch lpadmin calls in a script file by commenting them out.
# This prevents Brother's cupswrapper scripts from auto-creating printers.
# Usage: patch_lpadmin_calls <file> [sudo]
patch_lpadmin_calls() {
    local file="$1"
    local prefix="${2:-}"
    if grep -q 'lpadmin' "$file"; then
        # Comment out any non-comment line containing lpadmin (covers bare
        # "lpadmin", "/usr/sbin/lpadmin", backtick/subshell calls, and
        # variable-assigned invocations like result=`lpadmin ...`).
        # Lines that already start with # are left alone.
        $prefix sed -i '/^[[:space:]]*#/!{/lpadmin/s|^\([[:space:]]*\)\(.*\)|\1# [patched] \2|}' "$file"
    fi
}

# Driver filenames
DRIVER_LPR_FILE="dcp130clpr-1.0.1-1.i386.deb"
DRIVER_CUPS_FILE="dcp130ccupswrapper-1.0.1-1.i386.deb"

# Multiple download sources (tried in order). Brother has moved files across
# domains over the years, so we try several known locations plus the
# Internet Archive as a last resort.
# The dlf number is Brother's internal download file ID.
DRIVER_LPR_URLS=(
    "https://download.brother.com/welcome/dlf005579/${DRIVER_LPR_FILE}"
    "http://download.brother.com/welcome/dlf005579/${DRIVER_LPR_FILE}"
    "http://www.brother.com/pub/bsc/linux/dlf/${DRIVER_LPR_FILE}"
    "https://web.archive.org/web/2024if_/https://download.brother.com/welcome/dlf005579/${DRIVER_LPR_FILE}"
)
DRIVER_CUPS_URLS=(
    "https://download.brother.com/welcome/dlf005581/${DRIVER_CUPS_FILE}"
    "http://download.brother.com/welcome/dlf005581/${DRIVER_CUPS_FILE}"
    "http://www.brother.com/pub/bsc/linux/dlf/${DRIVER_CUPS_FILE}"
    "https://web.archive.org/web/2024if_/https://download.brother.com/welcome/dlf005581/${DRIVER_CUPS_FILE}"
)

# Check if running as root
check_root() {
    if [[ $EUID -eq 0 ]]; then
        log_warn "Running as root. This is recommended for installation."
    else
        log_warn "Not running as root. You may need to enter your password for sudo commands."
    fi
}

# Check system architecture
check_architecture() {
    log_info "Checking system architecture..."
    ARCH=$(uname -m)
    log_info "Detected architecture: $ARCH"
    
    if [[ "$ARCH" != "armv7l" && "$ARCH" != "armv6l" && "$ARCH" != "aarch64" ]]; then
        log_warn "This script is designed for ARM architecture (Raspberry Pi). Detected: $ARCH"
        read -p "Continue anyway? (y/n): " -n 1 -r
        echo
        if [[ ! $REPLY =~ ^[Yy]$ ]]; then
            exit 1
        fi
    fi
}

# Ask user whether to enable printer sharing on the local network.
# When enabled, the printer will be shared via CUPS and discoverable
# on the LAN through Avahi/Bonjour (mDNS).
ask_printer_sharing() {
    echo
    log_info "Printer sharing allows other devices on your local network to discover and use this printer."
    read -p "Do you want to enable printer sharing on the local network? (Y/n): " -n 1 -r
    echo
    if [[ $REPLY =~ ^[Nn]$ ]]; then
        PRINTER_SHARED=false
        log_info "Printer sharing will not be enabled. The printer will only be available locally."
    else
        PRINTER_SHARED=true
        log_info "Printer sharing will be enabled."
    fi
}

# Check if a package (or its t64 variant) is already installed.
# Returns 0 if installed, 1 otherwise. Prints the installed package name.
is_package_installed() {
    local pkg="$1"
    if dpkg -s "$pkg" &>/dev/null; then
        echo "$pkg"
        return 0
    fi
    local t64_pkg="${pkg}t64"
    if dpkg -s "$t64_pkg" &>/dev/null; then
        echo "$t64_pkg"
        return 0
    fi
    return 1
}

# Resolve a package name, preferring the original but falling back to the t64 variant.
# On newer Debian/Raspbian (trixie+), some libraries were renamed with a t64 suffix
# (e.g. libcups2 -> libcups2t64). This function detects which variant is available.
# It first checks if the package is already installed, then falls back to apt-cache.
resolve_package() {
    local pkg="$1"
    local installed
    # Check if already installed (original or t64 variant)
    if installed=$(is_package_installed "$pkg"); then
        echo "$installed"
        return
    fi
    # Not installed - check which variant is available in apt
    local policy
    local candidate
    policy=$(apt-cache policy "$pkg" 2>/dev/null)
    candidate=$(echo "$policy" | grep "Candidate:" | awk '{print $2}')
    if [[ -n "$candidate" && "$candidate" != "(none)" ]]; then
        echo "$pkg"
        return
    fi
    # Try the t64 variant
    local t64_pkg="${pkg}t64"
    policy=$(apt-cache policy "$t64_pkg" 2>/dev/null)
    candidate=$(echo "$policy" | grep "Candidate:" | awk '{print $2}')
    if [[ -n "$candidate" && "$candidate" != "(none)" ]]; then
        echo "$t64_pkg"
        return
    fi
    # Fall back to the original name and let apt-get report the error
    echo "$pkg"
}

# Fix broken dpkg state from previous failed installs.
# A broken package (e.g. dcp130clpr:i386 "needs to be reinstalled") blocks
# ALL apt-get operations, so this must run before install_dependencies().
# We also detect "unpacked" state (package extracted but not configured),
# which can leave broken dependency chains.
fix_broken_packages() {
    local packages_fixed=0
    for pkg in dcp130clpr dcp130ccupswrapper "dcp130clpr:i386" "dcp130ccupswrapper:i386"; do
        if dpkg -s "$pkg" &>/dev/null; then
            local status
            status=$(dpkg -s "$pkg" 2>/dev/null | grep "^Status:" || true)
            if echo "$status" | grep -qi "reinst-required\|half-installed\|half-configured" || \
               echo "$status" | grep -qw "unpacked"; then
                log_warn "Fixing broken package state: $pkg ($status)"

                # pkg_base is the package name without architecture qualifier
                # (e.g. "dcp130clpr" from "dcp130clpr:i386"). Both forms are
                # needed: dpkg commands use the full name, while dpkg info files
                # on disk may use either form depending on the system.
                local pkg_base="${pkg%%:*}"

                # First, neutralize any broken maintainer scripts that may
                # prevent dpkg from completing the removal (e.g. scripts that
                # call /etc/init.d/lpd which doesn't exist on modern systems).
                for script in preinst postinst prerm postrm; do
                    for sp in "/var/lib/dpkg/info/${pkg_base}.${script}" \
                              "/var/lib/dpkg/info/${pkg}.${script}"; do
                        if [[ -f "$sp" ]]; then
                            sudo cp "$sp" "${sp}.bak" 2>/dev/null || true
                            echo '#!/bin/sh' | sudo tee "$sp" > /dev/null
                            echo 'exit 0' | sudo tee -a "$sp" > /dev/null
                            sudo chmod 755 "$sp"
                        fi
                    done
                done

                # Now try aggressive removal with all forces enabled
                sudo dpkg --purge --force-all "$pkg" 2>/dev/null || true

                # Verify removal succeeded
                if dpkg -s "$pkg" &>/dev/null; then
                    local new_status
                    new_status=$(dpkg -s "$pkg" 2>/dev/null | grep "^Status:" || true)

                    # Last resort: directly clean the dpkg database
                    log_warn "Standard removal failed for $pkg, cleaning dpkg database directly..."
                    sudo rm -f "/var/lib/dpkg/info/${pkg_base}".* 2>/dev/null || true
                    sudo rm -f "/var/lib/dpkg/info/${pkg}".* 2>/dev/null || true
                    # Remove the package entry from dpkg status file using
                    # exact match on the package name (without arch qualifier)
                    if [[ -f /var/lib/dpkg/status ]]; then
                        sudo cp /var/lib/dpkg/status /var/lib/dpkg/status.bak
                        sudo awk -v pkg="$pkg_base" '
                            BEGIN { skip=0 }
                            /^Package:/ { skip=($2 == pkg) }
                            /^$/ { if (skip) { skip=0; next } }
                            !skip { print }
                        ' /var/lib/dpkg/status.bak | sudo tee /var/lib/dpkg/status > /dev/null
                    fi
                fi

                packages_fixed=1
            fi
        fi
    done

    if [[ $packages_fixed -eq 1 ]]; then
        # Run apt-get install -f to resolve any remaining dependency issues
        # left over after purging broken packages
        sudo apt-get install -f -y 2>/dev/null || true

        # Verify apt-get works now
        local check_output
        check_output=$(sudo apt-get check 2>&1 || true)
        if echo "$check_output" | grep -qi "reinst-required\|needs to be reinstalled"; then
            log_error "apt-get is still blocked by broken packages after cleanup."
            log_error "apt-get check output:"
            log_error "$check_output"
            log_error "Try manually running: sudo dpkg --configure -a"
            exit 1
        fi
        log_info "Cleaned up broken package state. apt-get is working."
    fi
}

# Install required dependencies
install_dependencies() {
    log_info "Installing required dependencies..."
    
    sudo apt-get update
    
    # Detect CUPS status
    if command -v systemctl &>/dev/null && systemctl is-active cups &>/dev/null; then
        log_info "CUPS is already running on this system."
    fi
    
    # Resolve library package names that may differ across Debian/Raspbian versions
    # On trixie+, libcups2 -> libcups2t64, libcupsimage2 -> libcupsimage2t64
    log_info "Detecting correct package names for this system..."
    LIBCUPS=$(resolve_package "libcups2")
    LIBCUPSIMAGE=$(resolve_package "libcupsimage2")
    log_info "Resolved: libcups2 -> $LIBCUPS, libcupsimage2 -> $LIBCUPSIMAGE"
    
    # Build list of packages to install
    local packages=(
        cups
        cups-client
        cups-bsd
        "$LIBCUPS"
        "$LIBCUPSIMAGE"
        printer-driver-all
        ghostscript
        psutils
        a2ps
    )


    # Install CUPS and required tools
    sudo apt-get install -y "${packages[@]}"
    
    log_info "Dependencies installed successfully."
}

# IPP encryption mode helpers (see PLAN_ENCRYPTION_IPP.md).
# Modes: unencrypted (default) keeps DefaultEncryption IfRequested and does
# not manage certificates; self-signed installs a generated server.crt|key
# (SANs: DNS <short-hostname>.local + LAN IP) at the CUPS-determined live names
# <hostname>.crt/.key that this CUPS build (2.4.10+rpt, GnuTLS) actually
# serves, so IPPS works after one CA install per client.
# Proven on the Pi 2026-12-07: ServerCertificate/ServerKey are IGNORED here
# (cupsd.conf: deprecation warning; cups-files.conf: still serves
# <hostname>.crt) - only the <hostname>.crt/.key files matter.
# All cupsd.conf lines added by the installer are guarded by markers so
# re-running with the opposite --encryption flag only replaces the marked
# block; live cert files are tracked via .pre-brother backups (rollback).
IPP_MARK_BEGIN="# --- Brother IPP encryption ---"
IPP_MARK_END="# --- End Brother IPP encryption ---"

# parse_encryption_args: validate --encryption flag values.
# Usage: parse_encryption_args "$@" (or single mode string).
# Sets ENCRYPTION_MODE on success, returns 1 on invalid input.
parse_encryption_args() {
    local a
    for a in "$@"; do
        case "$a" in
            --encryption=unencrypted|unencrypted)
                ENCRYPTION_MODE="unencrypted"
                ;;
            --encryption=self-signed|self-signed)
                ENCRYPTION_MODE="self-signed"
                ;;
            --encryption=*)
                log_error "Invalid --encryption mode: '${a#--encryption=}'. Use unencrypted or self-signed."
                return 1
                ;;
            --encryption)
                # Space-separated form handled by top-level loop; bare flag
                # here means the value follows - accept silently.
                ;;
            --debug|--help|-h)
                ;;
        esac
    done
    if [[ "$ENCRYPTION_MODE" != "unencrypted" && "$ENCRYPTION_MODE" != "self-signed" ]]; then
        log_error "Invalid ENCRYPTION_MODE='$ENCRYPTION_MODE'. Use unencrypted or self-signed."
        return 1
    fi
    return 0
}

# _ipp_conf_path: echo effective cupsd.conf (test override via CUPSD_CONF).
_ipp_conf_path() {
    echo "${CUPSD_CONF:-/etc/cups/cupsd.conf}"
}

# _ipp_ssl_dir: echo effective CUPS ssl dir (test override via CUPS_SSL_DIR).
_ipp_ssl_dir() {
    echo "${CUPS_SSL_DIR:-/etc/cups/ssl}"
}

# _ipp_use_sudo: return 0 when path needs sudo (system path under /etc/).
_ipp_use_sudo() {
    case "$1" in
        /etc/*) return 0 ;;
        *) return 1 ;;
    esac
}

# _ipp_hostname_base: short hostname used by CUPS for its live cert files.
# Override with CUPS_HOST_CERT_NAME (tests). Fails (non-zero) when no
# hostname source yields a value - callers must handle it. No static
# fallback: the name always comes from the machine itself.
_ipp_hostname_base() {
    local base="${CUPS_HOST_CERT_NAME:-}"
    if [[ -z "$base" ]]; then
        base=$(hostname 2>/dev/null | cut -d. -f1 || true)
    fi
    if [[ -z "$base" ]]; then
        base=$(uname -n 2>/dev/null | cut -d. -f1 || true)
    fi
    if [[ -z "$base" && -r /etc/hostname ]]; then
        base=$(cut -d. -f1 /etc/hostname 2>/dev/null || true)
    fi
    base=$(printf '%s' "$base" | tr -d '[:space:]' || true)
    if [[ -z "$base" ]]; then
        return 1
    fi
    echo "$base"
}

# _ipp_lan_ip: first non-loopback IPv4 on this machine, or fail.
# Tries `hostname -I`, then `ip -4 addr show scope global`. Never returns
# a loopback address and never falls back to a static literal - when
# detection is impossible the caller must ask for ENCRYPTION_IP explicitly.
_ipp_lan_ip() {
    local cand f
    for cand in $(hostname -I 2>/dev/null || true); do
        case "$cand" in
            127.*|::*) continue ;;
        esac
        if [[ "$cand" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
            echo "$cand"
            return 0
        fi
    done
    if command -v ip &>/dev/null; then
        for f in $(ip -4 -o addr show scope global 2>/dev/null | grep -oE 'inet [0-9.]+' | awk '{print $2}' || true); do
            case "$f" in
                127.*) continue ;;
            esac
            if [[ "$f" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
                echo "$f"
                return 0
            fi
        done
    fi
    return 1
}

# _ipp_cert_host: DNS name for the cert CN/SAN. Honors ENCRYPTION_HOST when
# set; otherwise derives "<short-hostname>.local" from the machine itself.
# Fails when the hostname cannot be determined.
_ipp_cert_host() {
    if [[ -n "${ENCRYPTION_HOST:-}" ]]; then
        echo "$ENCRYPTION_HOST"
        return 0
    fi
    local base
    base=$(_ipp_hostname_base) || return 1
    echo "${base}.local"
}

# _ipp_fingerprint: print SHA256 fingerprint of a PEM cert (empty on failure).
_ipp_fingerprint() {
    openssl x509 -in "$1" -noout -fingerprint -sha256 2>/dev/null | sed 's/^.*=//'
}

# _ipp_cert_ip_san: print first IP Address from a cert's SAN (empty if none).
_ipp_cert_ip_san() {
    openssl x509 -in "$1" -noout -ext subjectAltName 2>/dev/null | grep -oE 'IP Address:[0-9.]+' | head -n 1 | cut -d: -f2
}

# _ipp_ensure_canonical_cert: generate server.crt/key if missing, regenerate
# on LAN-IP drift, warn when expiry is near. Args: cert key host lan_ip ssl_sudo
_ipp_ensure_canonical_cert() {
    local cert="$1" key="$2" host="$3" lan_ip="$4" ssl_sudo="$5"
    if [[ ! -f "$cert" || ! -f "$key" ]]; then
        if ! command -v openssl &>/dev/null; then
            log_error "openssl not found; cannot generate self-signed certificate."
            return 1
        fi
        log_info "Generating self-signed cert for $host ($lan_ip)..."
        if [[ -n "$ssl_sudo" ]]; then
            $ssl_sudo openssl req -x509 -nodes -days 825 -newkey rsa:2048 \
                -keyout "$key" -out "$cert" \
                -subj "/CN=$host" \
                -addext "subjectAltName=DNS:$host,IP:$lan_ip" 2>/dev/null
            $ssl_sudo chmod 640 "$key" "$cert" 2>/dev/null || true
            $ssl_sudo chgrp lp "$key" "$cert" 2>/dev/null || true
        else
            openssl req -x509 -nodes -days 825 -newkey rsa:2048 \
                -keyout "$key" -out "$cert" \
                -subj "/CN=$host" \
                -addext "subjectAltName=DNS:$host,IP:$lan_ip" 2>/dev/null
            chmod 640 "$key" "$cert" 2>/dev/null || true
        fi
        log_info "Self-signed certificate created: $cert"
    else
        local cert_ip
        cert_ip=$(_ipp_cert_ip_san "$cert" || true)
        if [[ -n "$lan_ip" && -n "$cert_ip" && "$cert_ip" != "$lan_ip" ]]; then
            log_warn "LAN IP drift: cert carries IP $cert_ip but LAN is $lan_ip; regenerating."
            if [[ -n "$ssl_sudo" ]]; then
                $ssl_sudo mv -f "$cert" "${cert}.prev" 2>/dev/null || true
                $ssl_sudo mv -f "$key" "${key}.prev" 2>/dev/null || true
            else
                mv -f "$cert" "${cert}.prev" 2>/dev/null || true
                mv -f "$key" "${key}.prev" 2>/dev/null || true
            fi
            _ipp_ensure_canonical_cert "$cert" "$key" "$host" "$lan_ip" "$ssl_sudo"
            return $?
        fi
        log_info "Reusing existing IPPS certificate: $cert"
    fi
    # Tighten permissions (system paths only; harmless no-op elsewhere).
    if [[ -n "$ssl_sudo" ]]; then
        $ssl_sudo chmod 640 "$key" "$cert" 2>/dev/null || true
        $ssl_sudo chgrp lp "$key" "$cert" 2>/dev/null || true
    fi
    # Warn well before expiry (825-day certs outlive attention spans).
    if ! openssl x509 -in "$cert" -noout -checkend $((90 * 86400)) 2>/dev/null; then
        log_warn "IPPS certificate expires within 90 days ($cert). Rotate: delete server.crt/key and re-run with --encryption=self-signed."
    fi
}

# _ipp_install_live_cert: publish the canonical cert at the CUPS-determined
# live names <hostname>.crt/.key that this CUPS build actually serves.
# Backs up foreign live files once (*.pre-brother) before replacing.
# Args: cert key live_cert live_key ssl_sudo
_ipp_install_live_cert() {
    local cert="$1" key="$2" live_cert="$3" live_key="$4" ssl_sudo="$5"
    if [[ "$live_cert" == "$cert" ]]; then
        return 0
    fi
    local can_fp cur_fp need_install=0
    can_fp=$(_ipp_fingerprint "$cert" || true)
    if [[ -f "$live_cert" && -f "$live_key" ]]; then
        cur_fp=$(_ipp_fingerprint "$live_cert" || true)
        if [[ "$cur_fp" != "$can_fp" ]]; then
            if [[ ! -f "${live_cert}.pre-brother" ]]; then
                log_info "Backing up pre-existing live cert to ${live_cert}.pre-brother"
                if [[ -n "$ssl_sudo" ]]; then
                    $ssl_sudo cp -n "$live_cert" "${live_cert}.pre-brother" 2>/dev/null || true
                    $ssl_sudo cp -n "$live_key" "${live_key}.pre-brother" 2>/dev/null || true
                else
                    cp -n "$live_cert" "${live_cert}.pre-brother" 2>/dev/null || true
                    cp -n "$live_key" "${live_key}.pre-brother" 2>/dev/null || true
                fi
            fi
            need_install=1
        fi
    else
        need_install=1
    fi
    if [[ "$need_install" == "1" ]]; then
        log_info "Installing Brother IPPS cert as live CUPS identity: $live_cert"
        if [[ -n "$ssl_sudo" ]]; then
            $ssl_sudo cp -f "$cert" "$live_cert"
            $ssl_sudo cp -f "$key" "$live_key"
            $ssl_sudo chmod 640 "$live_cert" "$live_key" 2>/dev/null || true
            $ssl_sudo chgrp lp "$live_cert" "$live_key" 2>/dev/null || true
        else
            cp -f "$cert" "$live_cert"
            cp -f "$key" "$live_key"
            chmod 640 "$live_cert" "$live_key" 2>/dev/null || true
        fi
    else
        log_info "Live CUPS cert already ours: $live_cert"
        if [[ -n "$ssl_sudo" ]]; then
            $ssl_sudo chmod 640 "$live_cert" "$live_key" 2>/dev/null || true
            $ssl_sudo chgrp lp "$live_cert" "$live_key" 2>/dev/null || true
        fi
    fi
}

# _ipp_restore_live_cert: rollback for --encryption=unencrypted. Restores
# .pre-brother backups when present; removes OUR live copies (fingerprints
# match canonical) so CUPS falls back to its default identity; never touches
# foreign files. Args: cert live_cert live_key ssl_sudo
_ipp_restore_live_cert() {
    local cert="$1" live_cert="$2" live_key="$3" ssl_sudo="$4"
    if [[ "$live_cert" == "$cert" ]]; then
        return 0
    fi
    if [[ -f "${live_cert}.pre-brother" ]]; then
        log_info "Rollback: restoring pre-Brother live cert from ${live_cert}.pre-brother"
        if [[ -n "$ssl_sudo" ]]; then
            $ssl_sudo mv -f "${live_cert}.pre-brother" "$live_cert"
            $ssl_sudo mv -f "${live_key}.pre-brother" "$live_key" 2>/dev/null || true
        else
            mv -f "${live_cert}.pre-brother" "$live_cert"
            mv -f "${live_key}.pre-brother" "$live_key" 2>/dev/null || true
        fi
        return 0
    fi
    local can_fp cur_fp
    can_fp=$(_ipp_fingerprint "$cert" || true)
    if [[ -f "$live_cert" ]]; then
        cur_fp=$(_ipp_fingerprint "$live_cert" || true)
    else
        cur_fp=""
    fi
    if [[ -n "$cur_fp" && -n "$can_fp" && "$cur_fp" == "$can_fp" ]]; then
        log_info "Rollback: removing our live cert copies ($live_cert); CUPS falls back to its default identity."
        if [[ -n "$ssl_sudo" ]]; then
            $ssl_sudo rm -f "$live_cert" "$live_key"
        else
            rm -f "$live_cert" "$live_key"
        fi
    elif [[ -f "$live_cert" ]]; then
        log_info "Live cert files are foreign and unbacked-up; leaving untouched: $live_cert"
    fi
}

# _ipp_verify_served_cert: compare the cert CUPS actually serves on
# localhost:631 against the expected live file. The tripwire for the
# "cupsd ignores ServerCertificate" class of bug. Returns 0 on match.
_ipp_verify_served_cert() {
    local live_cert="$1"
    local want_fp got_fp
    want_fp=$(_ipp_fingerprint "$live_cert" || true)
    if [[ -z "$want_fp" ]]; then
        log_warn "Cannot read live cert for served-identity check: $live_cert"
        return 1
    fi
    got_fp=$(echo | openssl s_client -connect localhost:631 2>/dev/null | openssl x509 -noout -fingerprint -sha256 2>/dev/null | sed 's/^.*=//' || true)
    if [[ -z "$got_fp" ]]; then
        log_warn "Could not fetch served TLS cert from localhost:631 for identity check."
        return 1
    fi
    if [[ "$got_fp" == "$want_fp" ]]; then
        log_info "Served-identity check passed: cupsd serves $live_cert."
        return 0
    fi
    log_warn "Served-identity MISMATCH: cupsd serves [$got_fp] but live file is [$want_fp] ($live_cert)."
    log_warn "This CUPS build selects certs by <hostname>.crt filename; check /etc/cups/ssl/ contents."
    return 1
}

# ensure_ipp_encryption_mode: idempotent IPP/IPPS configuration.
# Reads ENCRYPTION_MODE (unencrypted|self-signed). Uses CUPSD_CONF,
# CUPS_SSL_DIR, ENCRYPTION_IP, ENCRYPTION_HOST, CUPS_HOST_CERT_NAME overrides
# when set (tests). On this CUPS build the live TLS identity is the file
# /etc/cups/ssl/<hostname>.crt/.key - ServerCertificate/ServerKey directives
# are ignored, so self-signed mode installs our cert at those live names.
ensure_ipp_encryption_mode() {
    local mode="${ENCRYPTION_MODE:-unencrypted}"
    local conf ssl_dir cert key host lan_ip live_base live_cert live_key
    conf=$(_ipp_conf_path)
    ssl_dir=$(_ipp_ssl_dir)
    cert="$ssl_dir/server.crt"
    key="$ssl_dir/server.key"
    live_base=$(_ipp_hostname_base) || {
        log_error "Cannot determine short hostname (hostname/uname -n/ENCRYPTION_HOST all empty). Set CUPS_HOST_CERT_NAME or ENCRYPTION_HOST explicitly."
        return 1
    }
    live_cert="$ssl_dir/${live_base}.crt"
    live_key="$ssl_dir/${live_base}.key"
    host=$(_ipp_cert_host) || {
        log_error "Cannot determine cert hostname. Set ENCRYPTION_HOST explicitly (e.g. ENCRYPTION_HOST=printer.local)."
        return 1
    }
    lan_ip="${ENCRYPTION_IP:-}"
    if [[ -z "$lan_ip" ]]; then
        lan_ip=$(_ipp_lan_ip || true)
    fi
    if [[ -z "$lan_ip" ]]; then
        log_error "Cannot auto-detect LAN IPv4 (no non-loopback address from hostname -I / ip addr). Set ENCRYPTION_IP explicitly to this Pi's LAN address."
        return 1
    fi

    case "$mode" in
        unencrypted|self-signed) ;;
        *)
            log_error "Invalid ENCRYPTION_MODE='$mode'. Use unencrypted or self-signed."
            return 1
            ;;
    esac

    local use_sudo=""
    if _ipp_use_sudo "$conf"; then
        use_sudo="sudo"
    fi
    local ssl_sudo=""
    if _ipp_use_sudo "$ssl_dir"; then
        ssl_sudo="sudo"
    fi

    if [[ ! -f "$conf" ]]; then
        log_warn "cupsd.conf not found at $conf; creating minimal config for IPP encryption."
        if [[ -n "$use_sudo" ]]; then
            echo "# CUPS scheduler configuration (created by Brother installer)" | $use_sudo tee "$conf" > /dev/null
        else
            echo "# CUPS scheduler configuration (created by Brother installer)" > "$conf"
        fi
    fi

    if [[ -n "$use_sudo" ]]; then
        $use_sudo cp -n "$conf" "${conf}.bak-ipp" 2>/dev/null || true
    else
        [[ -f "${conf}.bak-ipp" ]] || cp -n "$conf" "${conf}.bak-ipp" 2>/dev/null || true
    fi

    if [[ "$mode" == "self-signed" ]]; then
        log_info "Setting up self-signed IPPS certificate (mode: self-signed)..."
        if [[ -n "$ssl_sudo" ]]; then
            $ssl_sudo mkdir -p "$ssl_dir" 2>/dev/null || true
        else
            mkdir -p "$ssl_dir" 2>/dev/null || true
        fi
        _ipp_ensure_canonical_cert "$cert" "$key" "$host" "$lan_ip" "$ssl_sudo" || return 1
        _ipp_install_live_cert "$cert" "$key" "$live_cert" "$live_key" "$ssl_sudo"
        _ipp_write_block "$conf" "$mode" "$use_sudo"
        if [[ -n "$use_sudo" ]] && $use_sudo grep -q '^ServerCertificate' /etc/cups/cups-files.conf 2>/dev/null; then
            log_warn "cups-files.conf contains ServerCertificate lines; this CUPS build serves <hostname>.crt regardless - check its contents."
        fi
        log_info "IPPS enabled via live cert $live_cert: clients that trust the CA get zero prompts; others fall back to IPP."
    else
        log_info "Using documented-unencrypted IPP mode (DefaultEncryption IfRequested)."
        log_debug "Clients that never saw a trusted IPPS cert fall back to plain IPP (see PLAN_ENCRYPTION_IPP.md)."
        _ipp_restore_live_cert "$cert" "$live_cert" "$live_key" "$ssl_sudo"
        _ipp_write_block "$conf" "$mode" "$use_sudo"
        log_info "IPP encryption mode: unencrypted (expect the one-time 'allow unencrypted' prompt per phone, see README)."
    fi

    # Validate + reload when touching the live system config.
    if [[ -n "$use_sudo" ]]; then
        if command -v cupsd &>/dev/null; then
            if $use_sudo cupsd -t 2>/dev/null; then
                log_info "cupsd -t: configuration syntax OK."
            else
                log_warn "cupsd -t reported a problem; check $conf."
            fi
        fi
        if command -v systemctl &>/dev/null; then
            $use_sudo systemctl restart cups 2>/dev/null || log_warn "Could not restart CUPS; run: sudo systemctl restart cups"
            sleep 1
        fi
        if [[ "$mode" == "self-signed" ]]; then
            _ipp_verify_served_cert "$live_cert" || log_warn "Served-identity check failed (see above); TLS still works but clients may see the wrong identity."
        fi
    fi
}

# _ipp_write_block: replace or append the marked encryption block.
# The block carries ONLY DefaultEncryption: on this CUPS build
# ServerCertificate/ServerKey directives are ignored (the live identity is
# the file /etc/cups/ssl/<hostname>.crt/.key), and writing them only emits
# deprecation warnings. Old blocks containing those lines are replaced
# wholesale on rewrite, which also migrates 1st-generation installs.
# Args: conf mode use_sudo
_ipp_write_block() {
    local conf="$1" mode="$2" use_sudo="$3"
    local tmp block_tmp
    tmp=$(mktemp)
    block_tmp=$(mktemp)
    if [[ -n "$use_sudo" ]]; then
        $use_sudo cat "$conf" > "$tmp" 2>/dev/null || cat "$conf" > "$tmp" || true
    else
        cat "$conf" > "$tmp" || true
    fi
    {
        echo "$IPP_MARK_BEGIN"
        echo "DefaultEncryption IfRequested"
        if [[ "$mode" == "self-signed" ]]; then
            echo "# Live TLS identity: /etc/cups/ssl/<hostname>.crt/.key"
            echo "# (this CUPS build serves those files; ServerCertificate is ignored)"
        else
            echo "# Plain-IPP fallback mode: clients without the CA use unencrypted IPP."
        fi
        echo "$IPP_MARK_END"
    } > "$block_tmp"

    if grep -qF "$IPP_MARK_BEGIN" "$tmp"; then
        # Replace existing marked block (rollback-safe: only our lines).
        awk -v begin="$IPP_MARK_BEGIN" -v end="$IPP_MARK_END" -v block="$block_tmp" '
            $0 == begin { inblock=1; while ((getline line < block) > 0) print line; next }
            $0 == end { inblock=0; next }
            !inblock { print }
        ' "$tmp" > "${tmp}.new" && mv "${tmp}.new" "$tmp"
    else
        # Normalize any pre-existing DefaultEncryption outside our block so
        # the effective value is IfRequested, then append our marked block.
        # (ServerCertificate/ServerKey lines are deliberately never written:
        # this CUPS build ignores them. A 1st-generation marker block that
        # still carries them is replaced wholesale by the branch above.)
        if grep -q '^DefaultEncryption' "$tmp"; then
            sed -i 's/^DefaultEncryption .*/DefaultEncryption IfRequested/' "$tmp"
        fi
        cat "$block_tmp" >> "$tmp"
        # $tmp without trailing newline handling: ensure file ends with newline
        tail -c1 "$tmp" | read -r _ || echo "" >> "$tmp"
    fi

    if [[ -n "$use_sudo" ]]; then
        $use_sudo cp "$tmp" "$conf"
    else
        cp "$tmp" "$conf"
    fi
    rm -f "$tmp" "$block_tmp" "${tmp}.new"
}

# verify_ipp_encryption: check IPP (and IPPS in self-signed mode) responds.
# Uses ipptool when available; never fails the install on missing ipptool.
verify_ipp_encryption() {
    local mode="${ENCRYPTION_MODE:-unencrypted}"
    local printer="${PRINTER_NAME:-Brother_DCP_130C}"
    local testfile="/usr/share/cups/ipptool/get-printer-attributes.test"
    if ! command -v ipptool &>/dev/null; then
        log_warn "ipptool not found; skipping IPP verification (install cups-tests to enable)."
        return 0
    fi
    if [[ ! -f "$testfile" ]]; then
        testfile=$(find /usr/share/cups /usr/share/doc -name 'get-printer-attributes.test' 2>/dev/null | head -n 1)
    fi
    if [[ -z "${testfile:-}" || ! -f "$testfile" ]]; then
        log_warn "ipptool test file not found; skipping IPP verification."
        return 0
    fi
    log_info "Verifying IPP: ipptool ipp://localhost:631/printers/$printer ..."
    if ipptool -v "ipp://localhost:631/printers/$printer" "$testfile" 2>&1 | grep -q "successful-ok"; then
        log_info "IPP verification passed (successful-ok)."
    else
        log_warn "IPP verification did not return successful-ok; check CUPS and queue $printer."
    fi
    if [[ "$mode" == "self-signed" ]]; then
        log_info "Verifying IPPS: ipptool ipps://localhost:631/printers/$printer ..."
        if ipptool -X -v "ipps://localhost:631/printers/$printer" "$testfile" 2>&1 | grep -q "successful-ok"; then
            log_info "IPPS verification passed (successful-ok)."
        else
            log_warn "IPPS verification failed; did you trust the CA on the client?"
        fi
        # Tripwire: confirm cupsd serves OUR live file, not a stale identity.
        local _trip_base
        if _trip_base=$(_ipp_hostname_base 2>/dev/null); then
            _ipp_verify_served_cert "$(_ipp_ssl_dir)/${_trip_base}.crt" || true
        else
            log_warn "Served-identity check skipped: hostname undetermined."
        fi
    fi
}

# _ipp_build_cert_webroot: build the static CA landing page.
# Pure file operations (testable): copies the live cert, writes url.txt,
# index.html (Polish) and qr.png (when qrencode is available).
# Args: webroot live_cert lan_ip
_ipp_build_cert_webroot() {
    local webroot="$1" live_cert="$2" lan_ip="$3"
    local pagedir="$webroot/printercert"
    local page_url="http://$lan_ip/printercert/"
    local fp printer_host today
    mkdir -p "$pagedir" 2>/dev/null || return 1
    if [[ ! -f "$live_cert" ]]; then
        log_warn "Live cert not found ($live_cert); landing page skipped."
        return 1
    fi
    cp -f "$live_cert" "$pagedir/server.crt" 2>/dev/null || return 1
    chmod 644 "$pagedir/server.crt" 2>/dev/null || true
    echo -n "$page_url" > "$pagedir/url.txt" 2>/dev/null || true
    fp=$(_ipp_fingerprint "$live_cert" || true)
    printer_host=$(_ipp_hostname_base) || printer_host="$(hostname 2>/dev/null || echo printer)"
    today=$(date +%Y-%m-%d 2>/dev/null || echo "")
    cat > "$pagedir/index.html" << PAGE
<!DOCTYPE html>
<html lang="pl">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Certyfikat drukarki Brother DCP-130C</title>
<style>body{font-family:sans-serif;max-width:40em;margin:1em auto;padding:0 1em;line-height:1.5} .btn{display:inline-block;background:#1a73e8;color:#fff !important;padding:.8em 1.4em;border-radius:.5em;text-decoration:none;font-size:1.2em} code{background:#eee;padding:.2em .4em;word-break:break-all} img{border:1px solid #ccc}</style>
</head>
<body>
<h1>Certyfikat drukarki Brother DCP-130C</h1>
<p>Zeskanowano kod QR drukarki. <b>Zainstaluj certyfikat raz</b> — potem każde drukowanie działa bez żadnych pytań i potwierdzeń.</p>
<p><a class="btn" href="server.crt" download="printer-server.crt">Zainstaluj certyfikat drukarki</a></p>
<h2>Android</h2>
<ol>
<li>Pobierz certyfikat przyciskiem powyżej.</li>
<li>Otwórz <b>Ustawienia → Zabezpieczenia i prywatność → Więcej ustawień zabezpieczeń → Instaluj certyfikaty → Certyfikat CA</b> (nazwy pozycji mogą się nieznacznie różnić w zależności od telefonu).</li>
<li>Wybierz pobrany plik i potwierdź. Ostrzeżenie o monitorowaniu sieci oznacza, że ten certyfikat będzie potwierdzał tożsamość drukarki w Twojej sieci — dokładnie o to chodzi.</li>
</ol>
<h2>iPhone / iPad</h2>
<ol>
<li>Pobierz certyfikat, otwórz go i zainstaluj profil.</li>
<li>Włącz pełne zaufanie: <b>Ustawienia → Ogólne → To urządzenie → Ustawienia zaufania certyfikatów</b>.</li>
</ol>
<h2>Sprawdź odcisk (zabezpieczenie przed podmianą naklejki)</h2>
<p>Po instalacji porównaj odcisk palca certyfikatu z poniższym:</p>
<p><code>SHA-256: $fp</code></p>
<p>Musi być identyczny. W razie wątpliwości rozstrzyga odcisk wydrukowany przez instalator na Raspberry Pi.</p>
<h2>Drukarka</h2>
<ul>
<li>Nazwa w sieci: <b>$printer_host</b>, kolejka: <b>$PRINTER_NAME</b>, adres: <b>$lan_ip</b> (strona wygenerowana $today).</li>
<li>Drukarka pojawia się sama w oknie drukowania (wykrywanie sieciowe) — nic więcej nie trzeba konfigurować.</li>
</ul>
<p><img src="qr.png" alt="Kod QR do tej strony" width="200"></p>
</body>
</html>
PAGE
    chmod 644 "$pagedir/index.html" "$pagedir/url.txt" 2>/dev/null || true
    if command -v qrencode &>/dev/null; then
        # -s 10 -m 4: ~330px, scannable even after B&W inkjet dither, still small.
        qrencode -o "$pagedir/qr.png" -s 10 -m 4 "$page_url" 2>/dev/null || log_warn "qrencode failed; QR code not generated."
        chmod 644 "$pagedir/qr.png" 2>/dev/null || true
    else
        log_warn "qrencode not found; landing page works but qr.png was not generated."
    fi
    log_info "Certificate landing page ready: $page_url (fingerprint ${fp:-unknown})."
}

# setup_cert_landing_page: serve the CA + Polish onboarding page on port 80.
# Tiny static endpoint: python3 http.server as nobody (CAP_NET_BIND_SERVICE),
# webroot holds only printercert/{index.html,server.crt,qr.png,url.txt}.
# The QR sticker on the printer encodes http://<lan-ip>/printercert/.
setup_cert_landing_page() {
    local webroot="${CERT_WEBROOT:-/usr/local/share/brother-printer-cert}"
    local unitdir="${CERT_SYSTEMD_DIR:-/etc/systemd/system}"
    local unit="$unitdir/brother-printer-cert.service"
    local lan_ip="${ENCRYPTION_IP:-}"
    if [[ -z "$lan_ip" ]]; then
        lan_ip=$(_ipp_lan_ip || true)
    fi
    if [[ -z "$lan_ip" ]]; then
        log_warn "Cannot auto-detect LAN IPv4; landing page skipped. Set ENCRYPTION_IP explicitly to this Pi's LAN address."
        return 1
    fi
    log_info "Setting up certificate landing page at http://$lan_ip/printercert/ ..."
    local use_sudo=""
    if [[ "$webroot" == "/usr/local/share/brother-printer-cert" && "$unitdir" == "/etc/systemd/system" ]]; then
        use_sudo="sudo"
    fi
    if [[ -n "$use_sudo" ]]; then
        if ! command -v qrencode &>/dev/null; then
            log_info "Installing qrencode for QR code generation..."
            sudo apt-get install -y qrencode 2>&1 | tail -2 || log_warn "Could not install qrencode; continuing without QR image."
        fi
        $use_sudo mkdir -p "$webroot" 2>/dev/null || true
        $use_sudo chmod 755 "$webroot" 2>/dev/null || true
    else
        mkdir -p "$webroot" 2>/dev/null || true
    fi
    # Build the page (runs as root on the Pi, so live-cert reads never fail
    # on permissions; world-readable webroot by design - cert is public).
    local live_cert live_base
    live_base=$(_ipp_hostname_base) || {
        log_warn "Cannot determine hostname; landing page skipped. Set CUPS_HOST_CERT_NAME or ENCRYPTION_HOST explicitly."
        return 1
    }
    live_cert="$(_ipp_ssl_dir)/${live_base}.crt"
    if ! _ipp_build_cert_webroot "$webroot" "$live_cert" "$lan_ip"; then
        log_warn "Landing page build failed; skipping cert endpoint."
        return 1
    fi
    if [[ -n "$use_sudo" ]]; then
        $use_sudo tee "$unit" > /dev/null << UNIT
[Unit]
Description=Brother DCP-130C printer certificate landing page (port 80)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=nobody
AmbientCapabilities=CAP_NET_BIND_SERVICE
CapabilityBoundingSet=CAP_NET_BIND_SERVICE
NoNewPrivileges=true
ExecStart=/usr/bin/python3 -m http.server 80 --directory $webroot
Restart=on-failure

[Install]
WantedBy=multi-user.target
UNIT
        $use_sudo systemctl daemon-reload 2>/dev/null || true
        $use_sudo systemctl enable --now brother-printer-cert 2>/dev/null \
            || log_warn "Could not start brother-printer-cert; run: sudo systemctl enable --now brother-printer-cert"
    else
        log_info "(test mode) unit file skipped; page built at $webroot/printercert/"
    fi
}

# Enable and start CUPS service
setup_cups_service() {
    log_info "Setting up CUPS service..."
    
    sudo systemctl enable cups
    sudo systemctl start cups
    
    # Add user to lpadmin group if not already
    if ! groups "$USER" | grep -q lpadmin; then
        sudo usermod -a -G lpadmin "$USER"
        log_info "Added $USER to lpadmin group. You may need to log out and back in for this to take effect."
    fi

    if [[ "$PRINTER_SHARED" == true ]]; then
        log_info "Configuring CUPS for network printer sharing..."

        # Allow CUPS to listen on all network interfaces (not just localhost)
        local cupsd_conf="/etc/cups/cupsd.conf"
        if [[ -f "$cupsd_conf" ]]; then
            # Back up the original configuration
            sudo cp "$cupsd_conf" "${cupsd_conf}.bak"

            # Replace "Listen localhost:631" with "Port 631" so CUPS listens on all interfaces
            if grep -q '^Listen localhost:631' "$cupsd_conf"; then
                sudo sed -i 's/^Listen localhost:631/Port 631/' "$cupsd_conf"
            elif ! grep -q '^Port 631' "$cupsd_conf"; then
                echo 'Port 631' | sudo tee -a "$cupsd_conf" > /dev/null
            fi

            # Accept requests using any hostname. Android's print service
            # connects via the mDNS-discovered hostname which may not match
            # CUPS' ServerName, causing a "printing service is not enabled"
            # error on the client even though the job prints.
            if ! grep -q '^ServerAlias' "$cupsd_conf"; then
                sudo sed -i '/^Port 631/a ServerAlias *' "$cupsd_conf" 2>/dev/null \
                    || echo 'ServerAlias *' | sudo tee -a "$cupsd_conf" > /dev/null
            fi

            # IPP encryption mode (see PLAN_ENCRYPTION_IPP.md). Runs right
            # after the ServerAlias block so TLS/DefaultEncryption is in place
            # before the final CUPS restart at the end of this function.
            # Uses CUPSD_CONF override when set (tests); defaults to the live
            # $cupsd_conf otherwise.
            CUPSD_CONF="${CUPSD_CONF:-$cupsd_conf}" ensure_ipp_encryption_mode

            # Enable sharing in cupsd.conf
            if grep -q '^Browsing' "$cupsd_conf"; then
                sudo sed -i 's/^Browsing .*/Browsing On/' "$cupsd_conf"
            else
                echo 'Browsing On' | sudo tee -a "$cupsd_conf" > /dev/null
            fi

            # Advertise shared printers via DNS-SD (mDNS) so they are
            # discoverable by Android, iOS, macOS and other devices that
            # use mDNS-based printer discovery.
            if grep -q '^BrowseLocalProtocols' "$cupsd_conf"; then
                sudo sed -i 's/^BrowseLocalProtocols .*/BrowseLocalProtocols dnssd/' "$cupsd_conf"
            else
                echo 'BrowseLocalProtocols dnssd' | sudo tee -a "$cupsd_conf" > /dev/null
            fi

            # Allow remote access to the printer in the <Location /> block
            # Add "Allow @LOCAL" if not already present so LAN clients can print
            if ! grep -q 'Allow @LOCAL' "$cupsd_conf"; then
                sudo sed -i '/<Location \/>/,/<\/Location>/ {
                    /Order allow,deny/a\  Allow @LOCAL
                }' "$cupsd_conf"
            fi

            # Allow remote access to /printers as well
            if grep -q '<Location /printers>' "$cupsd_conf"; then
                if ! sudo sed -n '/<Location \/printers>/,/<\/Location>/p' "$cupsd_conf" | grep -q 'Allow @LOCAL'; then
                    sudo sed -i '/<Location \/printers>/,/<\/Location>/ {
                        /Order allow,deny/a\  Allow @LOCAL
                    }' "$cupsd_conf"
                fi
            fi

        fi

        # Install and enable Avahi for mDNS/Bonjour printer discovery on LAN
        if ! dpkg -s avahi-daemon &>/dev/null; then
            log_info "Installing Avahi daemon for network printer discovery..."
            sudo apt-get install -y avahi-daemon 2>&1 | tail -3
        fi
        sudo systemctl enable avahi-daemon || log_warn "Failed to enable avahi-daemon"
        sudo systemctl start avahi-daemon || log_warn "Failed to start avahi-daemon"

        # Restart CUPS to apply configuration changes
        log_info "Restarting CUPS to apply sharing configuration..."
        sudo systemctl restart cups
    fi

    # Ensure IPP encryption mode even for local-only installs (no sharing).
    # When sharing was enabled the mode was already applied after the
    # ServerAlias block above; this second call is a no-op in that case
    # (idempotent) and ensures local-only queues still get
    # DefaultEncryption IfRequested.
    if [[ "${PRINTER_SHARED:-false}" != true ]]; then
        ensure_ipp_encryption_mode
    fi
    
    log_info "CUPS service is running."
}

# Create temporary directory
create_temp_dir() {
    log_info "Creating temporary directory..."
    mkdir -p "$TMP_DIR"
    cd "$TMP_DIR"
    log_info "Working directory: $TMP_DIR"
}

# Try downloading a file from multiple URLs until one succeeds.
# Usage: try_download output_file url1 url2 url3 ...
# Returns 0 on success, 1 if all URLs fail.
try_download() {
    local output_file="$1"
    shift
    local urls=("$@")
    
    for url in "${urls[@]}"; do
        if wget -q --timeout=30 --tries=2 -O "$output_file" "$url" 2>/dev/null; then
            # Verify we got an actual file (not an HTML error page)
            if [[ -s "$output_file" ]] && file "$output_file" | grep -qi "debian\|archive\|data"; then
                log_info "Downloaded successfully from: $url"
                return 0
            fi
            rm -f "$output_file"
        fi
    done
    
    return 1
}

# Download printer drivers
download_drivers() {
    log_info "Downloading Brother DCP-130C printer drivers..."
    
    # Download LPR driver
    log_info "Downloading LPR driver (${DRIVER_LPR_FILE})..."
    if ! try_download dcp130clpr.deb "${DRIVER_LPR_URLS[@]}"; then
        log_error "Failed to download LPR driver from all sources."
        log_error "URLs tried:"
        for url in "${DRIVER_LPR_URLS[@]}"; do
            log_error "  - $url"
        done
        log_error "Please download ${DRIVER_LPR_FILE} manually and place it in ${TMP_DIR}/"
        exit 1
    fi
    
    # Download CUPS wrapper driver
    log_info "Downloading CUPS wrapper driver (${DRIVER_CUPS_FILE})..."
    if ! try_download dcp130ccupswrapper.deb "${DRIVER_CUPS_URLS[@]}"; then
        log_error "Failed to download CUPS wrapper driver from all sources."
        log_error "URLs tried:"
        for url in "${DRIVER_CUPS_URLS[@]}"; do
            log_error "  - $url"
        done
        log_error "Please download ${DRIVER_CUPS_FILE} manually and place it in ${TMP_DIR}/"
        exit 1
    fi
    
    log_info "Drivers downloaded successfully."
}

# Extract and modify drivers for ARM architecture
extract_and_modify_drivers() {
    log_info "Extracting and preparing drivers for ARM architecture..."
    
    # Create working directories
    mkdir -p lpr_extract cups_extract
    
    # Extract LPR driver
    log_info "Extracting LPR driver..."
    dpkg-deb -x dcp130clpr.deb lpr_extract/
    dpkg-deb -e dcp130clpr.deb lpr_extract/DEBIAN
    
    # Extract CUPS wrapper driver
    log_info "Extracting CUPS wrapper driver..."
    dpkg-deb -x dcp130ccupswrapper.deb cups_extract/
    dpkg-deb -e dcp130ccupswrapper.deb cups_extract/DEBIAN
    
    # Modify control files to remove architecture restrictions
    sed -i 's/Architecture: .*/Architecture: all/' lpr_extract/DEBIAN/control
    sed -i 's/Architecture: .*/Architecture: all/' cups_extract/DEBIAN/control
    
    # Remove the placeholder CONFLICT_PACKAGE from CUPS wrapper control
    sed -i '/^Conflicts: CONFLICT_PACKAGE$/d' cups_extract/DEBIAN/control
    
    # Fix maintainer scripts that reference /etc/init.d/lpd which doesn't
    # exist on modern systems and causes "Permission denied" errors.
    # Replace calls to /etc/init.d/lpd with a harmless no-op.
    # Also comment out lpadmin calls in the cupswrapper postinst/prerm to
    # prevent the package from auto-creating/removing a "DCP130C" printer
    # during dpkg install — we handle printer setup in configure_printer().
    for script_dir in lpr_extract/DEBIAN cups_extract/DEBIAN; do
        for script in preinst postinst prerm postrm; do
            if [[ -f "$script_dir/$script" ]]; then
                if grep -q '/etc/init.d/lpd' "$script_dir/$script"; then
                    sed -i 's|/etc/init.d/lpd|/bin/true|g' "$script_dir/$script"
                fi
                if [[ "$script_dir" == "cups_extract/DEBIAN" ]]; then
                    patch_lpadmin_calls "$script_dir/$script"
                fi
                # Ensure script is executable
                chmod 755 "$script_dir/$script"
            fi
        done
    done

    # Also patch the cupswrapper script that gets installed to
    # /usr/local/Brother/Printer/dcp130c/cupswrapper/cupswrapperdcp130c
    # This script is called from the CUPS wrapper postinst and itself
    # references /etc/init.d/lpd. Without patching it, the filter
    # pipeline setup may fail silently.
    # Additionally, the cupswrapper script calls lpadmin to auto-create a
    # printer named "DCP130C". We patch those calls out so only our own
    # configure_printer() creates the printer with the correct name and URI,
    # preventing duplicate printers from appearing in CUPS.
    local wrapper_script
    wrapper_script=$(find cups_extract/ -name 'cupswrapper*dcp130c*' -type f 2>/dev/null | head -n 1)
    if [[ -n "$wrapper_script" ]]; then
        if grep -qF '/etc/init.d/lpd' "$wrapper_script"; then
            sed -i 's|/etc/init.d/lpd|/bin/true|g' "$wrapper_script"
        fi
        if grep -q 'lpadmin' "$wrapper_script"; then
            patch_lpadmin_calls "$wrapper_script"
        fi
        chmod 755 "$wrapper_script"
    fi
    
    
    log_info "Drivers prepared for ARM installation."
}

# Repackage drivers
repackage_drivers() {
    log_info "Repackaging drivers for ARM architecture..."
    
    # Repackage LPR driver
    dpkg-deb -b lpr_extract dcp130clpr_arm.deb
    
    # Repackage CUPS wrapper driver
    dpkg-deb -b cups_extract dcp130ccupswrapper_arm.deb
    
    log_info "Drivers repackaged successfully."
}

# Remove any duplicate Brother DCP-130C printers from CUPS.
# The cupswrapper postinst and the cupswrapper script itself call lpadmin
# to create a printer (typically named "DCP130C") every time the package
# is installed. This conflicts with our canonical printer name
# ($PRINTER_NAME = "Brother_DCP_130C"). This function detects ALL
# DCP-130C printers and removes any that are not $PRINTER_NAME, so only
# one properly-configured printer remains.
remove_duplicate_printers() {

    # List all CUPS printer names
    local all_printers
    all_printers=$(lpstat -e 2>/dev/null || true)

    # Known auto-created names from Brother's cupswrapper scripts,
    # plus common variations from manual/repeated installs.
    local known_variants=("DCP130C" "dcp130c" "DCP-130C" "Brother-DCP-130C")
    local removed=0

    # Helper: fully remove a printer queue AND its leftover PPD/config
    # files so CUPS does not re-create it on restart.
    _remove_printer() {
        local p="$1"
        sudo lpadmin -x "$p" 2>/dev/null || true
        # Remove leftover PPD and config that would cause CUPS to
        # resurrect the queue on next restart.
        sudo rm -f "/etc/cups/ppd/${p}.ppd" 2>/dev/null || true
        sudo rm -f "/etc/cups/ppd/${p}.ppd.O" 2>/dev/null || true
    }

    # First check known name variants
    for variant in "${known_variants[@]}"; do
        if [[ "$variant" == "$PRINTER_NAME" ]]; then
            continue  # don't remove our own printer
        fi
        if lpstat -p "$variant" &>/dev/null; then
            log_info "Removing duplicate printer '$variant' (auto-created by cupswrapper; we use '$PRINTER_NAME' instead)"
            _remove_printer "$variant"
            removed=$((removed + 1))
        fi
    done

    # Also scan for any other DCP-130C / dcp130c printers we might have missed
    if [[ -n "$all_printers" ]]; then
        while IFS= read -r printer; do
            # Skip our canonical printer name
            [[ "$printer" == "$PRINTER_NAME" ]] && continue
            # Match any DCP-130C/dcp130c name variant (case-insensitive)
            if echo "$printer" | grep -qi "dcp[-_.]130c\|dcp130c"; then
                log_info "Removing duplicate printer '$printer' (matches DCP-130C pattern)"
                _remove_printer "$printer"
                removed=$((removed + 1))
            fi
        done <<< "$all_printers"
    fi

    # Also clean up orphan PPD files for known duplicate names even if
    # the queue is already gone (prevents CUPS from re-creating them).
    local ppd
    for ppd in /etc/cups/ppd/*; do
        [[ -f "$ppd" ]] || continue
        local ppd_base
        ppd_base=$(basename "$ppd" | sed 's/\.ppd\.O$//;s/\.ppd$//')
        # Skip our canonical printer
        [[ "$ppd_base" == "$PRINTER_NAME" ]] && continue
        # Remove any PPD matching DCP-130C variants (case-insensitive)
        if echo "$ppd_base" | grep -qi "dcp[-_.]130c\|dcp130c"; then
            sudo rm -f "$ppd"
        fi
    done

    if [[ $removed -gt 0 ]]; then
        log_info "Removed $removed duplicate DCP-130C printer(s)."
    fi
}

# Install drivers
install_drivers() {
    log_info "Installing printer drivers..."
    
    # Clean up any broken dpkg state from previous failed installs
    if dpkg -s dcp130clpr &>/dev/null && dpkg -s dcp130clpr 2>/dev/null | grep -q "needs to be reinstalled\|half-installed\|half-configured"; then
        log_warn "Cleaning up broken dcp130clpr package state from previous install..."
        sudo dpkg --remove --force-remove-reinstreq dcp130clpr 2>/dev/null || true
    fi
    if dpkg -s dcp130ccupswrapper &>/dev/null && dpkg -s dcp130ccupswrapper 2>/dev/null | grep -q "needs to be reinstalled\|half-installed\|half-configured"; then
        log_warn "Cleaning up broken dcp130ccupswrapper package state from previous install..."
        sudo dpkg --remove --force-remove-reinstreq dcp130ccupswrapper 2>/dev/null || true
    fi
    
    # Install LPR driver
    log_info "Installing LPR driver..."
    if ! sudo dpkg -i --force-all dcp130clpr_arm.deb; then
        log_warn "LPR driver installation reported errors, attempting to fix dependencies..."
    fi
    
    # Install CUPS wrapper driver
    log_info "Installing CUPS wrapper driver..."
    if ! sudo dpkg -i --force-all dcp130ccupswrapper_arm.deb; then
        log_warn "CUPS wrapper driver installation reported errors, attempting to fix dependencies..."
    fi

    # Debug: show what printers dpkg postinst created
    
    # Fix any dependency issues
    sudo apt-get install -f -y || true

    # Patch the installed cupswrapper script if it still has /etc/init.d/lpd references
    # or lpadmin calls that would create a duplicate printer.
    local installed_wrapper="/usr/local/Brother/Printer/dcp130c/cupswrapper/cupswrapperdcp130c"
    if [[ -f "$installed_wrapper" ]]; then
        if grep -qF '/etc/init.d/lpd' "$installed_wrapper"; then
            sudo sed -i 's|/etc/init.d/lpd|/bin/true|g' "$installed_wrapper"
        fi
        if grep -q 'lpadmin' "$installed_wrapper"; then
            patch_lpadmin_calls "$installed_wrapper" sudo
        fi
    fi

    # Re-run the cupswrapper script to ensure filter pipeline is set up correctly.
    # The postinst may have failed partially due to /etc/init.d/lpd errors.
    # The lpadmin calls are already patched out, so this will only set up
    # the filter/PPD pipeline without creating any printer queues.
    if [[ -f "$installed_wrapper" ]]; then
        log_info "Re-running cupswrapper setup to ensure filter pipeline is configured..."
        sudo "$installed_wrapper" 2>&1 | while IFS= read -r line; do
            true
        done || log_warn "cupswrapper script returned non-zero exit code"
    fi

    # Debug: show printer state after cupswrapper re-run

    # Remove any auto-created DCP-130C printers. The cupswrapper postinst
    # (before our patches took effect) or a previous installation may have
    # created printers with various names. We check for all known variants
    # and remove any that are not our canonical $PRINTER_NAME, which is set
    # up later by configure_printer() with the correct URI and settings.
    remove_duplicate_printers

    # Verify the filter binary/script exists
    local filter_path="/usr/lib/cups/filter/brlpdwrapperdcp130c"
    if [[ ! -f "$filter_path" ]] && [[ ! -L "$filter_path" ]]; then
        # Check alternative locations
        local alt_filter
        alt_filter=$(find /usr/lib/cups/filter/ /usr/libexec/cups/filter/ -iname '*dcp130c*' 2>/dev/null | head -n 1)
        if [[ -z "$alt_filter" ]]; then
            log_warn "Brother filter not found in CUPS filter directory!"
        fi
    fi

    # Check if the Brother LPR binaries can execute on this architecture.
    # The driver is compiled for i386 — the main filter scripts (filterdcp130c,
    # brlpdwrapperdcp130c) are shell wrappers, but they call actual i386 ELF
    # binaries (e.g. brdcp130cfilter, brprintconfdcp130c) that need
    # binfmt_misc/qemu-user-static to run on ARM.
    #
    # can_execute_binary: test if a single binary can run on this system
    can_execute_binary() {
        local f="$1"
        "$f" --version &>/dev/null || "$f" --help &>/dev/null || "$f" &>/dev/null
    }

    local i386_binaries_found=0
    local i386_binaries_failed=0
    while IFS= read -r -d '' bin_file; do
        local bin_type
        bin_type=$(file "$bin_file" 2>/dev/null || echo 'unknown')
        if echo "$bin_type" | grep -qi "ELF.*Intel 80386\|ELF.*i386\|ELF.*x86-64\|ELF.*80386"; then
            i386_binaries_found=$((i386_binaries_found + 1))
            if ! can_execute_binary "$bin_file"; then
                i386_binaries_failed=$((i386_binaries_failed + 1))
            fi
        fi
    done < <(find /usr/local/Brother/Printer/dcp130c/ -type f -print0 2>/dev/null)

    if [[ $i386_binaries_found -gt 0 ]]; then
        if [[ $i386_binaries_failed -gt 0 ]]; then
            log_warn "$i386_binaries_failed of $i386_binaries_found Brother i386 binaries cannot execute on this ARM system."
            log_info "Setting up i386 binary support..."

            # Step 1: Ensure qemu-user-static is installed for binfmt_misc i386 emulation
            if ! dpkg -s qemu-user-static &>/dev/null; then
                log_info "Installing qemu-user-static..."
                sudo apt-get install -y qemu-user-static 2>&1 | tail -3
            fi

            # Step 2: Provide the i386 dynamic linker (/lib/ld-linux.so.2)
            # On Raspberry Pi OS (armhf), libc6:i386 is not available via apt
            # because i386 repos don't exist. We download it directly from
            # Debian mirrors and extract the needed files.
            if [[ ! -f /lib/ld-linux.so.2 ]] || [[ ! -f /lib/i386-linux-gnu/libc.so.6 ]]; then
                log_info "i386 libraries missing. Downloading from Debian mirrors..."
                local i386_tmp
                i386_tmp=$(mktemp -d)
                local libc6_deb="${i386_tmp}/libc6_i386.deb"
                local libc6_url="https://deb.debian.org/debian/pool/main/g/glibc/"

                # Find the latest libc6 i386 deb from Debian pool
                local libc6_filename
                libc6_filename=$(wget -q -O - "$libc6_url" 2>/dev/null \
                    | grep -oP 'libc6_[0-9][0-9.~+-]*_i386\.deb' \
                    | sort -V | tail -1)

                if [[ -n "$libc6_filename" ]]; then
                    if wget -q --timeout=30 -O "$libc6_deb" "${libc6_url}${libc6_filename}" 2>/dev/null; then
                        dpkg-deb -x "$libc6_deb" "${i386_tmp}/extract/" 2>/dev/null
                        # Debug: show what was extracted
                        # Copy ld-linux.so.2 to /lib/ where the kernel's binfmt_misc expects it
                        local ld_linux
                        ld_linux=$(find "${i386_tmp}/extract/" \( -name 'ld-linux.so.2' -o -name 'ld-linux*.so*' \) 2>/dev/null | head -1)
                        if [[ -n "$ld_linux" ]]; then
                            sudo cp "$ld_linux" /lib/ld-linux.so.2
                            sudo chmod 755 /lib/ld-linux.so.2
                            log_info "Installed i386 dynamic linker: /lib/ld-linux.so.2"
                        fi
                        # Find and copy i386 libs — glibc 2.43+ may use usr/lib/i386-linux-gnu/ instead of lib/i386-linux-gnu/
                        local i386_lib_dir
                        i386_lib_dir=$(find "${i386_tmp}/extract/" -type d -name 'i386-linux-gnu' 2>/dev/null | head -1)
                        if [[ -n "$i386_lib_dir" ]]; then
                            sudo mkdir -p /lib/i386-linux-gnu
                            sudo cp -a "${i386_lib_dir}/"* /lib/i386-linux-gnu/ 2>/dev/null || true
                        else
                            local libc_so
                            libc_so=$(find "${i386_tmp}/extract/" \( -name 'libc.so.6' -o -name 'libc-*.so' \) 2>/dev/null | head -1)
                            if [[ -n "$libc_so" ]]; then
                                local libc_dir
                                libc_dir=$(dirname "$libc_so")
                                sudo mkdir -p /lib/i386-linux-gnu
                                sudo cp -a "${libc_dir}/"*.so* /lib/i386-linux-gnu/ 2>/dev/null || true
                            else
                                log_warn "Could not find libc.so.6 anywhere in extracted package"
                            fi
                        fi
                        # Verify libc.so.6 was installed
                        if [[ -f /lib/i386-linux-gnu/libc.so.6 ]]; then
                            log_info "Installed i386 libc: /lib/i386-linux-gnu/libc.so.6"
                        else
                            log_warn "libc.so.6 not found at /lib/i386-linux-gnu/libc.so.6 after extraction"
                        fi
                        # Register i386 library paths with the dynamic linker
                        if ! grep -qsF 'i386-linux-gnu' /etc/ld.so.conf.d/i386-linux-gnu.conf 2>/dev/null; then
                            printf "/lib/i386-linux-gnu\n/usr/lib/i386-linux-gnu\n" | sudo tee /etc/ld.so.conf.d/i386-linux-gnu.conf > /dev/null
                        fi
                        sudo ldconfig 2>/dev/null || true
                    else
                        log_warn "Could not download libc6 i386 from Debian mirrors."
                    fi
                else
                    log_warn "Could not find libc6 i386 package in Debian pool."
                fi
                rm -rf "$i386_tmp"
            fi

            # Fix Raspberry Pi /etc/ld.so.preload that causes errors under qemu-user-static.
            # The ARM-specific libarmmem library preload makes i386 binaries emit errors.
            # We comment out the libarmmem line so it doesn't interfere with i386 execution.
            if [[ -f /etc/ld.so.preload ]] && grep -q 'libarmmem' /etc/ld.so.preload 2>/dev/null; then
                log_info "Fixing /etc/ld.so.preload for i386 compatibility..."
                sudo sed -i 's|^[[:space:]]*/usr/lib/arm-linux-gnueabihf/libarmmem|# Commented for i386 compat: /usr/lib/arm-linux-gnueabihf/libarmmem|' /etc/ld.so.preload
            fi

            # Re-check binaries after installing i386 support
            log_info "Re-checking binaries..."
            local recheck_failed=0
            while IFS= read -r -d '' bin_file; do
                local bin_type
                bin_type=$(file "$bin_file" 2>/dev/null || echo 'unknown')
                if echo "$bin_type" | grep -qi "ELF.*Intel 80386\|ELF.*i386\|ELF.*x86-64\|ELF.*80386"; then
                    if ! can_execute_binary "$bin_file"; then
                        recheck_failed=$((recheck_failed + 1))
                        local run_err
                        run_err=$("$bin_file" 2>&1 || true)
                    fi
                fi
            done < <(find /usr/local/Brother/Printer/dcp130c/ -type f -print0 2>/dev/null)
            if [[ $recheck_failed -gt 0 ]]; then
                log_warn "$recheck_failed binaries still can't execute. Printing may not work."
                log_warn "The Brother i386 binaries need additional i386 libraries."
                log_warn "Check: file /usr/local/Brother/Printer/dcp130c/lpd/brdcp130cfilter"
                log_warn "Then run the binary directly to see what libraries are missing."
            else
                log_info "All Brother binaries now execute successfully."
            fi
        else
            log_info "All Brother i386 binaries execute successfully on this ARM system."
        fi
    fi

    # Restore original Brother filter if it was previously wrapped.
    # Previous versions wrapped brlpdwrapperdcp130c with a Ghostscript
    # grayscale converter, but this caused "No pages found!" errors
    # because Ghostscript's ps2write output is incompatible with the
    # Brother binary filter. The Brother driver has its own native
    # BRMonoColor option for grayscale — no wrapper is needed.
    local brother_filter="/usr/lib/cups/filter/brlpdwrapperdcp130c"
    if [[ -f "${brother_filter}.real" ]]; then
        sudo mv -f "${brother_filter}.real" "$brother_filter"
    fi

    # Patch the Brother filter script to translate CUPS color mode options
    # to the Brother-specific BRMonoColor option.
    #
    # When Android/iOS sends print-color-mode=monochrome, CUPS maps it to
    # ColorModel=Gray (standard PPD option). But the Brother driver reads
    # BRMonoColor (a Brother-specific PPD option) and ignores ColorModel.
    # This patch injects BRMonoColor=BrMono into the options when the CUPS
    # options contain ColorModel=Gray or print-color-mode=monochrome.
    if [[ -f "$brother_filter" ]]; then
        if ! grep -q 'BRMonoColor' "$brother_filter"; then
            # Insert color mode translation right after the shebang line
            sudo sed -i '1 a\
# --- Grayscale patch: translate CUPS ColorModel to Brother BRMonoColor ---\
# CUPS maps IPP print-color-mode=monochrome to ColorModel=Gray,\
# but the Brother driver reads BRMonoColor instead of ColorModel.\
case "$5" in\
  *ColorModel=Gray*|*print-color-mode=monochrome*)\
    set -- "$1" "$2" "$3" "$4" "$(echo "$5" | sed '\''s/BRMonoColor=BrColor/BRMonoColor=BrMono/g'\'') BRMonoColor=BrMono" "$6"\
    ;;\
esac\
# --- End grayscale patch ---' "$brother_filter"
        fi
        # Speed: skip 11s qemu brcupsconfpt1 on repeated options (cached).
        ensure_brcups_cache "$brother_filter" || true
        # Speed: native in-process RCFILE writer (<0.1s) with binary fallback.
        ensure_brcups_native "$brother_filter" || true
        # Speed: restore numeric->driver resolution mapping (300dpi Fast etc).
        ensure_resolution_mapping "$brother_filter" || true
    fi

    # Restart CUPS to pick up new filters
    sudo systemctl restart cups 2>/dev/null || true

    log_info "Drivers installed successfully."
}

# Detect printer USB connection
detect_printer() {
    log_info "Detecting Brother DCP-130C printer..."
    
    
    # Check USB connection
    if lsusb | grep -i "Brother"; then
        log_info "Brother printer detected on USB."
        lsusb | grep -i "Brother"
    else
        log_warn "Brother printer not detected on USB. Please ensure the printer is connected and powered on."
    fi
    
    
    # Check printer device
    if lpinfo -v | grep -i "Brother"; then
        log_info "Printer device found:"
        lpinfo -v | grep -i "Brother"
    else
        log_warn "Printer device not found in CUPS. Continuing with installation..."
    fi
}

# Persistent logging: keep a per-print record AFTER installation.
# CUPS rotates access_log/error_log and (at LogLevel warn) writes no
# page_log, so a 2nd user print cannot be proven later. This sets up:
#   1. CUPS job history (PreserveJobHistory On, MaxJobs 500, LogLevel info)
#      so `lpstat -W completed` and page_log survive reboots/rotation.
#   2. A filter shim around brlpdwrapperdcp130c that appends one START/END
#      pair per user print to /var/log/brother_dcp130c_prints.log.
#   3. A logrotate config so the persistent log never fills the disk.
# Idempotent: safe to re-run. Does not submit any jobs itself.
# ensure_page_log: set CUPS PageLogFormat so /var/log/cups/page_log is written.
# Proven 2026-12-07 (see PLAN_PRINTER_SIDE_FIXES.md §1): Pi cupsd.conf has a bare
# `PageLogFormat` line (no value), so per-page accounting is silently off and
# /var/log/cups/page_log is missing. CUPS default format string restores it.
# Idempotent: single line, replaces bare/wrong values, appends when missing.
# Uses CUPSD_CONF override (tests); needs sudo only for live /etc paths.
# No CUPS restart here - caller (setup_persistent_logging) restarts once.
ensure_page_log() {
    local conf desired use_sudo tmp
    conf=$(_ipp_conf_path)
    desired='PageLogFormat "%p %u %j %T %P %C %{job-billing} %{job-originating-host-name} %{job-name} %{media} %{sides}"'
    use_sudo=""
    if _ipp_use_sudo "$conf"; then
        use_sudo="sudo"
    fi
    if [[ ! -f "$conf" ]]; then
        log_warn "cupsd.conf not found at $conf; skipping PageLogFormat."
        return 0
    fi
    if [[ -n "$use_sudo" ]]; then
        if $use_sudo grep -qxF -- "$desired" "$conf" 2>/dev/null; then
            log_info "PageLogFormat already set."
            return 0
        fi
    else
        if grep -qxF -- "$desired" "$conf" 2>/dev/null; then
            log_info "PageLogFormat already set."
            return 0
        fi
    fi
    tmp=$(mktemp)
    if [[ -n "$use_sudo" ]]; then
        $use_sudo cat "$conf" > "$tmp" 2>/dev/null || cat "$conf" > "$tmp" || true
    else
        cat "$conf" > "$tmp" || true
    fi
    # Drop every existing PageLogFormat line (bare, wrong, or duplicated),
    # then append exactly one correct line.
    grep -v '^PageLogFormat' "$tmp" > "${tmp}.new" || true
    echo "$desired" >> "${tmp}.new"
    if [[ -n "$use_sudo" ]]; then
        $use_sudo cp -n "$conf" "${conf}.bak-pagelog" 2>/dev/null || true
        $use_sudo cp "${tmp}.new" "$conf" 2>/dev/null || {
            log_warn "Could not write PageLogFormat to $conf."
            rm -f "$tmp" "${tmp}.new"
            return 0
        }
    else
        cp "${tmp}.new" "$conf" || {
            log_warn "Could not write PageLogFormat to $conf."
            rm -f "$tmp" "${tmp}.new"
            return 0
        }
    fi
    rm -f "$tmp" "${tmp}.new"
    log_info "PageLogFormat set (page_log accounting enabled)."
}

setup_persistent_logging() {
    log_info "Setting up persistent print logging..."
    local persist_log="/var/log/brother_dcp130c_prints.log"
    local cupsd_conf="/etc/cups/cupsd.conf"

    # 1. Create the persistent log (survives CUPS rotation)
    sudo touch "$persist_log" 2>/dev/null || true
    sudo chown lp:adm "$persist_log" 2>/dev/null || sudo chown root:lp "$persist_log" 2>/dev/null || true
    sudo chmod 640 "$persist_log" 2>/dev/null || true

    # 2. CUPS history + log level so completed jobs stay queryable
    # Page accounting first (own function for testability; restart happens once below).
    CUPSD_CONF="${CUPSD_CONF:-$cupsd_conf}" ensure_page_log || true
    if [[ -f "$cupsd_conf" ]]; then
        sudo cp -n "$cupsd_conf" "${cupsd_conf}.bak-persist" 2>/dev/null || true
        # LogLevel warn -> info (needed for page_log/job history; debug would be too noisy)
        if grep -qi '^LogLevel warn' "$cupsd_conf"; then
            sudo sed -i 's/^LogLevel .*/LogLevel info/' "$cupsd_conf"
            log_info "CUPS LogLevel warn -> info (enables page_log)."
        elif ! grep -qi '^LogLevel' "$cupsd_conf"; then
            echo 'LogLevel info' | sudo tee -a "$cupsd_conf" > /dev/null
        fi
        # Keep completed-job history (lets `lpstat -W completed` prove a 2nd print)
        if grep -qi '^PreserveJobHistory' "$cupsd_conf"; then
            sudo sed -i 's/^PreserveJobHistory .*/PreserveJobHistory On/' "$cupsd_conf"
        else
            echo 'PreserveJobHistory On' | sudo tee -a "$cupsd_conf" > /dev/null
        fi
        # Keep job files off (save SD-card space) but retain history metadata
        if grep -qi '^PreserveJobFiles' "$cupsd_conf"; then
            sudo sed -i 's/^PreserveJobFiles .*/PreserveJobFiles No/' "$cupsd_conf"
        else
            echo 'PreserveJobFiles No' | sudo tee -a "$cupsd_conf" > /dev/null
        fi
        if grep -qi '^MaxJobs' "$cupsd_conf"; then
            sudo sed -i 's/^MaxJobs .*/MaxJobs 500/' "$cupsd_conf"
        else
            echo 'MaxJobs 500' | sudo tee -a "$cupsd_conf" > /dev/null
        fi
    fi

    # 3. Filter shim: wrap brlpdwrapperdcp130c so every USER print appends
    #    START/END lines to the persistent log, then runs the real filter.
    local filter_path=""
    for cand in /usr/lib/cups/filter/brlpdwrapperdcp130c /usr/libexec/cups/filter/brlpdwrapperdcp130c; do
        if [[ -f "$cand" ]] || [[ -L "$cand" ]]; then
            filter_path="$cand"
            break
        fi
    done
    if [[ -n "$filter_path" ]]; then
        # If an old Ghostscript wrapper backup exists (not our shim), keep behavior:
        # our .real IS the real filter; only restore pre-shim backups once.
        if grep -q 'persistent logging shim' "$filter_path" 2>/dev/null; then
            log_info "Print-logging shim already installed at $filter_path."
        else
            # Move real filter aside (unless already backed up by a previous run)
            if [[ ! -f "${filter_path}.real" ]]; then
                sudo mv -f "$filter_path" "${filter_path}.real"
            else
                # .real exists from an older run without shim: keep .real as real,
                # back up the stray file just in case, then proceed to wrap.
                if ! grep -q 'persistent logging shim' "${filter_path}.real" 2>/dev/null; then
                    sudo cp -f "$filter_path" "${filter_path}.pre-shim-bak" 2>/dev/null || true
                    sudo mv -f "$filter_path" "${filter_path}.real" 2>/dev/null || true
                fi
            fi
            # Install the shim (heredoc keeps installer self-contained)
            sudo tee "$filter_path" > /dev/null << 'SHIM'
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
SHIM
            sudo chmod 755 "$filter_path" 2>/dev/null || true
            log_info "Installed print-logging shim at $filter_path."
        fi
    else
        log_warn "Brother filter not found; persistent shim will be installed on next run after drivers."
    fi
    # Speed: ensure the 11s-qemu cache exists on the real filter too
    # (covers upgrades where .real predates the cache patch).
    ensure_brcups_cache || true
    # Speed: native RCFILE writer with binary fallback.
    ensure_brcups_native || true
    # Speed: ensure numeric->driver resolution mapping exists too.
    ensure_resolution_mapping || true

    # 4. Logrotate so the persistent log never fills the Pi's SD card
    if [[ -d /etc/logrotate.d ]]; then
        sudo tee /etc/logrotate.d/brother_dcp130c > /dev/null << 'ROTATE'
/var/log/brother_dcp130c_prints.log {
    weekly
    rotate 52
    compress
    delaycompress
    missingok
    notifempty
    create 640 lp adm
}
ROTATE
    fi

    # 5. Restart CUPS once so LogLevel/history changes take effect.
    #    No jobs are submitted here; existing queued jobs are left alone
    #    (restart only if cupsd.conf was touched this run).
    sudo systemctl restart cups 2>/dev/null || true
    sleep 2

    log_info "Persistent logging ready: $persist_log"
    log_info "After install, every user print appends START/END lines there."
    log_info "Check with: lpstat -W completed -o $PRINTER_NAME | cat $persist_log"
}

# Stable UUID helpers: keep CUPS printer identity fixed across re-installs.
# Background: CUPS assigns a fresh random printer-uuid on every queue
# delete+create. Android caches each UUID as a separate RESTORED printer,
# producing phantom duplicates. These helpers generate one UUID per machine
# at install time, persist it, preserve any existing printers.conf UUID,
# and pin it instead.
# is_valid_uuid_urn: return 0 iff $1 looks like urn:uuid:<uuid>.
is_valid_uuid_urn() {
    [[ "${1:-}" =~ ^urn:uuid:[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$ ]]
}

# generate_random_uuid_urn: print a fresh urn:uuid:... (v4 random).
generate_random_uuid_urn() {
    local raw=""
    if [[ -r /proc/sys/kernel/random/uuid ]]; then
        raw=$(cat /proc/sys/kernel/random/uuid 2>/dev/null | tr -d ' \t\r\n' || true)
    fi
    if [[ -z "$raw" ]] && command -v uuidgen &>/dev/null; then
        raw=$(uuidgen 2>/dev/null | tr -d ' \t\r\n' || true)
    fi
    if [[ -z "$raw" ]] && command -v python3 &>/dev/null; then
        raw=$(python3 -c 'import uuid; print(uuid.uuid4())' 2>/dev/null | tr -d ' \t\r\n' || true)
    fi
    if [[ "$raw" =~ ^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$ ]]; then
        echo "urn:uuid:$raw"
        return 0
    fi
    return 1
}

# resolve_printer_uuid: pure priority logic, no sudo (testable).
#   $1 = printers.conf path, $2 = state-file path. Prints chosen UUID.
# Priority: existing printers.conf UUID > persisted state file.
# Returns 1 when neither holds a valid UUID (caller must generate one).
resolve_printer_uuid() {
    local conf="$1"
    local state_file="$2"
    local u=""
    u=$(get_printer_uuid_from_conf "$conf" "$PRINTER_NAME" 2>/dev/null || true)
    if is_valid_uuid_urn "$u"; then
        echo "$u"
        return 0
    fi
    if [[ -f "$state_file" ]]; then
        u=$(tr -d ' \t\r\n' < "$state_file" 2>/dev/null || true)
        if is_valid_uuid_urn "$u"; then
            echo "$u"
            return 0
        fi
    fi
    return 1
}

# load_or_generate_printer_uuid: set PRINTER_UUID for this machine.
# Preserves the live printers.conf UUID when present (avoids one more
# rotation), else reuses the persisted state file, else generates a fresh
# UUID and persists it. Must run before any lpadmin queue changes.
load_or_generate_printer_uuid() {
    local conf="/etc/cups/printers.conf"
    local conf_tmp state_tmp resolved
    conf_tmp=$(mktemp)
    state_tmp=$(mktemp)
    sudo cat "$conf" > "$conf_tmp" 2>/dev/null || true
    sudo cat "$PRINTER_UUID_STATE_FILE" > "$state_tmp" 2>/dev/null || true
    # state_tmp may be empty; resolve handles missing/invalid gracefully
    if [[ ! -s "$state_tmp" ]]; then
        # point at the real state path semantics: resolve checks -f, so
        # copy temp content to a temp file only if sudo read succeeded
        : # (resolve reads conf_tmp + a file; use conf_tmp + state_tmp fallback below)
    fi
    resolved=$(resolve_printer_uuid "$conf_tmp" "$state_tmp" || true)
    # resolve_printer_uuid reads state via -f; state_tmp always exists here,
    # which is fine: empty/invalid content simply doesn't resolve.
    rm -f "$conf_tmp" "$state_tmp"
    if is_valid_uuid_urn "$resolved"; then
        PRINTER_UUID="$resolved"
        # Make sure the persistent state file matches (survives printers.conf wipes)
        local persisted=""
        persisted=$(sudo cat "$PRINTER_UUID_STATE_FILE" 2>/dev/null | tr -d ' \t\r\n' || true)
        if [[ "$persisted" != "$PRINTER_UUID" ]]; then
            echo "$PRINTER_UUID" | sudo tee "$PRINTER_UUID_STATE_FILE" > /dev/null
            sudo chmod 644 "$PRINTER_UUID_STATE_FILE" 2>/dev/null || true
        fi
        log_info "Using stable printer UUID $PRINTER_UUID."
        return 0
    fi
    PRINTER_UUID=$(generate_random_uuid_urn) || {
        log_error "Could not generate a printer UUID."
        return 1
    }
    echo "$PRINTER_UUID" | sudo tee "$PRINTER_UUID_STATE_FILE" > /dev/null
    sudo chmod 644 "$PRINTER_UUID_STATE_FILE" 2>/dev/null || true
    log_info "Generated new stable printer UUID $PRINTER_UUID (persisted to $PRINTER_UUID_STATE_FILE)."
}
# get_printer_uuid_from_conf: print the UUID for <printer> from <conf>.
# Usage: get_printer_uuid_from_conf /etc/cups/printers.conf Brother_DCP_130C
get_printer_uuid_from_conf() {
    local conf="$1"
    local printer="$2"
    [[ -f "$conf" ]] || return 1
    awk -v p="$printer" '
        $1 == "<Printer" || $1 == "<DefaultPrinter" { n = $2; sub(/>$/, "", n); in_block = (n == p) }
        in_block && $1 == "UUID" { print $2; exit }
        $1 == "</Printer>" || $1 == "</DefaultPrinter>" { in_block = 0 }
    ' "$conf"
}

# set_printer_uuid_in_conf: idempotently set UUID for <printer> in <conf>.
# Replaces the existing UUID line or inserts one after "<Printer ...>".
# Prints "changed" or "ok". Caller handles sudo / cups restart.
set_printer_uuid_in_conf() {
    local conf="$1"
    local printer="$2"
    local uuid="$3"
    local current
    current=$(get_printer_uuid_from_conf "$conf" "$printer" || true)
    if [[ "$current" == "$uuid" ]]; then
        echo "ok"
        return 0
    fi
    if grep -Eq "^<(Default)?Printer $printer>" "$conf" 2>/dev/null; then
        if awk -v p="$printer" '
            $1 == "<Printer" || $1 == "<DefaultPrinter" { n = $2; sub(/>$/, "", n); in_block = (n == p) }
            in_block && $1 == "UUID" { found = 1; exit }
            $1 == "</Printer>" || $1 == "</DefaultPrinter>" { in_block = 0 }
            END { exit !found }
        ' "$conf"; then
            # Replace existing UUID line within this printer block only
            awk -v p="$printer" -v u="$uuid" '
                $1 == "<Printer" || $1 == "<DefaultPrinter" { n = $2; sub(/>$/, "", n); in_block = (n == p) }
                in_block && $1 == "UUID" { print "UUID " u; in_block = 0; next }
                { print }
            ' "$conf" > "${conf}.tmp" && mv "${conf}.tmp" "$conf"
        else
            # Insert UUID right after "<Printer ...>" / "<DefaultPrinter ...>"
            awk -v p="$printer" -v u="$uuid" '
                { print }
                $1 == "<Printer" || $1 == "<DefaultPrinter" { n = $2; sub(/>$/, "", n); if (n == p) print "UUID " u }
            ' "$conf" > "${conf}.tmp" && mv "${conf}.tmp" "$conf"
        fi
        echo "changed"
    else
        echo "missing"
        return 1
    fi
}

# ensure_stable_uuid: make the live CUPS queue use PRINTER_UUID.
# Edits /etc/cups/printers.conf with cups stopped (required - cupsd
# rewrites the file on shutdown), then restarts and verifies.
ensure_stable_uuid() {
    local conf="/etc/cups/printers.conf"
    local current
    current=$(sudo cat "$conf" 2>/dev/null | awk -v p="$PRINTER_NAME" '
        $1 == "<Printer" || $1 == "<DefaultPrinter" { n = $2; sub(/>$/, "", n); in_block = (n == p) }
        in_block && $1 == "UUID" { print $2; exit }
        $1 == "</Printer>" || $1 == "</DefaultPrinter>" { in_block = 0 }
    ' || true)
    if [[ "$current" == "$PRINTER_UUID" ]]; then
        log_info "Printer UUID already stable ($PRINTER_UUID)."
        return 0
    fi
    if [[ -n "$current" ]]; then
        log_info "Pinning printer UUID $current -> $PRINTER_UUID (prevents Android phantom duplicates)."
    else
        log_info "Setting printer UUID to stable value $PRINTER_UUID."
    fi
    sudo systemctl stop cups 2>/dev/null || true
    sleep 1
    sudo cp -n "$conf" "${conf}.bak-uuid" 2>/dev/null || true
    # Reuse the pure helper on a temp copy, then install with sudo
    local tmp
    tmp=$(mktemp)
    sudo cat "$conf" > "$tmp" 2>/dev/null || true
    set_printer_uuid_in_conf "$tmp" "$PRINTER_NAME" "$PRINTER_UUID" > /dev/null || {
        rm -f "$tmp"
        sudo systemctl start cups 2>/dev/null || true
        log_warn "Could not set stable UUID (printer block not found)."
        return 1
    }
    sudo cp "$tmp" "$conf"
    rm -f "$tmp"
    sudo systemctl start cups 2>/dev/null || true
    sleep 2
    local verify
    verify=$(sudo cat "$conf" 2>/dev/null | awk -v p="$PRINTER_NAME" '
        $1 == "<Printer" || $1 == "<DefaultPrinter" { n = $2; sub(/>$/, "", n); in_block = (n == p) }
        in_block && $1 == "UUID" { print $2; exit }
        $1 == "</Printer>" || $1 == "</DefaultPrinter>" { in_block = 0 }
    ' || true)
    if [[ "$verify" == "$PRINTER_UUID" ]]; then
        log_info "Stable printer UUID verified."
        echo "$PRINTER_UUID" | sudo tee "$PRINTER_UUID_STATE_FILE" > /dev/null 2>&1 || true
    else
        log_warn "UUID verification failed (got '${verify:-none}'). CUPS may have rewritten the file."
    fi
}

# Configure printer in CUPS
# ensure_valid_resolution: rewrite a Brother PPD's *Resolution block to
# CUPS-valid numeric DPI choice names. Proven 2026-12-08 (see
# PLAN_PRINTER_SIDE_FIXES.md §3): the stock Brother DCP-130C PPD advertises
# named quality modes (Draft/Fast/Normal/Fine/Photo/Highest) with empty
# PostScript snippets, and CUPS 2.4 logs `Bad resolution "<name>"` for each
# on every reload. The backend handles quality internally (snippets are
# empty), so only the choice NAMES are CUPS-invalid - behavior is unchanged
# by renaming. Mapping preserves user-facing translations and empty snippets:
#   Draft->150dpi, Fast->300dpi, Normal->600dpi (default),
#   Fine->600x600dpi, Photo->600x1200dpi, Highest->1200dpi.
# (1200dpi matches this repo's own generated fallback PPD precedent.)
# Translations after "/" stay byte-identical to stock
# (Fast, Fast Normal, Normal, Fine, Photo, Highest).
# Idempotent: PPDs whose choices are all numeric are left byte-identical;
# PPDs with no *Resolution block are left alone. Takes an explicit PPD path;
# uses sudo only for live /etc paths. Callers: configure_printer() on the
# staged PPD before lpadmin and on the installed PPD after queue setup.
# Rollback: reinstall queue from the stock PPD (or git-stash the block).
ensure_valid_resolution() {
    local ppd="$1"
    local use_sudo="" src tmp
    if [[ -z "$ppd" ]]; then
        log_warn "ensure_valid_resolution: no PPD path given."
        return 0
    fi
    if _ipp_use_sudo "$ppd"; then
        use_sudo="sudo"
    fi
    if [[ -n "$use_sudo" ]]; then
        [[ -f "$ppd" ]] || { log_warn "PPD not found at $ppd; skipping resolution fix."; return 0; }
    else
        [[ -f "$ppd" ]] || { log_warn "PPD not found at $ppd; skipping resolution fix."; return 0; }
    fi
    if [[ -n "$use_sudo" ]]; then
        $use_sudo grep -q '^\*OpenUI \*Resolution' "$ppd" 2>/dev/null || { log_info "No *Resolution block in $ppd; leaving alone."; return 0; }
    else
        grep -q '^\*OpenUI \*Resolution' "$ppd" 2>/dev/null || { log_info "No *Resolution block in $ppd; leaving alone."; return 0; }
    fi
    # Any non-numeric choice name? (valid: 600dpi or 600x600dpi forms).
    # NOTE: stock Brother PPDs separate "*Resolution" from the choice name
    # with a TAB, not a space - match both.
    local bad
    if [[ -n "$use_sudo" ]]; then
        bad=$($use_sudo awk '/^\*OpenUI \*Resolution/{inb=1} inb && /^\*Resolution[ \t]/{print} /^\*CloseUI: \*Resolution/{inb=0}' "$ppd" 2>/dev/null | grep -v -E '^\*Resolution[ \t][0-9]+(x[0-9]+)?dpi/' || true)
    else
        bad=$(awk '/^\*OpenUI \*Resolution/{inb=1} inb && /^\*Resolution[ \t]/{print} /^\*CloseUI: \*Resolution/{inb=0}' "$ppd" 2>/dev/null | grep -v -E '^\*Resolution[ \t][0-9]+(x[0-9]+)?dpi/' || true)
    fi
    # Also trim unsupported high modes (600x600/Fine, 600x1200/Photo,
    # 1200/Highest hang >30s in brdcp130cfilter - see PLAN_SPEED_OPTIMIZATION
    # §2). A 6-choice numeric PPD is otherwise "valid" but must be trimmed.
    local unsupported=""
    if [[ -z "$bad" ]]; then
        if [[ -n "$use_sudo" ]]; then
            unsupported=$($use_sudo grep -E '^\*Resolution[ \t](600x600dpi|600x1200dpi|1200dpi)/' "$ppd" 2>/dev/null || true)
        else
            unsupported=$(grep -E '^\*Resolution[ \t](600x600dpi|600x1200dpi|1200dpi)/' "$ppd" 2>/dev/null || true)
        fi
        if [[ -z "$unsupported" ]]; then
            log_info "PPD Resolution choices already valid in $ppd."
            return 0
        fi
        log_info "Trimming unsupported Resolution modes (Fine/Photo/Highest hang) in $ppd."
    fi
    src=$(mktemp)
    tmp=$(mktemp)
    if [[ -n "$use_sudo" ]]; then
        $use_sudo cat "$ppd" > "$src" 2>/dev/null || cat "$ppd" > "$src" || true
    else
        cat "$ppd" > "$src" || true
    fi
    awk '
        /^\*OpenUI \*Resolution/ {
            print "*OpenUI *Resolution/Quality: PickOne"
            print "*OrderDependency: 14 AnySetup *Resolution"
            print "*DefaultResolution: 600dpi"
            print "*Resolution 150dpi/Fast: \"\""
            print "*Resolution 300dpi/Fast Normal: \"\""
            print "*Resolution 600dpi/Normal: \"\""
            inb=1; next
        }
        inb && /^\*CloseUI: \*Resolution/ { print "*CloseUI: *Resolution"; inb=0; next }
        inb { next }
        { print }
    ' "$src" > "$tmp"
    if [[ -n "$use_sudo" ]]; then
        $use_sudo cp -n "$ppd" "${ppd}.bak-resolution" 2>/dev/null || true
        $use_sudo cp "$tmp" "$ppd" 2>/dev/null || {
            log_warn "Could not write Resolution fix to $ppd."
            rm -f "$src" "$tmp"
            return 0
        }
    else
        cp "$tmp" "$ppd" || {
            log_warn "Could not write Resolution fix to $ppd."
            rm -f "$src" "$tmp"
            return 0
        }
    fi
    rm -f "$src" "$tmp"
    log_info "PPD Resolution block rewritten to numeric DPI in $ppd."
}

# ensure_filter_ready: post-install gate before the queue accepts jobs.
# Proven need 2026-12-04 (see PLAN_PRINTER_SIDE_FIXES.md §6): error_log showed
# `File /usr/lib/cups/filter/brlpdwrapperdcp130c not available` during a
# queue delete+create window - jobs accepted in that window die in the
# backend. In-place updates (stable-UUID) mostly avoid it, but first-time
# installs still have the window. The gate checks the filter exists AND is
# executable, then `cupsd -t` for config syntax; on either failure it returns
# 1 WITHOUT running cupsaccept, so configure_printer() aborts before the
# queue opens (callers bail out on failure).
# Accepts explicit paths (tests); defaults to both known filter locations.
# Rollback: none needed - check only, mutates nothing.
ensure_filter_ready() {
    local candidates=("$@")
    if [[ ${#candidates[@]} -eq 0 ]]; then
        candidates=(/usr/lib/cups/filter/brlpdwrapperdcp130c /usr/libexec/cups/filter/brlpdwrapperdcp130c)
    fi
    local found="" c
    for c in "${candidates[@]}"; do
        if [[ -x "$c" ]]; then
            found="$c"
            break
        fi
    done
    if [[ -z "$found" ]]; then
        log_error "Brother filter missing or not executable (${candidates[*]}); refusing to open the queue (cupsaccept skipped)."
        return 1
    fi
    log_info "Brother filter ready: $found."
    if command -v cupsd >/dev/null 2>&1; then
        if sudo cupsd -t 2>/dev/null; then
            log_info "cupsd -t: configuration syntax OK."
        else
            log_error "cupsd -t failed; refusing to open the queue (cupsaccept skipped)."
            return 1
        fi
    else
        log_info "cupsd not present; skipping syntax check."
    fi
}

configure_printer() {
    log_info "Configuring printer in CUPS..."

    # Resolve the per-machine stable UUID first (preserves live UUID,
    # else reuses persisted state, else generates + persists a fresh one).
    load_or_generate_printer_uuid

    # Remove any duplicate DCP-130C printers that may have been created
    # by a previous install or by the cupswrapper postinst before our
    # lpadmin patches took effect.
    remove_duplicate_printers
    
    # Get the printer URI
    PRINTER_URI=$(lpinfo -v | grep -i "Brother.*DCP-130C" | awk '{print $2}' | head -n 1)
    
    if [[ -z "$PRINTER_URI" ]]; then
        log_warn "Could not auto-detect printer URI. Using default USB URI."
        PRINTER_URI="usb://Brother/DCP-130C"
    fi
    
    log_info "Printer URI: $PRINTER_URI"
    
    # Idempotent queue setup: update in place when the queue already exists
    # instead of delete+recreate. Delete+create mints a fresh random
    # printer-uuid, and Android caches every UUID as a separate RESTORED
    # printer (phantom duplicates). lpadmin -p on an existing queue
    # modifies it and preserves the UUID; ensure_stable_uuid() pins it
    # afterwards regardless.
    if lpstat -p "$PRINTER_NAME" &>/dev/null; then
        log_info "Printer '$PRINTER_NAME' already exists - updating in place (preserves UUID)."
    else
        log_info "Creating printer '$PRINTER_NAME' (UUID will be pinned afterwards)."
    fi
    
    # Search for PPD file in common locations
    local ppd_file=""
    local ppd_search_paths=(
        "/usr/share/cups/model/Brother/brother_dcp130c_printer_en.ppd"
        "/usr/share/cups/model/brother_dcp130c_printer_en.ppd"
    )
    
    # Also search dynamically
    local found_ppd
    found_ppd=$(find /usr/share/cups/model/ /usr/share/ppd/ /opt/brother/ -iname '*dcp130c*.ppd' 2>/dev/null | head -n 1)
    if [[ -n "$found_ppd" ]]; then
        ppd_search_paths=("$found_ppd" "${ppd_search_paths[@]}")
    fi
    
    for path in "${ppd_search_paths[@]}"; do
        if [[ -f "$path" ]]; then
            ppd_file="$path"
            break
        fi
    done

    # Patch the discovered PPD to advertise print-color-mode support.
    # The original Brother PPD has a BRMonoColor option for grayscale
    # but doesn't include the IPP color-mode attributes that Android/iOS
    # need to map their "Black & White" option. We add APPrinterPreset
    # entries that map IPP print-color-mode to the Brother driver's
    # native BRMonoColor option.
    if [[ -n "$ppd_file" ]] && ! grep -q 'APPrinterPreset' "$ppd_file"; then
        local patched_ppd
        patched_ppd=$(mktemp /tmp/brother_dcp130c_patched.XXXXXX.ppd)
        cp "$ppd_file" "$patched_ppd"
        cat >> "$patched_ppd" << 'COLORPATCH'

*% IPP print-color-mode mapping for Android/iOS printing.
*% Maps to Brother's native BRMonoColor option which the driver
*% understands natively — no Ghostscript conversion needed.
*cupsIPPSupplies: True
*APPrinterPreset Color/Color: "*BRMonoColor BrColor"
*APPrinterPreset Grayscale/Grayscale: "*BRMonoColor BrMono"
COLORPATCH
        ppd_file="$patched_ppd"
    fi

    # Normalize *Resolution choice names to numeric DPI so CUPS 2.4 stops
    # logging `Bad resolution` on every reload (PLAN_PRINTER_SIDE_FIXES.md §3).
    # Never edits vendor files in place: work on a /tmp copy (matches the
    # COLORPATCH discipline above). No-op for already-valid PPDs.
    if [[ -n "$ppd_file" && -f "$ppd_file" ]]; then
        if [[ "$ppd_file" != /tmp/* ]]; then
            local staged_ppd
            staged_ppd=$(mktemp /tmp/brother_dcp130c_staged.XXXXXX.ppd)
            cp "$ppd_file" "$staged_ppd"
            ppd_file="$staged_ppd"
        fi
        ensure_valid_resolution "$ppd_file"
    fi
    
    # Check if we also have a PPD via lpinfo -m (CUPS driver list)
    if [[ -z "$ppd_file" ]]; then
        local cups_driver
        cups_driver=$(lpinfo -m 2>/dev/null | grep -i "dcp.*130c\|DCP-130C" | awk '{print $1}' | head -n 1)
        if [[ -n "$cups_driver" ]]; then
            log_info "Found CUPS driver: $cups_driver"
            log_info "Adding printer to CUPS using driver..."
            local share_opt="printer-is-shared=$PRINTER_SHARED"
            sudo lpadmin -p "$PRINTER_NAME" \
                -v "$PRINTER_URI" \
                -m "$cups_driver" \
                -E \
                -o "$share_opt"

            # Set color mode options so Android/IPP clients can switch
            # between color and monochrome printing.
            sudo lpadmin -p "$PRINTER_NAME" \
                -o print-color-mode-default=color \
                -o print-color-mode-supported=color,monochrome \
                -o ColorModel=RGB

            # Debug: verify options were set

            # Gate §6: filter + config must be sane before this queue opens.
            ensure_filter_ready || return 1

            sudo lpadmin -d "$PRINTER_NAME"
            sudo cupsenable "$PRINTER_NAME"
            sudo cupsaccept "$PRINTER_NAME"
            # Same installed-PPD repair as the main path (driver-supplied PPD
            # carries the same named quality modes).
            if [[ -f "/etc/cups/ppd/${PRINTER_NAME}.ppd" ]]; then
                ensure_valid_resolution "/etc/cups/ppd/${PRINTER_NAME}.ppd"
            fi
            # Pin stable UUID on this path too (early return)
            ensure_stable_uuid
            log_info "Printer configured successfully."
            return
        fi
    fi
    
    if [[ -z "$ppd_file" ]]; then
        log_warn "PPD file not found. Generating a basic PPD for Brother DCP-130C..."
        ppd_file=$(mktemp /tmp/brother_dcp130c.XXXXXX.ppd)
        cat > "$ppd_file" << 'PPEOF'
*PPD-Adobe: "4.3"
*FormatVersion: "4.3"
*FileVersion: "1.0"
*LanguageVersion: English
*LanguageEncoding: ISOLatin1
*PCFileName: "DCP130C.PPD"
*Manufacturer: "Brother"
*Product: "(Brother DCP-130C)"
*ModelName: "Brother DCP-130C"
*ShortNickName: "Brother DCP-130C"
*NickName: "Brother DCP-130C"
*PSVersion: "(3010.000) 550"
*LanguageLevel: "3"
*ColorDevice: True
*DefaultColorSpace: RGB
*FileSystem: False
*Throughput: "12"
*LandscapeOrientation: Plus90
*TTRasterizer: Type42
*cupsFilter: "application/vnd.cups-raster 0 brlpdwrapperdcp130c"
*cupsModelNumber: 0

*OpenUI *PageSize/Media Size: PickOne
*OrderDependency: 10 AnySetup *PageSize
*DefaultPageSize: Letter
*PageSize Letter/US Letter: "<</PageSize[612 792]>>setpagedevice"
*PageSize A4/A4: "<</PageSize[595 842]>>setpagedevice"
*PageSize Legal/US Legal: "<</PageSize[612 1008]>>setpagedevice"
*CloseUI: *PageSize

*OpenUI *PageRegion: PickOne
*OrderDependency: 10 AnySetup *PageRegion
*DefaultPageRegion: Letter
*PageRegion Letter/US Letter: "<</PageRegion[612 792]>>setpagedevice"
*PageRegion A4/A4: "<</PageRegion[595 842]>>setpagedevice"
*PageRegion Legal/US Legal: "<</PageRegion[612 1008]>>setpagedevice"
*CloseUI: *PageRegion

*DefaultImageableArea: Letter
*ImageableArea Letter/US Letter: "18 18 594 774"
*ImageableArea A4/A4: "18 18 577 824"
*ImageableArea Legal/US Legal: "18 18 594 990"

*DefaultPaperDimension: Letter
*PaperDimension Letter/US Letter: "612 792"
*PaperDimension A4/A4: "595 842"
*PaperDimension Legal/US Legal: "612 1008"

*OpenUI *Resolution/Resolution: PickOne
*OrderDependency: 20 AnySetup *Resolution
*DefaultResolution: 600dpi
*Resolution 300dpi/300 DPI: "<</HWResolution[300 300]>>setpagedevice"
*Resolution 600dpi/600 DPI: "<</HWResolution[600 600]>>setpagedevice"
*Resolution 1200dpi/1200 DPI: "<</HWResolution[1200 1200]>>setpagedevice"
*CloseUI: *Resolution

*OpenUI *ColorModel/Color Mode: PickOne
*OrderDependency: 10 AnySetup *ColorModel
*DefaultColorModel: RGB
*ColorModel RGB/Color: "<</cupsColorOrder 0/cupsColorSpace 1/cupsCompression 1/cupsBitsPerColor 8>>setpagedevice"
*ColorModel Gray/Grayscale: "<</cupsColorOrder 0/cupsColorSpace 0/cupsCompression 1/cupsBitsPerColor 8>>setpagedevice"
*CloseUI: *ColorModel

*cupsIPPSupplies: True
*cupsLanguages: "en"

*% Map IPP print-color-mode to ColorModel so Android/iOS color
*% choices (monochrome / color) are applied correctly.
*APPrinterPreset Color/Color: "*ColorModel RGB"
*APPrinterPreset Grayscale/Grayscale: "*ColorModel Gray"
PPEOF
    fi
    
    # Add the printer
    local share_opt="printer-is-shared=$PRINTER_SHARED"
    log_info "Adding printer to CUPS..."
    sudo lpadmin -p "$PRINTER_NAME" \
        -v "$PRINTER_URI" \
        -P "$ppd_file" \
        -E \
        -o "$share_opt"

    # Set color mode options so Android/IPP clients can switch
    # between color and monochrome printing.
    sudo lpadmin -p "$PRINTER_NAME" \
        -o print-color-mode-default=color \
        -o print-color-mode-supported=color,monochrome \
        -o ColorModel=RGB

    # Verify the installed PPD and Brother filter
    local installed_ppd="/etc/cups/ppd/${PRINTER_NAME}.ppd"
    if [[ -f "$installed_ppd" ]]; then
        # Ensure no stale cupsFilter2 entries from previous installs
        if grep -q 'cupsFilter2.*brother_grayscale_prefilter' "$installed_ppd"; then
            sudo sed -i '/cupsFilter2.*brother_grayscale_prefilter/d' "$installed_ppd"
        fi
        # Repair pre-existing installs whose PPD predates the staged fix above
        # (also covers the lpinfo -m driver path, which has no staged PPD).
        ensure_valid_resolution "$installed_ppd"
    fi

    # Debug: verify PPD options are visible to CUPS

    # Gate §6: filter + config must be sane before this queue opens.
    ensure_filter_ready || return 1

    # Set as default printer
    sudo lpadmin -d "$PRINTER_NAME"
    
    # Enable the printer
    sudo cupsenable "$PRINTER_NAME"
    sudo cupsaccept "$PRINTER_NAME"

    # Pin the stable UUID so re-installs never rotate the printer identity
    ensure_stable_uuid
    
    log_info "Printer configured successfully."
}

# ensure_color_renderer: default the PDF->PostScript renderer to Ghostscript.
# Proven 2026-12-07 (see PLAN_COLOR_CONVERSION.md): the chain is
# pdftopdf -> pdftops (Poppler default) -> brlpdwrapperdcp130c -> usb, and
# Poppler pdftops cannot produce grayscale PostScript, so B&W jobs
# (print-color-mode=monochrome) log "Poppler is not able to convert to
# grayscale/monochrome PostScript" and print in color / dither wrong - even
# though the BRMonoColor=BrMono option translation (grayscale patch above)
# arrives correctly. Rendering and option translation are orthogonal.
# cups-filters pdftops (1.28.x, verified on Pi via strings: accepted values
# gs/pdftops/mupdf/hybrid) honors the JOB option "pdftops-renderer" but
# defines NO PPD keyword, so the only persistent route is a per-queue
# default: lpadmin -p <queue> -o pdftops-renderer=gs. Queue defaults ride
# along as job options; per-job -o pdftops-renderer= still overrides.
# (The Poppler engine's keyword is "pdftops" - the filter binary's name, not
# "poppler": an invalid value is rejected with 'Invalid value for
# "pdftops-renderer"' and falls back to Poppler behavior. Proven 2026-12-07
# with Job 74.)
# Idempotent: skips lpadmin when the default already matches. No CUPS
# restart needed (no cupsd.conf change). Rollback: lpadmin -p <queue> -R
# pdftops-renderer (or COLOR_RENDERER=poppler and re-run).
# COLOR_RENDERER env forces a value (gs|mupdf|pdftops|hybrid, with poppler
# accepted as an alias for pdftops) - used by tests and as an explicit
# override/rollback knob; when unset, auto-detect prefers
# gs, then mupdf (mutool), else warns and leaves Poppler in place.
# ensure_brcups_cache: skip the 11s qemu brcupsconfpt1 call on repeated jobs.
# Proven 2026-12-08 (see PLAN_SPEED_OPTIMIZATION.md §1/§3.1): the i386
# brcupsconfpt1 takes 10.4-11.0s under qemu-user-static on Pi 2B for every
# job, even when CUPSOPTION is identical to the previous job (the common
# phone-reprint case). The RCFILE it writes persists, so re-running with
# identical options is pure overhead. This patch wraps the brcupsconfpt1
# block in brlpdwrapperdcp130c.real with a cache check:
# /var/cache/brother_dcp130c_last_opts holds the NORMALIZED last CUPSOPTION
# (volatile job-uuid/time-at/date-time/document-name-supplied stripped -
# they differ per job but never affect RCFILE, so exact-string caching would
# never hit); on hit the 11s binary is skipped entirely. On miss (or first
# run) the binary runs and the cache is updated. Idempotent
# (marker-guarded, v1->v2 auto-upgrade), check-only when already patched.
# Accepts explicit filter path (tests); defaults to both known filter
# locations. Rollback: delete the marker block or restore
# ${filter}.bak-brcups-cache.
ensure_brcups_cache() {
    local filter_real="${1:-}"
    local candidates=()
    if [[ -n "$filter_real" ]]; then
        candidates=("$filter_real")
    else
        candidates=(/usr/lib/cups/filter/brlpdwrapperdcp130c.real /usr/libexec/cups/filter/brlpdwrapperdcp130c.real)
    fi
    local f
    for f in "${candidates[@]}"; do
        if [[ ! -f "$f" ]]; then
            continue
        fi
        local use_sudo=""
        if [[ "$f" == /usr/* || "$f" == /etc/* ]] && [[ $EUID -ne 0 ]]; then
            use_sudo="sudo"
        fi
        # Migrate lp-unwritable cache path (/var/cache is root-only; lp
        # runs filters and silently failed to write). CUPS cache dir is
        # root:lp 0770 and lp-writable (proven live 2026-12-08, job 80
        # completed but cache file missing).
        if grep -q '/var/cache/brother_dcp130c_last_opts' "$f" 2>/dev/null; then
            $use_sudo sed -i 's|/var/cache/brother_dcp130c_last_opts|/var/cache/cups/brother_dcp130c_last_opts|g' "$f" 2>/dev/null || \
                sed -i 's|/var/cache/brother_dcp130c_last_opts|/var/cache/cups/brother_dcp130c_last_opts|g' "$f" || true
            log_info "Migrated BRCUPS cache path to lp-writable /var/cache/cups in $f."
        fi
        if grep -q 'BRCUPS cache v2' "$f" 2>/dev/null && grep -q '/var/cache/cups/brother_dcp130c_last_opts' "$f" 2>/dev/null; then
            log_info "BRCUPS cache already installed in $f."
            continue
        fi
        local has_v1=0
        if grep -q 'BRCUPS cache' "$f" 2>/dev/null; then
            has_v1=1
        fi
        if [[ "$has_v1" -eq 0 ]] && ! grep -q 'brcupsconfpt1' "$f" 2>/dev/null; then
            log_warn "No brcupsconfpt1 block in $f; skipping cache patch."
            continue
        fi
        local use_sudo=""
        if [[ "$f" == /usr/* || "$f" == /etc/* ]] && [[ $EUID -ne 0 ]]; then
            use_sudo="sudo"
        fi
        $use_sudo cp -n "$f" "${f}.bak-brcups-cache" 2>/dev/null || true
        local tmp
        tmp=$(mktemp)
        # Python for exact block replacement (avoids sed quoting hell).
        FILTER_REAL="$f" python3 - "$f" "$tmp" << 'PYEOF'
import sys
src, dst = sys.argv[1], sys.argv[2]
with open(src) as fh:
    content = fh.read()
old_v1 = '''# --- BRCUPS cache (speed): skip 11s qemu when options unchanged ---
_BRCUPS_CACHE="/var/cache/brother_dcp130c_last_opts"
_BRCUPS_HIT=0
if [ -f "$_BRCUPS_CACHE" ] && [ -f "/usr/local/Brother/Printer/dcp130c/inf/brdcp130crc" ]; then
  if [ "$(cat "$_BRCUPS_CACHE" 2>/dev/null)" = "$CUPSOPTION" ]; then
    _BRCUPS_HIT=1
  fi
fi
if [ "$_BRCUPS_HIT" = "0" ]; then
if [ -e "/usr/local/Brother/Printer/dcp130c/cupswrapper/brcupsconfpt1" ]; then
  if [ $DEBUG = 0 ]; then
     /usr/local/Brother/Printer/dcp130c/cupswrapper/brcupsconfpt1  DCP130C  $PPDC 0 "$CUPSOPTION" "dcp130c">> /dev/null
  else
     /usr/local/Brother/Printer/dcp130c/cupswrapper/brcupsconfpt1  DCP130C  $PPDC $LOGCLEVEL "$CUPSOPTION" "dcp130c">>$LOGFILE
  fi
fi
  printf '%s' "$CUPSOPTION" > "$_BRCUPS_CACHE" 2>/dev/null || true
fi
# --- End BRCUPS cache ---'''
old_clean = '''if [ -e "/usr/local/Brother/Printer/dcp130c/cupswrapper/brcupsconfpt1" ]; then
  if [ $DEBUG = 0 ]; then
     /usr/local/Brother/Printer/dcp130c/cupswrapper/brcupsconfpt1  DCP130C  $PPDC 0 "$CUPSOPTION" "dcp130c">> /dev/null
  else
     /usr/local/Brother/Printer/dcp130c/cupswrapper/brcupsconfpt1  DCP130C  $PPDC $LOGCLEVEL "$CUPSOPTION" "dcp130c">>$LOGFILE
  fi
fi'''
new = '''# --- BRCUPS cache v2 (speed): skip 11s qemu when effective options unchanged ---
# Normalized key: volatile per-job tokens (job-uuid/time-at/date-time/
# document-name-supplied/originating-host-name) differ every job but never
# affect RCFILE, so exact-string caching would never hit. Strip them.
# Path is /var/cache/cups (root:lp 0770, lp-writable; /var/cache is
# root-only and the lp filter user silently fails there - job 80 proof).
_BRCUPS_CACHE="/var/cache/cups/brother_dcp130c_last_opts"
_brcups_norm() {
  printf '%s' "$1" | sed -e 's/job-uuid=[^ ]*//g' -e 's/date-time-at-[^ ]*//g' -e 's/time-at-[^ ]*//g' -e 's/document-name-supplied=[^ ]*//g' -e 's/job-originating-host-name=[^ ]*//g' | tr -s ' ' | sed -e 's/^ //;s/ $//'
}
_BRCUPS_KEY="$(_brcups_norm "$CUPSOPTION")"
_BRCUPS_HIT=0
if [ -f "$_BRCUPS_CACHE" ] && [ -f "/usr/local/Brother/Printer/dcp130c/inf/brdcp130crc" ]; then
  if [ "$(cat "$_BRCUPS_CACHE" 2>/dev/null)" = "$_BRCUPS_KEY" ]; then
    _BRCUPS_HIT=1
  fi
fi
if [ "$_BRCUPS_HIT" = "0" ]; then
if [ -e "/usr/local/Brother/Printer/dcp130c/cupswrapper/brcupsconfpt1" ]; then
  if [ $DEBUG = 0 ]; then
     /usr/local/Brother/Printer/dcp130c/cupswrapper/brcupsconfpt1  DCP130C  $PPDC 0 "$CUPSOPTION" "dcp130c">> /dev/null
  else
     /usr/local/Brother/Printer/dcp130c/cupswrapper/brcupsconfpt1  DCP130C  $PPDC $LOGCLEVEL "$CUPSOPTION" "dcp130c">>$LOGFILE
  fi
fi
  printf '%s' "$_BRCUPS_KEY" > "$_BRCUPS_CACHE" 2>/dev/null || true
fi
# --- End BRCUPS cache v2 ---'''
if old_v1 in content:
    content = content.replace(old_v1, new, 1)
elif old_clean in content:
    content = content.replace(old_clean, new, 1)
else:
    raise SystemExit("brcupsconfpt1 block not found (neither v1 nor clean)")
with open(dst, "w") as out:
    out.write(content)
PYEOF
        if [[ -n "$use_sudo" ]]; then
            $use_sudo cp "$tmp" "$f" 2>/dev/null || cp "$tmp" "$f"
        else
            cp "$tmp" "$f"
        fi
        rm -f "$tmp"
        log_info "Installed BRCUPS cache in $f (skips 11s qemu on repeated options)."
    done
}

# ensure_resolution_mapping: restore driver resolution control (speed).
# Proven 2026-12-08 (see PLAN_SPEED_OPTIMIZATION.md §2): ensure_valid_resolution
# renamed PPD choices to numeric DPI to silence CUPS `Bad resolution`, but the
# i386 brcupsconfpt1 only understands stock RResolution names, so it ignores
# `Resolution=300dpi` and leaves RCFILE at 600/Normal (job 79 proven). Selection
# is dead and every job pays full 600dpi cost (92MB PPM, 24s qemu, 1.9MB USB).
# This patch inserts a native fixup in brlpdwrapperdcp130c.real AFTER the BRCUPS
# cache block (runs on hit AND miss): it maps CUPSOPTION Resolution to RCFILE:
# 150dpi->150/Draft (227KB, 7-9s), 300dpi->300/Fast (785-907KB, 12-18s),
# 600dpi->600/Normal (1.7MB, 24s). Unknown/unsupported (600x600/Fine,
# 600x1200/Photo, 1200/Highest - all hang >30s with current psconvertij2)
# fall back to 600/Normal. Idempotent, backup .bak-resolution-map.
ensure_resolution_mapping() {
    local filter_real="${1:-}"
    local candidates=()
    if [[ -n "$filter_real" ]]; then
        candidates=("$filter_real")
    else
        candidates=(/usr/lib/cups/filter/brlpdwrapperdcp130c.real /usr/libexec/cups/filter/brlpdwrapperdcp130c.real)
    fi
    local f
    for f in "${candidates[@]}"; do
        if [[ ! -f "$f" ]]; then
            continue
        fi
        if grep -q 'Resolution mapping' "$f" 2>/dev/null; then
            log_info "Resolution mapping already installed in $f."
            continue
        fi
        if ! grep -q 'filterdcp130c' "$f" 2>/dev/null; then
            log_warn "No filterdcp130c call in $f; skipping resolution mapping."
            continue
        fi
        local use_sudo=""
        if [[ "$f" == /usr/* || "$f" == /etc/* ]] && [[ $EUID -ne 0 ]]; then
            use_sudo="sudo"
        fi
        $use_sudo cp -n "$f" "${f}.bak-resolution-map" 2>/dev/null || true
        local tmp
        tmp=$(mktemp)
        FILTER_REAL="$f" python3 - "$f" "$tmp" << 'PYEOF'
import sys
src, dst = sys.argv[1], sys.argv[2]
with open(src) as fh:
    content = fh.read()
anchor = 'cat    $INPUT_TEMP_PS | /usr/local/Brother/Printer/dcp130c/lpd/filterdcp130c'
assert anchor in content, "filterdcp130c call not found"
block = '''# --- Resolution mapping (speed): numeric DPI -> driver RResolution ---
# brcupsconfpt1 ignores Resolution=...dpi; fix RCFILE natively (no qemu).
_BR_RC="/usr/local/Brother/Printer/dcp130c/inf/brdcp130crc"
_BR_RES="600"; _BR_RRES="Normal"
case "$CUPSOPTION" in
  *Resolution=150dpi*) _BR_RES="150"; _BR_RRES="Draft" ;;
  *Resolution=300dpi*) _BR_RES="300"; _BR_RRES="Fast" ;;
  *Resolution=600dpi*|*) _BR_RES="600"; _BR_RRES="Normal" ;;
esac
if [ -f "$_BR_RC" ]; then
  sed -i -e "s/^Resolution=.*/Resolution=$_BR_RES/" -e "s/^RResolution=.*/RResolution=$_BR_RRES/" "$_BR_RC" 2>/dev/null || true
fi
# --- End Resolution mapping ---
'''
if block.strip() not in content:
    content = content.replace(anchor, block + anchor, 1)
with open(dst, "w") as out:
    out.write(content)
PYEOF
        if [[ -n "$use_sudo" ]]; then
            $use_sudo cp "$tmp" "$f" 2>/dev/null || cp "$tmp" "$f"
        else
            cp "$tmp" "$f"
        fi
        rm -f "$tmp"
        log_info "Installed resolution mapping in $f."
    done
}

# ensure_brcups_native: replace the 17-fork i386 config writer (11s/miss).
# Proven 2026-12-08 (Pi strace): brcupsconfpt1 forks /usr/bin/brprintconf_dcp130c
# once per option (17 forks for a default job: -pt/-corm/-sd/-bidir/...), each
# ~0.6s under qemu-user-static. brcups_native.py applies identical RCFILE
# updates in-process (<0.1s), validated dict-identical across a 7-case matrix
# (the 2 diffs are binary bugs it fixes: ignored Resolution= and Copies=).
# Installs the script to the cupswrapper dir, then patches the miss branch of
# the BRCUPS cache block in brlpdwrapperdcp130c.real: try native first, fall
# back to the i386 binary on exit 3 (unknown value) or any error. Cache-hit
# path unchanged (skips both). Idempotent, backup .bak-brcups-native.
ensure_brcups_native() {
    local filter_real="${1:-}"
    local src_script="${2:-}"
    local candidates=()
    if [[ -n "$filter_real" ]]; then
        candidates=("$filter_real")
    else
        candidates=(/usr/lib/cups/filter/brlpdwrapperdcp130c.real /usr/libexec/cups/filter/brlpdwrapperdcp130c.real)
    fi
    if [[ -z "$src_script" ]]; then
        src_script="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/brcups_native.py"
    fi
    local target="/usr/local/Brother/Printer/dcp130c/cupswrapper/brcupsconf_native"
    if [[ -f "$src_script" ]]; then
        if [[ -w "$(dirname "$target")" ]]; then
            cp "$src_script" "$target" 2>/dev/null || true
            chmod 755 "$target" 2>/dev/null || true
        else
            sudo cp "$src_script" "$target" 2>/dev/null || log_warn "Could not install brcups_native.py to $target."
            sudo chmod 755 "$target" 2>/dev/null || true
        fi
    else
        log_warn "brcups_native.py not found at $src_script; skipping native install."
        return 0
    fi
    local f
    for f in "${candidates[@]}"; do
        if [[ ! -f "$f" ]]; then
            continue
        fi
        if grep -q 'brcupsconf_native' "$f" 2>/dev/null; then
            log_info "Native brcups already wired in $f."
            continue
        fi
        if ! grep -q 'brcupsconfpt1' "$f" 2>/dev/null; then
            log_warn "No brcupsconfpt1 block in $f; skipping native wiring."
            continue
        fi
        local use_sudo=""
        if [[ "$f" == /usr/* || "$f" == /etc/* ]] && [[ $EUID -ne 0 ]]; then
            use_sudo="sudo"
        fi
        $use_sudo cp -n "$f" "${f}.bak-brcups-native" 2>/dev/null || true
        local tmp
        tmp=$(mktemp)
        FILTER_REAL="$f" python3 - "$f" "$tmp" << 'PYEOF'
import sys
src, dst = sys.argv[1], sys.argv[2]
with open(src) as fh:
    content = fh.read()
old = '''if [ -e "/usr/local/Brother/Printer/dcp130c/cupswrapper/brcupsconfpt1" ]; then
  if [ $DEBUG = 0 ]; then
     /usr/local/Brother/Printer/dcp130c/cupswrapper/brcupsconfpt1  DCP130C  $PPDC 0 "$CUPSOPTION" "dcp130c">> /dev/null
  else
     /usr/local/Brother/Printer/dcp130c/cupswrapper/brcupsconfpt1  DCP130C  $PPDC $LOGCLEVEL "$CUPSOPTION" "dcp130c">>$LOGFILE
  fi
fi'''
new = '''_BRCUPS_NATIVE="/usr/local/Brother/Printer/dcp130c/cupswrapper/brcupsconf_native"
_BRCUPS_NATIVE_OK=0
if [ -x "$_BRCUPS_NATIVE" ]; then
  if "$_BRCUPS_NATIVE" DCP130C "$PPDC" 0 "$CUPSOPTION" "dcp130c" >> /dev/null 2>&1; then
    _BRCUPS_NATIVE_OK=1
  fi
fi
if [ "$_BRCUPS_NATIVE_OK" = "0" ]; then
if [ -e "/usr/local/Brother/Printer/dcp130c/cupswrapper/brcupsconfpt1" ]; then
  if [ $DEBUG = 0 ]; then
     /usr/local/Brother/Printer/dcp130c/cupswrapper/brcupsconfpt1  DCP130C  $PPDC 0 "$CUPSOPTION" "dcp130c">> /dev/null
  else
     /usr/local/Brother/Printer/dcp130c/cupswrapper/brcupsconfpt1  DCP130C  $PPDC $LOGCLEVEL "$CUPSOPTION" "dcp130c">>$LOGFILE
  fi
fi
fi'''
if old not in content:
    raise SystemExit("brcupsconfpt1 block not found (cache v2 not installed?)")
content = content.replace(old, new, 1)
with open(dst, "w") as out:
    out.write(content)
PYEOF
        if [[ -n "$use_sudo" ]]; then
            $use_sudo cp "$tmp" "$f" 2>/dev/null || cp "$tmp" "$f"
        else
            cp "$tmp" "$f"
        fi
        rm -f "$tmp"
        log_info "Wired native brcups (fallback: i386 binary) in $f."
    done
}

ensure_color_renderer() {
    local printer="${PRINTER_NAME:-Brother_DCP_130C}"
    local want="${COLOR_RENDERER:-}"
    if [[ -z "$want" ]]; then
        if command -v gs >/dev/null 2>&1; then
            want="gs"
        elif command -v mutool >/dev/null 2>&1; then
            want="mupdf"
        else
            log_warn "No Ghostscript (gs) or MuPDF (mutool) found; leaving Poppler pdftops renderer (B&W jobs may warn)."
            return 0
        fi
    fi
    case "$want" in
        gs|mupdf|pdftops|hybrid) ;;
        poppler) want="pdftops" ;; # alias: the Poppler engine's keyword is the filter name
        *)
            log_warn "Ignoring unknown COLOR_RENDERER='$want' (want gs|mupdf|pdftops|hybrid)."
            return 0
            ;;
    esac
    local opts
    opts=$(lpoptions -p "$printer" 2>/dev/null || true)
    if [[ "$opts" == *"pdftops-renderer=$want "* || "$opts" == *"pdftops-renderer=$want" ]]; then
        log_info "PDF renderer already defaulted to '$want' on '$printer'."
        return 0
    fi
    if sudo lpadmin -p "$printer" -o "pdftops-renderer=$want" 2>/dev/null; then
        log_info "PDF renderer defaulted to '$want' on '$printer' (per-job -o pdftops-renderer= still overrides)."
    else
        log_warn "Could not set pdftops-renderer=$want on '$printer'; B&W jobs may keep the Poppler warning."
    fi
}

# Test print
test_print() {
    log_info "Testing printer..."
    
    # Check printer status
    lpstat -p "$PRINTER_NAME"
    
    # Ask user if they want to print a test page
    read -p "Do you want to print a test page? (y/n): " -n 1 -r
    echo
    
    if [[ $REPLY =~ ^[Yy]$ ]]; then
        # Create a simple test page
        cat > /tmp/test_page.txt << EOF
Brother DCP-130C Test Page
==========================

This is a test print from your Brother DCP-130C printer.

If you can read this, your printer is working correctly!

Date: $(date)
Hostname: $(hostname)
User: $USER

Congratulations! Your printer installation was successful.
EOF
        
        # Record CUPS error log position before printing
        local log_lines_before=0
        if [[ -f /var/log/cups/error_log ]]; then
            log_lines_before=$(wc -l < /var/log/cups/error_log 2>/dev/null || echo 0)
        fi

        # Temporarily enable CUPS debug logging to capture filter pipeline details
        local cups_log_level_changed=0
        local current_log_level="warn"
        if [[ "$DEBUG" == "1" ]]; then
            current_log_level=$(grep -i "^LogLevel" /etc/cups/cupsd.conf 2>/dev/null | awk '{print $2}' || echo "warn")
            if [[ "$current_log_level" != "debug" && "$current_log_level" != "debug2" ]]; then
                sudo sed -i "s/^LogLevel .*/LogLevel debug/" /etc/cups/cupsd.conf 2>/dev/null || true
                sudo systemctl restart cups 2>/dev/null || true
                sleep 2
                cups_log_level_changed=1
                # Update log position after restart
                if [[ -f /var/log/cups/error_log ]]; then
                    log_lines_before=$(wc -l < /var/log/cups/error_log 2>/dev/null || echo 0)
                fi
            fi
        fi
        
        # Print the test page
        log_info "Sending test page to printer..."
        local job_output
        job_output=$(lpr -P "$PRINTER_NAME" /tmp/test_page.txt 2>&1) || true
        
        # Wait for the job to be processed
        sleep 5
        
        # Show job status and diagnostics
        log_info "Test page sent. Checking job status..."
        
        local printer_status
        printer_status=$(lpstat -p "$PRINTER_NAME" 2>/dev/null || echo 'unknown')
        log_info "Printer status: $printer_status"
        
        # Show all recent jobs for this printer
        # Instrumentation: snapshot queue immediately so a 2nd job can be
        # proven queued (job IDs, timestamps, lpstat -o / lpq output).
        log_info "Queue snapshot at $(date -Is):"
        lpstat -o "$PRINTER_NAME" 2>&1 | while IFS= read -r line; do log_info "lpstat-o: $line"; done || true
        lpq -P "$PRINTER_NAME" 2>&1 | while IFS= read -r line; do log_info "lpq: $line"; done || true

        # Check CUPS error log for new entries since we sent the job
        if [[ -f /var/log/cups/error_log ]]; then
            local new_log_entries
            new_log_entries=$(tail -n +"$((log_lines_before + 1))" /var/log/cups/error_log 2>/dev/null || true)
            if [[ -n "$new_log_entries" ]]; then
                # Check for actual filter/backend errors (NOT normal client disconnects)
                if echo "$new_log_entries" | grep -qiE "\[Job [0-9]+\].*(not available|no such file|filter failed|exec format error|ld-linux|Could not open|cannot open shared object|libarmmem)" \
                    || echo "$new_log_entries" | grep -qP "\[Job [0-9]+\].*Sent 0 bytes"; then
                    log_warn "CUPS filter errors detected — the filter pipeline is not working correctly."
                    if echo "$new_log_entries" | grep -qiE "ld-linux|Could not open|cannot open shared object"; then
                        log_warn "Root cause: i386 shared libraries are missing or not found."
                        log_warn "The Brother driver binary cannot execute without them."
                        log_warn "Re-run this script to attempt automatic fix, or see README for manual steps."
                    elif echo "$new_log_entries" | grep -qiE "libarmmem"; then
                        log_warn "Root cause: ARM-specific preload library interfering with i386 emulation."
                        log_warn "Re-run this script — it will fix /etc/ld.so.preload automatically."
                    else
                        log_warn "This usually means the Brother i386 binary can't run on ARM."
                    fi
                fi
            fi
        fi

        # Wait for the print job to leave the queue before restarting CUPS
        # (restarting while the job is active would kill it)
        local wait_count=0
        while lpq -P "$PRINTER_NAME" 2>/dev/null | grep -q "active\|pending" && [[ $wait_count -lt 30 ]]; do
            sleep 2
            wait_count=$((wait_count + 1))
        done
        if [[ $wait_count -ge 30 ]]; then
            log_warn "Print job still in queue after 60 seconds. It may be stuck."
        fi

        # Restore CUPS log level if we changed it
        if [[ $cups_log_level_changed -eq 1 ]]; then
            sudo sed -i "s/^LogLevel .*/LogLevel $current_log_level/" /etc/cups/cupsd.conf 2>/dev/null || true
            sudo systemctl restart cups 2>/dev/null || true
        fi
        
        log_info "Test page sent to printer. Please check the printer output."
        log_info "If nothing printed, check CUPS logs: sudo tail -50 /var/log/cups/error_log"
    else
        log_info "Skipping test print."
    fi
}

# Cleanup
cleanup() {
    log_info "Cleaning up temporary files..."
    cd ~
    # Safety check: only remove if TMP_DIR is set and not empty
    if [[ -n "$TMP_DIR" && "$TMP_DIR" != "/" ]]; then
        rm -rf "$TMP_DIR"
        log_info "Cleanup complete."
    else
        log_warn "Skipping cleanup: TMP_DIR not properly set."
    fi
}

# Display printer information
display_info() {
    log_info "============================================"
    log_info "Brother DCP-130C Printer Installation Complete!"
    log_info "============================================"
    echo
    log_info "Printer Name: $PRINTER_NAME"
    log_info "Printer Status:"
    lpstat -p "$PRINTER_NAME" || true
    echo
    if [[ "$PRINTER_SHARED" == true ]]; then
        local ip_addr
        ip_addr=$(_ipp_lan_ip 2>/dev/null || true)
        log_info "Printer sharing: ENABLED"
        log_info "Other devices on the network can discover and use this printer."
        log_info "Android: The printer will appear automatically in the Default Print Service."
        log_info "         If you see stale/dead printers on Android, go to"
        log_info "         Settings > Apps > Default Print Service > Storage > Clear Cache"
        if [[ -n "$ip_addr" ]]; then
            log_info "CUPS web interface: http://${ip_addr}:631"
            log_info "Certificate onboarding (Polish, QR-ready): http://${ip_addr}/printercert/"
            log_info "QR sticker image: /usr/local/share/brother-printer-cert/printercert/qr.png"
        fi
    else
        log_info "Printer sharing: DISABLED (local only)"
    fi
    echo
    log_info "To print a file, use: lpr -P $PRINTER_NAME <filename>"
    log_info "To check printer status: lpstat -p $PRINTER_NAME"
    log_info "To view print queue: lpq -P $PRINTER_NAME"
    log_info "To see completed prints: lpstat -W completed -o $PRINTER_NAME"
    log_info "Persistent print log (every user print): /var/log/brother_dcp130c_prints.log"
    log_info "To manage printer: http://localhost:631"
    echo
    log_info "If you were added to the lpadmin group, you may need to log out and back in."
}

# Main installation process
main() {
    log_info "Starting Brother DCP-130C printer driver installation..."
    echo

    parse_encryption_args "$@" || exit 1
    log_info "IPP encryption mode: $ENCRYPTION_MODE (override with --encryption=unencrypted|self-signed)"
    
    check_root
    check_architecture
    ask_printer_sharing
    fix_broken_packages
    install_dependencies
    setup_cups_service
    create_temp_dir
    download_drivers
    extract_and_modify_drivers
    repackage_drivers
    install_drivers
    detect_printer
    configure_printer
    ensure_color_renderer
    setup_persistent_logging
    verify_ipp_encryption || true
    setup_cert_landing_page || true
    test_print
    cleanup

    # Final cleanup: remove any duplicate printers that may have been
    # re-created by CUPS restarts during installation.  This must be the
    # last step before displaying results.
    remove_duplicate_printers
    # Restart CUPS once more so it forgets the removed queues
    sudo systemctl restart cups 2>/dev/null || true
    # Brief pause to let CUPS settle, then verify
    sleep 2

    display_info
    
    log_info "Installation script completed successfully!"
}

# Run main function
main
