# Brother DCP-130C Printer Installation — Step-by-Step Guide

This document explains in detail what `install_printer.sh` does at every stage. The script automates the full installation of the Brother DCP-130C printer driver on a Raspberry Pi (ARM) system, from dependency installation through CUPS configuration and optional network sharing.

---

## Table of Contents

1. [Initialization](#1-initialization)
2. [Root & Architecture Checks](#2-root--architecture-checks)
3. [Printer Sharing Prompt](#3-printer-sharing-prompt)
4. [Fix Broken Packages](#4-fix-broken-packages)
5. [Install Dependencies](#5-install-dependencies)
6. [Set Up CUPS Service](#6-set-up-cups-service)
7. [Download Drivers](#7-download-drivers)
8. [Extract & Modify Drivers for ARM](#8-extract--modify-drivers-for-arm)
9. [Repackage Drivers](#9-repackage-drivers)
10. [Install Drivers](#10-install-drivers)
11. [Detect Printer](#11-detect-printer)
12. [Configure Printer in CUPS](#12-configure-printer-in-cups)
13. [Test Print](#13-test-print)
14. [Cleanup](#14-cleanup)
15. [Display Summary](#15-display-summary)
16. [IPP Encryption Mode](#16-ipp-encryption-mode)

---

## 1. Initialization

**What happens:** The script sets up its environment before doing any real work.

- **`set -e`** — Enables "exit on error" so any failing command stops the script immediately rather than continuing in a broken state.
- **Debug mode** — Checks for `--debug` flag or `DEBUG=1` environment variable. When enabled, the script emits verbose `[DEBUG]` messages to stderr showing internal state, command outputs, and decision points.
- **Color codes** — Defines ANSI color escape sequences for the four log levels:
  - `[INFO]` (green) — normal progress messages
  - `[WARN]` (yellow) — non-fatal issues
  - `[ERROR]` (red) — fatal problems
  - `[DEBUG]` (cyan) — verbose diagnostics (only shown in debug mode)
- **Variables** — Sets:
  - `PRINTER_NAME="Brother_DCP_130C"` — the canonical CUPS queue name
  - `TMP_DIR="/tmp/brother_dcp130c_install"` — working directory for downloads
  - `PRINTER_SHARED=false` — whether to enable network sharing (set later by user prompt)
- **Driver URLs** — Defines arrays of download URLs for the LPR driver (`dcp130clpr-1.0.1-1.i386.deb`) and CUPS wrapper driver (`dcp130ccupswrapper-1.0.1-1.i386.deb`). Multiple mirrors are listed because Brother has moved files across domains over the years; the Internet Archive is included as a last resort.

---

## 2. Root & Architecture Checks

### `check_root()`

Checks the effective user ID (`$EUID`). If running as root, logs a note; otherwise warns that `sudo` will be needed for privileged commands. The script works either way — it uses `sudo` for individual commands rather than requiring root for the entire script.

### `check_architecture()`

Runs `uname -m` to detect the CPU architecture. The script is designed for:
- `armv7l` — Raspberry Pi 2/3/4 (32-bit)
- `armv6l` — Raspberry Pi Zero/1
- `aarch64` — Raspberry Pi 3/4/5 (64-bit)

If a non-ARM architecture is detected, the user is warned and asked whether to continue.

---

## 3. Printer Sharing Prompt

### `ask_printer_sharing()`

Asks the user whether to enable printer sharing on the local network. If the user answers **yes**, `PRINTER_SHARED` is set to `true`, which later triggers:
- CUPS configuration to listen on all network interfaces
- Avahi/Bonjour daemon installation for mDNS printer discovery
- The printer queue is marked as shared in CUPS

If **no**, the printer is only accessible locally on the Raspberry Pi.

---

## 4. Fix Broken Packages

### `fix_broken_packages()`

**Why this is needed:** A previous failed installation can leave Brother packages (e.g., `dcp130clpr`, `dcp130ccupswrapper`) in a broken dpkg state ("needs to be reinstalled", "half-installed", "half-configured", or "unpacked"). This blocks ALL `apt-get` operations on the system.

**What it does, step by step:**

1. Iterates through the four package variants: `dcp130clpr`, `dcp130ccupswrapper`, `dcp130clpr:i386`, `dcp130ccupswrapper:i386`
2. For each, checks `dpkg -s` for broken status indicators
3. If broken:
   - **Neutralizes maintainer scripts** — Replaces `preinst`, `postinst`, `prerm`, `postrm` with simple `exit 0` scripts. This is necessary because the original scripts may reference `/etc/init.d/lpd` which doesn't exist on modern systems, causing dpkg to fail.
   - **Attempts aggressive purge** — Runs `dpkg --purge --force-all`
   - **Last resort: manual database cleanup** — If dpkg purge fails, directly removes the package's info files from `/var/lib/dpkg/info/` and edits `/var/lib/dpkg/status` to remove the package entry
4. After cleanup, runs `apt-get install -f` to fix remaining dependency issues
5. Verifies `apt-get check` passes

---

## 5. Install Dependencies

### `install_dependencies()`

Runs `apt-get update` and then installs the required packages:

| Package | Purpose |
|---------|---------|
| `cups` | The CUPS print server |
| `cups-client` | Command-line CUPS tools (`lpr`, `lpstat`, etc.) |
| `cups-bsd` | BSD printing compatibility (`lpr`, `lpq`) |
| `libcups2` (or `libcups2t64`) | CUPS client library |
| `libcupsimage2` (or `libcupsimage2t64`) | CUPS image library |
| `printer-driver-all` | Common printer drivers |
| `ghostscript` | PostScript/PDF interpreter |
| `psutils` | PostScript utilities |
| `a2ps` | Text-to-PostScript converter |

**Package name resolution:** On newer Debian/Raspbian (Trixie+), some libraries were renamed with a `t64` suffix (e.g., `libcups2` → `libcups2t64`). The `resolve_package()` function detects which variant is available by:
1. Checking if the original or t64 variant is already installed (`is_package_installed()`)
2. Querying `apt-cache policy` for available candidates
3. Falling back to the original name if neither is found

---

## 6. Set Up CUPS Service

### `setup_cups_service()`

**Basic setup:**
1. Enables and starts the CUPS systemd service
2. Adds the current user to the `lpadmin` group (needed for printer administration)

**If printer sharing is enabled (`PRINTER_SHARED=true`):**

The function modifies `/etc/cups/cupsd.conf`:

| Change | Purpose |
|--------|---------|
| `Listen localhost:631` → `Port 631` | Listen on all network interfaces, not just localhost |
| Add `ServerAlias *` | Accept requests using any hostname (fixes Android "printing service is not enabled" error caused by mDNS hostname mismatch) |
| `Browsing On` | Enable CUPS printer browsing |
| `BrowseLocalProtocols dnssd` | Advertise printers via DNS-SD/mDNS |
| Add `Allow @LOCAL` to `<Location />` and `<Location /printers>` | Allow LAN clients to access the printer |

Then installs and enables **Avahi daemon** for mDNS/Bonjour printer discovery, and restarts CUPS to apply changes.

**IPP encryption:** after the `ServerAlias` block the script calls `ensure_ipp_encryption_mode()` (see [16. IPP Encryption Mode](#16-ipp-encryption-mode)). The mode is selected with `--encryption=unencrypted` (default) or `--encryption=self-signed`. Even for local-only installs the function runs once at the end of `setup_cups_service()` so `DefaultEncryption IfRequested` is always present.

---

## 7. Download Drivers

### `download_drivers()`

Downloads two `.deb` files from Brother's servers:

1. **LPR driver** (`dcp130clpr-1.0.1-1.i386.deb`) — Contains the core printer filter binaries and configuration
2. **CUPS wrapper** (`dcp130ccupswrapper-1.0.1-1.i386.deb`) — Contains the CUPS filter wrapper script, PPD template, and cupswrapper setup script

### `try_download()`

For each file, tries multiple URLs in order until one succeeds:
1. `download.brother.com` (HTTPS)
2. `download.brother.com` (HTTP)
3. `www.brother.com/pub/bsc/linux/dlf/`
4. `web.archive.org` (Internet Archive fallback)

After downloading, validates the file is a real Debian package (not an HTML error page) using the `file` command.

---

## 8. Extract & Modify Drivers for ARM

### `extract_and_modify_drivers()`

The Brother drivers are built for i386 (x86 32-bit). This step modifies them to install on ARM:

1. **Extracts both `.deb` packages** using `dpkg-deb -x` (data) and `dpkg-deb -e` (control files)

2. **Changes architecture** — In both `DEBIAN/control` files, replaces `Architecture: i386` with `Architecture: all`. This lets dpkg install the package on any architecture.

3. **Removes placeholder conflict** — The CUPS wrapper control file has `Conflicts: CONFLICT_PACKAGE` (a Brother build artifact). This is removed.

4. **Patches `/etc/init.d/lpd` references** — Brother's maintainer scripts reference `/etc/init.d/lpd` which doesn't exist on modern systems (systemd). All such references are replaced with `/bin/true`.

5. **Patches `lpadmin` calls** — The `patch_lpadmin_calls()` function comments out all `lpadmin` invocations in:
   - CUPS wrapper postinst/prerm scripts
   - The cupswrapper script itself (`cupswrapperdcp130c`)
   
   This prevents Brother's scripts from auto-creating a printer named "DCP130C", which would conflict with our canonical name "Brother_DCP_130C". The script uses its own `configure_printer()` function instead.

---

## 9. Repackage Drivers

### `repackage_drivers()`

Rebuilds both modified packages using `dpkg-deb -b`:
- `dcp130clpr_arm.deb` — Modified LPR driver
- `dcp130ccupswrapper_arm.deb` — Modified CUPS wrapper

---

## 10. Install Drivers

### `install_drivers()`

This is the most complex step, handling the actual driver installation and i386 binary compatibility:

1. **Cleans up broken package state** from any previous installs
2. **Installs both `.deb` packages** using `dpkg -i --force-all`
3. **Fixes dependencies** with `apt-get install -f`
4. **Patches the installed cupswrapper script** — Re-applies `/etc/init.d/lpd` and `lpadmin` patches to the now-installed file at `/usr/local/Brother/Printer/dcp130c/cupswrapper/cupswrapperdcp130c`
5. **Re-runs the cupswrapper script** to ensure the CUPS filter pipeline (PPD + filter scripts) is set up correctly
6. **Removes duplicate printers** created by the cupswrapper script

### `remove_duplicate_printers()`

Brother's cupswrapper script creates a printer named "DCP130C" via `lpadmin`. Despite our patches, this can happen if the postinst ran before patches took effect, or from a previous install. This function:

1. Checks for known name variants: `DCP130C`, `dcp130c`, `DCP-130C`, `Brother-DCP-130C`
2. Scans all CUPS printers for any DCP-130C pattern match (case-insensitive)
3. Removes any that don't match our canonical `Brother_DCP_130C` name
4. Cleans up orphan PPD files to prevent CUPS from recreating removed queues

### i386 Binary Support

The LPR driver contains actual i386 ELF binaries (e.g., `brdcp130cfilter`, `brprintconfdcp130c`). On ARM, these need:

1. **`qemu-user-static`** — Provides binfmt_misc i386 emulation
2. **i386 dynamic linker** (`/lib/ld-linux.so.2`) — Downloaded from Debian's libc6 i386 package
3. **i386 C library** (`/lib/i386-linux-gnu/libc.so.6`) — Extracted from the same package
4. **Library path registration** — Creates `/etc/ld.so.conf.d/i386-linux-gnu.conf`
5. **ARM preload fix** — Comments out `libarmmem` in `/etc/ld.so.preload` to prevent errors under qemu

After installing i386 support, the script re-checks all Brother binaries to verify they can execute.

### Grayscale Patch

Patches the Brother filter script (`brlpdwrapperdcp130c`) to translate CUPS color mode options to Brother's proprietary `BRMonoColor` option. When Android/iOS sends `print-color-mode=monochrome`, CUPS maps it to `ColorModel=Gray` (standard PPD), but the Brother driver only reads `BRMonoColor`. The patch detects `ColorModel=Gray` or `print-color-mode=monochrome` in CUPS job options and injects `BRMonoColor=BrMono`.

---

## 11. Detect Printer

### `detect_printer()`

Verifies the printer is connected:
1. Runs `lsusb` to check for a Brother device on USB
2. Runs `lpinfo -v` to check if CUPS has discovered the printer backend

---

## 12. Configure Printer in CUPS

### `configure_printer()`

Sets up the printer queue in CUPS:

1. **Removes duplicate printers** (again, in case CUPS restarts recreated them)
2. **Detects the printer URI** — Queries `lpinfo -v` for `Brother.*DCP-130C`. Falls back to `usb://Brother/DCP-130C` if auto-detection fails.
3. **Finds the PPD file** — Searches common locations:
   - `/usr/share/cups/model/Brother/brother_dcp130c_printer_en.ppd`
   - Dynamic search via `find` and `lpinfo -m`
4. **Patches the PPD** — Adds `APPrinterPreset` entries for print-color-mode mapping (allows Android/iOS to switch between color and monochrome)
5. **Generates a fallback PPD** — If no Brother PPD is found, generates a basic PPD with standard page sizes, resolutions, and color modes
6. **Creates or updates the printer queue** — Uses `lpadmin -p` with the PPD, URI, and sharing options. If the queue already exists it is updated in place (no delete), preserving the CUPS `printer-uuid`.
7. **Sets color mode defaults** — Configures `print-color-mode-supported=color,monochrome`
8. **Sets as default printer** and enables the queue
9. **Pins stable UUID** — resolves the per-machine UUID (live `printers.conf` UUID wins, else persisted `/etc/brother_dcp130c_printer_uuid`, else a fresh generated one that is then persisted) and writes it to `/etc/cups/printers.conf` (with CUPS stopped) so re-installs never rotate the printer identity and Android stops accumulating RESTORED phantom entries.

### `ensure_color_renderer()`

Runs right after `configure_printer()` in `main()`. Defaults the per-queue
PDF→PostScript renderer to Ghostscript:

- **Why:** the chain is `pdftopdf → pdftops (Poppler default) →
  brlpdwrapperdcp130c → usb`, and Poppler `pdftops` cannot produce grayscale
  PostScript. B&W jobs (`print-color-mode=monochrome`) logged `Poppler is not
  able to convert to grayscale/monochrome PostScript` and printed in color /
  dithered wrong — even though the `BRMonoColor=BrMono` option translation
  arrives correctly (rendering vs option are orthogonal; the grayscale patch
  is untouched).
- **How:** `lpadmin -p Brother_DCP_130C -o pdftops-renderer=gs`. Verified on
  the Pi (cups-filters 1.28.17) that `pdftops` honors the **job** option
  `pdftops-renderer` (accepted values `gs/pdftops/mupdf/hybrid`, from binary
  strings) but defines **no PPD keyword** — so a per-queue default is the
  only persistent route. Queue defaults ride along as job options; per-job
  `-o pdftops-renderer=` still overrides.
- **Selection:** `COLOR_RENDERER` env forces `gs|mupdf|pdftops|hybrid`
  (`poppler` accepted as an alias for `pdftops`, the engine's real keyword)
  as an explicit override; when unset, auto-detect
  prefers `gs`, then `mupdf` (`mutool`), else warns and leaves Poppler.
  Idempotent (skips `lpadmin` when already set), no CUPS restart needed.
  Rollback: `lpadmin -p Brother_DCP_130C -R pdftops-renderer` (or
  `COLOR_RENDERER=pdftops` and re-run).
- **Proven 2026-12-07:** with the default set, a B&W PDF (`-o
  print-color-mode=monochrome`) completes with zero Poppler warnings; the
  same file with explicit `-o pdftops-renderer=poppler` reproduces the
  warning (mechanism check); a color print completes unchanged.

### `ensure_page_log()`

Called at the start of `setup_persistent_logging()`. The Pi shipped a bare
`PageLogFormat` line (no value), so CUPS wrote no `/var/log/cups/page_log`
and per-page accounting was silently off. The function writes exactly one
CUPS-default line
`PageLogFormat "%p %u %j %T %P %C %{job-billing} %{job-originating-host-name} %{job-name} %{media} %{sides}"`
(replaces bare/wrong values, appends when missing, no-op when already set).
No restart of its own — `setup_persistent_logging()` restarts CUPS once after.
Proven 2026-12-07: bare line on line 9 replaced, `page_log` appears after the next job.

### `ensure_valid_resolution()`

Called in `configure_printer()` on the staged PPD before `lpadmin` (via a
`/tmp` copy — vendor files under `/usr/share` are never edited in place)
and on the installed `/etc/cups/ppd/<queue>.ppd` after queue setup (repairs
pre-existing installs and the `lpinfo -m` driver path, which has no staged
PPD). The stock Brother DCP-130C PPD names its quality modes
`Draft/Fast/Normal/Fine/Photo/Highest` (TAB-separated, empty snippets —
the backend handles quality internally), and CUPS 2.4 logs `Bad resolution`
for each on every reload. The function rewrites only the choice names to
`150dpi/300dpi/600dpi/600x600dpi/600x1200dpi/1200dpi`, keeps translations
(`Fast`, `Fast Normal`, …) and empty snippets byte-identical, and sets
`*DefaultResolution: 600dpi` — zero driver-behavior change. Idempotent
(all-numeric PPDs left byte-identical; PPDs without a `*Resolution` block,
e.g. this repo's generated fallback, untouched). Verify live with
`sudo systemctl restart cups` then `grep -i 'Bad resolution'`
`/var/log/cups/error_log` — zero new lines. (Note: `reload` is not
applicable to this Pi's cups unit; restart everywhere.)

### `ensure_filter_ready()`

Gate in `configure_printer()` on both queue-open paths (main `lpadmin -P`
path and the `lpinfo -m` driver path), immediately before `cupsenable` /
`cupsaccept`. Checks the Brother filter exists AND is executable (both
known locations), then `cupsd -t` for config syntax. Either failure returns
1 and the queue is never opened — jobs accepted into a filterless window
die in the backend (the Dec 4 `brlpdwrapperdcp130c not available` incident).
Check-only, mutates nothing; in-place updates make the window rare, but
first-time installs still cross it. Accepts explicit paths (tests).

### `ensure_brcups_cache()`

Speed fix (see `PLAN_SPEED_OPTIMIZATION.md` §3.1/§6): the i386
`brcupsconfpt1` costs 10–11s under `qemu-user-static` on Pi 2B for *every*
job, even when the effective CUPS options match the previous job (the
common phone-reprint case). The RCFILE it writes persists, so re-running is
pure overhead. The function patches `brlpdwrapperdcp130c(.real)` to cache
the NORMALIZED last `CUPSOPTION` in
`/var/cache/cups/brother_dcp130c_last_opts` (root:lp 0770, lp-writable —
`/var/cache` itself is root-only and the lp filter user silently fails
there, proven by job 80): volatile per-job tokens (`job-uuid`,
`date-time-at-*`, `time-at-*`, `document-name-supplied`,
`job-originating-host-name`) are stripped before comparing, or the cache
would never hit. On hit the binary is skipped, on miss it runs and the
cache is updated. Called after the grayscale patch in `install_drivers()`
and after the shim in `setup_persistent_logging()` (covers upgrades;
v1→v2 auto-upgrade + path migration included). Idempotent
(marker-guarded), backup `${filter}.bak-brcups-cache`. Proven 2026-12-08
in production: identical text jobs 81→82 went 27s→15s (12s saved), zero
errors, `page_log` + `START/END exit=0`.

### `ensure_resolution_mapping()`

Speed + correctness fix (see `PLAN_SPEED_OPTIMIZATION.md` §2/§6):
`ensure_valid_resolution()` renames PPD choices to numeric DPI, but the
i386 `brcupsconfpt1` only understands stock `RResolution` names, so it
ignores `Resolution=300dpi` and leaves the RCFILE at 600/Normal (job 79
proven — selection dead, every job pays full 600dpi cost). The function
patches `brlpdwrapperdcp130c(.real)` with a native fixup that runs after
the BRCUPS cache block (hit and miss): `150dpi→150/Draft`,
`300dpi→300/Fast`, default `600/Normal`; unsupported
`600x600/600x1200/1200` fall back to 600/Normal (they hang >30s).
`ensure_valid_resolution()` now emits only the 3 valid choices.
Proven 2026-12-08: job 83 `-o Resolution=300dpi` wrote `300/Fast`,
completed 21s vs 27s at 600 with zero errors; user eyeball of the 300dpi
page confirmed readable 2026-12-08 (reprint jobs 93–95).

### `ensure_brcups_native()`

Miss-path fix (see `PLAN_SPEED_OPTIMIZATION.md` §7): even with the cache,
every first-seen option combo paid 11s (17 qemu forks: strace-proven
`brprintconf_dcp130c -pt/-corm/-sd/...` per option). `brcups_native.py`
(Python3, stdlib only) applies identical RCFILE updates in-process;
the miss branch tries it first and falls back to the i386 binary on exit 3
(unknown value) or error. Installed to
`.../cupswrapper/brcupsconf_native` (755). Parity matrix 5/7 identical;
the 2 diffs fix binary bugs (ignored `Resolution=`/`Copies=` — multi-copy
printed 1 page before). Proven live: miss job 86 in 16s (was 27s);
`lp -n 2` writes `Copies=2` and completes (eyeball confirmed 2026-12-08).
Idempotent, backup `.bak-brcups-native`.

---

## 13. Test Print

### `test_print()`

1. Shows printer status via `lpstat`
2. Asks the user if they want to print a test page
3. If yes:
   - Creates a simple text test page in `/tmp/test_page.txt`
   - In debug mode, temporarily enables CUPS debug logging
   - Sends the test page via `lpr -P Brother_DCP_130C`
   - Waits for the job to be processed and shows status
   - Checks CUPS error log for filter/backend errors and reports diagnostics
   - Restores original CUPS log level if changed

---

## 14. Cleanup

### `cleanup()`

Removes the temporary working directory (`/tmp/brother_dcp130c_install`) with a safety check to ensure `TMP_DIR` is set and not `/`.

---

## 15. Display Summary

### `display_info()`

Shows a summary of the completed installation:
- Printer name and status
- If sharing is enabled: IP address, CUPS web interface URL, Android discovery instructions
- Usage commands (`lpr`, `lpstat`, `lpq`, CUPS web interface URL)
- Reminder about lpadmin group re-login

The main function also performs a **final duplicate printer cleanup** and CUPS restart before displaying the summary.

---

## 16. IPP Encryption Mode

### `ensure_ipp_encryption_mode()`

**Background (proven 2026-12-07, see `PLAN_ENCRYPTION_IPP.md`):** Android's Default Print Service discovers both `_ipp` and `_ipps` from our Avahi advertisement and tries IPPS first. With no trusted TLS identity, the phone holds the job and shows an "Allow unencrypted?" prompt instead of opening `<pi-lan-ip>:631`. If the user misses that prompt, a packet capture shows mDNS queries only and zero TCP connections to port 631 — the printer looks dead even though CUPS is fine.

**Key platform finding (proven same night, see investigation in PR):** this CUPS build (`2.4.10+rpt`, GnuTLS) **ignores `ServerCertificate`/`ServerKey`** — in `cupsd.conf` (deprecation warning) *and* in `cups-files.conf` (silently). It always serves `/etc/cups/ssl/<hostname>.crt` + `.key` (derived from the Pi's own hostname — e.g. `<short-hostname>.crt/.key`), auto-generating them on first TLS contact (`CreateSelfSignedCerts yes` default). Verified by fingerprint: after wiring both config files and restarting (fresh PIDs), `s_client` still showed the old cert; symlinking our cert to the CUPS-determined names flipped the served identity immediately.

**Two modes** (select with `./install_printer.sh --encryption=<mode>`, default `unencrypted`):

| Mode | Pi effect | Client experience |
|------|-----------|-------------------|
| `unencrypted` (default) | Ensures `DefaultEncryption IfRequested` in `cupsd.conf`. Manages no certificates. | One "allow unencrypted" tap per phone (see README), then printing works. Never zero-prompt. |
| `self-signed` | Generates `/etc/cups/ssl/server.crt|key` (RSA 2048, 825 days, `CN=<short-hostname>.local` auto-derived, SANs `DNS:<short-hostname>.local,IP:<lan-ip>` both auto-detected, `CA:TRUE`), then **installs copies at the CUPS-determined live names** `<short-hostname>.crt/.key` (the files CUPS actually serves). Pre-existing live files are backed up once to `*.pre-brother`. No `ServerCertificate` lines are written anywhere (they are ignored and only emit warnings). | After the CA is installed once per device: **zero prompts, first try** — `.local`/hostname clients validate via DNS SAN, IP-based clients (Windows by IP) via IP SAN. |

**Implementation notes:**

- The `cupsd.conf` marker block (`# --- Brother IPP encryption ---`) carries only `DefaultEncryption IfRequested` plus comments. Re-running with the opposite flag replaces just that block; file rollback for `--encryption=unencrypted` restores `*.pre-brother` backups (or removes our live copies when no backup exists) and never touches foreign files.
- Self-signed mode also handles **LAN-IP drift** (regenerates when the cert's IP SAN no longer matches, keeping a `.prev` copy) and **warns when expiry is < 90 days** (rotate: delete `server.crt/key` and re-run).
- After every live restart the installer runs a **served-identity check**: it compares the fingerprint served on `localhost:631` (`s_client`) with the live file. A mismatch fails loudly instead of silently serving a stale identity — the tripwire for this whole class of bug.
- Overrides for testing/advanced setups: `CUPSD_CONF`, `CUPS_SSL_DIR`, `ENCRYPTION_IP`, `ENCRYPTION_HOST`, `CUPS_HOST_CERT_NAME` environment variables.
- No hardcoded network identity: the LAN IPv4 is auto-detected (`_ipp_lan_ip()`: first non-loopback IPv4 from `hostname -I`, then `ip -4 addr show scope global`) and the DNS name is derived (`_ipp_cert_host()`: `ENCRYPTION_HOST` or `<short-hostname>.local`); both fail loudly with an `ENCRYPTION_IP=`/`ENCRYPTION_HOST=` hint instead of falling back to a static literal.
- `main()` validates the flag via `parse_encryption_args()` and logs the active mode; after `configure_printer()` it runs `verify_ipp_encryption()` (IPP + IPPS `successful-ok` plus served-identity check).

**Verify:**

```bash
# Served identity must equal the live file (catches ignored-directive regressions)
LIVE=/etc/cups/ssl/$(hostname | cut -d. -f1).crt
sudo openssl x509 -in $LIVE -noout -fingerprint -sha256
echo | openssl s_client -connect localhost:631 2>/dev/null \
  | openssl x509 -noout -fingerprint -sha256   # must match
# Both modes: plain IPP must return successful-ok
ipptool -v ipp://localhost:631/printers/Brother_DCP_130C \
  /usr/share/cups/ipptool/get-printer-attributes.test
# Self-signed mode only: IPPS with trust must also return successful-ok
ipptool -X -v ipps://localhost:631/printers/Brother_DCP_130C \
  /usr/share/cups/ipptool/get-printer-attributes.test
cupsd -t
grep -A4 'Brother IPP encryption' /etc/cups/cupsd.conf
ls -l /etc/cups/ssl/
```

**Rollback:** re-run the installer with the opposite flag (`sudo ./install_printer.sh --encryption=unencrypted` or `--encryption=self-signed`). The marker block is replaced and live cert files are restored/removed as described above; then `cupsd -t` and a CUPS restart confirm.

### Certificate landing page + QR sticker (`setup_cert_landing_page()`)

To make *obtaining* the CA effortless (trust itself stays a deliberate one-time user tap — Android mandates it), the installer serves a static onboarding page at **`http://<lan-ip>/printercert/`** (port 80, tiny `python3 http.server` as `nobody` with only `CAP_NET_BIND_SERVICE`, webroot holds just `printercert/{index.html,server.crt,qr.png,url.txt}`). The page is in **Polish** and contains: a big certificate-install button, the SHA-256 fingerprint for the sticker-swap cross-check, 3-step Android/iOS instructions, and the note that the printer already appears in the print dialog by itself.

- The QR sticker encodes `http://<lan-ip>/printercert/` (`qrencode -s 10 -m 4`, ~330 px — scannable after B&W inkjet dither). The PNG is built into the page itself (`qr.png`), so it can be printed from any browser: `qr.png` is also listed in the install summary (`/usr/local/share/brother-printer-cert/printercert/qr.png`).
- The `server.crt` copy is refreshed on every run (rotation-safe); the QR encodes only the URL, so rotation never invalidates printed stickers.
- Stable IP required: get a router DHCP reservation for the Pi, or the QR URL and the cert's IP SAN go stale on IP change (the installer regenerates the cert on drift, but the sticker would still point at the old IP).
- `main()` runs this after `verify_ipp_encryption()`; failures are warn-only and never break printing.
