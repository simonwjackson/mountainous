/* SPDX-License-Identifier: GPL-2.0 */
#ifndef USB_SOURCE_H
#define USB_SOURCE_H

/* Does the USB-C source offer 3 A at 5 V? Pure code, the caller supplies bool.
 *
 * As stock (kernel_samsung_sm8150_gts6lwifi, 37cf30da, s2mm005_pd.c:361-377):
 * the pull-up (Rp) counts only while no Power Delivery contract stands, PD state
 * 17. In state 21 the source's own list counts. PD 3 sources use the pull-up to
 * say who may talk then: 10k no longer means 3 A.
 * Whatever is not plainly 3 A is no: the charger then keeps its 2 A.
 */
#define S2MM005_FUNC_STATE	0x0020	/* s2mm005.h, FUNC_STATE_Type */
#define S2MM005_TX_REQUEST	0x0240	/* s2mm005.h:48 */
#define S2MM005_RX_SRC_CAPA	0x0260	/* s2mm005.h:49 */
#define S2MM005_SNK_WAIT_CAP	17
#define S2MM005_SNK_READY	21
/* Byte 3: attached, source, (DFP,) Rp, CC or SBU shorted to VBUS. */
#define S2MM005_FLAGS		0x7b
#define S2MM005_SINK_RP_3A	0x19
#define SM5705_MUIC_DEVT1	0x0a
#define SM5705_DEVT1_DCP	0x40	/* muic_regmap_sm5705.c, DEDICATED_CHG */

struct usb_source {
	bool ok;			/* every read worked */
	unsigned char state[4];		/* FUNC_STATE */
	unsigned char devt[3];		/* MUIC DEVT1 to 3 */
	/* Only read in state 21: header in the first two bytes, objects from 4. */
	unsigned char caps[8], request[8];
};

static inline unsigned int usb_source_le32(const unsigned char *b)
{
	return b[0] | b[1] << 8 | b[2] << 16 | (unsigned int)b[3] << 24;
}

/* mA of the first object, which is always 5 V; 0 when it is no such list. */
static inline int usb_source_pdo_ma(const unsigned char *caps)
{
	unsigned int pdo = usb_source_le32(caps + 4);

	if ((caps[0] & 0x0f) != 1 || !(caps[1] >> 4 & 7))
		return 0;
	if (pdo >> 30 || (pdo >> 10 & 0x3ff) != 100)
		return 0;
	return (int)(pdo & 0x3ff) * 10;
}

/* Which object we hold a contract for; 0 when it is no request. */
static inline int usb_source_position(const unsigned char *request)
{
	if ((request[0] & 0x0f) != 2)
		return 0;
	return usb_source_le32(request + 4) >> 28 & 7;
}

static inline bool usb_source_offers_3a(const struct usb_source *s, const char **why)
{
	*why = "not readable";
	if (!s->ok || s->state[3] == 0xff)
		return false;
	*why = "not a wall charger";
	if (s->devt[0] != SM5705_DEVT1_DCP || s->devt[1] || s->devt[2])
		return false;
	*why = "no 3 A pull-up";
	if ((s->state[3] & S2MM005_FLAGS) != S2MM005_SINK_RP_3A)
		return false;
	if (s->state[0] == S2MM005_SNK_WAIT_CAP) {
		*why = "3 A by pull-up";
		return true;
	}
	*why = "connection not settled";
	if (s->state[0] != S2MM005_SNK_READY)
		return false;
	*why = "Power Delivery without 3 A at 5 V";
	if (usb_source_pdo_ma(s->caps) < 3000)
		return false;
	*why = "Power Delivery, not at 5 V";
	if (usb_source_position(s->request) != 1)
		return false;
	*why = "3 A by Power Delivery";
	return true;
}
#endif
