// ReflectorLink: a simulated terminal-mode radio for tests. Builds the frames an MMDVM modem would send the host
// (payload after the command byte: control byte + raw frame), using MMDVMHost's own encoders the same way its
// network→RF builders do (P25Control::createNet*, NXDNControl::writeNetwork, YSFControl). Plus small decoders
// for assertions.

#include "include/MMDVMCore.h"

#include "Sync.h"
#include "YSFDefines.h"
#include "YSFFICH.h"
#include "YSFPayload.h"
#include "P25Defines.h"
#include "P25Data.h"
#include "P25Audio.h"
#include "P25NID.h"
#include "P25LowSpeedData.h"
#include "NXDNDefines.h"
#include "NXDNLICH.h"
#include "NXDNSACCH.h"
#include "NXDNFACCH1.h"
#include "NXDNLayer3.h"
#include "NXDNAudio.h"

#include <cstring>
#include <string>

static const unsigned char BIT_MASK[] = {0x80U, 0x40U, 0x20U, 0x10U, 0x08U, 0x04U, 0x02U, 0x01U};
#define SIM_WRITE_BIT(p, i, b) p[(i) >> 3] = (b) ? (p[(i) >> 3] | BIT_MASK[(i) & 7]) : (p[(i) >> 3] & ~BIT_MASK[(i) & 7])

// MARK: - YSF

extern "C" unsigned int mmdvm_sim_ysf(int kind, unsigned int fn, const char* source, const char* dest, unsigned char* out)
{
	unsigned char* frame = out + 1U;
	out[0U] = 0x01U;
	::memset(frame, 0x00U, YSF_FRAME_LENGTH_BYTES);
	CSync::addYSFSync(frame);

	CYSFFICH fich;
	fich.setFI(kind == 0 ? YSF_FI_HEADER : (kind == 2 ? YSF_FI_TERMINATOR : YSF_FI_COMMUNICATIONS));
	fich.setBN(0U);
	fich.setBT(0U);
	fich.setFN(kind == 1 ? (unsigned char)(fn % 7U) : 0U);
	fich.setFT(6U);
	fich.setMR(YSF_MR_DIRECT);
	fich.setVoIP(false);
	fich.setDev(false);
	fich.setDGId(0U);
	fich.encode(frame);
	// CYSFFICH has no CS/CM/DT setters and starts zeroed: CM=0 (group), DT=0 (V/D mode 1), as MMDVMHost leaves them.

	if (kind != 1) {
		unsigned char csd1[20U], csd2[20U];
		std::string d(dest != nullptr ? dest : "ALL"), s(source != nullptr ? source : "");
		d.resize(YSF_CALLSIGN_LENGTH, ' ');
		s.resize(YSF_CALLSIGN_LENGTH, ' ');
		::memcpy(csd1, d.c_str(), YSF_CALLSIGN_LENGTH);
		::memcpy(csd1 + YSF_CALLSIGN_LENGTH, s.c_str(), YSF_CALLSIGN_LENGTH);
		::memset(csd2, ' ', 20U);
		CYSFPayload payload;
		payload.writeHeader(frame, csd1, csd2);
	}
	return YSF_FRAME_LENGTH_BYTES + 1U;
}

extern "C" bool mmdvm_decode_ysf_fich(const unsigned char* frame, unsigned int* fi, unsigned int* fn, unsigned int* dt)
{
	CYSFFICH fich;
	if (!fich.decode(frame))
		return false;
	*fi = fich.getFI();
	*fn = fich.getFN();
	*dt = fich.getDT();
	return true;
}

extern "C" bool mmdvm_decode_ysf_source(const unsigned char* frame, char* source11)
{
	unsigned char copy[YSF_FRAME_LENGTH_BYTES];
	::memcpy(copy, frame, YSF_FRAME_LENGTH_BYTES);
	CYSFPayload payload;
	if (!payload.processHeaderData(copy))
		return false;
	unsigned char* s = payload.getSource();
	if (s == nullptr)
		return false;
	::memcpy(source11, s, YSF_CALLSIGN_LENGTH);
	source11[YSF_CALLSIGN_LENGTH] = 0;
	return true;
}

// MARK: - P25

static void p25BusyBits(unsigned char* data, unsigned int lengthBits)
{
	for (unsigned int ss0 = P25_SS0_START; ss0 < lengthBits; ss0 += P25_INCREMENT) {
		SIM_WRITE_BIT(data, ss0, false);
		SIM_WRITE_BIT(data, ss0 + 1U, true);
	}
}

/// kind: 0 header (HDU), 1 LDU1, 2 LDU2, 3 terminator (TDU). Returns payload length; *command = MMDVM command.
extern "C" unsigned int mmdvm_sim_p25(int kind, unsigned int srcId, unsigned int dstId, unsigned int nac,
                                      unsigned char* out, unsigned char* command)
{
	unsigned char* frame = out + 1U;
	out[0U] = 0x01U;  // sync seen
	CP25NID nid(nac);
	CP25Data data;
	data.setLCF(P25_LCF_GROUP);
	data.setMFId(0U);
	data.setSrcId(srcId);
	data.setDstId(dstId);

	unsigned int bytes = kind == 0 ? P25_HDR_FRAME_LENGTH_BYTES : (kind == 3 ? P25_TERM_FRAME_LENGTH_BYTES : P25_LDU_FRAME_LENGTH_BYTES);
	::memset(frame, 0x00U, bytes);
	CSync::addP25Sync(frame);
	*command = kind == 0 ? 0x30U : 0x31U;

	if (kind == 0) {
		nid.encode(frame, P25_DUID_HEADER);
		data.encodeHeader(frame);
	} else if (kind == 3) {
		nid.encode(frame, P25_DUID_TERM);
	} else {
		nid.encode(frame, kind == 1 ? P25_DUID_LDU1 : P25_DUID_LDU2);
		if (kind == 1) data.encodeLDU1(frame); else data.encodeLDU2(frame);
		CP25Audio audio;
		for (unsigned int n = 0U; n < 9U; n++)
			audio.encode(frame, P25_NULL_IMBE, n);
		CP25LowSpeedData lsd;
		lsd.encode(frame);
	}
	p25BusyBits(frame, bytes * 8U);
	return bytes + 1U;
}

extern "C" bool mmdvm_decode_p25(const unsigned char* frame, unsigned int nac, unsigned int* duid, unsigned int* srcId, unsigned int* dstId)
{
	CP25NID nid(nac);
	if (!nid.decode(frame))
		return false;
	*duid = nid.getDUID();
	*srcId = 0U;
	*dstId = 0U;
	if (*duid == P25_DUID_LDU1) {
		CP25Data data;
		if (data.decodeLDU1(frame)) {
			*srcId = data.getSrcId();
			*dstId = data.getDstId();
		}
	}
	return true;
}

// MARK: - NXDN

static const unsigned char NXDN_SCRAMBLER[] = {
	0x00U, 0x00U, 0x00U, 0x82U, 0xA0U, 0x88U, 0x8AU, 0x00U, 0xA2U, 0xA8U, 0x82U, 0x8AU, 0x82U, 0x02U,
	0x20U, 0x08U, 0x8AU, 0x20U, 0xAAU, 0xA2U, 0x82U, 0x08U, 0x22U, 0x8AU, 0xAAU, 0x08U, 0x28U, 0x88U,
	0x28U, 0x28U, 0x00U, 0x0AU, 0x02U, 0x82U, 0x20U, 0x28U, 0x82U, 0x2AU, 0xAAU, 0x20U, 0x22U, 0x80U,
	0xA8U, 0x8AU, 0x08U, 0xA0U, 0xAAU, 0x02U};

static void nxdnLayer3(unsigned char type, unsigned int srcId, unsigned int dstId, unsigned char* msg22)
{
	::memset(msg22, 0x00U, 22U);
	msg22[0U] = type;
	msg22[2U] = 0x20U;  // call type 001 = group (NXDNGateway tests 0x20; MMDVMHost tests 0x80 = individual)
	msg22[3U] = (srcId >> 8) & 0xFFU;
	msg22[4U] = srcId & 0xFFU;
	msg22[5U] = (dstId >> 8) & 0xFFU;
	msg22[6U] = dstId & 0xFFU;
}

/// kind: 0 voice header (VCALL on FACCH1), 1 voice frame n (0…3, SACCH carries VCALL quarter n), 2 TX release.
extern "C" unsigned int mmdvm_sim_nxdn(int kind, unsigned int n, unsigned int srcId, unsigned int dstId, unsigned int ran,
                                       unsigned char* out)
{
	unsigned char* frame = out + 1U;
	out[0U] = 0x01U;
	::memset(frame, 0x00U, NXDN_FRAME_LENGTH_BYTES);
	CSync::addNXDNSync(frame);

	unsigned char msg[22U];
	nxdnLayer3(kind == 2 ? NXDN_MESSAGE_TYPE_TX_REL : NXDN_MESSAGE_TYPE_VCALL, srcId, dstId, msg);

	CNXDNLICH lich;
	lich.setRFCT(NXDN_LICH_RFCT_RDCH);
	lich.setFCT(kind == 1 ? NXDN_LICH_USC_SACCH_SS : NXDN_LICH_USC_SACCH_NS);
	lich.setOption(kind == 1 ? NXDN_LICH_STEAL_NONE : NXDN_LICH_STEAL_FACCH);
	lich.setDirection(NXDN_LICH_DIRECTION_INBOUND);
	lich.encode(frame);

	CNXDNSACCH sacch;
	sacch.setRAN(ran);
	if (kind == 1) {
		static const unsigned char SR[] = {NXDN_SR_1_4, NXDN_SR_2_4, NXDN_SR_3_4, NXDN_SR_4_4};
		CNXDNLayer3 l3;
		l3.setData(msg, 22U);
		unsigned char part[3U] = {0U, 0U, 0U};
		l3.encode(part, 18U, (n % 4U) * 18U);
		sacch.setStructure(SR[n % 4U]);
		sacch.setData(part);
		sacch.encode(frame);
		// Four AMBE+2 voice channels of silence-ish bits.
		unsigned char ambe[14U];
		::memset(ambe, 0x55U, sizeof(ambe));
		CNXDNAudio audio;
		audio.encode(ambe, frame + NXDN_FSW_LICH_SACCH_LENGTH_BYTES + 0U);
		audio.encode(ambe, frame + NXDN_FSW_LICH_SACCH_LENGTH_BYTES + 18U);
	} else {
		sacch.setStructure(NXDN_SR_SINGLE);
		sacch.setData(SACCH_IDLE);
		sacch.encode(frame);
		CNXDNFACCH1 facch;
		facch.setData(msg);
		facch.encode(frame, NXDN_FSW_LENGTH_BITS + NXDN_LICH_LENGTH_BITS + NXDN_SACCH_LENGTH_BITS);
		facch.encode(frame, NXDN_FSW_LENGTH_BITS + NXDN_LICH_LENGTH_BITS + NXDN_SACCH_LENGTH_BITS + NXDN_FACCH1_LENGTH_BITS);
	}
	for (unsigned int i = 0U; i < NXDN_FRAME_LENGTH_BYTES; i++)
		frame[i] ^= NXDN_SCRAMBLER[i];
	return NXDN_FRAME_LENGTH_BYTES + 1U;
}

/// Descrambles and decodes LICH; for SACCH_NS frames also the FACCH1 layer 3 (type, src, dst).
extern "C" bool mmdvm_decode_nxdn(const unsigned char* scrambled, unsigned int* usc, unsigned int* type, unsigned int* srcId, unsigned int* dstId)
{
	unsigned char frame[NXDN_FRAME_LENGTH_BYTES];
	for (unsigned int i = 0U; i < NXDN_FRAME_LENGTH_BYTES; i++)
		frame[i] = scrambled[i] ^ NXDN_SCRAMBLER[i];
	CNXDNLICH lich;
	if (!lich.decode(frame))
		return false;
	*usc = lich.getFCT();
	*type = 0xFFU;
	*srcId = 0U;
	*dstId = 0U;
	if (*usc == NXDN_LICH_USC_SACCH_NS) {
		CNXDNFACCH1 facch;
		bool ok = facch.decode(frame, NXDN_FSW_LENGTH_BITS + NXDN_LICH_LENGTH_BITS + NXDN_SACCH_LENGTH_BITS);
		if (!ok)
			ok = facch.decode(frame, NXDN_FSW_LENGTH_BITS + NXDN_LICH_LENGTH_BITS + NXDN_SACCH_LENGTH_BITS + NXDN_FACCH1_LENGTH_BITS);
		if (ok) {
			unsigned char msg[10U];
			facch.getData(msg);
			CNXDNLayer3 l3;
			l3.setData(msg, 10U);
			*type = l3.getMessageType();
			*srcId = l3.getSourceUnitId();
			*dstId = l3.getDestinationGroupId();
		}
	}
	return true;
}

// MARK: - M17

#include "M17Defines.h"
#include "M17LSF.h"
#include "M17Convolution.h"
#include "M17Utils.h"
#include "M17CRC.h"
#include "Golay24128.h"

// M17Control.cpp's tables (static there), copied verbatim.
static const unsigned int M17_INTERLEAVER[] = {
	0U, 137U, 90U, 227U, 180U, 317U, 270U, 39U, 360U, 129U, 82U, 219U, 172U, 309U, 262U, 31U, 352U, 121U, 74U, 211U, 164U,
	301U, 254U, 23U, 344U, 113U, 66U, 203U, 156U, 293U, 246U, 15U, 336U, 105U, 58U, 195U, 148U, 285U, 238U, 7U, 328U, 97U,
	50U, 187U, 140U, 277U, 230U, 367U, 320U, 89U, 42U, 179U, 132U, 269U, 222U, 359U, 312U, 81U, 34U, 171U, 124U, 261U, 214U,
	351U, 304U, 73U, 26U, 163U, 116U, 253U, 206U, 343U, 296U, 65U, 18U, 155U, 108U, 245U, 198U, 335U, 288U, 57U, 10U, 147U,
	100U, 237U, 190U, 327U, 280U, 49U, 2U, 139U, 92U, 229U, 182U, 319U, 272U, 41U, 362U, 131U, 84U, 221U, 174U, 311U, 264U,
	33U, 354U, 123U, 76U, 213U, 166U, 303U, 256U, 25U, 346U, 115U, 68U, 205U, 158U, 295U, 248U, 17U, 338U, 107U, 60U, 197U,
	150U, 287U, 240U, 9U, 330U, 99U, 52U, 189U, 142U, 279U, 232U, 1U, 322U, 91U, 44U, 181U, 134U, 271U, 224U, 361U, 314U, 83U,
	36U, 173U, 126U, 263U, 216U, 353U, 306U, 75U, 28U, 165U, 118U, 255U, 208U, 345U, 298U, 67U, 20U, 157U, 110U, 247U, 200U,
	337U, 290U, 59U, 12U, 149U, 102U, 239U, 192U, 329U, 282U, 51U, 4U, 141U, 94U, 231U, 184U, 321U, 274U, 43U, 364U, 133U, 86U,
	223U, 176U, 313U, 266U, 35U, 356U, 125U, 78U, 215U, 168U, 305U, 258U, 27U, 348U, 117U, 70U, 207U, 160U, 297U, 250U, 19U,
	340U, 109U, 62U, 199U, 152U, 289U, 242U, 11U, 332U, 101U, 54U, 191U, 144U, 281U, 234U, 3U, 324U, 93U, 46U, 183U, 136U, 273U,
	226U, 363U, 316U, 85U, 38U, 175U, 128U, 265U, 218U, 355U, 308U, 77U, 30U, 167U, 120U, 257U, 210U, 347U, 300U, 69U, 22U,
	159U, 112U, 249U, 202U, 339U, 292U, 61U, 14U, 151U, 104U, 241U, 194U, 331U, 284U, 53U, 6U, 143U, 96U, 233U, 186U, 323U,
	276U, 45U, 366U, 135U, 88U, 225U, 178U, 315U, 268U, 37U, 358U, 127U, 80U, 217U, 170U, 307U, 260U, 29U, 350U, 119U, 72U,
	209U, 162U, 299U, 252U, 21U, 342U, 111U, 64U, 201U, 154U, 291U, 244U, 13U, 334U, 103U, 56U, 193U, 146U, 283U, 236U, 5U,
	326U, 95U, 48U, 185U, 138U, 275U, 228U, 365U, 318U, 87U, 40U, 177U, 130U, 267U, 220U, 357U, 310U, 79U, 32U, 169U, 122U,
	259U, 212U, 349U, 302U, 71U, 24U, 161U, 114U, 251U, 204U, 341U, 294U, 63U, 16U, 153U, 106U, 243U, 196U, 333U, 286U, 55U,
	8U, 145U, 98U, 235U, 188U, 325U, 278U, 47U};

static const unsigned char M17_SCRAMBLER[] = {
	0x00U, 0x00U, 0xD6U, 0xB5U, 0xE2U, 0x30U, 0x82U, 0xFFU, 0x84U, 0x62U, 0xBAU, 0x4EU, 0x96U, 0x90U, 0xD8U, 0x98U, 0xDDU,
	0x5DU, 0x0CU, 0xC8U, 0x52U, 0x43U, 0x91U, 0x1DU, 0xF8U, 0x6EU, 0x68U, 0x2FU, 0x35U, 0xDAU, 0x14U, 0xEAU, 0xCDU, 0x76U,
	0x19U, 0x8DU, 0xD5U, 0x80U, 0xD1U, 0x33U, 0x87U, 0x13U, 0x57U, 0x18U, 0x2DU, 0x29U, 0x78U, 0xC3U};

// #define	DUMP_M17


#define SIM_READ_BIT(p, i) (p[(i) >> 3] & BIT_MASK[(i) & 7])

// M17Control::interleaver / decorrelator (the interleaver is its own inverse).
static void m17Interleave(const unsigned char* in, unsigned char* out)
{
	::memcpy(out, in, M17_SYNC_LENGTH_BYTES);
	for (unsigned int i = 0U; i < (M17_FRAME_LENGTH_BITS - M17_SYNC_LENGTH_BITS); i++) {
		bool b = SIM_READ_BIT(in, i + M17_SYNC_LENGTH_BITS) != 0U;
		unsigned int n2 = M17_INTERLEAVER[i] + M17_SYNC_LENGTH_BITS;
		SIM_WRITE_BIT(out, n2, b);
	}
}

static void m17Decorrelate(const unsigned char* in, unsigned char* out)
{
	::memcpy(out, in, M17_SYNC_LENGTH_BYTES);
	for (unsigned int i = M17_SYNC_LENGTH_BYTES; i < M17_FRAME_LENGTH_BYTES; i++)
		out[i] = in[i] ^ M17_SCRAMBLER[i];
}

static void m17Finish(unsigned char* frame)
{
	unsigned char temp[M17_FRAME_LENGTH_BYTES];
	m17Interleave(frame, temp);
	m17Decorrelate(temp, frame);
}

/// kind: 0 link setup, 1 stream frame `fn` (LICH fragment fn % 6), 2 EOT. Payload = control byte + 48-byte frame.
/// The voice LSF (3200 bps, CAN `can`) is built as M17Control::writeNetwork does.
extern "C" unsigned int mmdvm_sim_m17(int kind, unsigned int fn, bool last, const char* source, const char* dest,
                                      unsigned int can, unsigned char* out)
{
	unsigned char* frame = out + 1U;
	out[0U] = 0x00U;
	::memset(frame, 0x00U, M17_FRAME_LENGTH_BYTES);

	CM17LSF lsf;
	lsf.setSource(source != nullptr ? source : "");
	lsf.setDest(dest != nullptr ? dest : "ALL");
	lsf.setPacketStream(M17_STREAM_TYPE);
	lsf.setDataType(M17_DATA_TYPE_VOICE);
	lsf.setEncryptionType(M17_ENCRYPTION_TYPE_NONE);
	lsf.setEncryptionSubType(M17_ENCRYPTION_SUB_TYPE_TEXT);
	lsf.setCAN(can);

	if (kind == 0) {
		CSync::addM17LinkSetupSync(frame);
		unsigned char setup[M17_LSF_LENGTH_BYTES];
		lsf.getLinkSetup(setup);
		CM17Convolution conv;
		conv.encodeLinkSetup(setup, frame + M17_SYNC_LENGTH_BYTES);
		m17Finish(frame);
	} else if (kind == 1) {
		CSync::addM17StreamSync(frame);
		unsigned int n = fn % 6U;
		unsigned char lich[M17_LICH_FRAGMENT_LENGTH_BYTES];
		lsf.getFragment(lich, n);
		lich[5U] = (n & 0x07U) << 5;
		unsigned int f1, f2, f3, f4;
		CM17Utils::splitFragmentLICH(lich, f1, f2, f3, f4);
		CM17Utils::combineFragmentLICHFEC(CGolay24128::encode24128(f1), CGolay24128::encode24128(f2),
		                                  CGolay24128::encode24128(f3), CGolay24128::encode24128(f4),
		                                  frame + M17_SYNC_LENGTH_BYTES);
		unsigned char payload[M17_FN_LENGTH_BYTES + M17_PAYLOAD_LENGTH_BYTES];
		unsigned int f = (fn & 0x7FFFU) | (last ? 0x8000U : 0U);
		payload[0U] = (f >> 8) & 0xFFU;
		payload[1U] = f & 0xFFU;
		::memset(payload + 2U, 0x55U, M17_PAYLOAD_LENGTH_BYTES);
		CM17Convolution conv;
		conv.encodeData(payload, frame + M17_SYNC_LENGTH_BYTES + M17_LICH_FRAGMENT_FEC_LENGTH_BYTES);
		m17Finish(frame);
	} else {
		for (unsigned int i = 0U; i < M17_FRAME_LENGTH_BYTES; i += M17_SYNC_LENGTH_BYTES)
			CSync::addM17EOTSync(frame + i);
	}
	return M17_FRAME_LENGTH_BYTES + 1U;
}

/// Decodes a link setup frame (48 bytes as sent to the modem): source / destination callsigns (10 bytes each).
extern "C" bool mmdvm_decode_m17_lsf(const unsigned char* frame48, char* source10, char* dest10, unsigned int* can)
{
	unsigned char temp[M17_FRAME_LENGTH_BYTES], data[M17_FRAME_LENGTH_BYTES];
	m17Decorrelate(frame48, temp);
	m17Interleave(temp, data);
	unsigned char setup[M17_LSF_LENGTH_BYTES];
	CM17Convolution conv;
	conv.decodeLinkSetup(data + M17_SYNC_LENGTH_BYTES, setup);
	if (!CM17CRC::checkCRC16(setup, M17_LSF_LENGTH_BYTES))
		return false;
	CM17LSF lsf;
	lsf.setLinkSetup(setup);
	std::string s = lsf.getSource(), d = lsf.getDest();
	::snprintf(source10, 10U, "%s", s.c_str());
	::snprintf(dest10, 10U, "%s", d.c_str());
	*can = lsf.getCAN();
	return true;
}
