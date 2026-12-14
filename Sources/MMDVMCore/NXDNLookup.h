// ReflectorLink shim for MMDVMHost's NXDNLookup.
#if !defined(NXDNLookup_H)
#define NXDNLookup_H
#include <string>
#include "UserDBentry.h"
class CNXDNLookup {
public:
	std::string find(unsigned int id);
	void findWithName(unsigned int id, class CUserDBentry* entry);
	bool exists(unsigned int id);
};
#endif
