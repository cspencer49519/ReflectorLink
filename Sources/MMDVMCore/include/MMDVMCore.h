// C interface to MMDVMHost's YSF / P25 / NXDN control and network classes (G4KLX, GPL-2.0), vendored unchanged
// in this target. The Swift side moves modem frames in and out, clocks the engine, and carries the network
// packets the vendored classes produce to and from real reflectors.
#ifndef MMDVMCORE_H
#define MMDVMCORE_H

#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef void (*mmdvm_log_cb)(unsigned int level, const char* message);
/// MMDVMHost status JSON, flattened to "key=value\n" lines (topic "YSF", "P25", "NXDN", "BER", "RSSI").
typedef void (*mmdvm_json_cb)(const char* topic, const char* keyValues);
void mmdvm_set_callbacks(mmdvm_log_cb log, mmdvm_json_cb json);

typedef struct mmdvm_engine mmdvm_engine;

enum { MMDVM_ENGINE_YSF = 3, MMDVM_ENGINE_P25 = 4, MMDVM_ENGINE_NXDN = 5, MMDVM_ENGINE_M17 = 7 };

/// `id` is the DMR/NXDN ID (P25 & NXDN), `nacOrRan` the P25 NAC, NXDN RAN or M17 CAN. `channel` names the socket bridge.
mmdvm_engine* mmdvm_engine_create(int mode, const char* callsign, unsigned int id, unsigned int nacOrRan,
                                  unsigned short channel);
void mmdvm_engine_destroy(mmdvm_engine* engine);

/// A frame from the modem as MMDVMHost queues it: data[0] = TAG (0 header, 1 data, 2 lost, 3 EOT), then the
/// MMDVM payload after the command byte. Returns MMDVMHost's "keep the mode active" result.
bool mmdvm_engine_write_modem(mmdvm_engine* engine, const unsigned char* data, unsigned int length);
/// Next frame for the modem (same layout), 0 if none. `buffer` must hold 300 bytes.
unsigned int mmdvm_engine_read_modem(mmdvm_engine* engine, unsigned char* buffer);
void mmdvm_engine_clock(mmdvm_engine* engine, unsigned int ms);

/// Socket bridge for the vendored network classes.
void mmdvm_net_push(unsigned short channel, const unsigned char* data, unsigned int length);
unsigned int mmdvm_net_pop(unsigned short channel, unsigned char* buffer, unsigned int capacity);
void mmdvm_net_clear(unsigned short channel);

// Test support: a simulated terminal-mode radio (MMDVM payloads: control byte + raw frame) and decoders.
unsigned int mmdvm_sim_ysf(int kind, unsigned int fn, const char* source, const char* dest, unsigned char* out);
bool mmdvm_decode_ysf_fich(const unsigned char* frame, unsigned int* fi, unsigned int* fn, unsigned int* dt);
bool mmdvm_decode_ysf_source(const unsigned char* frame, char* source11);
unsigned int mmdvm_sim_p25(int kind, unsigned int srcId, unsigned int dstId, unsigned int nac, unsigned char* out,
                           unsigned char* command);
bool mmdvm_decode_p25(const unsigned char* frame, unsigned int nac, unsigned int* duid, unsigned int* srcId,
                      unsigned int* dstId);
unsigned int mmdvm_sim_nxdn(int kind, unsigned int n, unsigned int srcId, unsigned int dstId, unsigned int ran,
                            unsigned char* out);
bool mmdvm_decode_nxdn(const unsigned char* scrambled, unsigned int* usc, unsigned int* type, unsigned int* srcId,
                       unsigned int* dstId);
unsigned int mmdvm_sim_m17(int kind, unsigned int fn, bool last, const char* source, const char* dest, unsigned int can,
                           unsigned char* out);
bool mmdvm_decode_m17_lsf(const unsigned char* frame48, char* source10, char* dest10, unsigned int* can);

#ifdef __cplusplus
}
#endif

#endif
