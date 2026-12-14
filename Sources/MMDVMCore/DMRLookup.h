// ReflectorLink shim for MMDVMHost's DMRLookup (names are looked up on radioid.net by the Swift side).
#if !defined(DMRLookup_H)
#define DMRLookup_H
#include <string>
#include "UserDBentry.h"
class CDMRLookup {
public:
	std::string find(unsigned int id);
	void findWithName(unsigned int id, class CUserDBentry* entry);
	bool exists(unsigned int id);
};
#endif
