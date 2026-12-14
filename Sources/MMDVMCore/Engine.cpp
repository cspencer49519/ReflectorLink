// ReflectorLink: constructs MMDVMHost's control + network objects the way MMDVM-Host.cpp does (simplex,
// MMDVM.ini defaults: Timeout=180, P25 OverrideUIDCheck, NXDN jitter 320 ms) and exposes them to Swift.

#include "include/MMDVMCore.h"

#include "YSFControl.h"
#include "YSFNetwork.h"
#include "P25Control.h"
#include "P25Network.h"
#include "NXDNControl.h"
#include "NXDNIcomNetwork.h"
#include "M17Control.h"
#include "M17Network.h"
#include "Display.h"
#include "DMRLookup.h"
#include "NXDNLookup.h"
#include "RSSIInterpolator.h"

struct mmdvm_engine {
	int mode = 0;
	CRSSIInterpolator rssi;
	CDMRLookup dmrLookup;
	CNXDNLookup nxdnLookup;
	CYSFNetwork* ysfNet = nullptr;
	CYSFControl* ysf = nullptr;
	CP25Network* p25Net = nullptr;
	CP25Control* p25 = nullptr;
	CNXDNIcomNetwork* nxdnNet = nullptr;
	CNXDNControl* nxdn = nullptr;
	CDisplay display;
	CM17Network* m17Net = nullptr;
	CM17Control* m17 = nullptr;
};

static const unsigned int TIMEOUT = 180U;

extern "C" mmdvm_engine* mmdvm_engine_create(int mode, const char* callsign, unsigned int id, unsigned int nacOrRan,
                                             unsigned short channel)
{
	mmdvm_engine* e = new mmdvm_engine;
	e->mode = mode;
	std::string cs(callsign != nullptr ? callsign : "");
	switch (mode) {
	case MMDVM_ENGINE_YSF:
		e->ysfNet = new CYSFNetwork("127.0.0.1", channel, "127.0.0.1", 4200U, cs, false);
		e->ysfNet->open();
		e->ysfNet->enable(true);
		e->ysf = new CYSFControl(cs, false, e->ysfNet, TIMEOUT, false, false, false, &e->rssi);
		break;
	case MMDVM_ENGINE_P25:
		e->p25Net = new CP25Network("127.0.0.1", 4210U, "127.0.0.1", channel, false);
		e->p25Net->open();
		e->p25Net->enable(true);
		e->p25 = new CP25Control(nacOrRan, id, false, true, e->p25Net, TIMEOUT, false, &e->dmrLookup, false, false, &e->rssi);
		break;
	case MMDVM_ENGINE_NXDN:
		e->nxdnNet = new CNXDNIcomNetwork("127.0.0.1", channel, "127.0.0.1", 4220U, false);
		e->nxdnNet->open();
		e->nxdnNet->enable(true);
		e->nxdn = new CNXDNControl(nacOrRan, id, false, e->nxdnNet, TIMEOUT, false, false, 320U, &e->nxdnLookup, &e->rssi);
		break;
	case MMDVM_ENGINE_M17:
		// MMDVMHost 218a017: CAN = nacOrRan, SelfOnly off, AllowEncryption off.
		e->m17Net = new CM17Network("127.0.0.1", channel, "127.0.0.1", 17011U, false);
		e->m17Net->open();
		e->m17Net->enable(true);
		e->m17 = new CM17Control(cs, nacOrRan & 0x0FU, false, false, e->m17Net, &e->display, TIMEOUT, false, &e->rssi);
		e->m17->enable(true);
		break;
	default:
		delete e;
		return nullptr;
	}
	return e;
}

extern "C" void mmdvm_engine_destroy(mmdvm_engine* e)
{
	if (e == nullptr)
		return;
	delete e->ysf;
	delete e->ysfNet;
	delete e->p25;
	delete e->p25Net;
	delete e->nxdn;
	delete e->nxdnNet;
	delete e->m17;
	delete e->m17Net;
	delete e;
}

extern "C" bool mmdvm_engine_write_modem(mmdvm_engine* e, const unsigned char* data, unsigned int length)
{
	unsigned char buffer[300U];
	if (length > sizeof(buffer))
		return false;
	::memcpy(buffer, data, length);
	if (e->ysf != nullptr) return e->ysf->writeModem(buffer, length);
	if (e->p25 != nullptr) return e->p25->writeModem(buffer, length);
	if (e->nxdn != nullptr) return e->nxdn->writeModem(buffer, length);
	if (e->m17 != nullptr) return e->m17->writeModem(buffer, length);
	return false;
}

extern "C" unsigned int mmdvm_engine_read_modem(mmdvm_engine* e, unsigned char* buffer)
{
	if (e->ysf != nullptr) return e->ysf->readModem(buffer);
	if (e->p25 != nullptr) return e->p25->readModem(buffer);
	if (e->nxdn != nullptr) return e->nxdn->readModem(buffer);
	if (e->m17 != nullptr) return e->m17->readModem(buffer);
	return 0U;
}

extern "C" void mmdvm_engine_clock(mmdvm_engine* e, unsigned int ms)
{
	// MMDVM-Host.cpp: controls first, then their networks.
	if (e->ysf != nullptr) { e->ysf->clock(ms); e->ysfNet->clock(ms); }
	if (e->p25 != nullptr) { e->p25->clock(ms); e->p25Net->clock(ms); }
	if (e->nxdn != nullptr) { e->nxdn->clock(ms); e->nxdnNet->clock(ms); }
	if (e->m17 != nullptr) { e->m17->clock(ms); e->m17Net->clock(ms); }
}
