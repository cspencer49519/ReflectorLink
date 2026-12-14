// ReflectorLink shim for MMDVMHost's RSSIInterpolator (no RSSI from a terminal-mode radio).
#if !defined(RSSIINTERPOLATOR_H)
#define RSSIINTERPOLATOR_H
#include <cstdint>
class CRSSIInterpolator {
public:
	int interpolate(uint16_t raw) const;
};
#endif
