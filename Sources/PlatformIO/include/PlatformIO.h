// OS glue for the Linux and Windows builds: serial-port discovery, Win32 serial I/O and Bluetooth Serial Port
// Profile sockets. On macOS every function is a stub (the app uses IOKit and IOBluetooth there).
#ifndef PLATFORMIO_H
#define PLATFORMIO_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
	char path[256];   // what rl_serial_open / open(2) take: "/dev/serial/by-id/…", "/dev/rfcomm0", "COM5"
	char label[256];  // "TH-D74 — ttyACM0", "Standard Serial over Bluetooth link (COM6)"
	int isKenwood;    // USB vendor 0x2166 (JVC KENWOOD) or a TH-D7x product name
	int isBluetooth;  // an RFCOMM tty or a Bluetooth SPP COM port
} rl_port_info;

/// Serial ports present now, up to `max`. Returns the count (0 on macOS).
int rl_list_serial_ports(rl_port_info* out, int max);

// Win32 serial port at 115200 8N1 (overlapped I/O, so a pending read never holds up a write). -1 on other OSes.
intptr_t rl_serial_open(const char* path, int raiseDTR, char* err, int errLength);
/// > 0 bytes read, 0 timeout, < 0 error / device gone.
int rl_serial_read(intptr_t handle, unsigned char* buffer, int capacity, int timeoutMs);
/// Bytes written, < 0 on error.
int rl_serial_write(intptr_t handle, const unsigned char* buffer, int length);
void rl_serial_close(intptr_t handle);

typedef struct {
	char address[18]; // "AA:BB:CC:DD:EE:FF"
	char name[256];
} rl_bt_device;

/// Paired Bluetooth Classic devices (bluetoothctl on Linux, BluetoothFindFirstDevice on Windows).
int rl_bt_list_paired(rl_bt_device* out, int max);
/// Connects to the device's Serial Port service: SDP lookup of the RFCOMM channel, then an RFCOMM socket.
/// Returns the socket, or -1 with a reason in err.
intptr_t rl_bt_connect(const char* address, char* err, int errLength);
int rl_bt_read(intptr_t sock, unsigned char* buffer, int capacity, int timeoutMs);
int rl_bt_write(intptr_t sock, const unsigned char* buffer, int length);
void rl_bt_close(intptr_t sock);

/// Bytes of `value` (≤ capacity) for a secret stored under `name` in the Windows Credential Manager; -1 if absent.
int rl_secret_read(const char* name, char* value, int capacity);
/// Stores (or, for an empty value, deletes) a Credential Manager secret. 0 on success.
int rl_secret_write(const char* name, const char* value);

#ifdef __cplusplus
}
#endif

#endif
