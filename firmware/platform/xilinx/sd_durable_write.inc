/* SPDX-License-Identifier: GPL-3.0-only */
/* Compiled in the CPU0 xilffs diskio.c, with its single shared XSdPs instance.
 * Protocol fields follow SD Physical Layer, sections 4.10, 4.17 and 5.7. */
#if defined(FILE_SYSTEM_INTERFACE_SD) && defined(XPAR_XSDPS_NUM_INSTANCES)
#include "xsdps_core.h"
#ifdef MT_SD_BSP_COMPONENT
#define MT_CARD_EVENT(kind,begin) mt_profile_event(kind,begin,0)
#else
#define MT_CARD_EVENT(kind,begin) ((void)0)
#endif

/* Applications sharing this BSP can omit the IIgs WAL. In the IIgs app the
 * strong hook is defined by the same object that owns all WAL writes. */
extern int mt_smartport_durable_write_active(void) __attribute__((weak));
static u8 mt_sd_cache_verified[XSDPS_NUM_INSTANCES];
/* A failed transfer may still own this buffer until the controller is reset. */
static u8 mt_sd_extension[1024] __attribute__((aligned(64)));

/* R1 error and locked-card flags. Exclude informational bits, e.g. APP_CMD. */
#define MT_SD_R1_ERRORS 0xFFF9A008U
#define MT_SD_R1_READY_TRAN 0x0900U
#define MT_SD_R1_READY_STATE 0x1F00U
/* These commands are absent from XSdPs_FrameCmd's table. Its default case
 * passes through the command register, including response CRC/index checks. */
#define MT_SD_SEND_STATUS ((13U << 8) | RESP_R1)
#define MT_SD_READ_EXTENSION ((48U << 8) | RESP_R1 | XSDPS_DAT_PRESENT_SEL_MASK)

static int mt_sd_r1_error(XSdPs *sd, u32 offset)
{
    return (XSdPs_ReadReg(sd->Config.BaseAddress, offset) & MT_SD_R1_ERRORS) != 0U;
}

/* CMD48 always transfers 512 bytes even for a single register byte. */
static s32 mt_sd_read_extension(XSdPs *sd, u32 function, u32 address,
                                unsigned length, u8 *out)
{
    u32 arg = (function << 27) | (address << 9) | (length - 1U);
    XSdPs_SetupReadDma(sd, 1U, 512U, out);
    if (XSdPs_CmdTransfer(sd, MT_SD_READ_EXTENSION, arg, 1U) != XST_SUCCESS ||
        XSdps_CheckTransferDone(sd) != XST_SUCCESS || mt_sd_r1_error(sd, XSDPS_RESP0_OFFSET))
        return XST_FAILURE;
    Xil_DCacheInvalidateRange((INTPTR)out, 512U);
    return XST_SUCCESS;
}

static unsigned mt_sd_le16(const u8 *p)
{
    return (unsigned)p[0] | ((unsigned)p[1] << 8);
}

/* A warm handoff does not establish the state of a capable card's cache.
 * Read its enable bit before the first protected write of each initialization.
 * This board and its USB mass-storage backend never enable that cache. */
static s32 mt_sd_verify_cache(XSdPs *sd)
{
    u8 *info = mt_sd_extension;
    if (sd->CardType != XSDPS_CARD_SD || sd->RelCardAddr == 0U ||
        XSdPs_Get_Status(sd, info) != XST_SUCCESS || mt_sd_r1_error(sd, XSDPS_RESP0_OFFSET))
        return XST_FAILURE;
    if ((info[22] & 4U) == 0U) return XST_SUCCESS; /* SD Status bit 330. */

    if (mt_sd_read_extension(sd, 0U, 0U, 512U, info) != XST_SUCCESS) return XST_FAILURE;
    unsigned length = mt_sd_le16(info + 2);
    unsigned entries = info[4];
    if (mt_sd_le16(info) != 0U || length < 64U || length > sizeof(mt_sd_extension) ||
        entries == 0U || entries > 15U) return XST_FAILURE;
    if (length > 512U &&
        mt_sd_read_extension(sd, 0U, 512U, 512U, info + 512) != XST_SUCCESS) return XST_FAILURE;

    unsigned offset = 16U;
    for (unsigned i = 0; i < entries; ++i) {
        if (offset + 48U > length) return XST_FAILURE;
        const u8 *entry = info + offset;
        if (mt_sd_le16(entry) == 2U) { /* Performance Enhancement Function */
            const u32 reg = mt_sd_le16(entry + 44) | ((u32)mt_sd_le16(entry + 46) << 16);
            const u32 function = (reg >> 18) & 15U;
            const u32 base = reg & 0x1FFFFU;
            if (entry[42] != 1U || (reg & 0xFFC20000U) != 0U || function == 0U ||
                base + 260U > 0x1FFFFU) return XST_FAILURE;
            if (mt_sd_read_extension(sd, function, base + 4U, 1U, info) != XST_SUCCESS ||
                (info[0] & 1U) == 0U) return XST_FAILURE;
            if (mt_sd_read_extension(sd, function, base + 260U, 1U, info) != XST_SUCCESS ||
                (info[0] & 1U) != 0U) return XST_FAILURE;
            return XST_SUCCESS;
        }
        unsigned next = mt_sd_le16(entry + 40);
        if (next < offset + 48U) return XST_FAILURE;
        offset = next;
    }
    return XST_FAILURE;
}

static s32 mt_sd_write_checked(BYTE drive, u32 address, UINT count, const BYTE *buf)
{
    XSdPs *sd = &SdInstance[drive];
    if (mt_smartport_durable_write_active == NULL || !mt_smartport_durable_write_active())
        return XSdPs_WritePolled(sd, address, count, buf);
    if (!mt_sd_cache_verified[drive]) {
        MT_CARD_EVENT(MT_SD_BSP_CACHE_CHECK,1);
        const s32 verified = mt_sd_verify_cache(sd);
        MT_CARD_EVENT(MT_SD_BSP_CACHE_CHECK,0);
        if (verified != XST_SUCCESS) return XST_FAILURE;
        mt_sd_cache_verified[drive] = 1U;
    }
    if (XSdPs_WritePolled(sd, address, count, buf) != XST_SUCCESS ||
        mt_sd_r1_error(sd, XSDPS_RESP0_OFFSET) ||
        (count > 1U && mt_sd_r1_error(sd, XSDPS_RESP3_OFFSET))) return XST_FAILURE;

    /* Transfer complete has already waited out DAT0 busy. Check both the
     * CMD24/25 and auto-CMD12 responses above, then get programming status
     * before a later command can clear an error. Normally one CMD13 suffices. */
    sd->TransferMode = 0U;
    for (unsigned poll = 0; poll < 1000U; ++poll) {
        MT_CARD_EVENT(MT_SD_BSP_CARD_STATUS,1);
        const s32 checked = XSdPs_CmdTransfer(sd, MT_SD_SEND_STATUS, sd->RelCardAddr, 0U);
        MT_CARD_EVENT(MT_SD_BSP_CARD_STATUS,0);
        if (checked != XST_SUCCESS)
            return XST_FAILURE;
        u32 status = XSdPs_ReadReg(sd->Config.BaseAddress, XSDPS_RESP0_OFFSET);
        if ((status & MT_SD_R1_ERRORS) != 0U) return XST_FAILURE;
        if ((status & MT_SD_R1_READY_STATE) == MT_SD_R1_READY_TRAN) return XST_SUCCESS;
        /* A card can still be in PRG, or have returned to TRAN before
         * asserting READY_FOR_DATA. Both must reach ready TRAN by the deadline. */
        u32 state = (status >> 9) & 15U;
        if (state != 7U && state != 4U) return XST_FAILURE;
        MT_CARD_EVENT(MT_SD_BSP_CARD_RETRY_DELAY,1);
        (void)usleep(1000U);
        MT_CARD_EVENT(MT_SD_BSP_CARD_RETRY_DELAY,0);
    }
    return XST_FAILURE;
}
#endif
