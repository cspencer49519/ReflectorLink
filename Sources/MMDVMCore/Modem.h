// ReflectorLink shim: the vendored control classes include Modem.h but use nothing from it (only Defines.h tags).
#if !defined(MODEM_H)
#define MODEM_H
#include "Defines.h"
// MMDVMHost 218a017's M17Control predates the switch to scoped enums: alias the old names.
#if defined(USE_M17)
constexpr RPT_RF_STATE RS_RF_LISTENING  = RPT_RF_STATE::LISTENING;
constexpr RPT_RF_STATE RS_RF_LATE_ENTRY = RPT_RF_STATE::LATE_ENTRY;
constexpr RPT_RF_STATE RS_RF_AUDIO      = RPT_RF_STATE::AUDIO;
constexpr RPT_RF_STATE RS_RF_DATA_AUDIO = RPT_RF_STATE::DATA_AUDIO;
constexpr RPT_RF_STATE RS_RF_DATA       = RPT_RF_STATE::DATA;
constexpr RPT_RF_STATE RS_RF_REJECTED   = RPT_RF_STATE::REJECTED;
constexpr RPT_RF_STATE RS_RF_INVALID    = RPT_RF_STATE::INVALID;
constexpr RPT_NET_STATE RS_NET_IDLE       = RPT_NET_STATE::IDLE;
constexpr RPT_NET_STATE RS_NET_AUDIO      = RPT_NET_STATE::AUDIO;
constexpr RPT_NET_STATE RS_NET_DATA_AUDIO = RPT_NET_STATE::DATA_AUDIO;
constexpr RPT_NET_STATE RS_NET_DATA       = RPT_NET_STATE::DATA;
#endif

#endif
