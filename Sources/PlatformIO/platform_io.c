// OS glue for the Linux and Windows builds. See include/PlatformIO.h.
#include "PlatformIO.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static void set_error(char* err, int length, const char* message)
{
	if (err != NULL && length > 0) {
		strncpy(err, message, (size_t)length - 1);
		err[length - 1] = 0;
	}
}

/// "AA:BB:CC:DD:EE:FF" → bytes in written order. 0 on success.
static int parse_address(const char* text, unsigned char out[6])
{
	unsigned int b[6];
	if (sscanf(text, "%2x:%2x:%2x:%2x:%2x:%2x", &b[0], &b[1], &b[2], &b[3], &b[4], &b[5]) != 6)
		return -1;
	for (int i = 0; i < 6; i++)
		out[i] = (unsigned char)b[i];
	return 0;
}

#if defined(_WIN32)
// MARK: - Windows

#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>
#include <ws2bth.h>
#include <bluetoothapis.h>
#include <setupapi.h>
#include <wincred.h>

static void win_error(char* err, int length, const char* what)
{
	char msg[200] = "";
	DWORD code = GetLastError();
	FormatMessageA(FORMAT_MESSAGE_FROM_SYSTEM | FORMAT_MESSAGE_IGNORE_INSERTS, NULL, code, 0, msg, sizeof(msg), NULL);
	size_t n = strlen(msg);
	while (n > 0 && (msg[n - 1] == '\r' || msg[n - 1] == '\n' || msg[n - 1] == '.'))
		msg[--n] = 0;
	char full[300];
	snprintf(full, sizeof(full), "%s: %s (%lu)", what, msg, (unsigned long)code);
	set_error(err, length, full);
}

int rl_list_serial_ports(rl_port_info* out, int max)
{
	// GUID_DEVCLASS_PORTS
	static const GUID ports = {0x4D36E978, 0xE325, 0x11CE, {0xBF, 0xC1, 0x08, 0x00, 0x2B, 0xE1, 0x03, 0x18}};
	HDEVINFO set = SetupDiGetClassDevsA(&ports, NULL, NULL, DIGCF_PRESENT);
	if (set == INVALID_HANDLE_VALUE)
		return 0;
	int count = 0;
	SP_DEVINFO_DATA d;
	d.cbSize = sizeof(d);
	for (DWORD i = 0; count < max && SetupDiEnumDeviceInfo(set, i, &d); i++) {
		char port[64] = "";
		HKEY key = SetupDiOpenDevRegKey(set, &d, DICS_FLAG_GLOBAL, 0, DIREG_DEV, KEY_READ);
		if (key == INVALID_HANDLE_VALUE)
			continue;
		DWORD len = sizeof(port) - 1, type = 0;
		LONG r = RegQueryValueExA(key, "PortName", NULL, &type, (BYTE*)port, &len);
		RegCloseKey(key);
		if (r != ERROR_SUCCESS || strncmp(port, "COM", 3) != 0)
			continue;
		char friendly[256] = "";
		char hwid[512] = "";
		SetupDiGetDeviceRegistryPropertyA(set, &d, SPDRP_FRIENDLYNAME, NULL, (BYTE*)friendly, sizeof(friendly) - 1, NULL);
		SetupDiGetDeviceRegistryPropertyA(set, &d, SPDRP_HARDWAREID, NULL, (BYTE*)hwid, sizeof(hwid) - 2, NULL);
		for (char* p = hwid; *p; p++)
			if (*p >= 'a' && *p <= 'z')
				*p -= 32;
		rl_port_info* o = &out[count++];
		memset(o, 0, sizeof(*o));
		snprintf(o->path, sizeof(o->path), "%s", port);
		snprintf(o->label, sizeof(o->label), "%s", friendly[0] ? friendly : port);
		o->isKenwood = strstr(hwid, "VID_2166") != NULL || strstr(friendly, "TH-D7") != NULL;
		o->isBluetooth = strncmp(hwid, "BTHENUM", 7) == 0;
	}
	SetupDiDestroyDeviceInfoList(set);
	return count;
}

typedef struct {
	HANDLE port;
	HANDLE readEvent;
	HANDLE writeEvent;
} rl_serial;

intptr_t rl_serial_open(const char* path, int raiseDTR, char* err, int errLength)
{
	char full[300];
	snprintf(full, sizeof(full), "\\\\.\\%s", path);
	HANDLE h = CreateFileA(full, GENERIC_READ | GENERIC_WRITE, 0, NULL, OPEN_EXISTING, FILE_FLAG_OVERLAPPED, NULL);
	if (h == INVALID_HANDLE_VALUE) {
		win_error(err, errLength, path);
		return -1;
	}
	DCB dcb;
	memset(&dcb, 0, sizeof(dcb));
	dcb.DCBlength = sizeof(dcb);
	GetCommState(h, &dcb);
	dcb.BaudRate = 115200;
	dcb.ByteSize = 8;
	dcb.Parity = NOPARITY;
	dcb.StopBits = ONESTOPBIT;
	dcb.fBinary = TRUE;
	dcb.fParity = FALSE;
	dcb.fOutxCtsFlow = FALSE;
	dcb.fOutxDsrFlow = FALSE;
	dcb.fDsrSensitivity = FALSE;
	dcb.fOutX = FALSE;
	dcb.fInX = FALSE;
	dcb.fNull = FALSE;
	dcb.fAbortOnError = FALSE;
	dcb.fDtrControl = raiseDTR ? DTR_CONTROL_ENABLE : DTR_CONTROL_DISABLE;
	dcb.fRtsControl = raiseDTR ? RTS_CONTROL_ENABLE : RTS_CONTROL_DISABLE;
	if (!SetCommState(h, &dcb)) {
		win_error(err, errLength, "SetCommState");
		CloseHandle(h);
		return -1;
	}
	// Return as soon as any byte is there; wait at most 100 ms for the first one.
	COMMTIMEOUTS to = {MAXDWORD, MAXDWORD, 100, 0, 1000};
	SetCommTimeouts(h, &to);
	PurgeComm(h, PURGE_RXCLEAR | PURGE_TXCLEAR);
	rl_serial* s = (rl_serial*)calloc(1, sizeof(rl_serial));
	s->port = h;
	s->readEvent = CreateEventA(NULL, TRUE, FALSE, NULL);
	s->writeEvent = CreateEventA(NULL, TRUE, FALSE, NULL);
	return (intptr_t)s;
}

int rl_serial_read(intptr_t handle, unsigned char* buffer, int capacity, int timeoutMs)
{
	(void)timeoutMs;
	rl_serial* s = (rl_serial*)handle;
	OVERLAPPED ov;
	memset(&ov, 0, sizeof(ov));
	ov.hEvent = s->readEvent;
	ResetEvent(ov.hEvent);
	DWORD n = 0;
	if (!ReadFile(s->port, buffer, (DWORD)capacity, &n, &ov)) {
		if (GetLastError() != ERROR_IO_PENDING)
			return -1;
		if (!GetOverlappedResult(s->port, &ov, &n, TRUE))
			return -1;
	}
	return (int)n;
}

int rl_serial_write(intptr_t handle, const unsigned char* buffer, int length)
{
	rl_serial* s = (rl_serial*)handle;
	OVERLAPPED ov;
	memset(&ov, 0, sizeof(ov));
	ov.hEvent = s->writeEvent;
	ResetEvent(ov.hEvent);
	DWORD n = 0;
	if (!WriteFile(s->port, buffer, (DWORD)length, &n, &ov)) {
		if (GetLastError() != ERROR_IO_PENDING)
			return -1;
		if (!GetOverlappedResult(s->port, &ov, &n, TRUE))
			return -1;
	}
	return (int)n;
}

void rl_serial_close(intptr_t handle)
{
	rl_serial* s = (rl_serial*)handle;
	if (s == NULL)
		return;
	CancelIoEx(s->port, NULL);
	CloseHandle(s->port);
	CloseHandle(s->readEvent);
	CloseHandle(s->writeEvent);
	free(s);
}

static void ensure_winsock(void)
{
	static int started = 0;
	if (!started) {
		WSADATA w;
		WSAStartup(MAKEWORD(2, 2), &w);
		started = 1;
	}
}

int rl_bt_list_paired(rl_bt_device* out, int max)
{
	BLUETOOTH_DEVICE_SEARCH_PARAMS p;
	memset(&p, 0, sizeof(p));
	p.dwSize = sizeof(p);
	p.fReturnAuthenticated = TRUE;
	p.fReturnRemembered = TRUE;
	p.fReturnConnected = TRUE;
	p.fReturnUnknown = FALSE;
	p.fIssueInquiry = FALSE;
	BLUETOOTH_DEVICE_INFO info;
	memset(&info, 0, sizeof(info));
	info.dwSize = sizeof(info);
	HBLUETOOTH_DEVICE_FIND f = BluetoothFindFirstDevice(&p, &info);
	if (f == NULL)
		return 0;
	int count = 0;
	do {
		if (!info.fAuthenticated && !info.fRemembered)
			continue;
		rl_bt_device* o = &out[count++];
		const BYTE* a = info.Address.rgBytes;
		snprintf(o->address, sizeof(o->address), "%02X:%02X:%02X:%02X:%02X:%02X", a[5], a[4], a[3], a[2], a[1], a[0]);
		if (WideCharToMultiByte(CP_UTF8, 0, info.szName, -1, o->name, sizeof(o->name), NULL, NULL) == 0 || o->name[0] == 0)
			snprintf(o->name, sizeof(o->name), "%s", o->address);
	} while (count < max && BluetoothFindNextDevice(f, &info));
	BluetoothFindDeviceClose(f);
	return count;
}

intptr_t rl_bt_connect(const char* address, char* err, int errLength)
{
	// Serial Port Profile: 00001101-0000-1000-8000-00805F9B34FB. Windows does the SDP lookup for port 0.
	static const GUID spp = {0x00001101, 0x0000, 0x1000, {0x80, 0x00, 0x00, 0x80, 0x5F, 0x9B, 0x34, 0xFB}};
	unsigned char b[6];
	if (parse_address(address, b) != 0) {
		set_error(err, errLength, "bad Bluetooth address");
		return -1;
	}
	ensure_winsock();
	SOCKADDR_BTH sa;
	memset(&sa, 0, sizeof(sa));
	sa.addressFamily = AF_BTH;
	for (int i = 0; i < 6; i++)
		sa.btAddr = (sa.btAddr << 8) | b[i];
	sa.serviceClassId = spp;
	sa.port = 0;
	SOCKET s = socket(AF_BTH, SOCK_STREAM, BTHPROTO_RFCOMM);
	if (s == INVALID_SOCKET) {
		set_error(err, errLength, "no Bluetooth adapter");
		return -1;
	}
	if (connect(s, (SOCKADDR*)&sa, sizeof(sa)) != 0) {
		char msg[200];
		snprintf(msg, sizeof(msg), "RFCOMM connect failed (WSA %d): is the radio on, paired and Bluetooth enabled (menu 930)?", WSAGetLastError());
		set_error(err, errLength, msg);
		closesocket(s);
		return -1;
	}
	return (intptr_t)s;
}

int rl_bt_read(intptr_t sock, unsigned char* buffer, int capacity, int timeoutMs)
{
	WSAPOLLFD p;
	p.fd = (SOCKET)sock;
	p.events = POLLRDNORM;
	p.revents = 0;
	int r = WSAPoll(&p, 1, timeoutMs);
	if (r == 0)
		return 0;
	if (r < 0)
		return -1;
	int n = recv((SOCKET)sock, (char*)buffer, capacity, 0);
	return n > 0 ? n : -1;
}

int rl_bt_write(intptr_t sock, const unsigned char* buffer, int length)
{
	int off = 0;
	while (off < length) {
		int n = send((SOCKET)sock, (const char*)buffer + off, length - off, 0);
		if (n <= 0)
			return -1;
		off += n;
	}
	return off;
}

void rl_bt_close(intptr_t sock)
{
	shutdown((SOCKET)sock, SD_BOTH);
	closesocket((SOCKET)sock);
}

int rl_secret_read(const char* name, char* value, int capacity)
{
	PCREDENTIALA c = NULL;
	if (!CredReadA(name, CRED_TYPE_GENERIC, 0, &c))
		return -1;
	int n = (int)c->CredentialBlobSize < capacity ? (int)c->CredentialBlobSize : capacity;
	memcpy(value, c->CredentialBlob, (size_t)n);
	CredFree(c);
	return n;
}

int rl_secret_write(const char* name, const char* value)
{
	if (value == NULL || value[0] == 0)
		return CredDeleteA(name, CRED_TYPE_GENERIC, 0) || GetLastError() == ERROR_NOT_FOUND ? 0 : -1;
	CREDENTIALA c;
	memset(&c, 0, sizeof(c));
	c.Type = CRED_TYPE_GENERIC;
	c.TargetName = (LPSTR)name;
	c.CredentialBlobSize = (DWORD)strlen(value);
	c.CredentialBlob = (LPBYTE)value;
	c.Persist = CRED_PERSIST_LOCAL_MACHINE;
	c.UserName = (LPSTR) "ReflectorLink";
	return CredWriteA(&c, 0) ? 0 : -1;
}

#elif defined(__linux__)
// MARK: - Linux

#include <dirent.h>
#include <errno.h>
#include <limits.h>
#include <poll.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <unistd.h>

static int read_line(const char* path, char* out, size_t capacity)
{
	FILE* f = fopen(path, "r");
	if (f == NULL)
		return -1;
	if (fgets(out, (int)capacity, f) == NULL)
		out[0] = 0;
	fclose(f);
	size_t n = strlen(out);
	while (n > 0 && (out[n - 1] == '\n' || out[n - 1] == '\r' || out[n - 1] == ' '))
		out[--n] = 0;
	return 0;
}

/// USB vendor ID and product name of a tty, found by walking up its sysfs device path.
static void usb_info(const char* tty, char* vendor, size_t vendorCapacity, char* product, size_t productCapacity)
{
	vendor[0] = 0;
	product[0] = 0;
	char link[PATH_MAX], dir[PATH_MAX], file[PATH_MAX + 16];
	snprintf(link, sizeof(link), "/sys/class/tty/%s/device", tty);
	if (realpath(link, dir) == NULL)
		return;
	for (int level = 0; level < 5; level++) {
		snprintf(file, sizeof(file), "%s/idVendor", dir);
		if (read_line(file, vendor, vendorCapacity) == 0) {
			snprintf(file, sizeof(file), "%s/product", dir);
			read_line(file, product, productCapacity);
			return;
		}
		char* slash = strrchr(dir, '/');
		if (slash == NULL || slash == dir)
			return;
		*slash = 0;
	}
}

static int is_candidate(const char* name)
{
	return strncmp(name, "ttyACM", 6) == 0 || strncmp(name, "ttyUSB", 6) == 0 || strncmp(name, "rfcomm", 6) == 0;
}

int rl_list_serial_ports(rl_port_info* out, int max)
{
	// Stable names first: /dev/serial/by-id/usb-JVC_KENWOOD_TH-D74_…-if00 → ../../ttyACM0.
	char byIdTarget[64][PATH_MAX];
	char byIdPath[64][PATH_MAX];
	int byIdCount = 0;
	DIR* d = opendir("/dev/serial/by-id");
	if (d != NULL) {
		struct dirent* e;
		while ((e = readdir(d)) != NULL && byIdCount < 64) {
			if (e->d_name[0] == '.')
				continue;
			char p[PATH_MAX];
			snprintf(p, sizeof(p), "/dev/serial/by-id/%.200s", e->d_name);
			if (realpath(p, byIdTarget[byIdCount]) == NULL)
				continue;
			snprintf(byIdPath[byIdCount], PATH_MAX, "%s", p);
			byIdCount++;
		}
		closedir(d);
	}

	int count = 0;
	d = opendir("/dev");
	if (d == NULL)
		return 0;
	struct dirent* e;
	while ((e = readdir(d)) != NULL && count < max) {
		if (!is_candidate(e->d_name))
			continue;
		char dev[PATH_MAX];
		snprintf(dev, sizeof(dev), "/dev/%.200s", e->d_name);
		char vendor[16], product[128];
		usb_info(e->d_name, vendor, sizeof(vendor), product, sizeof(product));
		rl_port_info* o = &out[count++];
		memset(o, 0, sizeof(*o));
		snprintf(o->path, sizeof(o->path), "%s", dev);
		for (int i = 0; i < byIdCount; i++)
			if (strcmp(byIdTarget[i], dev) == 0)
				snprintf(o->path, sizeof(o->path), "%s", byIdPath[i]);
		o->isBluetooth = strncmp(e->d_name, "rfcomm", 6) == 0;
		o->isKenwood = strcmp(vendor, "2166") == 0 || strstr(product, "TH-D7") != NULL;
		if (product[0])
			snprintf(o->label, sizeof(o->label), "%.120s — %.100s", product, e->d_name);
		else if (o->isKenwood)
			snprintf(o->label, sizeof(o->label), "Kenwood — %.100s", e->d_name);
		else if (o->isBluetooth)
			snprintf(o->label, sizeof(o->label), "Bluetooth serial — %.100s", e->d_name);
		else
			snprintf(o->label, sizeof(o->label), "%.200s", e->d_name);
	}
	closedir(d);
	return count;
}

intptr_t rl_serial_open(const char* path, int raiseDTR, char* err, int errLength)
{
	(void)path;
	(void)raiseDTR;
	set_error(err, errLength, "not used on Linux");
	return -1;
}
int rl_serial_read(intptr_t h, unsigned char* b, int c, int t) { (void)h; (void)b; (void)c; (void)t; return -1; }
int rl_serial_write(intptr_t h, const unsigned char* b, int l) { (void)h; (void)b; (void)l; return -1; }
void rl_serial_close(intptr_t h) { (void)h; }

int rl_bt_list_paired(rl_bt_device* out, int max)
{
	// bluetoothctl ≥ 5.65 takes "devices Paired"; older ones "paired-devices". timeout: it waits forever without bluetoothd.
	const char* commands[] = {"timeout 3 bluetoothctl devices Paired 2>/dev/null",
	                          "timeout 3 bluetoothctl paired-devices 2>/dev/null"};
	for (int c = 0; c < 2; c++) {
		FILE* p = popen(commands[c], "r");
		if (p == NULL)
			continue;
		int count = 0;
		char line[512];
		while (count < max && fgets(line, sizeof(line), p) != NULL) {
			char address[18];
			int consumed = 0;
			if (sscanf(line, "Device %17s %n", address, &consumed) != 1 || consumed == 0)
				continue;
			unsigned char b[6];
			if (parse_address(address, b) != 0)
				continue;
			rl_bt_device* o = &out[count++];
			snprintf(o->address, sizeof(o->address), "%s", address);
			snprintf(o->name, sizeof(o->name), "%s", line + consumed);
			size_t n = strlen(o->name);
			while (n > 0 && (o->name[n - 1] == '\n' || o->name[n - 1] == '\r'))
				o->name[--n] = 0;
			if (n == 0)
				snprintf(o->name, sizeof(o->name), "%s", address);
		}
		pclose(p);
		if (count > 0)
			return count;
	}
	return 0;
}

// BlueZ socket ABI (linux/bluetooth.h, without needing libbluetooth-dev).
#define RL_AF_BLUETOOTH 31
#define RL_BTPROTO_L2CAP 0
#define RL_BTPROTO_RFCOMM 3
typedef struct __attribute__((packed)) {
	unsigned char b[6];
} rl_bdaddr;
struct rl_sockaddr_l2 {
	sa_family_t l2_family;
	unsigned short l2_psm;
	rl_bdaddr l2_bdaddr;
	unsigned short l2_cid;
	unsigned char l2_bdaddr_type;
};
struct rl_sockaddr_rc {
	sa_family_t rc_family;
	rl_bdaddr rc_bdaddr;
	unsigned char rc_channel;
};

static int wait_readable(int fd, int timeoutMs)
{
	struct pollfd p = {fd, POLLIN, 0};
	return poll(&p, 1, timeoutMs);
}

/// SDP ServiceSearchAttribute for the Serial Port service (UUID 0x1101), attribute 0x0004
/// (ProtocolDescriptorList); returns the RFCOMM channel or -1.
static int spp_channel(const rl_bdaddr* bd, char* err, int errLength)
{
	int s = socket(RL_AF_BLUETOOTH, SOCK_SEQPACKET, RL_BTPROTO_L2CAP);
	if (s < 0) {
		set_error(err, errLength, "no Bluetooth support (is bluetoothd running?)");
		return -1;
	}
	struct rl_sockaddr_l2 a;
	memset(&a, 0, sizeof(a));
	a.l2_family = RL_AF_BLUETOOTH;
	a.l2_psm = 1; // SDP, little-endian on every Linux target we build for
	a.l2_bdaddr = *bd;
	if (connect(s, (struct sockaddr*)&a, sizeof(a)) != 0) {
		char msg[200];
		snprintf(msg, sizeof(msg), "SDP connect failed: %s (is the radio on, paired and Bluetooth enabled, menu 930?)", strerror(errno));
		set_error(err, errLength, msg);
		close(s);
		return -1;
	}
	const unsigned char request[] = {
		0x06, 0x00, 0x01, 0x00, 0x0F,             // ServiceSearchAttributeRequest, tid 1, 15 parameter bytes
		0x35, 0x03, 0x19, 0x11, 0x01,             // search pattern: UUID16 0x1101 (Serial Port)
		0xFF, 0xFF,                               // maximum attribute byte count
		0x35, 0x03, 0x09, 0x00, 0x04,             // attribute 0x0004
		0x00,                                     // no continuation
	};
	unsigned char rsp[1024];
	int n = -1;
	if (send(s, request, sizeof(request), 0) == (ssize_t)sizeof(request) && wait_readable(s, 5000) > 0)
		n = (int)recv(s, rsp, sizeof(rsp), 0);
	close(s);
	if (n < 7 || rsp[0] != 0x07) {
		set_error(err, errLength, "SDP query failed");
		return -1;
	}
	// RFCOMM protocol UUID (0x0003, short or 128-bit form) followed by uint8 channel.
	static const unsigned char long3[] = {0x1C, 0x00, 0x00, 0x00, 0x03, 0x00, 0x00, 0x10, 0x00, 0x80, 0x00, 0x00, 0x80, 0x5F, 0x9B, 0x34, 0xFB};
	for (int i = 0; i + 4 < n; i++) {
		if (rsp[i] == 0x19 && rsp[i + 1] == 0x00 && rsp[i + 2] == 0x03 && rsp[i + 3] == 0x08)
			return rsp[i + 4];
		if (i + (int)sizeof(long3) + 1 < n && memcmp(rsp + i, long3, sizeof(long3)) == 0 && rsp[i + sizeof(long3)] == 0x08)
			return rsp[i + sizeof(long3) + 1];
	}
	set_error(err, errLength, "radio has no Serial Port service (is Bluetooth on, menu 930?)");
	return -1;
}

intptr_t rl_bt_connect(const char* address, char* err, int errLength)
{
	unsigned char b[6];
	if (parse_address(address, b) != 0) {
		set_error(err, errLength, "bad Bluetooth address");
		return -1;
	}
	rl_bdaddr bd;
	for (int i = 0; i < 6; i++)
		bd.b[i] = b[5 - i]; // bdaddr_t is little-endian
	int channel = spp_channel(&bd, err, errLength);
	if (channel < 0)
		return -1;
	int s = socket(RL_AF_BLUETOOTH, SOCK_STREAM, RL_BTPROTO_RFCOMM);
	if (s < 0) {
		set_error(err, errLength, "no RFCOMM support");
		return -1;
	}
	struct rl_sockaddr_rc a;
	memset(&a, 0, sizeof(a));
	a.rc_family = RL_AF_BLUETOOTH;
	a.rc_bdaddr = bd;
	a.rc_channel = (unsigned char)channel;
	if (connect(s, (struct sockaddr*)&a, sizeof(a)) != 0) {
		char msg[200];
		snprintf(msg, sizeof(msg), "RFCOMM channel %d: %s", channel, strerror(errno));
		set_error(err, errLength, msg);
		close(s);
		return -1;
	}
	return s;
}

int rl_bt_read(intptr_t sock, unsigned char* buffer, int capacity, int timeoutMs)
{
	int r = wait_readable((int)sock, timeoutMs);
	if (r == 0 || (r < 0 && errno == EINTR))
		return 0;
	if (r < 0)
		return -1;
	ssize_t n = recv((int)sock, buffer, (size_t)capacity, 0);
	return n > 0 ? (int)n : -1;
}

int rl_bt_write(intptr_t sock, const unsigned char* buffer, int length)
{
	int off = 0;
	while (off < length) {
		ssize_t n = send((int)sock, buffer + off, (size_t)(length - off), MSG_NOSIGNAL);
		if (n < 0 && errno == EINTR)
			continue;
		if (n <= 0)
			return -1;
		off += (int)n;
	}
	return off;
}

void rl_bt_close(intptr_t sock)
{
	shutdown((int)sock, SHUT_RDWR);
	close((int)sock);
}

int rl_secret_read(const char* name, char* value, int capacity) { (void)name; (void)value; (void)capacity; return -1; }
int rl_secret_write(const char* name, const char* value) { (void)name; (void)value; return -1; }

#else
// MARK: - macOS: IOKit / IOBluetooth / Keychain are used from Swift instead.

int rl_list_serial_ports(rl_port_info* out, int max) { (void)out; (void)max; return 0; }
intptr_t rl_serial_open(const char* path, int raiseDTR, char* err, int errLength)
{
	(void)path;
	(void)raiseDTR;
	set_error(err, errLength, "not used on this platform");
	return -1;
}
int rl_serial_read(intptr_t h, unsigned char* b, int c, int t) { (void)h; (void)b; (void)c; (void)t; return -1; }
int rl_serial_write(intptr_t h, const unsigned char* b, int l) { (void)h; (void)b; (void)l; return -1; }
void rl_serial_close(intptr_t h) { (void)h; }
int rl_bt_list_paired(rl_bt_device* out, int max) { (void)out; (void)max; return 0; }
intptr_t rl_bt_connect(const char* address, char* err, int errLength)
{
	(void)address;
	set_error(err, errLength, "not used on this platform");
	return -1;
}
int rl_bt_read(intptr_t s, unsigned char* b, int c, int t) { (void)s; (void)b; (void)c; (void)t; return -1; }
int rl_bt_write(intptr_t s, const unsigned char* b, int l) { (void)s; (void)b; (void)l; return -1; }
void rl_bt_close(intptr_t s) { (void)s; }
int rl_secret_read(const char* name, char* value, int capacity) { (void)name; (void)value; (void)capacity; return -1; }
int rl_secret_write(const char* name, const char* value) { (void)name; (void)value; return -1; }
#endif
