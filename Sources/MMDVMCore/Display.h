// ReflectorLink shim: MMDVMHost's CDisplay, reduced to the calls M17Control makes. writeM17/clearM17 become the
// same start/end status events the other modes publish as JSON (see Shims.cpp).

#if !defined(DISPLAY_H)
#define DISPLAY_H

#include <string>

class CDisplay {
public:
	void writeM17(const char* source, const char* dest, const char* type);
	void writeM17RSSI(unsigned char) {}
	void writeM17BER(float) {}
	void clearM17();

private:
	std::string m_source;  // "rf" or "network" of the call in progress
};

#endif
