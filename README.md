# BrotherDCP130C_ARM
Driver installer for Brother DCP-130C on Raspberry PI 2B

## Overview

This repository contains automated installation scripts for the Brother DCP-130C printer and scanner drivers on Raspberry Pi ARM-based systems (armv7l, armv6l, aarch64).

## System Requirements

- Raspberry Pi (tested on Raspberry Pi 2B)
- Raspbian/Raspberry Pi OS
- Linux kernel 6.x or compatible
- Internet connection for downloading drivers
- Brother DCP-130C connected via USB

## Features

### Printer (`install_printer.sh`)

1. **Installs Dependencies**: Automatically installs CUPS and required packages
2. **Downloads Drivers**: Fetches official Brother DCP-130C drivers from Brother's website
3. **ARM Compatibility**: Modifies i386 drivers to work on ARM architecture
4. **Automatic Configuration**: Configures the printer in CUPS automatically
5. **Printer Sharing**: Optional LAN sharing with Avahi/Bonjour discovery so other devices on the network can find and use the printer
6. **Test Print**: Offers optional test page printing to verify installation
7. **Error Handling**: Includes robust error checking and logging

### Scanner (`install_scanner.sh`)

1. **Installs Dependencies**: Automatically installs SANE and required packages
2. **Downloads Drivers**: Fetches official Brother brscan2 scanner driver from Brother's website
3. **ARM Compatibility**: Modifies i386 driver to work on ARM architecture
4. **Automatic Configuration**: Configures the scanner in SANE with brsaneconfig2
5. **Scanner Sharing**: Optional LAN sharing with saned, Avahi/Bonjour discovery, and AirSane (eSCL) server so other devices on the network — including **Windows**, **macOS**, **iOS**, and **Android** — can find and use the scanner
6. **Test Scan**: Offers optional test scan to verify installation
7. **Error Handling**: Includes robust error checking and logging

## Installation

### Quick Start

1. Clone this repository:
   ```bash
   git clone https://github.com/viperx1/BrotherDCP130C_ARM.git
   cd BrotherDCP130C_ARM
   ```

2. Connect your Brother DCP-130C via USB and power it on

3. Install the printer driver:
   ```bash
   ./install_printer.sh
   ```

4. Install the scanner driver:
   ```bash
   ./install_scanner.sh
   ```

5. Follow the on-screen prompts

### Manual Installation

If you prefer to run the scripts with sudo:

```bash
sudo ./install_printer.sh
sudo ./install_scanner.sh
```

The printer script will:
- Check system architecture
- Ask whether to enable printer sharing on the local network
- Install CUPS and dependencies (plus Avahi if sharing is enabled)
- Download and prepare drivers for ARM
- Install the printer drivers
- Configure the printer in CUPS
- If sharing was enabled, configure CUPS for network access and Avahi/Bonjour discovery
- Optionally print a test page

The scanner script will:
- Check system architecture
- Ask whether to enable scanner sharing on the local network
- Install SANE, build tools, and dependencies (plus saned and Avahi if sharing is enabled)
- Download and prepare the brscan2 driver for ARM
- Install the scanner driver and create SANE backend symlinks
- **Compile a native ARM SANE backend from source** — this allows direct USB access without qemu emulation
- Create ARM-native stub libraries for scan data decoding and color matching
- Fall back to an i386 SANE environment with `qemu-i386-static` if native compilation fails
- Configure the scanner with brsaneconfig2
- If sharing was enabled, configure saned for network access, Avahi/Bonjour discovery, and build/install AirSane (eSCL server) for Windows/macOS/iOS/Android support
- Optionally perform a test scan

## Usage

### Printing

After installation, you can:

- **Print a file**:
  ```bash
  lpr -P Brother_DCP_130C myfile.txt
  ```

- **Check printer status**:
  ```bash
  lpstat -p Brother_DCP_130C
  ```

- **View print queue**:
  ```bash
  lpq -P Brother_DCP_130C
  ```

- **Manage printer via web interface**:
  Open http://localhost:631 in your browser

### Scanning

After installation, you can:

- **Scan a document**:
  ```bash
  scanimage -d 'brother2:bus1;dev1' --format=png --resolution=300 > scan.png
  ```

- **List available scanners**:
  ```bash
  scanimage -L
  ```

- **Check scanner configuration**:
  ```bash
  brsaneconfig2 -q
  ```

> **Architecture Note:** The Brother brscan2 driver is distributed as i386 (x86) binaries.
> The install script downloads the [brscan2 source code](https://download.brother.com/welcome/dlf006820/brscan2-src-0.2.5-1.tar.gz)
> and compiles a native ARM SANE backend, with ARM stub libraries for the closed-source
> scan decoder and color matching components. This allows direct USB access without qemu
> emulation. If native compilation fails, the script falls back to running an i386
> `scanimage` through `qemu-i386-static` (via the `brother-scanimage` wrapper).

### Printer Sharing

During installation, the script asks whether you want to share the printer on your local network. If you choose **yes**:

- CUPS is configured to listen on all network interfaces (port 631)
- Avahi (mDNS/Bonjour) is installed and enabled so other devices can automatically discover the printer
- The printer is marked as shared in CUPS

Other devices on the same network can then discover and use the printer automatically:

- **Android**: The printer appears in the built-in **Default Print Service** (no app needed). Open any document, tap **Print**, and select the Brother printer.
- **macOS / iOS**: It will appear in **System Settings > Printers & Scanners** and in the print dialog.
- **Linux**: It will appear through CUPS browsing.
- **Windows**: It can be added via the CUPS IPP URL (e.g. `http://<raspberry-pi-ip>:631/printers/Brother_DCP_130C`).

If you chose **no** during installation, the printer is only available locally on the Raspberry Pi.

### Scanner Sharing

During installation, the scanner script asks whether you want to share the scanner on your local network. If you choose **yes**:

- `saned` (SANE network daemon) is configured to accept connections from local network subnets via `/etc/sane.d/saned.conf`
- `saned.socket` is enabled for systemd socket-activated access on port 6566
- Avahi (mDNS/Bonjour) is installed and enabled, advertising the scanner as a `_sane-port._tcp` service so Linux SANE clients can discover it
- [AirSane](https://github.com/SimulPiscator/AirSane) eSCL server is built from source and installed — this exposes the scanner via the **eSCL/AirScan protocol** (`_uscan._tcp`), enabling discovery by **Windows 10/11, macOS, iOS, and Android**
- A udev rule is created so the `saned` user (which AirSane runs as) can access the Brother USB scanner

Other devices on the same network can then discover and use the scanner automatically:

- **Windows 10/11**: Go to **Settings > Bluetooth & devices > Printers & Scanners > Add Device**. The scanner will appear as an eSCL device. Click "Add" and use the Windows Scan app.
- **macOS / iOS**: The scanner appears in **Image Capture** and other scanning apps as a Bonjour scanner.
- **Android**: Install the [Mopria Scan](https://play.google.com/store/apps/details?id=org.mopria.scan.application) app to discover and scan.
- **Linux**: Install `sane-utils`, then run `scanimage -L` to discover the shared scanner. You may also need to add the Raspberry Pi's IP to `/etc/sane.d/net.conf` on the client.
- **Web interface**: Open `http://<raspberry-pi-ip>:8090/` in a browser to access AirSane's web interface for scanning.

If you chose **no** during installation, the scanner is only available locally on the Raspberry Pi.

## Verification

### Printer

To verify the printer is detected:

```bash
lpinfo -v | grep Brother
```

Expected output:
```
direct usb://Brother/DCP-130C?serial=BROB7F595603
```

### Scanner

To verify the scanner is detected:

```bash
brother-scanimage -L
```

Expected output:
```
device `brother2:bus1;dev1' is a Brother DCP-130C USB scanner
```

## Troubleshooting

### Debug mode

Run the scripts with `--debug` for verbose diagnostic output:
```bash
sudo ./install_printer.sh --debug
sudo ./install_scanner.sh --debug
```

### Driver download fails

Brother may remove or move driver files over time. The scripts try multiple
download sources automatically. If all sources fail, you can download the
drivers manually and place them in the temporary directory:

**Printer drivers:**
```bash
mkdir -p /tmp/brother_dcp130c_install
# Download dcp130clpr-1.0.1-1.i386.deb and dcp130ccupswrapper-1.0.1-1.i386.deb
# from Brother's support website or another source, then:
cp dcp130clpr-1.0.1-1.i386.deb /tmp/brother_dcp130c_install/dcp130clpr.deb
cp dcp130ccupswrapper-1.0.1-1.i386.deb /tmp/brother_dcp130c_install/dcp130ccupswrapper.deb
```

**Scanner driver:**
```bash
mkdir -p /tmp/brother_dcp130c_scanner_install
# Download brscan2-0.2.5-1.i386.deb from Brother's support website or another source, then:
cp brscan2-0.2.5-1.i386.deb /tmp/brother_dcp130c_scanner_install/brscan2.deb
```

### Printer not detected
- Ensure the printer is powered on and connected via USB
- Try a different USB cable or port
- Run `lsusb` to check if the printer appears

### Permission issues
- Make sure you're in the `lpadmin` group: `groups $USER`
- Log out and back in after installation if you were added to the group
- Try running with sudo: `sudo ./install_printer.sh`

### Print job stuck in queue
- Check printer status: `lpstat -p Brother_DCP_130C`
- Cancel stuck jobs: `cancel -a Brother_DCP_130C`
- Re-enable the queue after canceling: `sudo cupsenable Brother_DCP_130C`
- Restart CUPS: `sudo systemctl restart cups`

Why `retry-job` stays: `cupsd.conf` sets `ErrorPolicy retry-job`, so CUPS
keeps a stalled job queued instead of disabling the printer. That is what
you want for paper-out/jams — proven 2026-12-07 when a jammed color job
waited through the blockage and completed on its own after the jam was
cleared, with zero re-send. So if the printer shows "Receiving data" or
the queue says "Sending data to printer" with no progress: check paper/jam
first and wait. Only `cancel -a` a job that is wedged with no printer-side
cause (e.g. canceled-job residue filling the buffer), then `cupsenable` —
canceling a merely stalled job destroys it and you must re-send.

### Android: color settings ignored
CUPS maps IPP `print-color-mode=monochrome` to the PPD's standard `ColorModel`
option. But the Brother driver reads its own proprietary `BRMonoColor` option
and ignores `ColorModel`. The script patches the installed Brother filter script
(`brlpdwrapperdcp130c`) to detect `ColorModel=Gray` or `print-color-mode=monochrome`
in the CUPS job options and translate them to `BRMonoColor=BrMono`, so the
Brother driver receives the grayscale instruction in its native format.
If you installed before this fix, re-run the installer.

That covers the *option* half. The *rendering* half: Poppler's `pdftops`
cannot produce grayscale PostScript, so B&W PDFs used to log `Poppler is not
able to convert to grayscale/monochrome PostScript` and print in color anyway.
The installer now defaults the queue to the Ghostscript renderer
(`lpadmin -p Brother_DCP_130C -o pdftops-renderer=gs`), which converts
correctly — B&W jobs complete with no Poppler warning. Per-job override:
`lp -o print-color-mode=monochrome -o pdftops-renderer=gs file.pdf`
(queue default already does this; use `-o pdftops-renderer=pdftops` only to
reproduce the old behavior for comparison).

### Android: "printing service is not enabled" error
This is caused by a hostname mismatch — Android connects using the
mDNS-discovered name but CUPS only accepts its own `ServerName` by default.
The script adds `ServerAlias *` to `cupsd.conf` to accept any hostname.
If the error persists after re-running the installer, verify manually:
```bash
grep 'ServerAlias' /etc/cups/cupsd.conf
# Should show: ServerAlias *
```

### Printing with zero prompts: install the printer CA once per device (recommended)

The goal is **print with no issues or confirmations**: first try, every
device, no taps. Unencrypted IPP can never deliver that — Android 13+ always
shows a one-time "allow unencrypted" prompt for plain IPP. The way to zero
prompts is real IPPS: run the installer with `--encryption=self-signed` and
**install the printer's certificate once on each device**. After that, every
print goes through on the first try with no dialogs.

**Fastest path — scan the QR sticker on the printer.** It encodes
`http://<adres-IP-Pi>/printercert/` (the exact URL is auto-detected from the
Pi's LAN address at install time and printed in the install summary; find it
anytime with `hostname -I` on the Pi — if the Pi's IP ever changes, re-run
the installer to refresh the page + QR): a Polish onboarding page with a big
install button, the fingerprint to cross-check, and 3-step instructions.
No typing IPs, no file transfers.

Manual path (same result): the installer generates `/etc/cups/ssl/server.crt` on the Pi
(`CN=<short-hostname>.local`, auto-derived from the Pi's own hostname, with
SANs for the `.local` name **and** the auto-detected LAN IP, so both hostname
and IP clients validate cleanly) and publishes it at the live CUPS identity
(`/etc/cups/ssl/<short-hostname>.crt`, likewise derived — never hardcoded).
Copy that one file to the device and trust it. Override either value
explicitly with `ENCRYPTION_HOST=` / `ENCRYPTION_IP=` when needed:

```bash
# On the Pi: the file to distribute (public certificate only — the .key stays on the Pi)
sudo cat /etc/cups/ssl/server.crt
# Sanity: confirm CUPS actually serves this exact identity
LIVE=/etc/cups/ssl/$(hostname | cut -d. -f1).crt
sudo openssl x509 -in $LIVE -noout -fingerprint -sha256
echo | openssl s_client -connect localhost:631 2>/dev/null \
  | openssl x509 -noout -fingerprint -sha256   # must match
```

Per-device install (one time each):

- **Android**: copy `server.crt` to the phone, then **Settings → Security →
  More security settings → Install from storage / Install certificate →
  CA certificate** (accept the "network may be monitored" warning — that is
  Android telling you this CA can now vouch for LAN TLS, which is exactly
  what you want on your own network). Then print — expect **zero prompts**.
  Note: if a particular phone's print service ignores user-installed CAs,
  that phone keeps the single allow-once tap (status quo, still working).
- **iOS/iPadOS**: send `server.crt` (e.g. via Files/AirDrop/mail), tap it →
  Install profile, then enable full trust at **Settings → General → About →
  Certificate Trust Settings**. Print — zero prompts.
- **macOS**: double-click `server.crt` → Keychain Access, set to *Always
  Trust*. Printers & Scanners will then use IPPS cleanly.
- **Windows**: `server.crt` → Install Certificate → Local Machine → *Trusted
  Root Certification Authorities*. Adding the printer by IP
  (`https://<adres-IP-Pi>:631/printers/Brother_DCP_130C`) then validates via
  the IP SAN with no warnings.
- **Linux**: copy to `/usr/local/share/ca-certificates/` + `update-ca-certificates`
  (or point the client at it directly).

After the CA is trusted, a packet capture of a first-time print shows a TLS
1.3 handshake straight to `<adres-IP-Pi>:631` followed by `Validate-Job` +
`Print-Job` — no mDNS-only stall, no dialog.

### Android: first print does nothing / asks to "Allow unencrypted" once

This is what you see **without** the CA installed above: your phone
discovers both `_ipp` and `_ipps` and tries encrypted IPPS first. With no
trusted TLS identity it holds the first job and shows a one-time
**"Allow unencrypted?" / "Print without encryption?"** prompt instead of
contacting port 631. Until you accept, a packet capture shows only mDNS
queries and zero TCP connections to the Pi — the printer looks dead even
though CUPS is healthy (proven Dec 2026: `Validate-Job` + `Print-Job`
succeeded immediately after the tap).

Where the prompt hides: it is a system print-service dialog, not a
notification from your app. If you missed it, pull down the notification
shade, or open **Settings → Connected devices → Connection preferences →
Printing → Default Print Service**, tap the pending job/printer, and accept.
Then print again — the second attempt goes through on the first try.

```bash
# On the Pi, confirm the mode:
grep -A4 'Brother IPP encryption' /etc/cups/cupsd.conf
# Should show: DefaultEncryption IfRequested (no ServerCertificate lines —
# this CUPS build ignores them; the live identity is the ssl/ file itself)
```

To get rid of the prompt permanently, follow the CA install above
(`sudo ./install_printer.sh --encryption=self-signed` on the Pi first).
After upgrading, clear the Android cache once:
**Settings → Apps → Default Print Service → Storage → Clear Cache**.

### Android: stale/dead printers showing up
Android caches previously discovered printers. If you see old or dead printer
entries, clear the Android print service cache:

**Settings → Apps → Default Print Service → Storage → Clear Cache**

Root cause fixed in the installer: CUPS used to mint a fresh random
`printer-uuid` on every re-install (queue delete+create), and Android kept
each UUID as a separate RESTORED printer (phantom duplicates).
`install_printer.sh` now generates one UUID per machine at install time,
persists it to `/etc/brother_dcp130c_printer_uuid`, preserves the live
queue UUID when present, and updates the queue in place instead of
deleting it — so the identity no longer rotates. Note: the first run with
this fix pins the UUID (one final rotation) — clear the Android cache once
after upgrading.

### Scanner not detected
- Ensure the device is powered on and connected via USB
- Try a different USB cable or port
- Run `lsusb` to check if the Brother device appears
- Run `sudo scanimage -L` to list detected scanners
- Verify the SANE backend: `grep brother2 /etc/sane.d/dll.conf`

### Scanner permission issues
- Check if your user has access to the USB device
- Try running with sudo: `sudo scanimage -L`
- You may need to add udev rules for the Brother scanner

## Technical Details

### Driver Sources

**Printer:**
- **LPR Driver**: dcp130clpr-1.0.1-1.i386.deb
- **CUPS Wrapper**: dcp130ccupswrapper-1.0.1-1.i386.deb

**Scanner:**
- **SANE Backend**: brscan2-0.2.5-1.i386.deb

The scripts modify these i386 packages to work on ARM architecture by:
1. Extracting the .deb packages
2. Changing architecture from i386 to "all" in control files
3. Repackaging for ARM installation

### System Information

Tested on:
- **System**: Linux BrotherDCP130C 6.12.47+rpt-rpi-v7
- **Architecture**: armv7l
- **OS**: Raspbian 1:6.12.47-1+rpt1 (2025-09-16)
- **Hardware**: Raspberry Pi 2B

## License

This project is provided as-is for educational and practical purposes. Brother printer drivers are subject to Brother Industries' license terms.

## Contributing

Contributions are welcome! Please feel free to submit issues or pull requests.

## Acknowledgments

- Brother Industries for providing Linux drivers
- The CUPS project for printer management
- The Raspberry Pi community
