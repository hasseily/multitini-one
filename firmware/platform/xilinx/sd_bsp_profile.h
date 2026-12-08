/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef MULTITINI_SD_BSP_PROFILE_H
#define MULTITINI_SD_BSP_PROFILE_H

enum mt_sd_bsp_event {
    MT_SD_BSP_DISK_READ,
    MT_SD_BSP_DIR_WRITE,
    MT_SD_BSP_OTHER_WRITE,
    MT_SD_BSP_CTRL_SYNC,
    MT_SD_BSP_READ_WAIT,
    MT_SD_BSP_WRITE_WAIT,
    MT_SD_BSP_COMMAND_WAIT,
    MT_SD_BSP_DMA_SETUP, MT_SD_BSP_CMD_SETUP, MT_SD_BSP_CMD_SEND,
    MT_SD_BSP_CARD_STATUS, MT_SD_BSP_CARD_RETRY_DELAY, MT_SD_BSP_CACHE_CHECK,
    MT_SD_BSP_EVENT_COUNT
};

/* The wait events are nested inside a disk operation. sectors is the
 * requested count even on an I/O error; CTRL_SYNC carries zero. */
void multitini_sd_profile_event(unsigned event, unsigned begin, unsigned sectors);

/* CPU0 can also link against an earlier, uninstrumented platform. Each
 * instrumented BSP translation unit defines its own version function. */
#if defined(MT_SD_BSP_COMPONENT)
unsigned multitini_fatfs_profile_abi(void);
unsigned multitini_sdps_profile_abi(void);
unsigned multitini_sdps_command_profile_abi(void);
#elif defined(__ELF__) && (defined(__GNUC__) || defined(__clang__))
extern unsigned multitini_fatfs_profile_abi(void) __attribute__((weak));
extern unsigned multitini_sdps_profile_abi(void) __attribute__((weak));
extern unsigned multitini_sdps_command_profile_abi(void) __attribute__((weak));
static inline int mt_sd_bsp_profile_available(void)
{
    return multitini_fatfs_profile_abi && multitini_sdps_profile_abi &&
           multitini_sdps_command_profile_abi && multitini_fatfs_profile_abi() == 1U &&
           multitini_sdps_profile_abi() == 1U && multitini_sdps_command_profile_abi() == 1U;
}
#else
static inline int mt_sd_bsp_profile_available(void) { return 0; }
#endif

#endif
