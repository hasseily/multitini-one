/* SPDX-License-Identifier: GPL-3.0-only */
#include "sd_storage.h"
#if MT_SD_SYNC_PROFILE
#include "sd_bsp_profile.h"
#endif
#include "supervisor_settings.h"

#include <assert.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

#include "ff.h"
#ifdef MT_TEST_SD_IDENTITY
#include "diskio.h"
static FATFS *fake_fs;
static unsigned fake_fs_type;
static uint8_t created, modified, cid;
static uint32_t first_cluster=2;
static bool short_valid_length;
int disk_ioctl(unsigned drive,unsigned cmd,void *dst)
{
    assert(drive==0 && cmd==MMC_GET_CID);
    memset(dst,cid,16);
    return RES_OK;
}
#endif

static FRESULT mount_status;
static FRESULT unmount_status;
static FRESULT open_status;
static FRESULT read_status;
static FRESULT write_status;
static FRESULT sync_status;
#if MT_SD_SYNC_PROFILE
static bool emit_sync_events;
#endif
static FRESULT close_status;
static FRESULT unlink_status;
static FRESULT seek_status;
static FRESULT rename_status;
static FRESULT dir_open_status;
static FRESULT dir_read_status;
static FRESULT dir_close_status;
static FRESULT mkdir_status;
static unsigned mount_calls;
static unsigned stat_calls;
static unsigned attribute_calls;
static BYTE last_attributes, last_attribute_mask;
static unsigned unmount_calls;
static unsigned open_calls;
static unsigned open_failure_call;
static unsigned read_calls;
static unsigned read_failure_call;
static UINT largest_read_request;
static unsigned write_calls;
static unsigned sync_calls, data_sync_calls;
static unsigned close_calls;
static unsigned unlink_calls;
static unsigned dir_close_calls;
static bool backend_registered;
static FSIZE_t fake_file_size;
static const uint8_t *fake_file_data;
static bool short_read;
static bool short_write;
static unsigned write_failure_call;
static unsigned sync_failure_call;
static unsigned close_failure_call;
static bool target_exists;
static bool journal_exists;
static uint8_t target_data[MT_SETTINGS_WIRE_SIZE];
static size_t target_size;
static uint8_t journal_data[MT_SETTINGS_WIRE_SIZE + 40U];
static size_t journal_size;
static unsigned dir_entry_count;
static const char *dir_names[3];
static FSIZE_t dir_sizes[3];
static BYTE dir_attributes[3];

#define JOURNAL_TARGET "0:/multitini/cores/c64/media/writeback.d64"
#define JOURNAL_PATH "0:/multitini/cores/c64/media/writeback.d64.mtj"

static unsigned path_kind(const char *path)
{
    if (strcmp(path, JOURNAL_TARGET) == 0 || strcmp(path, MT_SETTINGS_PATH) == 0) return 1U;
    if (strcmp(path, JOURNAL_PATH) == 0 || strcmp(path, MT_SETTINGS_JOURNAL_PATH) == 0) return 2U;
    return 0U;
}

FRESULT f_mount(FATFS *file_system, const char *path, BYTE option)
{
    assert(strcmp(path, "0:/") == 0);
    if (file_system == NULL) {
        ++unmount_calls;
        if (unmount_status != FR_OK) return unmount_status;
        /* Match vendor FatFs: unregister first, then opt=1 attempts to mount
         * the now-missing object and returns FR_NOT_ENABLED (12). */
        backend_registered = false;
        if (option != 0U) return (FRESULT)12;
        return unmount_status;
    }
    assert(option == 1U);
    ++mount_calls;
    backend_registered = mount_status == FR_OK;
    file_system->n_fatent = 0x100002;
    file_system->csize = 64;
#ifdef MT_TEST_SD_IDENTITY
    fake_fs=file_system;
    file_system->fs_type=fake_fs_type;
#endif
    return mount_status;
}

FRESULT f_mkdir(const char *path)
{
    assert(path != NULL && path[0] != '\0');
    return mkdir_status;
}

FRESULT f_open(FIL *file, const char *path, BYTE mode)
{
    assert(file != NULL);
    assert(path != NULL);
    assert(backend_registered);
    ++open_calls;
    if (open_failure_call != 0U && open_calls == open_failure_call) return FR_DISK_ERR;
    file->placeholder = 0U;
    file->kind = path_kind(path);
    file->mode = mode;
#ifdef MT_TEST_SD_IDENTITY
    file->obj.sclust=first_cluster;
    file->dir_ptr[13]=created;
    file->dir_ptr[22]=modified;
    fake_fs->dirbuf[20]=created;
    fake_fs->dirbuf[12]=modified;
#endif
    if (open_status != FR_OK) return open_status;
    if ((mode & FA_CREATE_NEW) != 0U &&
        ((file->kind == 1U && target_exists) || (file->kind == 2U && journal_exists))) return FR_EXIST;
    if ((mode & (FA_CREATE_ALWAYS | FA_CREATE_NEW)) != 0U) {
        assert(file->kind != 0U);
        if (file->kind == 1U) {
            target_exists = true;
            target_size = 0U;
        } else {
            journal_exists = true;
            journal_size = 0U;
        }
    } else {
        if (file->kind == 1U && !target_exists) {
            if ((mode & FA_OPEN_ALWAYS) == 0U) return FR_NO_FILE;
            target_exists = true; target_size = 0U;
        }
        if (file->kind == 2U && !journal_exists) {
            if ((mode & FA_OPEN_ALWAYS) == 0U) return FR_NO_FILE;
            journal_exists = true; journal_size = 0U;
        }
    }
#ifdef MT_TEST_SD_IDENTITY
    uint64_t valid_length=f_size(file);
    if(short_valid_length && valid_length) --valid_length;
    for (unsigned i=0;i<8U;++i)
        fake_fs->dirbuf[40U+i]=(uint8_t)(valid_length>>(8U*i));
#endif
    return FR_OK;
}

FSIZE_t f_size(const FIL *file)
{
    assert(file != NULL);
    if (file->kind == 1U) return target_size;
    if (file->kind == 2U) return journal_size;
    return fake_file_size;
}

FRESULT f_read(FIL *file, void *buffer, UINT bytes_to_read,
               UINT *bytes_read)
{
    UINT delivered = bytes_to_read;
    assert(file != NULL);
    assert(buffer != NULL);
    assert(bytes_read != NULL);
    ++read_calls;
    if (bytes_to_read > largest_read_request) largest_read_request = bytes_to_read;
    if (read_status != FR_OK || read_calls == read_failure_call) {
        *bytes_read = 0U;
        return read_status == FR_OK ? FR_DISK_ERR : read_status;
    }
    if (short_read && delivered != 0U) --delivered;
    if ((FSIZE_t)delivered > f_size(file) - file->placeholder)
        delivered = (UINT)(f_size(file) - file->placeholder);
    if (file->kind == 1U) {
        assert(file->placeholder + delivered <= target_size);
        memcpy(buffer, target_data + file->placeholder, delivered);
    } else if (file->kind == 2U) {
        assert(file->placeholder + delivered <= journal_size);
        memcpy(buffer, journal_data + file->placeholder, delivered);
    } else {
        memcpy(buffer, fake_file_data + file->placeholder, delivered);
    }
    file->placeholder += delivered;
    *bytes_read = delivered;
    return FR_OK;
}

FRESULT f_write(FIL *file, const void *buffer, UINT bytes_to_write,
                UINT *bytes_written)
{
    UINT delivered = bytes_to_write;
    assert(file != NULL);
    assert(buffer != NULL);
    assert(bytes_written != NULL);
    ++write_calls;
    if (write_status != FR_OK ||
        (write_failure_call != 0U && write_calls == write_failure_call)) {
        *bytes_written = 0U;
        return write_status == FR_OK ? FR_DISK_ERR : write_status;
    }
    if ((short_write || write_failure_call == write_calls) && delivered != 0U)
        --delivered;
    if (file->kind == 1U) {
        assert(file->placeholder + delivered <= sizeof(target_data));
        memcpy(target_data + file->placeholder, buffer, delivered);
        if (file->placeholder + delivered > target_size) target_size = file->placeholder + delivered;
    } else {
        assert(file->kind == 2U);
        assert(file->placeholder + delivered <= sizeof(journal_data));
        memcpy(journal_data + file->placeholder, buffer, delivered);
        if (file->placeholder + delivered > journal_size) journal_size = file->placeholder + delivered;
    }
    file->placeholder += delivered;
    *bytes_written = delivered;
    return FR_OK;
}

FRESULT f_sync(FIL *file)
{
    assert(file != NULL);
    ++sync_calls;
#if MT_SD_SYNC_PROFILE
    if (emit_sync_events) {
        multitini_sd_profile_event(MT_SD_BSP_DISK_READ,1,2);
        multitini_sd_profile_event(MT_SD_BSP_COMMAND_WAIT,1,2);
        multitini_sd_profile_event(MT_SD_BSP_COMMAND_WAIT,0,2);
        multitini_sd_profile_event(MT_SD_BSP_READ_WAIT,1,2);
        multitini_sd_profile_event(MT_SD_BSP_READ_WAIT,0,2);
        multitini_sd_profile_event(MT_SD_BSP_DISK_READ,0,2);
        multitini_sd_profile_event(MT_SD_BSP_DIR_WRITE,1,1);
        multitini_sd_profile_event(MT_SD_BSP_COMMAND_WAIT,1,1);
        multitini_sd_profile_event(MT_SD_BSP_COMMAND_WAIT,0,1);
        multitini_sd_profile_event(MT_SD_BSP_WRITE_WAIT,1,1);
        multitini_sd_profile_event(MT_SD_BSP_WRITE_WAIT,0,1);
        multitini_sd_profile_event(MT_SD_BSP_DIR_WRITE,0,1);
        multitini_sd_profile_event(MT_SD_BSP_OTHER_WRITE,1,3);
        /* A command timeout before the transfer-completion check. */
        multitini_sd_profile_event(MT_SD_BSP_COMMAND_WAIT,1,3);
        multitini_sd_profile_event(MT_SD_BSP_COMMAND_WAIT,0,3);
        multitini_sd_profile_event(MT_SD_BSP_OTHER_WRITE,0,3);
        multitini_sd_profile_event(MT_SD_BSP_CTRL_SYNC,1,0);
        multitini_sd_profile_event(MT_SD_BSP_CTRL_SYNC,0,0);
    }
#endif
    if (sync_failure_call != 0U && sync_calls == sync_failure_call)
        return FR_DISK_ERR;
    return sync_status;
}

FRESULT mt_fatfs_sync_data(FIL *file)
{
    assert(file != NULL);
    ++data_sync_calls;
#if MT_SD_SYNC_PROFILE
    multitini_sd_profile_event(MT_SD_BSP_CTRL_SYNC,1,0);
    multitini_sd_profile_event(MT_SD_BSP_CTRL_SYNC,0,0);
#endif
    return sync_status;
}

FRESULT f_close(FIL *file)
{
    assert(file != NULL);
    ++close_calls;
    if (close_failure_call != 0U && close_calls == close_failure_call)
        return FR_DISK_ERR;
    return close_status;
}

FRESULT f_unlink(const char *path)
{
    assert(path != NULL);
    ++unlink_calls;
    if (unlink_status != FR_OK) return unlink_status;
    if (path_kind(path) == 1U) {
        if (!target_exists) return FR_NO_FILE;
        target_exists = false; target_size = 0U; return FR_OK;
    }
    assert(path_kind(path) == 2U);
    if (!journal_exists) return FR_NO_FILE;
    journal_exists = false;
    journal_size = 0U;
    return FR_OK;
}

FRESULT f_lseek(FIL *file, FSIZE_t offset)
{
    if (seek_status != FR_OK) return seek_status;
    assert(offset <= f_size(file));
    file->placeholder = (unsigned)offset;
    return FR_OK;
}

FRESULT f_rename(const char *old_path, const char *new_path)
{
    if (rename_status != FR_OK) return rename_status;
    assert(strcmp(old_path, JOURNAL_TARGET) == 0 && strcmp(new_path, JOURNAL_PATH) == 0);
    if (!target_exists) return FR_NO_FILE;
    if (journal_exists) return FR_EXIST;
    memcpy(journal_data, target_data, target_size); journal_size = target_size;
    target_exists = false; target_size = 0U; journal_exists = true;
    return FR_OK;
}

FRESULT f_opendir(DIR *directory, const char *path)
{
    assert(directory != NULL);
    assert(path != NULL);
    directory->placeholder = 0U;
    return dir_open_status;
}

FRESULT f_stat(const char *path, FILINFO *info)
{
    assert(path && info);
    ++stat_calls;
    if(open_status!=FR_OK)return open_status;
    memset(info,0,sizeof *info);
    const char *base=strrchr(path,'/');strcpy(info->fname,base?base+1:path);
    if (!strcmp(info->fname, "LONGDI~1")) strcpy(info->fname, "Long Directory");
    if (!strcmp(info->fname, "MOUNTE~1.D64")) strcpy(info->fname, "Mounted Disk.d64");
    if (!strcmp(info->fname, "new.prg")) return FR_NO_FILE;
    info->fsize=fake_file_size;info->fdate=0x5d18;info->ftime=0x6322;
    info->fattrib=!strcmp(path,"0:/capacity-dir") ? AM_DIR : AM_RDO;
    return FR_OK;
}
FRESULT f_chmod(const char *path, BYTE attributes, BYTE mask)
{
    assert(path && backend_registered);
    ++attribute_calls; last_attributes = attributes; last_attribute_mask = mask;
    return write_status;
}

FRESULT f_readdir(DIR *directory, FILINFO *info)
{
    const unsigned index = directory->placeholder++;
    assert(info != NULL);
    if (dir_read_status != FR_OK) return dir_read_status;
    if (index >= dir_entry_count) {
        info->fname[0] = '\0';
        return FR_OK;
    }
    assert(strlen(dir_names[index]) < sizeof(info->fname));
    strcpy(info->fname, dir_names[index]);
    info->fsize = dir_sizes[index];
    info->fattrib = dir_attributes[index];
    info->fdate=0x5d18;info->ftime=0x6322;
    return FR_OK;
}

FRESULT f_closedir(DIR *directory)
{
    assert(directory != NULL);
    ++dir_close_calls;
    return dir_close_status;
}

static void reset_fake(void)
{
    unmount_status = FR_OK;
    (void)mt_sd_storage_unmount();
    mount_status = FR_OK;
    unmount_status = FR_OK;
    open_status = FR_OK;
    read_status = FR_OK;
    write_status = FR_OK;
    sync_status = FR_OK;
    close_status = FR_OK;
    unlink_status = FR_OK;
    seek_status = FR_OK;
    rename_status = FR_OK;
    dir_open_status = FR_OK;
    dir_read_status = FR_OK;
    dir_close_status = FR_OK;
    mkdir_status = FR_OK;
    mount_calls = 0U;
    unmount_calls = 0U;
    open_calls = 0U;
    open_failure_call = 0U;
    read_calls = 0U;
    read_failure_call = 0U;
    largest_read_request = 0U;
    write_calls = 0U;
    sync_calls = 0U;
    data_sync_calls = 0U;
    close_calls = 0U;
    unlink_calls = 0U;
    dir_close_calls = 0U;
    fake_file_size = 0U;
    fake_file_data = NULL;
    short_read = false;
    short_write = false;
    write_failure_call = 0U;
    sync_failure_call = 0U;
    close_failure_call = 0U;
    target_exists = true;
    journal_exists = false;
    target_data[0] = 0xA5U;
    target_size = 1U;
    journal_size = 0U;
    dir_entry_count = 0U;
}

static void test_unmount_lifecycle(void)
{
    mt_sd_file_t *file = NULL;
    uint8_t byte;
    unsigned before;
    reset_fake();
    assert(mt_sd_storage_mount().status == MT_SD_OK && backend_registered);
    /* The actual FatFs option1-with-NULL operation detaches but reports
     * FR_NOT_ENABLED. The wrapper must use option0 and keep state coherent. */
    assert(mt_sd_storage_unmount().status == MT_SD_OK && !backend_registered);
    assert(mt_sd_storage_mount().status == MT_SD_OK && backend_registered);
    assert(mount_calls == 2U && unmount_calls == 1U);
    assert(mt_sd_file_open(JOURNAL_TARGET, "rb", &file).status == MT_SD_OK);
    before = unmount_calls;
    assert(mt_sd_storage_unmount().status == MT_SD_FILE_BUSY);
    assert(unmount_calls == before && backend_registered);
    assert(mt_sd_file_read(file, &byte, 1U).status == MT_SD_OK && byte == 0xa5U);
    close_status = FR_DISK_ERR;
    assert(mt_sd_file_close(file).status == MT_SD_CLOSE_FAILED);
    assert(mt_sd_storage_unmount().status == MT_SD_FILE_BUSY && unmount_calls == before);
    close_status = FR_OK;
    assert(mt_sd_file_close(file).status == MT_SD_OK);
    assert(mt_sd_storage_unmount().status == MT_SD_OK && !backend_registered);
    assert(mt_sd_storage_mount().status == MT_SD_OK);
    assert(mt_sd_file_open(JOURNAL_TARGET, "r+b", &file).status == MT_SD_OK);
    assert(mt_sd_file_write_buffered(file, "Z", 1U).status == MT_SD_OK);
    before = unmount_calls;
    assert(mt_sd_storage_unmount().status == MT_SD_FILE_BUSY && unmount_calls == before);
    sync_status = FR_DISK_ERR; close_status = FR_DISK_ERR;
    assert(mt_sd_file_close(file).status == MT_SD_SYNC_FAILED);
    assert(mt_sd_storage_unmount().status == MT_SD_FILE_BUSY && unmount_calls == before);
    sync_status = close_status = FR_OK;
    assert(mt_sd_file_close(file).status == MT_SD_OK);
    assert(target_size == 1U && target_data[0] == 'Z');
    assert(mt_sd_storage_unmount().status == MT_SD_OK && !backend_registered);
    assert(mt_sd_storage_mount().status == MT_SD_OK);
    assert(mt_sd_file_open(JOURNAL_TARGET, "rb", &file).status == MT_SD_OK);
    assert(mt_sd_file_read(file, &byte, 1U).status == MT_SD_OK && byte == 'Z');
    assert(mt_sd_file_close(file).status == MT_SD_OK);
    unmount_status = FR_DISK_ERR;
    assert(mt_sd_storage_unmount().status == MT_SD_UNMOUNT_FAILED && backend_registered);
    unmount_status = FR_OK;
    assert(mt_sd_storage_unmount().status == MT_SD_OK && !backend_registered);
}

typedef struct {
    unsigned count;
    size_t total_size;
    bool saw_directory;
    unsigned stop_after;
} list_context_t;

static int collect_entry(void *context, const char *name, size_t size,
                         bool is_directory)
{
    list_context_t *const list = context;
    assert(name != NULL);
    ++list->count;
    list->total_size += size;
    list->saw_directory = list->saw_directory || is_directory;
    return list->stop_after != 0U && list->count == list->stop_after;
}
static int collect_large_entry(void *context,const char *name,size_t size,bool is_directory)
{
    unsigned *count=context;
    if(*count==0U) {
        const uint64_t bytes=UINT64_C(5)*1024U*1024U*1024U;
        assert(strcmp(name,"wide.hdv")==0 && !is_directory);
        assert(size==(bytes>SIZE_MAX ? SIZE_MAX:(size_t)bytes));
    } else if(*count==1U)assert(strcmp(name,"subdir")==0 && is_directory && size==0U);
    else assert(*count==2U && strcmp(name,"small.po")==0 && !is_directory && size==512U);
    ++*count;return 0;
}

static void prefix_progress(void *context)
{
    unsigned *const calls = context;
    assert(calls != NULL && read_calls == *calls + 1U && close_calls == 0U);
    assert(largest_read_request <= 4096U);
    ++*calls;
}

static void test_prefix_reads(void)
{
    uint8_t data[10000], destination[10000];
    bool truncated = true;
    unsigned progress_calls = 0U;
    size_t index;
    mt_sd_result_t value;
    for (index = 0U; index < sizeof(data); ++index) data[index] = (uint8_t)index;

    reset_fake();
    fake_file_size = sizeof(data); fake_file_data = data;
    memset(destination, 0xA5, sizeof(destination));
    value = mt_sd_storage_read_file_prefix("prefix.txt", destination, 5000U,
                                            &truncated, prefix_progress, &progress_calls);
    assert(value.status == MT_SD_OK && value.size == 5000U && truncated);
    assert(read_calls == 2U && progress_calls == 2U && close_calls == 1U);
    assert(largest_read_request == 4096U && memcmp(destination, data, 5000U) == 0);
    assert(destination[5000] == 0xA5U);
    assert(mt_sd_storage_unmount().status == MT_SD_OK);

    reset_fake(); progress_calls = 0U;
    fake_file_size = sizeof(data); fake_file_data = data;
    value = mt_sd_storage_read_file_prefix("prefix.txt", destination, sizeof(destination),
                                            &truncated, prefix_progress, &progress_calls);
    assert(value.status == MT_SD_OK && value.size == sizeof(data) && !truncated);
    assert(read_calls == 3U && progress_calls == 3U && close_calls == 1U);
    assert(memcmp(destination, data, sizeof(data)) == 0);

    reset_fake(); progress_calls = 0U;
    value = mt_sd_storage_read_file_prefix("empty.txt", destination, sizeof(destination),
                                            &truncated, prefix_progress, &progress_calls);
    assert(value.status == MT_SD_OK && value.size == 0U && !truncated);
    assert(read_calls == 0U && progress_calls == 0U && close_calls == 1U);

    reset_fake();
    fake_file_size = sizeof(data); fake_file_data = data;
    value = mt_sd_storage_read_file_prefix("prefix.txt", destination, 0U,
                                            &truncated, NULL, NULL);
    assert(value.status == MT_SD_OK && value.size == 0U && truncated);
    assert(read_calls == 0U && close_calls == 1U);

    reset_fake();
    fake_file_size = UINT64_MAX; fake_file_data = data;
    value = mt_sd_storage_read_file_prefix("large.txt", destination, 8U,
                                            &truncated, NULL, NULL);
    assert(value.status == MT_SD_OK && value.size == 8U && truncated);
    assert(read_calls == 1U && close_calls == 1U && memcmp(destination, data, 8U) == 0);

    reset_fake(); progress_calls = 0U;
    fake_file_size = sizeof(data); fake_file_data = data;
    read_failure_call = 2U; close_status = FR_INVALID_PARAMETER;
    value = mt_sd_storage_read_file_prefix("prefix.txt", destination, sizeof(destination),
                                            &truncated, prefix_progress, &progress_calls);
    assert(value.status == MT_SD_READ_FAILED && value.backend_status == FR_DISK_ERR && value.size == 4096U);
    assert(read_calls == 2U && progress_calls == 1U && close_calls == 1U);
    assert(mt_sd_storage_unmount().status == MT_SD_OK);

    reset_fake(); progress_calls = 0U;
    fake_file_size = sizeof(data); fake_file_data = data; short_read = true;
    value = mt_sd_storage_read_file_prefix("prefix.txt", destination, sizeof(destination),
                                            &truncated, prefix_progress, &progress_calls);
    assert(value.status == MT_SD_READ_FAILED && value.size == 4095U);
    assert(read_calls == 1U && progress_calls == 0U && close_calls == 1U);

    reset_fake();
    fake_file_size = 4U; fake_file_data = data; close_status = FR_DISK_ERR;
    value = mt_sd_storage_read_file_prefix("prefix.txt", destination, sizeof(destination),
                                            &truncated, NULL, NULL);
    assert(value.status == MT_SD_CLOSE_FAILED && value.size == 4U && close_calls == 1U);
    assert(mt_sd_storage_unmount().status == MT_SD_OK);

    reset_fake(); mount_status = FR_DISK_ERR;
    value = mt_sd_storage_read_file_prefix("prefix.txt", destination, sizeof(destination),
                                            &truncated, NULL, NULL);
    assert(value.status == MT_SD_MOUNT_FAILED && !truncated && open_calls == 0U && close_calls == 0U);
    reset_fake(); open_status = FR_NO_FILE;
    value = mt_sd_storage_read_file_prefix("prefix.txt", destination, sizeof(destination),
                                            &truncated, NULL, NULL);
    assert(value.status == MT_SD_OPEN_FAILED && !truncated && read_calls == 0U && close_calls == 0U);
    reset_fake();
    assert(mt_sd_storage_read_file_prefix(NULL, destination, sizeof(destination), &truncated, NULL, NULL).status ==
           MT_SD_INVALID_ARGUMENT);
    assert(mt_sd_storage_read_file_prefix("prefix.txt", NULL, 0U, &truncated, NULL, NULL).status ==
           MT_SD_INVALID_ARGUMENT);
    assert(mt_sd_storage_read_file_prefix("prefix.txt", destination, sizeof(destination), NULL, NULL, NULL).status ==
           MT_SD_INVALID_ARGUMENT);
    assert(mount_calls == 0U && open_calls == 0U);
}

static void test_managed_files(void)
{
    mt_sd_file_t *file, *other, *files[24];
    mt_sd_result_t value;
    uint8_t data[16];
    const char *modes[] = {"r", "rb", "r+", "rb+", "r+b", "w", "wb", "w+", "wb+", "w+b",
        "a", "ab", "a+", "ab+", "a+b"};
    unsigned index;
    reset_fake();
    assert(mt_sd_file_open(JOURNAL_TARGET, "rb", &file).status == MT_SD_OK);
    assert(mt_sd_file_tell(file) == 0 && mt_sd_file_eof(file) == 0);
    assert(mt_sd_file_write(file, "x", 1U).status == MT_SD_INVALID_ARGUMENT);
    value = mt_sd_file_read(file, data, 1U);
    assert(value.status == MT_SD_OK && value.size == 1U && data[0] == 0xa5U);
    assert(mt_sd_file_tell(file) == 1 && mt_sd_file_eof(file) == 0);
    assert(mt_sd_file_read(file, data, 1U).size == 0U && mt_sd_file_eof(file) == 1);
    assert(mt_sd_file_seek(file, 0, 0).status == MT_SD_OK && mt_sd_file_eof(file) == 0);
    assert(mt_sd_file_seek(file, -1, 0).status == MT_SD_SEEK_FAILED);
    assert(mt_sd_file_seek(file, INT64_MIN, 1).status == MT_SD_SEEK_FAILED);
    assert(mt_sd_file_seek(file, 0, 3).status == MT_SD_INVALID_ARGUMENT);
    assert(mt_sd_file_seek(file, INT64_C(0x100000000), 0).status == MT_SD_OK);
    assert(mt_sd_file_tell(file)==INT64_C(0x100000000));
    assert(mt_sd_file_seek(file, INT64_MAX, 1).status==MT_SD_SEEK_FAILED);
    assert(mt_sd_file_tell(file)==INT64_C(0x100000000));
    assert(mt_sd_file_seek(file, 0, 0).status==MT_SD_OK);
    assert(mt_sd_file_open(JOURNAL_TARGET, "w", &other).status == MT_SD_FILE_BUSY);
    assert(mt_sd_file_remove(JOURNAL_TARGET).status == MT_SD_FILE_BUSY);
    assert(mt_sd_file_rename(JOURNAL_TARGET, JOURNAL_PATH).status == MT_SD_FILE_BUSY);
    assert(mt_sd_storage_unmount().status == MT_SD_FILE_BUSY);
    assert(mt_sd_file_close(file).status == MT_SD_OK);
    assert(mt_sd_file_eof(file) == -1 && mt_sd_file_tell(file) == -1);
    assert(mt_sd_file_close(file).status == MT_SD_INVALID_ARGUMENT);
    for (index = 0U; index < sizeof(modes) / sizeof(modes[0]); ++index) {
        assert(mt_sd_file_open(JOURNAL_TARGET, modes[index], &file).status == MT_SD_OK);
        assert(mt_sd_file_close(file).status == MT_SD_OK);
    }
    assert(mt_sd_file_open(JOURNAL_TARGET, "rbb", &file).status == MT_SD_INVALID_ARGUMENT);
    assert(mt_sd_file_open(JOURNAL_TARGET, "r++", &file).status == MT_SD_INVALID_ARGUMENT);
    assert(mt_sd_file_open(JOURNAL_TARGET, "q", &file).status == MT_SD_INVALID_ARGUMENT);
    assert(mt_sd_file_open(JOURNAL_TARGET, "", &file).status == MT_SD_INVALID_ARGUMENT);
    assert(mt_sd_file_open(JOURNAL_TARGET, "wb+", &file).status == MT_SD_OK && target_size == 0U);
    value = mt_sd_file_write(file, "abc", 3U);
    assert(value.status == MT_SD_OK && value.size == 3U && target_size == 3U);
    assert(mt_sd_file_seek(file, -2, 1).status == MT_SD_OK && mt_sd_file_tell(file) == 1);
    assert(mt_sd_file_write(file, "Z", 1U).status == MT_SD_OK);
    assert(memcmp(target_data, "aZc", 3U) == 0);
    assert(mt_sd_file_seek(file, 2, 2).status == MT_SD_OK && mt_sd_file_tell(file) == 5);
    assert(target_size == 3U); /* Seek cannot extend a file. */
    assert(mt_sd_file_write(file, "!", 1U).status == MT_SD_OK);
    assert(target_size == 6U && target_data[3] == 0 && target_data[4] == 0 && target_data[5] == '!');
    assert(mt_sd_file_seek(file, 0, 0).status == MT_SD_OK);
    value = mt_sd_file_read(file, data, sizeof(data));
    assert(value.status == MT_SD_OK && value.size == 6U && mt_sd_file_eof(file) == 1);
    assert(mt_sd_file_close(file).status == MT_SD_OK);
    assert(mt_sd_file_open(JOURNAL_TARGET, "a+", &file).status == MT_SD_OK && mt_sd_file_tell(file) == 0);
    assert(mt_sd_file_write(file, "?", 1U).status == MT_SD_OK && mt_sd_file_tell(file) == 7);
    assert(target_data[6] == '?' && mt_sd_file_seek(file, 0, 0).status == MT_SD_OK);
    assert(mt_sd_file_read(file, data, 1U).size == 1U && data[0] == 'a');
    assert(mt_sd_file_write(file, "$", 1U).status == MT_SD_OK && target_data[7] == '$');
    assert(mt_sd_file_close(file).status == MT_SD_OK);
    assert(mt_sd_file_rename(JOURNAL_TARGET, JOURNAL_PATH).status == MT_SD_OK && !target_exists && journal_exists);
    assert(mt_sd_file_remove(JOURNAL_PATH).status == MT_SD_OK && !journal_exists);
    assert(mt_sd_file_open(JOURNAL_TARGET, "r+", &file).status == MT_SD_OPEN_FAILED);
    assert(mt_sd_file_open(JOURNAL_TARGET, "ab", &file).status == MT_SD_OK && target_exists);
    short_write = true;
    assert(mt_sd_file_write(file, "abc", 3U).status == MT_SD_WRITE_FAILED);
    short_write = false; sync_status = FR_DISK_ERR;
    assert(mt_sd_file_write(file, "q", 1U).status == MT_SD_SYNC_FAILED);
    sync_status = FR_OK; close_status = FR_DISK_ERR;
    assert(mt_sd_file_close(file).status == MT_SD_CLOSE_FAILED);
    close_status = FR_OK;
    assert(mt_sd_file_close(file).status == MT_SD_OK);
    assert(mt_sd_file_open(JOURNAL_TARGET, "rb", &file).status == MT_SD_OK);
    seek_status = FR_DISK_ERR;
    assert(mt_sd_file_read(file, data, 1U).status == MT_SD_SEEK_FAILED);
    seek_status = FR_OK; read_status = FR_DISK_ERR;
    assert(mt_sd_file_read(file, data, 1U).status == MT_SD_READ_FAILED);
    read_status = FR_OK;
    assert(mt_sd_file_close(file).status == MT_SD_OK);
    rename_status = FR_DISK_ERR;
    assert(mt_sd_file_rename(JOURNAL_TARGET, JOURNAL_PATH).status == MT_SD_RENAME_FAILED);
    rename_status = FR_OK; unlink_status = FR_DISK_ERR;
    assert(mt_sd_file_remove(JOURNAL_TARGET).status == MT_SD_UNLINK_FAILED);
    unlink_status = FR_OK;
    for (index = 0U; index < 24U; ++index)
        assert(mt_sd_file_open(JOURNAL_TARGET, "rb", &files[index]).status == MT_SD_OK);
    assert(mt_sd_file_open(JOURNAL_TARGET, "rb", &file).status == MT_SD_FILE_LIMIT);
    for (index = 0U; index < 24U; ++index) assert(mt_sd_file_close(files[index]).status == MT_SD_OK);
    assert(mt_sd_storage_unmount().status == MT_SD_OK);
}

static void test_capture_file_creation(void)
{
    mt_sd_file_t *file;
    reset_fake();
    assert(mt_sd_storage_ensure_directory("0:/screenshots").status == MT_SD_OK);
    mkdir_status=FR_EXIST;
    assert(mt_sd_storage_ensure_directory("0:/screenshots").status == MT_SD_OK);
    assert(dir_close_calls == 1U && mount_calls == 1U);
    dir_open_status=FR_DISK_ERR;
    assert(mt_sd_storage_ensure_directory("0:/screenshots").status == MT_SD_CREATE_DIR_FAILED);
    dir_open_status=FR_OK; dir_close_status=FR_DISK_ERR;
    assert(mt_sd_storage_ensure_directory("0:/screenshots").status == MT_SD_DIR_CLOSE_FAILED);
    mkdir_status=FR_DISK_ERR;
    assert(mt_sd_storage_ensure_directory("0:/screenshots").status == MT_SD_CREATE_DIR_FAILED);
    assert(mt_sd_storage_ensure_directory(NULL).status == MT_SD_INVALID_ARGUMENT);
    reset_fake();
    const uint8_t saved=target_data[0];
    assert(mt_sd_file_open(JOURNAL_TARGET,"xb",&file).status == MT_SD_FILE_EXISTS);
    assert(file == NULL && target_size == 1U && target_data[0] == saved);
    target_exists=false;
    assert(mt_sd_file_open(JOURNAL_TARGET,"xb",&file).status == MT_SD_OK);
    assert(target_exists && target_size == 0U);
    assert(mt_sd_file_write_buffered(file,"PN",2U).status == MT_SD_OK);
    assert(mt_sd_file_write_buffered(file,"G",1U).status == MT_SD_OK);
    assert(sync_calls == 0U && mt_sd_file_tell(file) == 3);
    assert(mt_sd_file_rename(JOURNAL_TARGET,JOURNAL_PATH).status == MT_SD_FILE_BUSY);
    assert(mt_sd_storage_unmount().status == MT_SD_FILE_BUSY);
    assert(mt_sd_file_close(file).status == MT_SD_OK);
    assert(sync_calls == 1U);
    rename_status=FR_EXIST;
    assert(mt_sd_file_rename(JOURNAL_TARGET,JOURNAL_PATH).status == MT_SD_FILE_EXISTS);
    assert(target_exists && target_size == 3U && memcmp(target_data,"PNG",3U)==0);

    reset_fake();
    assert(mt_sd_file_write_buffered(NULL,"x",1U).status == MT_SD_INVALID_ARGUMENT);
    assert(mt_sd_file_open(JOURNAL_TARGET,"rb",&file).status == MT_SD_OK);
    assert(mt_sd_file_write_buffered(file,"x",1U).status == MT_SD_INVALID_ARGUMENT);
    assert(mt_sd_file_close(file).status == MT_SD_OK && sync_calls == 0U);
    assert(mt_sd_file_open(JOURNAL_TARGET,"wb",&file).status == MT_SD_OK);
    short_write=true;
    assert(mt_sd_file_write_buffered(file,"PNG",3U).status == MT_SD_WRITE_FAILED);
    assert(mt_sd_file_tell(file) == 2 && sync_calls == 0U);
    short_write=false;write_status=FR_DISK_ERR;
    assert(mt_sd_file_write_buffered(file,"PNG",3U).status == MT_SD_WRITE_FAILED);
    write_status=FR_OK;seek_status=FR_DISK_ERR;
    assert(mt_sd_file_write_buffered(file,"PNG",3U).status == MT_SD_SEEK_FAILED);
    seek_status=FR_OK;sync_status=FR_DISK_ERR;
    assert(mt_sd_file_close_retryable(file).status == MT_SD_SYNC_FAILED);
    assert(mt_sd_file_tell(file) == 2 && sync_calls == 1U);
    assert(mt_sd_storage_external_acquire().status == MT_SD_FILE_BUSY);
    assert(mt_sd_file_close(file).status == MT_SD_SYNC_FAILED);
    assert(mt_sd_file_tell(file) < 0 && sync_calls == 2U);
}

static void test_uci_storage(void)
{
    reset_fake();mt_sd_info_t info;
    fake_file_size=UINT64_C(5)*1024U*1024U*1024U;
    assert(mt_sd_file_stat("0:/wide.reu",&info).status==MT_SD_OK);
    assert(info.size==fake_file_size && info.date==0x5d18 && info.time==0x6322 && info.attributes==AM_RDO);
    assert(strcmp(info.name,"wide.reu")==0);
    dir_entry_count=1;dir_names[0]="first.prg";dir_sizes[0]=1234;dir_attributes[0]=0;
    mt_sd_directory_t *directories[5];
    for(unsigned i=0;i<4;i++)assert(mt_sd_directory_open("0:/media",&directories[i]).status==MT_SD_OK);
    assert(mt_sd_directory_open("0:/media",&directories[4]).status==MT_SD_FILE_LIMIT && directories[4]==NULL);
    assert(mt_sd_storage_external_acquire().status==MT_SD_FILE_BUSY);
    assert(mt_sd_storage_unmount().status==MT_SD_FILE_BUSY);
    assert(mt_sd_directory_next(directories[0],&info).status==MT_SD_OK && !strcmp(info.name,"first.prg") && info.size==1234);
    assert(info.date==0x5d18 && info.time==0x6322);
    assert(mt_sd_directory_next(directories[0],&info).status==MT_SD_OK && !info.name[0]);
    dir_close_status=FR_DISK_ERR;
    assert(mt_sd_directory_close(directories[0]).status==MT_SD_DIR_CLOSE_FAILED);
    assert(mt_sd_storage_unmount().status==MT_SD_FILE_BUSY);
    dir_close_status=FR_OK;
    for(unsigned i=0;i<4;i++)assert(mt_sd_directory_close(directories[i]).status==MT_SD_OK);
    assert(mt_sd_storage_unmount().status==MT_SD_OK);
    mt_sd_file_t *file=NULL;
    assert(mt_sd_file_open_flags("0:/flags",FA_READ|FA_WRITE|FA_OPEN_ALWAYS,&file).status==MT_SD_OK);
    assert(mt_sd_file_tell(file)==0 && mt_sd_file_path_busy("0:/flags",true));
    assert(mt_sd_file_close(file).status==MT_SD_OK);
    assert(mt_sd_file_open_flags("0:/flags",0,&file).status==MT_SD_INVALID_ARGUMENT);
    assert(mt_sd_file_open_flags("0:/flags",0xff,&file).status==MT_SD_INVALID_ARGUMENT);
}

static void test_fat_path_identity(void)
{
    reset_fake();
    char path[512] = "unchanged";
    assert(mt_sd_file_canonical_path("0:/LONGDI~1/MOUNTE~1.D64", path, sizeof path).status == MT_SD_OK);
    assert(!strcmp(path, "0:/Long Directory/Mounted Disk.d64"));
    assert(mt_sd_file_canonical_path("0:/LONGDI~1/new.prg", path, sizeof path).status == MT_SD_OK);
    assert(!strcmp(path, "0:/Long Directory/new.prg"));
    assert(mt_sd_file_canonical_path(path, path, sizeof path).status == MT_SD_OK);
    assert(!strcmp(path, "0:/Long Directory/new.prg"));
    static const char *const invalid[] = {"0:/disk.d64.", "0:/disk.d64 ",
        "0:/DIR./new.prg", "0:/DIR /new.prg", "0:/../escape", "0:/./x", "0:/a//b",
        "0:/existing/leaf.", "0:/existing/leaf ", "0:/existing/a\\b", "0:/existing/a:b",
        "0:/existing/a?b", "0:/existing/a*b", "0:/existing/a|b", "0:/existing/a<b",
        "0:/existing/a>b", "0:/existing/a\"b", "0:/existing/a\x01"};
    for (unsigned i = 0; i < sizeof invalid / sizeof invalid[0]; i++) {
        strcpy(path, "unchanged");
        unsigned queried = stat_calls, mounted = mount_calls;
        assert(mt_sd_file_canonical_path(invalid[i], path, sizeof path).status == MT_SD_INVALID_ARGUMENT);
        assert(!strcmp(path, "unchanged"));
        assert(stat_calls == queried && mount_calls == mounted);
    }
    assert(mt_sd_file_canonical_path("0:/LONGDI~1/new.prg", path, 8).status == MT_SD_INVALID_ARGUMENT);
    open_status = FR_DISK_ERR;
    assert(mt_sd_file_canonical_path("0:/LONGDI~1/new.prg", path, sizeof path).backend_status == FR_DISK_ERR);
    open_status = FR_OK;
    for (unsigned reverse = 0; reverse < 2; reverse++) {
        const char *long_path = "0:/Long Directory/Mounted Disk.d64";
        const char *short_path = "0:/LONGDI~1/MOUNTE~1.D64";
        mt_sd_file_t *file, *other;
        assert(mt_sd_file_open(reverse ? short_path : long_path, "rb", &file).status == MT_SD_OK);
        const char *alias = reverse ? long_path : short_path;
        unsigned before = open_calls;
        assert(mt_sd_file_path_busy(alias, true));
        assert(!mt_sd_file_path_busy(alias, false));
        assert(mt_sd_file_open_flags(alias, FA_WRITE | FA_CREATE_ALWAYS, &other).status == MT_SD_FILE_BUSY);
        assert(open_calls == before);
        assert(mt_sd_file_close(file).status == MT_SD_OK);
    }
}

static void settings_store_u32(uint8_t *data, uint32_t value)
{
    data[0] = (uint8_t)value;
    data[1] = (uint8_t)(value >> 8U);
    data[2] = (uint8_t)(value >> 16U);
    data[3] = (uint8_t)(value >> 24U);
}

static uint32_t settings_crc32(const uint8_t *data, size_t size)
{
    uint32_t crc = UINT32_C(0xFFFFFFFF);
    size_t index;
    for (index = 0U; index < size; ++index) {
        unsigned bit;
        crc ^= data[index];
        for (bit = 0U; bit < 8U; ++bit)
            crc = (crc >> 1U) ^ (UINT32_C(0xEDB88320) & (0U - (crc & 1U)));
    }
    return ~crc;
}

static void test_settings_journal_migration(void)
{
    mt_supervisor_settings_t original;
    mt_supervisor_settings_t expected;
    mt_supervisor_settings_t loaded;
    uint8_t current_wire[MT_SETTINGS_WIRE_SIZE];
    uint8_t wire[MT_SETTINGS_WIRE_SIZE];
    uint32_t schema;
    size_t index;

    reset_fake();
    mt_supervisor_settings_defaults(&original);
    assert(mt_supervisor_settings_remember_core(&original, "c64", "pal"));
    assert(mt_supervisor_settings_remember_c64_input(&original, "c64", false, 1U));
    assert(mt_supervisor_settings_remember_c64_fast_roms(&original, "c64", true));
    assert(mt_supervisor_settings_remember_c64_cpu_turbo(&original, "c64", true));
    assert(mt_supervisor_settings_remember_drive8(&original, "c64", "Writable Demo.d64"));
    assert(mt_supervisor_settings_remember_cartridge(&original, "c64", "Fast Load.crt"));
    assert(mt_supervisor_settings_remember_borders(&original, "c64", true, 4U, 15U, 20U));
    assert(mt_supervisor_settings_remember_core(&original, "gbc", "color"));
    assert(mt_supervisor_settings_remember_cartridge(&original, "gbc", "Yars' Revenge.gbc"));
    assert(mt_supervisor_settings_remember_core(&original, "vectrex", "native"));
    assert(mt_supervisor_settings_remember_cartridge(&original, "vectrex",
        "Classics/Arcade Games/Star Castle.vec"));
    assert(mt_supervisor_settings_remember_borders(&original, "vectrex", true, 2U, 9U, 3U));
    assert(mt_supervisor_settings_remember_vectrex_video(&original, "vectrex", false, 3U, 0U));
    original.auto_boot = true;
    assert(mt_supervisor_settings_save(&original).status == MT_SETTINGS_OK);
    assert(target_size == MT_SETTINGS_WIRE_SIZE && !journal_exists);
    memcpy(current_wire, target_data, sizeof(current_wire));
    for (schema = 1U; schema <= 10U; ++schema) {
        const size_t wire_size = schema == 10U ? MT_SETTINGS_WIRE_SIZE : schema >= 8U ? 10950U : schema == 7U ? 5054U : schema == 6U ? 5038U : schema == 5U ? 4696U :
            (schema == 4U ? 4088U : (schema == 3U ? 4024U : 3960U));
        unsigned fault;
        memcpy(wire, current_wire, sizeof(wire));
        expected = original;
        if (schema < 8U) {
            uint32_t crc;
            expected.legacy_gamepad_pending = (1U << MT_GAMEPAD_SLOTS) - 1U;
            const size_t profile_size = schema >= 5U ? 290U : schema == 4U ? 252U : schema == 3U ? 248U : 244U;
            for (index = 0U; index < MT_SETTINGS_MAX_PROFILES; ++index) {
                memcpy(wire + 56U + index * profile_size,
                       current_wire + 56U + index * 290U, profile_size);
            }
            settings_store_u32(wire + 8U, schema);
            settings_store_u32(wire + 12U, (uint32_t)wire_size);
            crc = settings_crc32(wire + 24U, wire_size - 24U);
            settings_store_u32(wire + 16U, crc);
            settings_store_u32(wire + 20U, ~crc);
            for (index = 0U; index < expected.profile_count; ++index) {
                if (schema < 3U) {
                    expected.profiles[index].border_enabled = false;
                    expected.profiles[index].border_style = 0U;
                    expected.profiles[index].border_color = 7U;
                    expected.profiles[index].border_padding = 6U;
                }
                if (schema < 4U) {
                    expected.profiles[index].vectrex_overlay_enabled = true;
                    expected.profiles[index].vectrex_beam_gain = 1U;
                    expected.profiles[index].vectrex_overlay_opacity = 1U;
                }
                if (schema < 5U) mt_video_effects_defaults(&expected.profiles[index].video_effects);
            }
            expected.profiles[0].c64_fast_roms = schema != 1U;
        }
        settings_store_u32(wire + 8U, schema);
        settings_store_u32(wire + 12U, (uint32_t)wire_size);
        const uint32_t crc = settings_crc32(wire + 24U, wire_size - 24U);
        settings_store_u32(wire + 16U, crc);
        settings_store_u32(wire + 20U, ~crc);
        /* Real storage optional/exact readers must accept each on-card length
         * without writing anything when there is no outstanding journal. */
        reset_fake();
        memcpy(target_data, wire, wire_size);
        target_size = wire_size;
        assert(mt_supervisor_settings_load(&loaded).status == MT_SETTINGS_OK);
        assert(memcmp(&loaded, &expected, sizeof(loaded)) == 0);
        assert(write_calls == 0U && sync_calls == 0U && unlink_calls == 0U);
        for (fault = 0U; fault < 3U; ++fault) {
            mt_sd_result_t replacement;
            reset_fake();
            if (fault == 0U) write_failure_call = 4U; /* Target write interrupted. */
            if (fault == 1U) sync_failure_call = 2U; /* Target sync failed. */
            if (fault == 2U) unlink_status = FR_DISK_ERR; /* Journal still present. */
            replacement = mt_sd_storage_journal_replace(
                MT_SETTINGS_PATH, MT_SETTINGS_JOURNAL_PATH, wire, wire_size);
            assert(replacement.status != MT_SD_OK && journal_exists);
            write_failure_call = 0U;
            sync_failure_call = 0U;
            unlink_status = FR_OK;
            assert(mt_supervisor_settings_load(&loaded).status == MT_SETTINGS_OK);
            assert(!journal_exists && target_size == wire_size);
            assert(memcmp(target_data, wire, wire_size) == 0);
            assert(memcmp(&loaded, &expected, sizeof(loaded)) == 0);
            /* Saving a migrated file always writes the complete new format. */
            assert(mt_supervisor_settings_save(&loaded).status == MT_SETTINGS_OK);
            assert(target_size == MT_SETTINGS_WIRE_SIZE && target_data[8U] == 10U);
            assert(mt_supervisor_settings_load(&loaded).status == MT_SETTINGS_OK);
            assert(memcmp(&loaded, &expected, sizeof(loaded)) == 0);
        }
        reset_fake();
        write_failure_call = 4U;
        assert(mt_sd_storage_journal_replace(MT_SETTINGS_PATH, MT_SETTINGS_JOURNAL_PATH,
            wire, wire_size).status == MT_SD_WRITE_FAILED);
        write_failure_call = 0U;
        journal_data[24U + 100U] ^= 1U;
        assert(mt_supervisor_settings_load(&loaded).status == MT_SETTINGS_RECOVERY_FAILED);
        assert(loaded.profile_count == 0U && !loaded.auto_boot);
        assert(journal_exists && target_size == 0U);
    }
}

static int reject_export_in_callback(void *context,const char *name,size_t size,bool directory)
{
    (void)context;(void)name;(void)size;(void)directory;
    assert(mt_sd_storage_external_acquire().status==MT_SD_FILE_BUSY);
    assert(!mt_sd_storage_external_active() && backend_registered);
    uint64_t bytes = 123;
    assert(mt_sd_storage_capacity("0:/", &bytes).status == MT_SD_EXTERNAL_ACCESS && !bytes);
    assert(mt_sd_file_attributes("0:/file",1,1).status == MT_SD_EXTERNAL_ACCESS);
    return 0;
}
static void reject_export_in_progress(void *context)
{
    (void)context;
    assert(mt_sd_storage_external_acquire().status==MT_SD_FILE_BUSY);
    assert(!mt_sd_storage_external_active() && backend_registered);
}
static void test_external_storage_lease(void)
{
    reset_fake();mt_sd_file_t *file=NULL;
    assert(mt_sd_file_open("0:/open.bin","rb",&file).status==MT_SD_OK);
    assert(mt_sd_storage_external_acquire().status==MT_SD_FILE_BUSY && !mt_sd_storage_external_active());
    assert(mt_sd_file_close(file).status==MT_SD_OK);
    unmount_status=FR_DISK_ERR;
    assert(mt_sd_storage_external_acquire().status==MT_SD_UNMOUNT_FAILED && backend_registered);
    assert(!mt_sd_storage_external_active());unmount_status=FR_OK;
    assert(mt_sd_storage_external_acquire().status==MT_SD_OK && !backend_registered);
    assert(mt_sd_storage_external_active());
    assert(mt_sd_storage_external_acquire().status==MT_SD_EXTERNAL_ACCESS);
    const unsigned opened=open_calls, mounted=mount_calls;
    uint8_t data[32]={0};bool found=false;
    assert(mt_sd_storage_mount().status==MT_SD_EXTERNAL_ACCESS);
    uint64_t capacity = 123;
    assert(mt_sd_storage_capacity("0:/", &capacity).status==MT_SD_EXTERNAL_ACCESS && !capacity);
    assert(mt_sd_file_attributes("0:/file",1,1).status==MT_SD_EXTERNAL_ACCESS);
    assert(mt_sd_storage_read_file_exact("0:/data",data,sizeof(data)).status==MT_SD_EXTERNAL_ACCESS);
    assert(mt_sd_storage_read_file_optional_max("0:/data",data,sizeof(data),&found).status==MT_SD_EXTERNAL_ACCESS);
    assert(mt_sd_storage_journal_replace(JOURNAL_TARGET,JOURNAL_PATH,data,sizeof(data)).status==MT_SD_EXTERNAL_ACCESS);
    assert(mt_sd_storage_journal_recover(JOURNAL_TARGET,JOURNAL_PATH,data,sizeof(data)).status==MT_SD_EXTERNAL_ACCESS);
    assert(mt_sd_file_open("0:/data","wb",&file).status==MT_SD_EXTERNAL_ACCESS && file==NULL);
    assert(mt_sd_file_remove("0:/data").status==MT_SD_EXTERNAL_ACCESS);
    assert(mt_sd_file_rename("0:/data","0:/new").status==MT_SD_EXTERNAL_ACCESS);
    assert(mt_sd_storage_ensure_directory("0:/directory").status==MT_SD_EXTERNAL_ACCESS);
    assert(mt_sd_storage_list("0:/",reject_export_in_callback,NULL).status==MT_SD_EXTERNAL_ACCESS);
    assert(open_calls==opened && mount_calls==mounted && !backend_registered);
    mount_status=FR_DISK_ERR;
    assert(mt_sd_storage_external_release().status==MT_SD_MOUNT_FAILED && mt_sd_storage_external_active());
    assert(mt_sd_storage_mount().status==MT_SD_EXTERNAL_ACCESS);
    mount_status=FR_OK;
    assert(mt_sd_storage_external_release().status==MT_SD_OK && !mt_sd_storage_external_active() && backend_registered);
    assert(mt_sd_storage_external_release().status==MT_SD_INVALID_ARGUMENT);
    dir_entry_count=1U;dir_names[0]="item";dir_sizes[0]=1U;dir_attributes[0]=0U;
    assert(mt_sd_storage_list("0:/",reject_export_in_callback,NULL).status==MT_SD_OK);
    uint8_t source[1]={0x55U};fake_file_data=source;fake_file_size=1U;bool truncated=false;
    assert(mt_sd_storage_read_file_prefix("0:/prefix",data,sizeof(data),&truncated,
        reject_export_in_progress,NULL).status==MT_SD_OK);
    assert(data[0]==0x55U && !truncated && !mt_sd_storage_external_active());
}

static void test_volume_capacity(void)
{
    reset_fake();
    uint64_t bytes = 123;
    assert(mt_sd_storage_capacity("0:/", &bytes).status == MT_SD_OK);
    assert(bytes == UINT64_C(32) * 1024 * 1024 * 1024);
    assert(mt_sd_storage_capacity("0:/capacity-dir", &bytes).status == MT_SD_OK);
    assert(bytes == UINT64_C(32) * 1024 * 1024 * 1024);
    assert(mt_sd_storage_capacity("0:/file.prg", &bytes).status == MT_SD_DIR_OPEN_FAILED && !bytes);
    assert(mt_sd_storage_capacity("0:/new.prg", &bytes).status == MT_SD_OPEN_FAILED && !bytes);
    assert(mt_sd_storage_capacity("1:/", &bytes).status == MT_SD_INVALID_ARGUMENT && !bytes);
    assert(mt_sd_storage_capacity("0:/../escape", &bytes).status == MT_SD_INVALID_ARGUMENT && !bytes);
    assert(mt_sd_storage_capacity(NULL, &bytes).status == MT_SD_INVALID_ARGUMENT && !bytes);
    assert(mt_sd_storage_capacity("0:/", NULL).status == MT_SD_INVALID_ARGUMENT);
    assert(mt_sd_file_attributes("0:/file",0x23,0x23).status==MT_SD_OK);
    assert(attribute_calls && last_attributes==0x23 && last_attribute_mask==0x23);
    mt_sd_file_t *file=NULL;
    assert(mt_sd_file_open("0:/file","r",&file).status==MT_SD_OK);
    assert(mt_sd_file_attributes("0:/file",0,1).status==MT_SD_FILE_BUSY);
    assert(mt_sd_file_close(file).status==MT_SD_OK);
    assert(mt_sd_file_attributes("0:/file",0,0x80).status==MT_SD_INVALID_ARGUMENT);
    assert(mt_sd_file_attributes("1:/file",0,1).status==MT_SD_INVALID_ARGUMENT);
    write_status=FR_WRITE_PROTECTED;
    assert(mt_sd_file_attributes("0:/file",0,1).status==MT_SD_WRITE_FAILED);
    write_status=FR_OK;
    assert(mt_sd_storage_unmount().status == MT_SD_OK);
    mount_status = FR_DISK_ERR;
    assert(mt_sd_storage_capacity("0:/", &bytes).status == MT_SD_MOUNT_FAILED && !bytes);
    mount_status = FR_OK;
}
#if MT_SD_SYNC_PROFILE
static uint64_t write_profile_clock(void *ctx)
{
    uint64_t *clock=ctx;
    *clock+=UINT64_C(1)<<32;
    return *clock;
}

static void assert_sync_detail(const mt_sd_sync_detail_t *detail,uint64_t count)
{
    const uint64_t step=UINT64_C(1)<<32;
    const uint64_t sectors[MT_SD_SYNC_IO_COUNT] = {
        [MT_SD_SYNC_DISK_READ]=2, [MT_SD_SYNC_DIR_WRITE]=1, [MT_SD_SYNC_OTHER_WRITE]=3
    };
    for (unsigned i=0;i<MT_SD_SYNC_IO_COUNT;++i) {
        const mt_sd_sync_io_t *io=&detail->io[i];
        const bool waited=i==MT_SD_SYNC_DIR_WRITE || i==MT_SD_SYNC_DISK_READ;
        const bool command=i!=MT_SD_SYNC_CTRL_SYNC;
        assert(io->calls==count && io->sectors==count*sectors[i]);
        assert(io->ticks==count*(1U + (command ? 2U : 0U) + (waited ? 2U : 0U))*step);
        assert(io->wait_calls==(waited ? count : 0));
        assert(io->wait_ticks==io->wait_calls*step);
        assert(io->cmd_calls==(command ? count : 0));
        assert(io->cmd_ticks==io->cmd_calls*step);
    }
}

static uint64_t deep_ticks;
static uint64_t deep_clock(void) {return ++deep_ticks;}
static void test_deep_trace(void)
{
    mt_sd_trace_start(deep_clock);
    mt_sd_trace_operation_start(2,42,1,deep_ticks);
    mt_sd_trace_scope(MT_TRACE_APPEND);
    multitini_sd_profile_event(MT_SD_BSP_OTHER_WRITE,1,2);
    multitini_sd_profile_event(MT_SD_BSP_CARD_STATUS,1,0);
    multitini_sd_profile_event(MT_SD_BSP_COMMAND_WAIT,1,0);
    deep_ticks+=30U;
    multitini_sd_profile_event(MT_SD_BSP_COMMAND_WAIT,0,0);
    multitini_sd_profile_event(MT_SD_BSP_CARD_STATUS,0,0);
    multitini_sd_profile_event(MT_SD_BSP_OTHER_WRITE,0,2);
    mt_sd_trace_scope(MT_TRACE_SCOPE_COUNT);
    mt_sd_trace_operation_metric(MT_TRACE_PAYLOAD_CRC,7,512);
    mt_sd_trace_operation_end(false,60);
    mt_sd_trace_operation_start(3,19,1,deep_ticks);
    mt_sd_trace_operation_end(false,4);
    mt_sd_trace_operation_start(3,20,64,deep_ticks);
    mt_sd_trace_scope(MT_TRACE_HEADER);
    multitini_sd_profile_event(MT_SD_BSP_CTRL_SYNC,1,0);
    multitini_sd_profile_event(MT_SD_BSP_CTRL_SYNC,0,0);
    mt_sd_trace_operation_end(true,80);
    mt_sd_trace_stop();
    const mt_sd_trace_t *r=mt_sd_trace_report();
    const uint64_t stopped=deep_ticks;
    multitini_sd_profile_event(MT_SD_BSP_DIR_WRITE,1,1);
    assert(deep_ticks==stopped && r->valid && r->timer_pair_min==1);
    assert(r->scope[MT_TRACE_APPEND][MT_SD_BSP_OTHER_WRITE].ticks==35 && r->scope[MT_TRACE_APPEND][MT_SD_BSP_OTHER_WRITE].bytes==1024);
    assert(r->scope[MT_TRACE_APPEND][MT_SD_BSP_CARD_STATUS].ticks==33 && r->scope[MT_TRACE_APPEND][MT_SD_BSP_COMMAND_WAIT].ticks==31);
    assert(r->scope[MT_TRACE_HEADER][MT_SD_BSP_CTRL_SYNC].calls==1);
    assert(r->worst_append.drive==2 && r->worst_append.lba==42 && r->worst_append.events[MT_TRACE_PAYLOAD_CRC].ticks==7);
    assert(r->worst_append.events[MT_SD_BSP_CARD_STATUS].calls==1 && r->worst_checkpoint.sectors==64);
    assert(r->worst_checkpoint.events[MT_SD_BSP_CTRL_SYNC].ticks==1 && r->worst_checkpoint.events[MT_TRACE_PAYLOAD_CRC].calls==0);
    mt_sd_trace_start(deep_clock);assert(mt_sd_trace_report()->worst_append.ticks==0);mt_sd_trace_stop();
}
static void test_sync_detail(void)
{
    test_deep_trace();
    reset_fake();
    mt_sd_write_profile_t p={0};
    uint64_t timer=0;
    uint8_t data[16]={0};
    mt_sd_file_t *handle=NULL;
    emit_sync_events=true;
    mt_sd_storage_write_profile(&p,write_profile_clock,&timer);
    /* The BSP also reports ordinary writes outside f_sync. They must not
     * sample the timer or be charged to any selected filesystem sync. */
    multitini_sd_profile_event(MT_SD_BSP_OTHER_WRITE,1,5);
    multitini_sd_profile_event(MT_SD_BSP_OTHER_WRITE,0,5);
    assert(timer==0);
    assert(mt_sd_storage_journal_replace(JOURNAL_TARGET,JOURNAL_PATH,data,sizeof data).status==MT_SD_OK);
    assert_sync_detail(&p.temp_detail,1);
    assert_sync_detail(&p.journal_detail,1);
    assert_sync_detail(&p.image_detail,0);
    assert(mt_sd_file_open(JOURNAL_TARGET,"r+b",&handle).status==MT_SD_OK);
    assert(mt_sd_file_sync(handle).status==MT_SD_OK);
    assert_sync_detail(&p.image_detail,1);
    sync_status=FR_DISK_ERR;
    assert(mt_sd_file_write_journal(handle,data,sizeof data).status==MT_SD_SYNC_FAILED);
    assert(p.journal_sync.calls==2);
    assert_sync_detail(&p.journal_detail,2);
    const uint64_t step=UINT64_C(1)<<32;
    assert(p.temp_sync.ticks==19U*step && p.image_sync.ticks==19U*step && p.journal_sync.ticks==38U*step);
    mt_sd_storage_write_profile(NULL,NULL,NULL);
    const uint64_t stopped=timer;
    sync_status=FR_OK;
    assert(mt_sd_file_sync(handle).status==MT_SD_OK);
    assert(mt_sd_file_close(handle).status==MT_SD_OK);
    assert(timer==stopped);
    assert_sync_detail(&p.image_detail,1);
    emit_sync_events=false;
}

#endif

static void test_journal_data_overwrite(void)
{
    reset_fake();
    mt_sd_file_t *file;
#if MT_SD_SYNC_PROFILE
    mt_sd_write_profile_t p={0};
    uint64_t clock=0;
    mt_sd_storage_write_profile(&p,write_profile_clock,&clock);
#endif
    uint8_t record[1024];
    memset(record,0xa5,sizeof record);
    journal_exists=true;
    journal_size=4096;
    assert(mt_sd_file_open(JOURNAL_PATH,"r+b",&file).status==MT_SD_OK);
    assert(mt_sd_file_overwrite_journal_data(file,4096,3072,record,sizeof record).status==MT_SD_INVALID_ARGUMENT);
    mt_sd_file_mark_journal(file);
    assert(mt_sd_file_overwrite_journal_data(file,4097,3072,record,sizeof record).status==MT_SD_SIZE_MISMATCH);
    assert(mt_sd_file_overwrite_journal_data(file,4096,4096,record,sizeof record).status==MT_SD_INVALID_ARGUMENT);
    assert(mt_sd_file_overwrite_journal_data(file,4096,1,record,sizeof record).status==MT_SD_INVALID_ARGUMENT);
    assert(mt_sd_file_overwrite_journal_data(file,4096,0,record,17).status==MT_SD_INVALID_ARGUMENT);
    assert(write_calls==0 && sync_calls==0 && data_sync_calls==0);
    assert(mt_sd_file_overwrite_journal_data(file,4096,3072,record,sizeof record).status==MT_SD_OK);
    assert(journal_size==4096 && !memcmp(journal_data+3072,record,sizeof record));
    assert(data_sync_calls==1 && sync_calls==0);
#if MT_SD_SYNC_PROFILE
    assert(p.journal_write.calls==1 && p.journal_sync.calls==1);
    assert(p.journal_detail.io[MT_SD_SYNC_CTRL_SYNC].calls==1 && p.journal_detail.io[MT_SD_SYNC_DIR_WRITE].calls==0);
#endif
    short_write=true;
    assert(mt_sd_file_overwrite_journal_data(file,4096,2048,record,sizeof record).status==MT_SD_WRITE_FAILED);
    assert(data_sync_calls==1);
    short_write=false;
    sync_status=FR_DISK_ERR;
    assert(mt_sd_file_overwrite_journal_data(file,4096,2048,record,sizeof record).status==MT_SD_SYNC_FAILED);
    assert(data_sync_calls==2 && sync_calls==0);
#if MT_SD_SYNC_PROFILE
    assert(p.journal_sync.calls==2);
    mt_sd_storage_write_profile(NULL,NULL,NULL);
#endif
    sync_status=FR_OK;
    assert(mt_sd_file_close_retryable(file).status==MT_SD_OK && sync_calls==1);
    assert(mt_sd_file_open(JOURNAL_PATH,"rb",&file).status==MT_SD_OK);
    mt_sd_file_mark_journal(file);
    assert(mt_sd_file_overwrite_journal_data(file,4096,2048,record,sizeof record).status==MT_SD_INVALID_ARGUMENT);
    assert(mt_sd_file_close(file).status==MT_SD_OK);
#ifdef MT_TEST_SD_IDENTITY
    /* FatFs presents DataLength for an exFAT stream even when its
     * ValidDataLength is shorter. A partial allocation is ineligible. */
    fake_fs->fs_type=FS_EXFAT;
    short_valid_length=true;
    assert(mt_sd_file_open(JOURNAL_PATH,"r+b",&file).status==MT_SD_OK);
    mt_sd_file_mark_journal(file);
    assert(mt_sd_file_overwrite_journal_data(file,4096,2048,record,sizeof record).status==MT_SD_SIZE_MISMATCH);
    assert(data_sync_calls==2);
    assert(mt_sd_file_close(file).status==MT_SD_OK);
    short_valid_length=false;
#endif
}
#if MT_SD_SYNC_PROFILE
static void test_write_profile(void)
{
    reset_fake();
    mt_sd_write_profile_t p={0};
    uint64_t timer=0;
    uint8_t data[32]={0},readback[sizeof(data)];
    mt_sd_file_t *handle=NULL;
    bool found=false;
    mt_sd_storage_write_profile(&p,write_profile_clock,&timer);
    assert(mt_sd_storage_journal_replace(JOURNAL_TARGET,JOURNAL_PATH,data,sizeof(data)).status==MT_SD_OK);
    assert(mt_sd_storage_read_file_optional_exact(JOURNAL_TARGET,readback,sizeof(data),&found).status==MT_SD_OK && found);
    assert(mt_sd_file_open(JOURNAL_TARGET,"r+b",&handle).status==MT_SD_OK);
    assert(mt_sd_file_write(handle,data,sizeof(data)).status==MT_SD_OK);
    assert(mt_sd_file_close(handle).status==MT_SD_OK);
    assert(mt_sd_file_remove(JOURNAL_TARGET).status==MT_SD_OK);
    const mt_sd_profile_sample_t samples[]={p.temp_write,p.temp_sync,p.journal_write,p.journal_sync,
        p.temp_unlink,p.journal_read,p.image_write,p.image_sync,p.journal_unlink};
    for(unsigned i=0;i<sizeof(samples)/sizeof(samples[0]);++i)
        assert(samples[i].calls==1 && samples[i].ticks==(UINT64_C(1)<<32));
    assert(timer==(UINT64_C(18)<<32));
    sync_status=FR_DISK_ERR;
    assert(mt_sd_storage_journal_replace(JOURNAL_TARGET,JOURNAL_PATH,data,sizeof(data)).status==MT_SD_SYNC_FAILED);
    assert(p.temp_write.calls==2 && p.temp_sync.calls==2 && p.journal_write.calls==1 && p.temp_unlink.calls==1);
    sync_status=FR_OK;
    open_failure_call=open_calls+1U;
    assert(mt_sd_storage_journal_replace(JOURNAL_TARGET,JOURNAL_PATH,data,sizeof(data)).status==MT_SD_OPEN_FAILED);
    assert(p.temp_write.calls==3 && p.temp_sync.calls==2);
    open_failure_call=open_calls+2U;
    assert(mt_sd_storage_journal_replace(JOURNAL_TARGET,JOURNAL_PATH,data,sizeof(data)).status==MT_SD_OPEN_FAILED);
    assert(p.temp_write.calls==4 && p.journal_write.calls==2 && p.journal_sync.calls==1);
    assert(mt_sd_file_open(JOURNAL_PATH,"rb",&handle).status==MT_SD_OK);
    const unsigned before_unlink=unlink_calls;
    assert(mt_sd_file_remove(JOURNAL_PATH).status==MT_SD_FILE_BUSY);
    assert(p.journal_unlink.calls==2 && unlink_calls==before_unlink);
    assert(mt_sd_file_close(handle).status==MT_SD_OK);
    mt_sd_storage_write_profile(NULL,NULL,NULL);
    const uint64_t stopped=timer;
    sync_status=FR_OK;
    assert(mt_sd_storage_journal_replace(JOURNAL_TARGET,JOURNAL_PATH,data,sizeof(data)).status==MT_SD_OK);
    assert(timer==stopped && p.temp_write.calls==4);
    memset(&p,0,sizeof p);
    assert(mt_sd_file_open(JOURNAL_TARGET,"rb+",&handle).status==MT_SD_OK);
    mt_sd_storage_write_profile(&p,write_profile_clock,&timer);
    assert(mt_sd_file_write_journal(handle,data,sizeof data).status==MT_SD_OK);
    assert(p.journal_write.calls==1 && p.journal_sync.calls==1);
    assert(p.image_write.calls==0 && p.image_sync.calls==0);
    assert(mt_sd_file_write_buffered(handle,data,sizeof data).status==MT_SD_OK);
    assert(p.image_write.calls==1 && p.image_sync.calls==0);
    assert(mt_sd_file_sync(handle).status==MT_SD_OK && p.image_sync.calls==1);
    mt_sd_storage_write_profile(NULL,NULL,NULL);
    assert(mt_sd_file_close_retryable(handle).status==MT_SD_OK);
}
#endif
#ifdef MT_TEST_SD_IDENTITY
static void identity(uint8_t out[24])
{
    mt_sd_file_t *file;
    assert(mt_sd_file_open(JOURNAL_TARGET,"rb+",&file).status==MT_SD_OK);
    assert(mt_sd_file_identity(file,out));
    assert(mt_sd_file_close(file).status==MT_SD_OK);
}
static void test_image_identity(void)
{
    for(unsigned format=3;format<=FS_EXFAT;++format) {
        reset_fake();
        fake_fs_type=format;
        uint8_t first[24], current[24];
        cid=1; first_cluster=2; created=0; modified=0;
        identity(first);
        ++modified; identity(current); assert(!memcmp(current,first,24));
        ++created; identity(current); assert(memcmp(current,first,24));
        --created; ++first_cluster; identity(current); assert(memcmp(current,first,24));
        --first_cluster; ++cid; identity(current); assert(memcmp(current,first,24));
        assert(mt_sd_storage_unmount().status==MT_SD_OK);
    }
}
#endif
int main(void)
{
#ifdef MT_TEST_SD_IDENTITY
    test_image_identity();
#endif
#if MT_SD_SYNC_PROFILE
    test_write_profile();
    test_sync_detail();
#endif
    test_journal_data_overwrite();
    test_unmount_lifecycle();
    test_capture_file_creation();
    test_volume_capacity();
    static const uint8_t data[] = {1U, 2U, 3U, 4U, 5U, 6U};
    uint8_t destination[sizeof(data)] = {0U};
    mt_sd_result_t result;
    list_context_t list = {0};

    reset_fake();
    result = mt_sd_storage_mount();
    assert(result.status == MT_SD_OK);
    assert(mt_sd_storage_mount().status == MT_SD_OK);
    assert(mount_calls == 1U);
    assert(mt_sd_storage_unmount().status == MT_SD_OK);
    assert(mt_sd_storage_unmount().status == MT_SD_OK);
    assert(unmount_calls == 1U);

    reset_fake();
    fake_file_data = data;
    fake_file_size = sizeof(data);
    result = mt_sd_storage_read_file_exact(
        "0:/multitini/cores/c64/roms/basic.bin", destination,
        sizeof(destination));
    assert(result.status == MT_SD_OK);
    assert(result.size == sizeof(data));
    assert(memcmp(destination, data, sizeof(data)) == 0);
    assert(mount_calls == 1U && open_calls == 1U && read_calls == 1U &&
           close_calls == 1U);

    fake_file_size = sizeof(data) - 1U;
    result = mt_sd_storage_read_file_exact(
        "0:/multitini/cores/c64/roms/basic.bin", destination,
        sizeof(destination));
    assert(result.status == MT_SD_SIZE_MISMATCH);
    assert(result.size == sizeof(data) - 1U);
    assert(read_calls == 1U && close_calls == 2U);

    fake_file_size = sizeof(data);
    result = mt_sd_storage_read_file_max(
        "0:/multitini/cores/c64/media/disk.d64", destination,
        sizeof(destination) - 1U);
    assert(result.status == MT_SD_TOO_LARGE);
    assert(result.size == sizeof(data));

    short_read = true;
    result = mt_sd_storage_read_file_max(
        "0:/multitini/cores/c64/media/disk.d64", destination,
        sizeof(destination));
    assert(result.status == MT_SD_READ_FAILED);
    assert(result.size == sizeof(data) - 1U);
    short_read = false;

    close_status = FR_DISK_ERR;
    result = mt_sd_storage_read_file_max(
        "0:/multitini/cores/c64/media/disk.d64", destination,
        sizeof(destination));
    assert(result.status == MT_SD_CLOSE_FAILED);
    assert(result.backend_status == (unsigned)FR_DISK_ERR);
    close_status = FR_OK;

    assert(mt_sd_storage_read_file_max(NULL, destination,
                                       sizeof(destination)).status ==
           MT_SD_INVALID_ARGUMENT);
    assert(mt_sd_storage_read_file_exact("0:/x", NULL, 1U).status ==
           MT_SD_INVALID_ARGUMENT);

    open_status = FR_NO_FILE;
    {
        bool found = true;
        result = mt_sd_storage_read_file_optional_exact(
            "0:/multitini/cores/gbc/media/demo.gbc.sav",
            destination, sizeof(destination), &found);
        assert(result.status == MT_SD_OK && !found && result.size == 0U);
    }
    open_status = FR_OK;
    {
        bool found = false;
        fake_file_data = data;
        fake_file_size = sizeof(data);
        result = mt_sd_storage_read_file_optional_exact(
            "0:/multitini/cores/gbc/media/demo.gbc.sav",
            destination, sizeof(destination), &found);
        assert(result.status == MT_SD_OK && found);
        assert(memcmp(destination, data, sizeof(data)) == 0);
    }

    {
        bool found = true;
        open_status = FR_NO_FILE;
        result = mt_sd_storage_read_file_optional_max("0:/art.ovr", destination,
            sizeof(destination), &found);
        assert(result.status == MT_SD_OK && !found && result.size == 0U);
        open_status = FR_DISK_ERR;
        result = mt_sd_storage_read_file_optional_max("0:/art.ovr", destination,
            sizeof(destination), &found);
        assert(result.status == MT_SD_OPEN_FAILED && !found);
        open_status = FR_OK;
        fake_file_size = sizeof(data) - 2U;
        result = mt_sd_storage_read_file_optional_max("0:/art.ovr", destination,
            sizeof(destination), &found);
        assert(result.status == MT_SD_OK && found && result.size == sizeof(data) - 2U);
        assert(memcmp(destination, data, result.size) == 0);
        fake_file_size = sizeof(data) + 1U;
        result = mt_sd_storage_read_file_optional_max("0:/art.ovr", destination,
            sizeof(destination), &found);
        assert(result.status == MT_SD_TOO_LARGE && !found);
        assert(mt_sd_storage_read_file_optional_max("0:/art.ovr", destination,
            sizeof(destination), NULL).status == MT_SD_INVALID_ARGUMENT);
        fake_file_size = sizeof(data);
    }

    dir_names[0] = "disk.d64";
    dir_names[1] = "subdir";
    dir_sizes[0] = 174848U;
    dir_sizes[1] = 0U;
    dir_attributes[0] = 0U;
    dir_attributes[1] = AM_DIR;
    dir_entry_count = 2U;
    result = mt_sd_storage_list("0:/multitini/cores/c64/media",
                                collect_entry, &list);
    assert(result.status == MT_SD_OK);
    assert(result.size == 2U);
    assert(list.count == 2U);
    assert(list.total_size == 174848U);
    assert(list.saw_directory);
    assert(dir_close_calls == 1U);

    memset(&list, 0, sizeof(list));
    list.stop_after = 1U;
    result = mt_sd_storage_list("0:/multitini/cores/c64/media",
                                collect_entry, &list);
    assert(result.status == MT_SD_OK);
    assert(result.size == 1U);
    assert(dir_close_calls == 2U);
    dir_names[0]="wide.hdv";dir_sizes[0]=UINT64_C(5)*1024U*1024U*1024U;
    dir_names[2]="small.po";dir_sizes[2]=512U;dir_attributes[2]=0U;dir_entry_count=3U;
    unsigned large_entries=0U;
    result=mt_sd_storage_list("0:/multitini/cores/apple-iigs/media",collect_large_entry,&large_entries);
    assert(result.status==MT_SD_OK && result.size==3U && large_entries==3U && dir_close_calls==3U);

    assert(strcmp(mt_sd_status_name(MT_SD_MOUNT_FAILED), "mount failed") ==
           0);

    reset_fake();
    result = mt_sd_storage_journal_replace(JOURNAL_TARGET, JOURNAL_PATH,
                                           data, sizeof(data));
    assert(result.status == MT_SD_OK && result.size == sizeof(data));
    assert(target_exists && !journal_exists);
    assert(target_size == sizeof(data));
    assert(memcmp(target_data, data, sizeof(data)) == 0);
    assert(write_calls == 4U && sync_calls == 2U && unlink_calls == 1U);

    /* Once the complete journal is synced, any interrupted primary write can
     * be replayed without rename or shared-cluster ambiguity. */
    reset_fake();
    write_failure_call = 4U;
    result = mt_sd_storage_journal_replace(JOURNAL_TARGET, JOURNAL_PATH,
                                           data, sizeof(data));
    assert(result.status == MT_SD_WRITE_FAILED);
    assert(journal_exists && target_exists && target_size == 0U);
    write_failure_call = 0U;
    result = mt_sd_storage_journal_recover(JOURNAL_TARGET, JOURNAL_PATH,
                                           destination,
                                           sizeof(destination));
    assert(result.status == MT_SD_OK && result.size == sizeof(data));
    assert(target_exists && !journal_exists);
    assert(memcmp(target_data, data, sizeof(data)) == 0);

    reset_fake();
    sync_failure_call = 1U;
    result = mt_sd_storage_journal_replace(JOURNAL_TARGET, JOURNAL_PATH,
                                           data, sizeof(data));
    assert(result.status == MT_SD_SYNC_FAILED);
    assert(journal_exists && target_size == 1U && target_data[0] == 0xA5U);

    reset_fake();
    sync_failure_call = 2U;
    result = mt_sd_storage_journal_replace(JOURNAL_TARGET, JOURNAL_PATH,
                                           data, sizeof(data));
    assert(result.status == MT_SD_SYNC_FAILED && journal_exists);
    sync_failure_call = 0U;
    result = mt_sd_storage_journal_recover(JOURNAL_TARGET, JOURNAL_PATH,
                                           destination,
                                           sizeof(destination));
    assert(result.status == MT_SD_OK && !journal_exists);
    assert(memcmp(target_data, data, sizeof(data)) == 0);

    reset_fake();
    write_failure_call = 4U;
    result = mt_sd_storage_journal_replace(JOURNAL_TARGET, JOURNAL_PATH,
                                           data, sizeof(data));
    assert(result.status == MT_SD_WRITE_FAILED && journal_exists);
    journal_data[24U] ^= 0x80U;
    write_failure_call = 0U;
    result = mt_sd_storage_journal_recover(JOURNAL_TARGET, JOURNAL_PATH,
                                           destination,
                                           sizeof(destination));
    assert(result.status == MT_SD_JOURNAL_INVALID);
    assert(journal_exists && target_size == 0U);

    reset_fake();
    unlink_status = FR_DISK_ERR;
    result = mt_sd_storage_journal_replace(JOURNAL_TARGET, JOURNAL_PATH,
                                           data, sizeof(data));
    assert(result.status == MT_SD_UNLINK_FAILED);
    assert(journal_exists && target_size == sizeof(data));
    unlink_status = FR_OK;
    result = mt_sd_storage_journal_recover(JOURNAL_TARGET, JOURNAL_PATH,
                                           destination,
                                           sizeof(destination));
    assert(result.status == MT_SD_OK && !journal_exists);

    reset_fake();
    result = mt_sd_storage_journal_recover(JOURNAL_TARGET, JOURNAL_PATH,
                                           destination,
                                           sizeof(destination));
    assert(result.status == MT_SD_OK && result.size == 0U);
    assert(target_size == 1U && target_data[0] == 0xA5U);

    assert(mt_sd_storage_journal_replace(JOURNAL_TARGET,
                                         "0:/MULTITINI/CORES/C64/MEDIA/WRITEBACK.D64",
                                         data, sizeof(data)).status ==
           MT_SD_INVALID_ARGUMENT);
    assert(mt_sd_storage_journal_recover(JOURNAL_TARGET, JOURNAL_TARGET,
                                         destination,
                                         sizeof(destination)).status ==
           MT_SD_INVALID_ARGUMENT);
    assert(strcmp(mt_sd_status_name(MT_SD_JOURNAL_INVALID),
                  "journal invalid") == 0);
    assert(strcmp(mt_sd_status_name((mt_sd_status_t)99), "unknown") == 0);
    test_prefix_reads();
    test_managed_files();
    test_settings_journal_migration();
    test_external_storage_lease();
    test_uci_storage();
    test_fat_path_identity();
    return 0;
}
