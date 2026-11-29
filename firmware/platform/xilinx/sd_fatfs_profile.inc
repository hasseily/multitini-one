/* SPDX-License-Identifier: GPL-3.0-only */
/* Included in the diagnostic build of the pinned, single-owner FatFs. */
static DRESULT mt_profile_disk_read(BYTE drive, BYTE *data, LBA_t sector, UINT count)
{
    mt_profile_event(MT_SD_BSP_DISK_READ, 1, count);
    DRESULT result = disk_read(drive, data, sector, count);
    mt_profile_event(MT_SD_BSP_DISK_READ, 0, count);
    return result;
}

#if !FF_FS_READONLY
static const FATFS *mt_profile_directory_fs;
static WORD mt_profile_directory_mount;
static LBA_t mt_profile_directory_sector;

/* Mark the dirty window when directory bytes are copied into it. A later
 * move_window can evict an exFAT directory sector while crossing an entry
 * set or walking the FAT chain. Marking the entire call would count unrelated
 * window I/O such as writing the FAT itself. */
static void mt_profile_directory_dirty(const FATFS *fs)
{
    mt_profile_directory_fs = fs;
    mt_profile_directory_mount = fs->id;
    mt_profile_directory_sector = fs->winsect;
}

static DRESULT mt_profile_disk_write(unsigned kind, BYTE drive, const BYTE *data,
                                     LBA_t sector, UINT count)
{
    mt_profile_event(kind, 1, count);
    DRESULT result = disk_write(drive, data, sector, count);
    mt_profile_event(kind, 0, count);
    return result;
}

static DRESULT mt_profile_window_write(FATFS *fs)
{
    unsigned kind = MT_SD_BSP_OTHER_WRITE;
    if (mt_profile_directory_fs == fs && mt_profile_directory_mount == fs->id &&
        mt_profile_directory_sector == fs->winsect) kind = MT_SD_BSP_DIR_WRITE;
    DRESULT result = mt_profile_disk_write(kind, fs->pdrv, fs->win, fs->winsect, 1);
    if (result == RES_OK && mt_profile_directory_fs == fs)
        mt_profile_directory_fs = NULL;
    return result;
}

static DRESULT mt_profile_ctrl_sync(BYTE drive)
{
    mt_profile_event(MT_SD_BSP_CTRL_SYNC, 1, 0);
    DRESULT result = disk_ioctl(drive, CTRL_SYNC, 0);
    mt_profile_event(MT_SD_BSP_CTRL_SYNC, 0, 0);
    return result;
}

#define disk_write(drive,data,sector,count) \
    mt_profile_disk_write(MT_SD_BSP_OTHER_WRITE,drive,data,sector,count)
#endif
#define disk_read(drive,data,sector,count) mt_profile_disk_read(drive,data,sector,count)
