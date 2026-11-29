/* SPDX-License-Identifier: GPL-3.0-only */
/* Golden updater includes diskio.h; it uses only FatFs public operations. */
#ifdef MT_TEST_SD_IDENTITY
#define MMC_GET_CID 12
#define RES_OK 0
int disk_ioctl(unsigned drive, unsigned cmd, void *dst);
#endif
