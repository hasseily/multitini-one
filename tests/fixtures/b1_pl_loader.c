/* SPDX-License-Identifier: GPL-3.0-only */
/* Run the production SD loader and supervisor with MMIO and PCAP on the host. */
#include "multitini_supervisor.h"
#include "pl_loader.h"
#include "sd_storage.h"
#include "xdevcfg.h"
#include "xdevcfg_hw.h"
#include "xil_cache.h"
#include "xiltimer.h"
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static uint8_t bytes[MT_CORE_BITSTREAM_MAX_BYTES];
static size_t length;
static uint32_t straps, mio[2], strap_samples, second_sample;
static unsigned reads, quiesces, config_access, fabric_writes, transfers;
static mt_core_selection_t selected;
static char expected_path[MT_CORE_DIRECTORY_MAX + MT_CORE_FILENAME_MAX + 2];

uint32_t Xil_In32(uintptr_t addr)
{
    switch (addr) {
    case 0xf8000740: return mio[0];
    case 0xf8000744: return mio[1];
    case 0xe000a060: return (strap_samples++ ? second_sample : straps) << 16;
    default: return 0U;
    }
}
void Xil_Out32(uintptr_t addr, uint32_t data)
{
    if (addr == 0xf8000740U || addr == 0xf8000744U)
        mio[(addr-0xf8000740U)/4U] = data;
    if (addr == 0xf8000240U || addr == 0xf8000900U) ++fabric_writes;
}
void usleep(uint32_t us) { (void)us; }
void XTime_GetTime(XTime *t) { *t = 0; }
void Xil_DCacheFlushRange(INTPTR p, uint32_t n) { assert(p && n == length); }
XDcfg_Config *XDcfg_LookupConfig(uintptr_t address)
{
    static XDcfg_Config cfg;
    ++config_access;
    cfg.BaseAddr = address;
    return &cfg;
}
int XDcfg_CfgInitialize(XDcfg *c, XDcfg_Config *cfg, uintptr_t addr)
{ (void)c; assert(cfg->BaseAddr == addr); return 0; }
void XDcfg_EnablePCAP(XDcfg *c) { (void)c; }
void XDcfg_SelectPcapInterface(XDcfg *c) { (void)c; }
void XDcfg_IntrClear(XDcfg *c, u32 mask) { (void)c; (void)mask; }
u32 XDcfg_GetStatusRegister(XDcfg *c) { return c->init; }
void XDcfg_SetControlRegister(XDcfg *c, u32 mask)
{ assert(mask == XDCFG_CTRL_PCFG_PROG_B_MASK); c->init=XDCFG_STATUS_PCFG_INIT_MASK; }
void XDcfg_ClearControlRegister(XDcfg *c, u32 mask)
{ assert(mask == XDCFG_CTRL_PCFG_PROG_B_MASK); c->init=0U; }
u32 XDcfg_IntrGetStatus(XDcfg *c)
{ (void)c; return XDCFG_IXR_DMA_DONE_MASK | XDCFG_IXR_PCFG_DONE_MASK; }
u32 XDcfg_Transfer(XDcfg *c, void *src, u32 words, void *dest, u32 count, u32 mode)
{
    (void)c; (void)dest;
    assert(count==0U && mode==XDCFG_NON_SECURE_PCAP_WRITE && 4U*words==length);
    assert(!memcmp((const void *)((uintptr_t)src & ~(uintptr_t)1U), bytes, length));
    ++transfers;
    return 0;
}

mt_sd_result_t mt_sd_storage_read_file_prefix(const char *p, uint8_t *dst, size_t cap,
    bool *truncated, void (*progress)(void *), void *ctx)
{
    (void)progress; (void)ctx;
    assert(!strcmp(p, expected_path) && length>cap);
    memcpy(dst,bytes,cap); *truncated=true;
    return (mt_sd_result_t){MT_SD_OK,0,cap};
}
mt_sd_result_t mt_sd_storage_read_file_exact(const char *p, uint8_t *dst, size_t n)
{
    assert(!strcmp(p,expected_path) && n==length);
    ++reads; memcpy(dst,bytes,n);
    return (mt_sd_result_t){MT_SD_OK,0,n};
}

static int prepare(void *ctx, const mt_core_selection_t *s)
{ (void)ctx; return mt_pl_check_selection(s->directory,&s->package.variants[s->variant_index]); }
static int quiesce(void *ctx) { (void)ctx; ++quiesces; return 0; }
static int load(void *ctx, const mt_core_selection_t *s)
{ (void)ctx; return mt_pl_load_selection(s->directory,&s->package.variants[s->variant_index]).status; }
static int probe(void *ctx, uint32_t id, uint16_t major, uint16_t minor)
{
    (void)ctx;
    assert(id==selected.package.core_id && major==selected.package.abi_major &&
           minor==selected.package.abi_minor);
    return 0;
}
static int activate(void *ctx, const mt_core_selection_t *s)
{ (void)ctx; (void)s; return 0; }

static void check(unsigned first, unsigned second, mt_pl_load_status_t expected)
{
    straps=first; second_sample=second; strap_samples=0;
    quiesces=reads=config_access=fabric_writes=transfers=0;
    assert(mt_pl_detect_board()==(first==second ? first : 2U));
    assert(mt_pl_board_model()==(first!=second ? 0U : first==3U ? 0x10U : first==0U ? 0x11U : 0U));
    assert(strap_samples==2U);
    assert(mio[0]==0x1001 && mio[1]==0x1001);
    const mt_supervisor_ops_t ops={quiesce,load,probe,activate,NULL,prepare};
    mt_supervisor_t supervisor;
    mt_supervisor_init(&supervisor,&ops,NULL);
    mt_core_selection_t s=selected;
    /* A rejected switch with an active machine must not invoke rollback PCAP. */
    mt_core_selection_t old=s;
    strcpy(old.package.id,"previous");
    assert(mt_supervisor_set_initial(&supervisor,&old)==MT_SUPERVISOR_OK);
    mt_supervisor_result_t rc=mt_supervisor_switch(&supervisor,&s);
    if (expected==MT_PL_LOAD_OK) {
        assert(rc==MT_SUPERVISOR_OK && quiesces==1 && config_access==1);
        assert(reads==1 && fabric_writes==4 && transfers==1);
    } else {
        assert(rc==MT_SUPERVISOR_PREFLIGHT_FAILED && supervisor.last_backend_error==(int)expected);
        assert(!quiesces && !reads && !strcmp(supervisor.active.package.id,"previous"));
        assert(load(NULL,&s)==(int)expected && reads==1);
        assert(!config_access && !fabric_writes && !transfers);
    }
}

static void put_word(size_t offset, uint32_t word)
{
    for (unsigned i = 0; i < 4; ++i)
        bytes[offset + i] = (uint8_t)(word >> (8 * i));
}

static void check_invalid_headers(void)
{
    uint8_t original[256];
    memcpy(original, bytes, sizeof original);
    memset(bytes, 0xff, sizeof original);
    /* A matching literal without a sync word and register write is insufficient. */
    put_word(8, 0x3001a001U);
    put_word(12, 0x41334231U);
    selected.package.variants[0].bitstream_crc32=mt_core_package_crc32(bytes,length);
    check(0, 0, MT_PL_LOAD_BOARD_INCOMPATIBLE);
    /* The apparent AXSS write is data inside a different packet. */
    put_word(0, 0xaa995566U);
    put_word(4, 0x30008002U);
    selected.package.variants[0].bitstream_crc32=mt_core_package_crc32(bytes,length);
    check(0, 0, MT_PL_LOAD_BOARD_INCOMPATIBLE);
    /* A packet extending beyond the bounded header must fail closed. */
    put_word(4, 0x300087ffU);
    selected.package.variants[0].bitstream_crc32=mt_core_package_crc32(bytes,length);
    check(0, 0, MT_PL_LOAD_BOARD_INCOMPATIBLE);
    /* Reject a truncated AXSS write even when the file has more frame data. */
    memset(bytes, 0xff, sizeof original);
    put_word(248, 0xaa995566U);
    put_word(252, 0x3001a001U);
    selected.package.variants[0].bitstream_crc32=mt_core_package_crc32(bytes,length);
    check(0, 0, MT_PL_LOAD_BOARD_INCOMPATIBLE);
    memcpy(bytes, original, sizeof original);
}

int main(int argc, char **argv)
{
    assert(argc==3 || argc==5);
    FILE *f=fopen(argv[2],"rb");
    assert(f);
    length=fread(bytes,1,sizeof bytes,f);
    assert(length>=MT_CORE_BITSTREAM_MIN_BYTES && fgetc(f)==EOF && !fclose(f));
    strcpy(selected.directory, "core");
    if (argc==5) {
        char manifest[MT_CORE_PACKAGE_TEXT_MAX];
        f=fopen(argv[3],"rb");
        assert(f);
        size_t count=fread(manifest,1,sizeof manifest,f);
        assert(count && fgetc(f)==EOF && !fclose(f));
        assert(mt_core_package_parse(manifest,count,&selected.package)==MT_CORE_PACKAGE_OK);
        while (selected.variant_index<selected.package.variant_count &&
               strcmp(selected.package.variants[selected.variant_index].filename,argv[4]))
            ++selected.variant_index;
        assert(selected.variant_index<selected.package.variant_count);
    } else {
        strcpy(selected.package.id,"machine");
        strcpy(selected.package.name,"Machine");
        strcpy(selected.package.variants[0].filename,"machine.bin");
        selected.package.core_id=1;
        selected.package.abi_minor=28;
        selected.package.variant_count=1;
        selected.package.variants[0].bitstream_size=(uint32_t)length;
        selected.package.variants[0].bitstream_crc32=mt_core_package_crc32(bytes,length);
    }
    const mt_core_variant_t *variant=&selected.package.variants[selected.variant_index];
    assert(variant->bitstream_size==length && variant->bitstream_crc32==mt_core_package_crc32(bytes,length));
    assert(mt_core_package_bitstream_path(selected.directory,variant,expected_path,sizeof expected_path)==MT_CORE_PACKAGE_OK);
    int legacy=!strcmp(argv[1],"legacy");
    assert(legacy || !strcmp(argv[1],"compatible"));
    check(3,3,MT_PL_LOAD_OK);
    check(0,0,legacy ? MT_PL_LOAD_BOARD_INCOMPATIBLE : MT_PL_LOAD_OK);
    check(1,1,MT_PL_LOAD_BOARD_UNKNOWN);
    check(2,2,MT_PL_LOAD_BOARD_UNKNOWN);
    check(3,0,MT_PL_LOAD_BOARD_UNKNOWN);
    if (argc==3) check_invalid_headers();
    printf("PASS production loader and supervisor: %s (%s)\n",argv[2],argv[1]);
    return 0;
}
