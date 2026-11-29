/* SPDX-License-Identifier: GPL-3.0-only */
#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#define FILE_SYSTEM_INTERFACE_SD 1
#define XPAR_XSDPS_NUM_INSTANCES 1
#define XSDPS_NUM_INSTANCES 1
#define XST_SUCCESS 0
#define XST_FAILURE 1
#define XSDPS_CARD_SD 1
#define XSDPS_RESP0_OFFSET 0x10U
#define XSDPS_RESP3_OFFSET 0x1CU
#define RESP_R1 0x1AU
#define XSDPS_DAT_PRESENT_SEL_MASK 0x20U

typedef uint32_t u32;
typedef uint8_t u8, BYTE;
typedef uintptr_t INTPTR;
typedef unsigned UINT;
typedef int s32;
typedef struct {
    struct { unsigned BaseAddress; } Config;
    u8 CardType;
    u32 RelCardAddr, TransferMode;
} XSdPs;
static XSdPs SdInstance[1];
static int guarded, has_cache, cache_enabled, advertised, bad_layout, multi_page;
static unsigned write_count, probe_count, status_count, ext_count, sleeps, busy_polls;
static unsigned failed_ext, failed_transfer;
static int write_result, status_result, card_status_result;
static u32 response, write_r1, stop_r1, final_r1, probe_r1, transient_r1;
static u8 *dma;

static int XSdPs_Get_Status(XSdPs *sd, u8 *buf)
{
    assert(sd == SdInstance);
    probe_count++;
    memset(buf, 0, 64);
    buf[22] = has_cache ? 4U : 0;
    response = probe_r1;
    return card_status_result;
}
static u32 XSdPs_ReadReg(unsigned base, unsigned offset)
{
    assert(base == 0x1000U);
    assert(offset == XSDPS_RESP0_OFFSET || offset == XSDPS_RESP3_OFFSET);
    return offset == XSDPS_RESP0_OFFSET ? response : stop_r1;
}
static void XSdPs_SetupReadDma(XSdPs *sd, unsigned count, unsigned size, u8 *buf)
{
    assert(sd == SdInstance && count == 1U && size == 512U);
    dma = buf;
}
static s32 XSdps_CheckTransferDone(XSdPs *sd)
{
    assert(sd == SdInstance);
    return ext_count == failed_transfer ? XST_FAILURE : XST_SUCCESS;
}
static void Xil_DCacheInvalidateRange(INTPTR ptr, unsigned size)
{
    assert(ptr == (INTPTR)dma && size == 512U);
}
static s32 XSdPs_CmdTransfer(XSdPs *sd, u32 cmd, u32 arg, u32 count)
{
    assert(sd == SdInstance);
    if (cmd == ((48U << 8) | RESP_R1 | XSDPS_DAT_PRESENT_SEL_MASK)) {
        assert(count == 1);
        const unsigned function = arg >> 27;
        const unsigned address = (arg >> 9) & 0x1ffff;
        unsigned descriptor = 16;
        ++ext_count;
        if (failed_ext == ext_count) return XST_FAILURE;
        memset(dma, 0, 512);
        if (function == 0) {
            assert((arg & 0x1ffU) == 511U);
            if (address == 0) {
                dma[2] = 64;
                dma[3] = multi_page ? 2 : 0;
                dma[4] = multi_page ? 2 : 1;
                if (multi_page) {
                    dma[16] = 1;
                    dma[16 + 41] = 2; /* Second descriptor at page 1. */
                    return 0;
                }
            } else {
                assert(address == 512 && multi_page);
                descriptor = 0;
            }
            dma[descriptor] = bad_layout ? 3 : 2;
            dma[descriptor + 42] = 1;
            /* Function 2, base address 513. */
            dma[descriptor + 44] = 1;
            dma[descriptor + 45] = 2;
            dma[descriptor + 46] = 8;
        } else {
            assert(function == 2 && (arg & 511U) == 0);
            assert(address == 517U || address == 773U);
            dma[0] = address == 517U ? advertised : cache_enabled;
        }
        response = 0x900;
        return 0;
    }
    assert(cmd == ((13U << 8) | RESP_R1) && arg == sd->RelCardAddr && count == 0);
    assert(sd->TransferMode == 0);
    ++status_count;
    response = status_count <= busy_polls ? transient_r1 : final_r1;
    return status_result;
}
static s32 XSdPs_WritePolled(XSdPs *sd, u32 addr, u32 count, const u8 *buf)
{
    assert(sd == SdInstance && addr == 96U && count >= 1 && buf != NULL);
    ++write_count;
    response = write_r1;
    return write_result;
}
static void usleep(unsigned ticks) { assert(ticks == 1000); ++sleeps; }

#include "../../firmware/platform/xilinx/sd_durable_write.inc"

int mt_smartport_durable_write_active(void) { return guarded; }

static unsigned cases;
static void reset(void)
{
    ++cases;
    guarded = advertised = 1;
    SdInstance[0] = (XSdPs){{0x1000U}, XSDPS_CARD_SD, 0x12340000U, 0x33U};
    memset(mt_sd_cache_verified, 0, sizeof(mt_sd_cache_verified));
    has_cache = cache_enabled = bad_layout = multi_page = 0;
    write_count = probe_count = status_count = ext_count = sleeps = busy_polls = 0;
    failed_ext = failed_transfer = 0;
    status_result = card_status_result = write_result = 0;
    response = write_r1 = stop_r1 = probe_r1 = 0;
    transient_r1 = 7U << 9;
    final_r1 = 0x900;
}
static int write_blocks(unsigned count)
{
    const u8 payload[1] = {0};
    return mt_sd_write_checked(0, 96, count, payload);
}

int main(void)
{
    reset(); guarded = 0; stop_r1 = 1U << 26;
    assert(!write_blocks(2) && !probe_count && !status_count && write_count == 1);
    reset(); assert(!write_blocks(1) && !write_blocks(2));
    assert(probe_count == 1 && !ext_count && status_count == 2 && write_count == 2);
    reset(); has_cache = 1; assert(!write_blocks(2) && ext_count == 3 && write_count == 1);
    reset(); has_cache = multi_page = 1; assert(!write_blocks(2) && ext_count == 4);
    reset(); has_cache = cache_enabled = 1; assert(write_blocks(2) && !write_count);
    reset(); has_cache = 1; advertised = 0; assert(write_blocks(2) && !write_count);
    reset(); has_cache = bad_layout = 1; assert(write_blocks(2) && !write_count);
    reset(); card_status_result = 1; assert(write_blocks(2) && !write_count);
    reset(); probe_r1 = 1U << 22; assert(write_blocks(2) && !write_count);
    reset(); SdInstance[0].CardType = 2; assert(write_blocks(1) && !write_count && !probe_count);
    for (unsigned i = 1; i <= 3; ++i) {
        reset(); has_cache = 1; failed_ext = i; assert(write_blocks(2) && !write_count);
        reset(); has_cache = 1; failed_transfer = i; assert(write_blocks(2) && !write_count);
    }
    reset(); write_result = 1; assert(write_blocks(2) && !status_count);
    reset(); write_r1 = 1U << 26; assert(write_blocks(2) && !status_count);
    reset(); stop_r1 = 1U << 19; assert(write_blocks(2) && !status_count);
    reset(); stop_r1 = 1U << 19; assert(!write_blocks(1) && status_count == 1);
    reset(); status_result = 1; assert(write_blocks(2) && status_count == 1);
    reset(); final_r1 |= 1U << 21; assert(write_blocks(2));
    reset(); final_r1 = (4U << 9); assert(write_blocks(2) && status_count == 1000);
    reset(); transient_r1 = (4U << 9); busy_polls = 1;
    assert(!write_blocks(2) && status_count == 2 && sleeps == 1);
    reset(); final_r1 = (3U << 9); assert(write_blocks(2) && status_count == 1);
    reset(); busy_polls = 1; assert(!write_blocks(1) && status_count == 2 && sleeps == 1);
    reset(); busy_polls = 1001; assert(write_blocks(1) && status_count == 1000);
    printf("Passed %u SmartPort SD completion and cache cases\n", cases);
    return 0;
}
