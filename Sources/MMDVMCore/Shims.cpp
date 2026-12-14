// ReflectorLink shims for MMDVMHost's process-level services: logging, JSON status, the UDP socket bridge,
// ID lookups (names come from radioid.net on the Swift side) and RSSI.

#include "Log.h"
#include "UDPSocket.h"
#include "DMRLookup.h"
#include "NXDNLookup.h"
#include "RSSIInterpolator.h"
#include "include/MMDVMCore.h"

#include <cstdarg>
#include <cstdio>
#include <cstring>
#include <deque>
#include "Display.h"

#include <map>
#include <mutex>
#include <vector>

bool g_listenOnly = false;

static mmdvm_log_cb s_log = nullptr;
static mmdvm_json_cb s_json = nullptr;

extern "C" void mmdvm_set_callbacks(mmdvm_log_cb log, mmdvm_json_cb json)
{
	s_log = log;
	s_json = json;
}

void Log(unsigned int level, const char* fmt, ...)
{
	if (s_log == nullptr || level < 2U)
		return;
	char buffer[512U];
	va_list vl;
	va_start(vl, fmt);
	::vsnprintf(buffer, sizeof(buffer), fmt, vl);
	va_end(vl);
	s_log(level, buffer);
}

void LogInitialise(unsigned int, unsigned int) {}
void LogFinalise() {}

void WriteJSON(const std::string& topLevel, nlohmann::json& json)
{
	if (s_json != nullptr)
		s_json(topLevel.c_str(), json.flatten().c_str());
}

// MARK: - Display (M17Control reports calls through CDisplay, not JSON)

static std::string trimmed(const char* s)
{
	std::string t(s != nullptr ? s : "");
	while (!t.empty() && t.back() == ' ')
		t.pop_back();
	return t;
}

void CDisplay::writeM17(const char* source, const char* dest, const char* type)
{
	m_source = (type != nullptr && type[0] == 'R') ? "rf" : "network";
	if (s_json == nullptr)
		return;
	std::string kv = "action=start\nsource=" + m_source + "\nsrc_callsign=" + trimmed(source) + "\ndst_callsign=" + trimmed(dest) + "\n";
	s_json("M17", kv.c_str());
}

void CDisplay::clearM17()
{
	if (m_source.empty())
		return;
	if (s_json != nullptr) {
		std::string kv = "action=end\nsource=" + m_source + "\n";
		s_json("M17", kv.c_str());
	}
	m_source.clear();
}

// MARK: - Socket bridge

namespace {
struct Channel {
	std::deque<std::vector<unsigned char>> toNetwork;   // written by the vendored class
	std::deque<std::vector<unsigned char>> fromNetwork; // read by the vendored class
};
std::mutex s_mutex;
std::map<unsigned short, Channel> s_channels;
}

CUDPSocket::CUDPSocket(const std::string&, unsigned short port) : m_channel(port) {}
CUDPSocket::CUDPSocket(unsigned short port) : m_channel(port) {}
CUDPSocket::~CUDPSocket() {}

bool CUDPSocket::open() { return true; }
bool CUDPSocket::open(const sockaddr_storage&) { return true; }
void CUDPSocket::close() {}

int CUDPSocket::read(unsigned char* buffer, unsigned int length, sockaddr_storage& address, unsigned int& addressLength)
{
	std::lock_guard<std::mutex> lock(s_mutex);
	Channel& ch = s_channels[m_channel];
	if (ch.fromNetwork.empty())
		return 0;
	std::vector<unsigned char> p = ch.fromNetwork.front();
	ch.fromNetwork.pop_front();
	unsigned int n = (unsigned int)p.size() < length ? (unsigned int)p.size() : length;
	::memcpy(buffer, p.data(), n);
	::memset(&address, 0, sizeof(address));
	address.ss_family = AF_INET;
	addressLength = sizeof(sockaddr_in);
	return int(n);
}

bool CUDPSocket::write(const unsigned char* buffer, unsigned int length, const sockaddr_storage&, unsigned int)
{
	std::lock_guard<std::mutex> lock(s_mutex);
	s_channels[m_channel].toNetwork.emplace_back(buffer, buffer + length);
	return true;
}

int CUDPSocket::lookup(const std::string&, unsigned short, sockaddr_storage& address, unsigned int& addressLength)
{
	::memset(&address, 0, sizeof(address));
	address.ss_family = AF_INET;
	addressLength = sizeof(sockaddr_in);
	return 0;
}

int CUDPSocket::lookup(const std::string& h, unsigned short p, sockaddr_storage& a, unsigned int& l, struct addrinfo&)
{
	return lookup(h, p, a, l);
}

bool CUDPSocket::match(const sockaddr_storage&, const sockaddr_storage&, IPMATCHTYPE) { return true; }

extern "C" void mmdvm_net_push(unsigned short channel, const unsigned char* data, unsigned int length)
{
	std::lock_guard<std::mutex> lock(s_mutex);
	s_channels[channel].fromNetwork.emplace_back(data, data + length);
}

extern "C" unsigned int mmdvm_net_pop(unsigned short channel, unsigned char* buffer, unsigned int capacity)
{
	std::lock_guard<std::mutex> lock(s_mutex);
	Channel& ch = s_channels[channel];
	if (ch.toNetwork.empty())
		return 0U;
	std::vector<unsigned char> p = ch.toNetwork.front();
	ch.toNetwork.pop_front();
	unsigned int n = (unsigned int)p.size() < capacity ? (unsigned int)p.size() : capacity;
	::memcpy(buffer, p.data(), n);
	return n;
}

extern "C" void mmdvm_net_clear(unsigned short channel)
{
	std::lock_guard<std::mutex> lock(s_mutex);
	s_channels.erase(channel);
}

// MARK: - Lookups / RSSI

std::string CDMRLookup::find(unsigned int id) { return std::to_string(id); }
void CDMRLookup::findWithName(unsigned int, class CUserDBentry*) {}
bool CDMRLookup::exists(unsigned int) { return true; }

std::string CNXDNLookup::find(unsigned int id) { return std::to_string(id); }
void CNXDNLookup::findWithName(unsigned int, class CUserDBentry*) {}
bool CNXDNLookup::exists(unsigned int) { return true; }

int CRSSIInterpolator::interpolate(uint16_t) const { return 0; }
