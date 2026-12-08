/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef MT_TEST_PCAP_XDEVCFG_H
#define MT_TEST_PCAP_XDEVCFG_H
#include <stdint.h>
typedef uint32_t u32;
typedef struct { uintptr_t BaseAddr; } XDcfg_Config;
typedef struct { unsigned init; } XDcfg;
#define XDCFG_CTRL_PCFG_PROG_B_MASK 1U
#define XDCFG_STATUS_PCFG_INIT_MASK 2U
#define XDCFG_STATUS_DMA_CMD_Q_F_MASK 4U
#define XDCFG_DMA_INVALID_ADDRESS UINT32_MAX
#define XDCFG_NON_SECURE_PCAP_WRITE 1U
#define XDCFG_IXR_ERROR_FLAGS_MASK 8U
#define XDCFG_IXR_DMA_DONE_MASK 16U
#define XST_DEVICE_BUSY 21U
XDcfg_Config *XDcfg_LookupConfig(uintptr_t address);
int XDcfg_CfgInitialize(XDcfg *cfg, XDcfg_Config *config, uintptr_t base);
void XDcfg_EnablePCAP(XDcfg *cfg);
void XDcfg_SelectPcapInterface(XDcfg *cfg);
void XDcfg_IntrClear(XDcfg *cfg, u32 mask);
u32 XDcfg_GetStatusRegister(XDcfg *cfg);
void XDcfg_SetControlRegister(XDcfg *cfg, u32 mask);
void XDcfg_ClearControlRegister(XDcfg *cfg, u32 mask);
u32 XDcfg_IntrGetStatus(XDcfg *cfg);
u32 XDcfg_Transfer(XDcfg *cfg, void *source, u32 words, void *dest, u32 count, u32 mode);
#endif
