// Test-vector oracle: MMDVMHost's own DMR FEC/LC code, compiled unchanged, prints JSON vectors.
#include "BPTC19696.h"
#include "DMRDefines.h"
#include "DMREMB.h"
#include "DMREmbeddedData.h"
#include "DMRFullLC.h"
#include "DMRLC.h"
#include "DMRSlotType.h"
#include "Golay2087.h"
#include "QR1676.h"
#include "Sync.h"
#include <cstdarg>
#include <cstdio>
#include <cstring>

void Log(unsigned int, const char*, ...) {}

static void hex(const unsigned char* d, unsigned int n) {
    printf("\"");
    for (unsigned int i = 0; i < n; i++) printf("%02X", d[i]);
    printf("\"");
}

int main() {
    struct { FLCO flco; unsigned int src, dst; unsigned char fid, opt; } lcs[] = {
        {FLCO::GROUP, 3100001, 91, 0, 0},
        {FLCO::GROUP, 1234567, 3100, 16, 0x20},
        {FLCO::USER_USER, 2041234, 3112345, 0, 0},
        {FLCO::GROUP, 16777215, 9, 0, 0},
    };
    printf("{\"lcs\":[\n");
    for (unsigned int k = 0; k < sizeof(lcs) / sizeof(lcs[0]); k++) {
        CDMRLC lc(lcs[k].flco, lcs[k].src, lcs[k].dst);
        lc.setFID(lcs[k].fid);
        unsigned char raw[12];
        unsigned char lcBytes[9];
        lc.getData(lcBytes);
        lcBytes[2] = lcs[k].opt;
        CDMRLC lc2(lcBytes);
        printf(" {\"flco\":%u,\"src\":%u,\"dst\":%u,\"fid\":%u,\"opt\":%u,\"lc\":", (unsigned)lcs[k].flco, lcs[k].src,
               lcs[k].dst, lcs[k].fid, lcs[k].opt);
        hex(lcBytes, 9);
        for (unsigned int cc = 1; cc <= 2; cc++) {
            for (int dt = 1; dt <= 2; dt++) {
                unsigned char burst[33];
                memset(burst, 0, 33);
                CSync::addDMRDataSync(burst, false);  // MS-sourced
                CDMRFullLC full;
                full.encode(lc2, burst, dt);
                CDMRSlotType st;
                st.setColorCode(cc);
                st.setDataType(dt);
                st.getData(burst);
                printf(",\"%s%u\":", dt == 1 ? "hdr" : "term", cc);
                hex(burst, 33);
                if (cc == 1 && dt == 1) {
                    // Decode with 3 bit errors.
                    burst[0] ^= 0x80; burst[5] ^= 0x04; burst[30] ^= 0x10;
                    CDMRLC* d = full.decode(burst, 1);
                    printf(",\"decoded\":");
                    if (d) { unsigned char b[9]; d->getData(b); hex(b, 9); delete d; } else printf("null");
                }
            }
        }
        // Embedded LC on voice frames B..E, then F (n=5), on a silence burst, cc=1.
        CDMREmbeddedData emb;
        emb.setLC(lc2);
        printf(",\"voice\":[");
        for (unsigned char n = 1; n <= 5; n++) {
            unsigned char burst[33];
            memcpy(burst, DMR_SILENCE_DATA + 2, 33);
            unsigned char lcss = emb.getData(burst, n);
            CDMREMB e;
            e.setColorCode(1);
            e.setLCSS(lcss);
            e.getData(burst);
            printf("%s{\"n\":%u,\"lcss\":%u,\"burst\":", n == 1 ? "" : ",", n, lcss);
            hex(burst, 33);
            printf("}");
        }
        printf("]}%s\n", k + 1 < sizeof(lcs) / sizeof(lcs[0]) ? "," : "");
    }
    printf("],\n\"golay\":[");
    for (unsigned int v = 0; v < 256; v++) {
        unsigned char d[3] = {(unsigned char)v, 0, 0};
        CGolay2087::encode(d);
        printf("%s%u", v ? "," : "", (d[0] << 16) | (d[1] << 8) | d[2]);
    }
    printf("],\n\"qr\":[");
    for (unsigned int v = 0; v < 128; v++) {
        unsigned char d[2] = {(unsigned char)(v << 1), 0};
        CQR1676::encode(d);
        printf("%s%u", v ? "," : "", (d[0] << 8) | d[1]);
    }
    unsigned char idle[35];
    memcpy(idle, DMR_IDLE_DATA, 35);
    CDMRSlotType st;
    st.setColorCode(1);
    st.setDataType(DT_IDLE);
    st.getData(idle + 2);
    printf("],\n\"idle1\":");
    hex(idle + 2, 33);
    unsigned char vs[33];
    memcpy(vs, DMR_SILENCE_DATA + 2, 33);
    CSync::addDMRAudioSync(vs, false);
    printf(",\n\"silenceSyncMS\":");
    hex(vs, 33);
    printf("}\n");
    return 0;
}
