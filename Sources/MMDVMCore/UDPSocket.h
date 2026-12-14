// ReflectorLink shim replacing MMDVMHost's UDPSocket: the vendored network classes (YSFNetwork, P25Network,
// NXDNIcomNetwork) keep their packet formats unchanged, but their "socket" is a pair of queues the Swift side
// drains and fills. The local port picks the channel (one per mode).
#if !defined(UDPSocket_H)
#define	UDPSocket_H

#if defined(_WIN32) || defined(_WIN64)
#include <winsock2.h>
#include <ws2tcpip.h>
#else
#include <netdb.h>
#include <netinet/in.h>
#include <sys/socket.h>
#endif

#include <string>

enum class IPMATCHTYPE {
	ADDRESS_AND_PORT,
	ADDRESS_ONLY
};

class CUDPSocket {
public:
	CUDPSocket(const std::string& address, unsigned short port = 0U);
	CUDPSocket(unsigned short port = 0U);
	~CUDPSocket();

	bool open();
	bool open(const sockaddr_storage& address);

	int  read(unsigned char* buffer, unsigned int length, sockaddr_storage& address, unsigned int &addressLength);
	bool write(const unsigned char* buffer, unsigned int length, const sockaddr_storage& address, unsigned int addressLength);

	void close();

	static void startup() {}
	static void shutdown() {}

	static int lookup(const std::string& hostName, unsigned short port, sockaddr_storage& address, unsigned int& addressLength);
	static int lookup(const std::string& hostName, unsigned short port, sockaddr_storage& address, unsigned int& addressLength, struct addrinfo& hints);

	static bool match(const sockaddr_storage& addr1, const sockaddr_storage& addr2, IPMATCHTYPE type = IPMATCHTYPE::ADDRESS_AND_PORT);

	static bool isNone(const sockaddr_storage& addr) { return false; }

private:
	unsigned short m_channel;
};

#endif
