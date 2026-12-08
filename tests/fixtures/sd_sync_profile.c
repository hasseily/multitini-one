/* SPDX-License-Identifier: GPL-3.0-only */
/* Test actual FatFs on an isolated 128 MiB block device. For exFAT place
 * the file's entry set across two sectors of one directory cluster. */
#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "ff.h"
#include "diskio.h"
#include "sd_bsp_profile.h"

enum { disk_sectors = 262144, block_bytes = 512 };
static BYTE *medium;
static int measuring, failed_sync, active_event = -1, failure_lba = -1;
static UINT active_count, calls[MT_SD_BSP_EVENT_COUNT], actual_dir, actual_other;
static unsigned actual_reads, actual_syncs;
static LBA_t directory_first, directory_last;
#if DATA_SYNC
extern FRESULT mt_fatfs_sync_data(FIL *file);
/* A volatile card cache for the two data sectors in the overwrite test.
 * Losing power discards the queue. Only successful CTRL_SYNC persists it. */
static int delay_writes;
static unsigned queued;
static struct { LBA_t lba; BYTE bytes[block_bytes]; } queue[4];
#endif

void multitini_sd_profile_event(unsigned event, unsigned begin, unsigned count)
{
    if (!measuring) return;
    assert(event < MT_SD_BSP_EVENT_COUNT);
    if (begin) {
        assert(active_event == -1);
        active_event = (int)event;
        active_count = count;
        ++calls[event];
    } else {
        assert(active_event == (int)event && active_count == count);
        active_event = -1;
    }
}

DSTATUS disk_initialize(BYTE drive) { return drive ? STA_NOINIT : 0; }
DSTATUS disk_status(BYTE drive) { return drive ? STA_NOINIT : 0; }
DWORD get_fattime(void) { return (46UL << 25) | (11UL << 21) | (29UL << 16); }

DRESULT disk_read(BYTE drive, BYTE *out, LBA_t sector, UINT count)
{
    assert(!drive && sector + count <= disk_sectors);
    if (measuring) {
        if (INSTRUMENTED) assert(active_event == MT_SD_BSP_DISK_READ && active_count == count);
        ++actual_reads;
    }
    memcpy(out, medium + sector*block_bytes, count*block_bytes);
#if DATA_SYNC
    for (unsigned i = 0; i < queued; ++i) {
        if (queue[i].lba >= sector && queue[i].lba - sector < count)
            memcpy(out + (queue[i].lba - sector)*block_bytes, queue[i].bytes, block_bytes);
    }
#endif
    return RES_OK;
}

DRESULT disk_write(BYTE drive, const BYTE *data, LBA_t sector, UINT count)
{
    assert(!drive && sector + count <= disk_sectors);
    if (measuring) {
        int is_dir = sector >= directory_first && sector <= directory_last;
        if (INSTRUMENTED) {
            assert(active_count == count);
            assert(active_event == (is_dir ? MT_SD_BSP_DIR_WRITE : MT_SD_BSP_OTHER_WRITE));
        }
        if (is_dir) ++actual_dir;
        else ++actual_other;
        if ((int)sector == failure_lba) return RES_ERROR;
    }
#if DATA_SYNC
    if (delay_writes) {
        for (UINT j = 0; j < count; ++j) {
            unsigned i = 0;
            while (i < queued && queue[i].lba != sector + j) ++i;
            if (i == queued) {
                assert(queued < sizeof queue / sizeof queue[0]);
                ++queued;
            }
            queue[i].lba = sector + j;
            memcpy(queue[i].bytes, data + j*block_bytes, block_bytes);
        }
        return RES_OK;
    }
#endif
    memcpy(medium + sector*block_bytes, data, count*block_bytes);
    return RES_OK;
}

DRESULT disk_ioctl(BYTE drive, BYTE cmd, void *data)
{
    assert(!drive);
    switch (cmd) {
    case CTRL_SYNC:
        if (measuring) {
            if (INSTRUMENTED) assert(active_event == MT_SD_BSP_CTRL_SYNC && active_count == 0);
            ++actual_syncs;
        }
        if (failed_sync) return RES_ERROR;
#if DATA_SYNC
        for (unsigned i = 0; i < queued; ++i)
            memcpy(medium + queue[i].lba*block_bytes, queue[i].bytes, block_bytes);
        queued = 0;
#endif
        return RES_OK;
    case GET_SECTOR_COUNT: *(LBA_t *)data = disk_sectors; return RES_OK;
    case GET_SECTOR_SIZE: *(WORD *)data = block_bytes; return RES_OK;
    case GET_BLOCK_SIZE: *(DWORD *)data = 1; return RES_OK;
    default: return RES_PARERR;
    }
}

static void observe(void)
{
    memset(calls, 0, sizeof calls);
    actual_dir = actual_other = actual_reads = actual_syncs = 0;
    measuring = 1;
}
static void end_observation(void)
{
    measuring = 0;
    assert(active_event == -1);
    if (INSTRUMENTED) {
        assert(calls[MT_SD_BSP_DIR_WRITE] == actual_dir);
        assert(calls[MT_SD_BSP_OTHER_WRITE] == actual_other);
        assert(calls[MT_SD_BSP_DISK_READ] == actual_reads);
        assert(calls[MT_SD_BSP_CTRL_SYNC] == actual_syncs);
    }
}

#if DATA_SYNC
static void check_data_sync(FATFS *fs, const char *path, int exfat)
{
    FIL file;
    BYTE record[1024], readback[sizeof record];
    UINT transferred;
    memset(record, 0x15, sizeof record);
    assert(f_open(&file, path, FA_WRITE) == FR_OK);
    assert(f_write(&file, record, sizeof record, &transferred) == FR_OK && transferred == sizeof record);
    assert(f_close(&file) == FR_OK); /* Publish the final allocation first. */
    assert(f_open(&file, path, FA_WRITE) == FR_OK);
    delay_writes = 1;
    memset(record, 0x27, sizeof record);
    assert(f_write(&file, record, sizeof record, &transferred) == FR_OK && transferred == sizeof record);
    assert(queued == 2);
    failed_sync = 1;
    observe(); assert(mt_fatfs_sync_data(&file) == FR_DISK_ERR); end_observation();
    assert(actual_dir == 0 && actual_other == 0 && actual_syncs == 1 && queued == 2);
    failed_sync = 0;
    observe(); assert(mt_fatfs_sync_data(&file) == FR_OK); end_observation();
    assert(actual_dir == 0 && actual_other == 0 && actual_syncs == 1 && queued == 0);

    /* Exercise a private dirty file buffer too, including its failed write. */
    assert(f_lseek(&file, 5) == FR_OK);
    record[5] = 0x38;
    assert(f_write(&file, record+5, 1, &transferred) == FR_OK && transferred == 1);
    failure_lba = (int)file.sect;
    observe(); assert(mt_fatfs_sync_data(&file) == FR_DISK_ERR); end_observation();
    assert(actual_dir == 0 && actual_other == 1 && actual_syncs == 0);
    failure_lba = -1;
    observe(); assert(mt_fatfs_sync_data(&file) == FR_OK); end_observation();
    assert(actual_dir == 0 && actual_other == 1 && actual_syncs == 1 && queued == 0);

    /* Cut without full sync or close. The previously published directory
     * must still locate both sectors of the last acknowledged record. */
    queued = 0;
    delay_writes = 0;
    assert(f_mount(NULL, "0:", 0) == FR_OK);
    assert(f_mount(fs, "0:", 1) == FR_OK);
    assert(mt_fatfs_sync_data(&file) == FR_INVALID_OBJECT);
    assert(f_open(&file, path, FA_READ) == FR_OK);
    assert(mt_fatfs_sync_data(&file) == FR_DENIED);
    assert(f_size(&file) == sizeof record);
    assert(f_read(&file, readback, sizeof readback, &transferred) == FR_OK && transferred == sizeof record);
    assert(memcmp(readback, record, sizeof record) == 0 && f_close(&file) == FR_OK);
    assert(mt_fatfs_sync_data(NULL) == FR_INVALID_OBJECT);

    /* Full sync can still write the pending metadata after a data barrier. */
    assert(f_open(&file, path, FA_WRITE) == FR_OK);
    assert(f_write(&file, record, sizeof record, &transferred) == FR_OK && transferred == sizeof record);
    assert(mt_fatfs_sync_data(&file) == FR_OK);
    observe(); assert(f_sync(&file) == FR_OK); end_observation();
    assert(actual_dir == (exfat ? 2U : 1U) && actual_syncs == 1);
    assert(f_close(&file) == FR_OK);
}
#endif

#if FF_USE_FASTSEEK
static void check_fixed_file_map(void)
{
    FIL image,other;
    BYTE block[4096],saved[512];
    UINT count;
    DWORD map[128];
    const BYTE flags=FA_CREATE_ALWAYS|FA_READ|FA_WRITE;
    assert(f_open(&image,"0:/mapped.hdf",flags)==FR_OK);
    assert(f_open(&other,"0:/other.hdf",flags)==FR_OK);
    for(unsigned i=0;i<16;++i) {
        memset(block,i,sizeof block);
        assert(f_write(&image,block,sizeof block,&count)==FR_OK && count==sizeof block);
        assert(f_sync(&image)==FR_OK);
        assert(f_write(&other,block,sizeof block,&count)==FR_OK && count==sizeof block);
        assert(f_sync(&other)==FR_OK);
    }
    assert(f_close(&other)==FR_OK && f_close(&image)==FR_OK);
    assert(f_open(&image,"0:/mapped.hdf",FA_READ|FA_WRITE)==FR_OK);
    image.cltbl=map;map[0]=4;
    assert(f_lseek(&image,CREATE_LINKMAP)==FR_NOT_ENOUGH_CORE && map[0]>4);
    image.cltbl=NULL;
    assert(f_lseek(&image,4096)==FR_OK && f_read(&image,saved,sizeof saved,&count)==FR_OK && saved[0]==1);
    image.cltbl=map;map[0]=128;
    assert(f_lseek(&image,CREATE_LINKMAP)==FR_OK && map[0]>4);
    for(unsigned i=16;i-->0;) {
        assert(f_lseek(&image,i*4096U)==FR_OK);
        assert(f_read(&image,block,sizeof block,&count)==FR_OK && count==sizeof block);
        for(unsigned j=0;j<sizeof block;j++)assert(block[j]==i);
        memset(saved,i+32,sizeof saved);
        assert(f_lseek(&image,i*4096U+3584U)==FR_OK);
        assert(f_write(&image,saved,sizeof saved,&count)==FR_OK && count==sizeof saved);
    }
    assert(f_close(&image)==FR_OK && f_open(&image,"0:/mapped.hdf",FA_READ)==FR_OK);
    for(unsigned i=0;i<16;i++) {
        assert(f_read(&image,block,sizeof block,&count)==FR_OK && count==sizeof block);
        for(unsigned j=0;j<sizeof block;j++)assert(block[j]==i+(j>=3584 ? 32U:0U));
    }
    assert(f_close(&image)==FR_OK);
}
#endif

static void check_format(int exfat)
{
    enum { flags = FA_CREATE_NEW | FA_WRITE };
    const char *path = "0:/dir/Long journal diagnostic entry - spans a sector.gswal";
    BYTE work[8192] = {0}, block[512] = {0};
    FATFS fs;
    FIL file;
    UINT written;
    MKFS_PARM format = {0};
    format.fmt = (exfat ? FM_EXFAT : FM_FAT32) | FM_SFD;
    format.au_size = exfat ? 4096 : 512;
    assert(f_mkfs("0:", &format, work, sizeof work) == FR_OK);
    assert(f_mount(&fs, "0:", 1) == FR_OK && fs.fs_type == (exfat ? FS_EXFAT : FS_FAT32));
    assert(f_mkdir("0:/dir") == FR_OK);
    for (int i=0; i<5; ++i) {
        char name[] = "0:/dir/p0";
        name[8] = (char)('0' + i);
        assert(f_open(&file, name, flags) == FR_OK && f_close(&file) == FR_OK);
    }
    assert(f_open(&file, path, flags) == FR_OK);
    assert(f_write(&file, block, sizeof block, &written) == FR_OK && written == sizeof block);
    assert(f_close(&file) == FR_OK);
    assert(f_open(&file,path,FA_WRITE) == FR_OK);
    directory_first = directory_last = file.dir_sect;
    if (exfat) {
        assert(file.obj.c_ofs == 15*32 && file.obj.c_scl >= 2);
        directory_first = fs.database + (file.obj.c_scl-2)*fs.csize;
        directory_last = directory_first+1;
    }
    /* A partial update deliberately leaves a dirty sector in the FIL.
     * Its f_sync write must never be attributed to the directory. */
    assert(f_write(&file, "X", 1, &written) == FR_OK && written == 1);
    observe(); assert(f_sync(&file) == FR_OK); end_observation();
    assert(actual_dir == (exfat ? 2U : 1U) && actual_other == 1 && actual_syncs == 1);
    unsigned reads = actual_reads;
    /* Inject failures before and after the directory media write. */
    assert(f_lseek(&file, 0) == FR_OK && f_write(&file, block, sizeof block, &written) == FR_OK);
    failure_lba = (int)directory_first;
    observe(); assert(f_sync(&file) == FR_DISK_ERR); end_observation();
    assert(actual_dir == 1 && actual_syncs == 0);
    failure_lba = -1;
    assert(f_lseek(&file, 0) == FR_OK && f_write(&file, block, sizeof block, &written) == FR_OK);
    failed_sync = 1;
    observe(); assert(f_sync(&file) == FR_DISK_ERR); end_observation();
    assert(actual_syncs == 1 && actual_dir >= 1);
    failed_sync = 0;
    assert(f_close(&file) == FR_OK);
#if DATA_SYNC
    check_data_sync(&fs, path, exfat);
#endif
#if FF_USE_FASTSEEK
    check_fixed_file_map();
#endif
    assert(f_mount(NULL,"0:",0) == FR_OK);
    printf("%s directory=%u data=1 reads=%u ioctl=1 errors-propagated\n",
           exfat ? "exFAT" : "FAT32", exfat ? 2U : 1U, reads);
}

int main(void)
{
    medium = calloc(disk_sectors, block_bytes);
    assert(medium);
    check_format(0);
    check_format(1);
    free(medium);
    return 0;
}
