# ReflectorLink

[![CI](https://github.com/cspencer49519/ReflectorLink/actions/workflows/ci.yml/badge.svg)](https://github.com/cspencer49519/ReflectorLink/actions/workflows/ci.yml)

A digital-voice hotspot app for macOS, Linux and Windows for the Kenwood **TH-D74** (on [OpenD74](https://github.com/cspencer49519/OpenD74)
firmware, menu 997 = MMDVM Terminal) and **TH-D75** (Reflector TERM mode), over USB or Bluetooth. The radio does all
the vocoding; the computer speaks the MMDVM modem protocol to it and links to D-STAR reflectors (REF, XRF, DCS, XLX), DMR
(BrandMeister / DMR+), YSF and FCS, P25, NXDN and M17 networks.

## Download

Each [release](https://github.com/cspencer49519/ReflectorLink/releases) has:

| File | Runs on |
|---|---|
| `ReflectorLink-<version>-macOS.zip` | macOS 14 or later (ad-hoc signed: right-click → Open the first time) |
| `ReflectorLink-<version>-linux-x86_64.tar.gz`, `…-linux-aarch64.tar.gz` | Linux with GTK 4.12 or later (Ubuntu 24.04, Debian 13, Fedora 39 or later) |
| `ReflectorLink-<version>-windows-x64.zip` | Windows 10 or 11 (unzip and run `ReflectorLink.exe`) |

Releases are built by `.github/workflows/release.yml` when a `v*` tag is pushed.

## Build and run

### macOS (SwiftUI)

```sh
./scripts/build-app.sh          # → build/ReflectorLink.app (ad-hoc signed)
open build/ReflectorLink.app
swift test                      # protocol unit tests + end-to-end loopback tests
```

### Linux (GTK 4)

```sh
sudo apt install libgtk-4-dev   # plus a Swift 6 toolchain from swift.org
swift build -c release --product reflectorlink && .build/release/reflectorlink
./scripts/package-linux.sh      # → dist/ReflectorLink-dev-linux-<arch>.tar.gz
```

USB: the radio appears as `/dev/ttyACM0` (listed by its `/dev/serial/by-id` name); add yourself to the `dialout`
group if it can't be opened. Bluetooth: pair the radio with `bluetoothctl`, and it shows up in the port menu (the
app finds its Serial Port channel by SDP and opens an RFCOMM socket). An `rfcomm` tty you bind yourself also works.
The hotspot password is kept in `~/.config/ReflectorLink/secrets.json` with mode 0600.

### Windows (Win32)

```powershell
swift build -c release --product ReflectorLink    # Swift 6 toolchain from swift.org
./scripts/package-windows.ps1                     # → dist\ReflectorLink-dev-windows-x64.zip (with the Swift runtime)
```

USB: the radio is a COM port (Kenwood ports are listed first). Bluetooth: pair the radio in Windows settings, and it
shows up in the port menu (Windows finds the Serial Port service); a Bluetooth COM port also works. The hotspot password is kept in the
Credential Manager.

### Code layout

| Target | What |
|---|---|
| `MMDVMCore` | MMDVMHost's YSF, P25, NXDN, M17 and DMR classes (C++) |
| `DStarCore` | MMDVM framing, gateway, reflector and network clients, transports (portable Swift) |
| `PlatformIO` | Serial-port discovery, Win32 serial I/O, Bluetooth SPP sockets (C, Linux and Windows) |
| `AppCore` | The app model every front end shares |
| `ReflectorLink` / `ReflectorLinkGTK` / `ReflectorLinkWin` | SwiftUI / GTK 4 / Win32 front ends |

### First run

1. Settings: set your callsign. Gateway module defaults to D.
2. Radio card: pick the radio's port (Kenwood ports are listed first) or the paired radio under Bluetooth, then
   Connect. The modem line should read `OpenD74 TH-D74 MMDVM D-Star terminal`.
3. Reflector card: choose XLX/REF/XRF/DCS, a reflector and a module, then Link. Or link from the radio itself:
   UR = `XLX007BL` links, `       U` unlinks, `       I` speaks the link status.

### Logs

Everything on the Log tab is also written to disk, one file a day (`ReflectorLink-YYYY-MM-DD.log`), and the last 7
days are kept. A day's file stops at 50 MB, which only a long packet trace reaches. **Show Log File** (macOS) or
**Open Log Folder** (Linux, Windows) on the Log tab opens it. Clear empties only the tab; the files keep everything.

| OS | Folder |
|---|---|
| macOS | `~/Library/Logs/ReflectorLink` (also listed in Console.app under Log Reports) |
| Linux | `$XDG_STATE_HOME/ReflectorLink/logs`, normally `~/.local/state/ReflectorLink/logs` |
| Windows | `%LOCALAPPDATA%\ReflectorLink\Logs` |

## D-STAR

| Part | Where |
|---|---|
| MMDVM frames, parser, radio handshake, DCS prebuffer, confirmation beep | `MMDVM.swift`, `Gateway.swift` |
| Radio pacing (10 ms, hold while radio space ≤ 32, status poll while sending) | `Gateway.drainRadioQueue` |
| D-Plus (REF, UDP 20001) | `DPlusClient.swift` |
| DCS (DCS/XLX, UDP 30051) | `DCSClient.swift` |
| DExtra (XRF, UDP 30001; D-Plus is an option in Settings) | `DExtraClient.swift` |
| Slow data: text, D-PRS with CRC check, text encoder | `SlowData.swift` |
| Spoken announcements (ircDDBGateway's `en_US.ambe`) | `Announcer.swift`, copied into the bundle by the build script |
| APRS-IS uplink for D-PRS (default rotate.aprs2.net) | `APRSClient.swift` |
| Reflector host lists (cached in the app-support folder: ~/Library/Application Support, ~/.local/share or %APPDATA%) | `HostList.swift` |
| Bluetooth (IOBluetooth RFCOMM on macOS, sockets elsewhere) / USB serial (VID 0x2166, 115200 8N1) | `BluetoothTransport.swift`, `PlatformIO` / `Transport.swift` |
| Last heard, favorites, radioid.net lookup | `Gateway` events → `AppModel` |

Notes:

- Headers sent to the radio carry a CRC computed after RPT1/RPT2/UR are rewritten.
- The host lookup picks the list from the name prefix, so an empty XLX list doesn't break REF/XRF/DCS lookup.
- A network stream with no end frame for 500 ms is closed on the radio with an EOT.
- Lost-frame fill always passes the current frame through.
- The radio's status byte is read unsigned (OpenD74 caps it at 127).
- Serial ports raise DTR/RTS by default (as pyserial / DroidStar); "both low" is a setting.

## DMR (BrandMeister)

Switch the dashboard to **DMR**, set your DMR ID, hotspot suffix and BrandMeister hotspot password (Settings → DMR;
the password goes in the Keychain), pick a master and Connect. The talkgroup is whatever the radio transmits to;
keying up links it dynamically on BrandMeister (TG 9990 is the parrot).

The app plays the part of MMDVMHost + DMRGateway for a **simplex (DMO) hotspot on TS2**, ported from G4KLX's code:

| Source (G4KLX, GPL-2.0) | Here |
|---|---|
| BPTC19696, Hamming, RS129, Golay2087, QR1676, CRC | `DMR/DMRFEC.swift`, `DMR/DMRTables.swift` (tables generated from the C++) |
| DMRLC, DMRFullLC, DMRSlotType, DMREMB, DMREmbeddedData, Sync | `DMR/DMRFrames.swift` |
| CDMRSlot writeModem / writeNetwork / insertSilence / writeEndNet | `DMR/DMRBridge.swift` |
| DMRGateway CDMRNetwork + getConfig (RPTL/RPTK/RPTC, ping, DMRD) | `DMR/HomebrewClient.swift` |
| CModem setConfig1, DMR_DATA2 framing and space-gated output | `MMDVM.setConfig`, `Gateway` |

The FEC and frame code is checked byte-for-byte against MMDVMHost itself: `Tests/Oracle/dmr_oracle.cpp` compiles the
unchanged C++ classes and writes `Tests/DStarCoreTests/Fixtures/dmr_vectors.json`. An end-to-end test runs the gateway
against a fake MMDVM modem and a fake BrandMeister master (login with SHA-256, both call directions, a lost frame).

Not ported yet: CSBK and data calls, talker alias / GPS forwarding to BrandMeister, AMBE FEC regeneration,
BER/RSSI reporting, duplex (TS1), static talkgroup management.

### What the modem has to do (contract for OpenD74 DMR terminal mode)

The host behaves exactly like MMDVMHost with `Duplex=0`:

- **Handshake:** GET_VERSION, SET_FREQ, then `SET_CONFIG` (26 bytes: flags 0x80 = simplex, modes 0x02 = DMR,
  colour code at payload byte 6), then `SET_MODE 2`. Status polls every 250 ms; DMR slot-2 space is read from v1 status
  payload byte 5 (`[8]` in the frame). The host sends only while that space is > 1.
- **Host → modem:** `E0 25 1A 00 <33-byte burst>`. Bursts carry MS-sourced sync, the host's colour code in the
  slot type / EMB, and the embedded LC. A call starts with 6 idle bursts and 8 voice LC headers, gaps are filled
  with silence, and it ends with 3 terminators.
- **Modem → host:** `E0 25 1A <control> <33-byte burst>` with control `0x41` = voice LC header, `0x42` = terminator,
  `0x20` = voice sync (A), `0x01`…`0x05` = voice B…F, and `E0 03 1B` (DMR_LOST2) when the signal goes.
  Bursts need a valid full LC (header) or embedded LC (late entry) and the configured colour code.

## YSF / FCS, P25, NXDN, M17

Pick **YSF**, **P25**, **NXDN** or **M17** on the dashboard, choose a reflector (YSF, M17 + module), an FCS room, or
a talkgroup (P25/NXDN) from the Pi-Star host lists, and Link. Settings → Digital modes holds the P25 NAC (default
293), NXDN ID and RAN, and M17 CAN (default 0).

To reach something that isn't in the downloaded list (a private reflector, or a local P25/NXDN parrot on TG 10),
type it under the list in the host-file layout, `ID host port [name]`, and click Add: for example
`10 192.168.0.10 42011 Parrot` for a P25Parrot. YSF also takes a `YSF_Hosts.txt` line (`ID;name;description;host;port`).
Custom hosts are listed first, replace a downloaded entry with the same ID, are kept in `custom_hosts.json` in the
app-support folder (refreshing the lists leaves them alone), and Remove deletes the selected one. FCS rooms are
reached by room number, so they take no custom hosts.

These modes run **MMDVMHost's own code**, not a port: `Sources/MMDVMCore` vendors G4KLX's YSF/P25/NXDN control,
network and FEC classes unchanged (GPL-2.0), with small shims in place of process services:

| Shim | Replaces |
|---|---|
| `UDPSocket.h`, `Shims.cpp` | the socket: the vendored `YSFNetwork` / `P25Network` / `NXDNIcomNetwork` write and read queues that Swift carries to the reflector |
| `nlohmann/json.hpp`, `Log.h` | status JSON and logging: call start/end events (what MMDVMHost publishes to dashboards) go to the UI |
| `DMRLookup.h`, `NXDNLookup.h`, `RSSIInterpolator.h`, `Modem.h` | ID lookups (radioid.net is used instead), RSSI, unused modem include |
| `Display.h` | M17Control's display calls → the same call start/end events |
| `Engine.cpp`, `include/MMDVMCore.h` | builds each control/network pair as `MMDVM-Host.cpp` does (simplex, Timeout 180, P25 UID override, NXDN jitter 320 ms) behind a C API |

**M17** comes from MMDVMHost **218a017** (Feb 2024): current MMDVMHost removed M17. Its `M17*` files are vendored
unchanged, with three small additions, each marked `ReflectorLink`: the M17 sync functions restored to `Sync.h/.cpp`
from that version (`USE_M17`), aliases for the pre-2025 state names (`RS_RF_LISTENING` …) in the `Modem.h` shim, and
the `Display.h` shim. The gateway side follows M17Gateway 072b0ad: mrefd's `CONN`/`ACKN`/`NACK`, `PING`→`PONG`,
`DISC`; the destination is rewritten to the reflector + module going up and to `ALL` coming down, with the source
and reflector put in META (callsign data) every ~40 frames. As in M17Gateway, transmitting to `M17-XXX C` links
there (looked up in the host list) and to `UNLINK` unlinks. Note that MMDVMHost puts its own callsign in the LSF
source of network calls it transmits; the caller is in that META field (and on the dashboard).

Swift (`Modes/`) does what MMDVMHost's main loop and G4KLX's gateways do: moves modem frames in and out (space-gated
like `CModem`), clocks the engine every 10 ms, and speaks the reflector protocols from YSFGateway (YSFP/YSFU polls,
FCS PING/130-byte frames on port 62500), P25Gateway (0xF0/0xF1 polls, LCF and talkgroup rewrite on records 0x64/0x65)
and NXDNGateway (NXDNP/NXDNU polls, Icom ↔ 43-byte NXDND).

Tests: `RadioSim.cpp` builds the frames a terminal-mode radio would send, with MMDVMHost's encoders. Each mode is
tested end to end through a fake reflector that parrots the call back, decoding what reaches the radio (YSF FICH and
source callsign, P25 NID and LDU1 IDs, NXDN LICH and VCALL IDs, M17 link setup frame).

### Modem contract (all modes)

As MMDVMHost in simplex: `SET_CONFIG` with the mode's bit (0x04 YSF, 0x08 P25, 0x10 NXDN, **0x40 M17** — the
capability bit in a v2 version reply is 0x20), flags 0x80, then `SET_MODE` 3 / 4 / 5 / 7; status every 250 ms, space
bytes from the v1 status (YSF payload [6], P25 [7], NXDN [8], M17 [10]; v2: M17 [9]). Frames are
`control byte + raw frame` both ways: YSF_DATA (0x20, 120 bytes), P25_HDR/P25_LDU (0x30 99 bytes, 0x31 216 bytes or
18 for a TDU), NXDN_DATA (0x40, 48 bytes, scrambled), M17_LINK_SETUP / M17_STREAM (0x45 / 0x46, 48 bytes from sync,
interleaved and decorrelated), M17_EOT (0x49: empty from the modem, an EOT-sync frame to it), and the matching LOST
commands (M17 0x48).

## Modes

OpenD74's terminal mode is D-STAR-only for now (`dmr/arm/mmdvm.c` in [OpenD74](https://github.com/cspencer49519/OpenD74)); the dashboard warns when the chosen
mode isn't reported by the modem. A standard MMDVM modem (MMDVM_HS) exercises DMR, YSF, P25, NXDN and M17 today.

## Licence

The DMR code is ported from G4KLX's MMDVMHost and DMRGateway, YSF/P25/NXDN vendor MMDVMHost's sources and
follow YSFGateway/P25Gateway/NXDNGateway, all GPL-2.0, so ReflectorLink as a whole is GPL-2.0 (compatible with OpenD74's GPL-2.0-or-later). `en_us.ambe` comes from ircDDBGateway (GPL-2.0).
