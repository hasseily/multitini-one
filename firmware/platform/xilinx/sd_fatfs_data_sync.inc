/* SPDX-License-Identifier: GPL-3.0-only */
/* Only for overwrites inside a previously published, fully allocated file.
 * The caller checks the range against the durable file size before writing.
 * Leave FA_MODIFIED set so the next full sync still publishes metadata. */
FRESULT mt_fatfs_sync_data(FIL *fp)
{
    FATFS *fs;
    FRESULT res = validate(fp ? &fp->obj : NULL, &fs);
    if (res != FR_OK) return res;

    if (fp->err) {
        LEAVE_FF(fs, (FRESULT)fp->err);
    }
    if (!(fp->flag & FA_WRITE)) {
        LEAVE_FF(fs, FR_DENIED);
    }
#if FF_FS_TINY
    /* move_window already wrote any earlier dirty file sector upon eviction. */
    if (fp->sect && fs->wflag && fs->winsect == fp->sect && sync_window(fs) != FR_OK) {
        LEAVE_FF(fs, FR_DISK_ERR);
    }
#else
    if (fp->flag & FA_DIRTY) {
        if (disk_write(fs->pdrv, fp->buf, fp->sect, 1) != RES_OK) {
            LEAVE_FF(fs, FR_DISK_ERR);
        }
        fp->flag &= (BYTE)~FA_DIRTY;
    }
#endif
    /* Full-sector writes may already have bypassed the file buffer. Always
     * execute the device barrier and propagate its result. */
#ifdef MT_SD_BSP_COMPONENT
    DRESULT completed = mt_profile_ctrl_sync(fs->pdrv);
#else
    DRESULT completed = disk_ioctl(fs->pdrv, CTRL_SYNC, 0);
#endif
    res = completed == RES_OK ? FR_OK : FR_DISK_ERR;
    LEAVE_FF(fs, res);
}
