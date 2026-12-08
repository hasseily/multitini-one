/* SPDX-License-Identifier: GPL-3.0-only */
#include "sd_storage.h"
#if MT_SD_SYNC_PROFILE
#include "sd_bsp_profile.h"
#endif

#include <limits.h>
#include <string.h>

#include "ff.h"

#define MT_SD_VOLUME "0:/"
#define MT_SD_JOURNAL_HEADER_SIZE 24U
#define MT_SD_JOURNAL_TRAILER_SIZE 16U

static const uint8_t journal_magic[8] = {
    'M', 'T', 'J', 'R', 'N', '0', '0', '1'
};
static const uint8_t journal_end_magic[8] = {
    'M', 'T', 'E', 'N', 'D', '0', '0', '1'
};

static FATFS sd_file_system;
static bool sd_mounted;
static bool sd_external_owned;
static unsigned sd_callback_depth;

#if MT_SD_SYNC_PROFILE
/* One active scope per synchronous operation. Disk I/O contains controller
 * events and is itself nested in FatFs. Keep a clock per event. */
static mt_sd_trace_t trace;
static mt_sd_trace_operation_t current_operation;
static uint64_t (*trace_clock)(void);
static uint64_t trace_epoch,trace_start[MT_TRACE_EVENT_COUNT];
static bool trace_open[MT_TRACE_EVENT_COUNT],tracing_operation;
static mt_sd_trace_scope_t trace_scope=MT_TRACE_SCOPE_COUNT;

void mt_sd_trace_stop(void)
{
    trace_scope=MT_TRACE_SCOPE_COUNT;
    tracing_operation=false;
    trace_clock=NULL;
}
void mt_sd_trace_start(uint64_t (*clock)(void))
{
    mt_sd_trace_stop();
    memset(&trace,0,sizeof(trace));
    memset(trace_open,0,sizeof(trace_open));
    trace_clock=clock;
    trace.valid=true;
    trace.timer_pair_min=UINT64_MAX;
    for(unsigned i=0;i<16;++i) {
        const uint64_t start=clock();
        const uint64_t ticks=clock()-start;
        if(ticks<trace.timer_pair_min)trace.timer_pair_min=ticks;
    }
    trace_epoch=clock();
}
const mt_sd_trace_t *mt_sd_trace_report(void) { return &trace; }
void mt_sd_trace_scope(mt_sd_trace_scope_t scope) { trace_scope=scope; }
void mt_sd_trace_operation_start(unsigned drive,uint32_t lba,unsigned sectors,uint64_t start)
{
    if(!trace_clock)return;
    memset(&current_operation,0,sizeof(current_operation));
    current_operation.lba=lba;
    current_operation.drive=drive;
    current_operation.sectors=sectors;
    current_operation.start_offset=start-trace_epoch;
    tracing_operation=true;
}
void mt_sd_trace_operation_end(bool checkpoint,uint64_t ticks)
{
    if(!tracing_operation)return;
    mt_sd_trace_operation_t *worst=checkpoint ? &trace.worst_checkpoint:&trace.worst_append;
    if(ticks>worst->ticks) {
        current_operation.ticks=ticks;
        *worst=current_operation;
    }
    tracing_operation=false;
}
static void trace_record(mt_sd_trace_metric_t *m,uint64_t ticks,uint64_t bytes)
{
    if(ticks>UINT64_MAX-m->ticks || m->calls==UINT64_MAX || bytes>UINT64_MAX-m->bytes) {
        trace.valid=false;
        return;
    }
    m->ticks+=ticks;
    m->bytes+=bytes;
    ++m->calls;
    if(ticks>m->max_ticks)m->max_ticks=ticks;
}
void mt_sd_trace_operation_metric(unsigned event,uint64_t ticks,size_t bytes)
{
    if(tracing_operation && event<MT_TRACE_EVENT_COUNT)
        trace_record(&current_operation.events[event],ticks,bytes);
}
static void trace_event(unsigned event,bool begin,uint64_t bytes)
{
    if(trace_scope>=MT_TRACE_SCOPE_COUNT || !trace_clock || event>=MT_TRACE_EVENT_COUNT)return;
    if(trace_open[event]==begin) { trace.valid=false; return; }
    trace_open[event]=begin;
    const uint64_t now=trace_clock();
    if(begin) { trace_start[event]=now; return; }
    const uint64_t ticks=now-trace_start[event];
    trace_record(&trace.scope[trace_scope][event],ticks,bytes);
    if(tracing_operation)trace_record(&current_operation.events[event],ticks,bytes);
}
#define MT_TRACE_EVENT(event,begin,bytes) trace_event(event,begin,bytes)
static mt_sd_write_profile_t *write_profile;
static uint64_t (*profile_clock)(void *);
static void *profile_context;

/* FatFs and the polled SD controller execute on the same cooperative owner.
 * A disk operation can contain consecutive command and transfer polls. */
static mt_sd_sync_detail_t *active_sync;
static mt_sd_sync_io_t *active_io;
static uint64_t io_start, wait_start;
static unsigned io_event, wait_event;

void mt_sd_storage_write_profile(mt_sd_write_profile_t *samples,
                                 uint64_t (*timer)(void *), void *context)
{
    write_profile = timer != NULL ? samples : NULL;
    profile_clock = timer;
    profile_context = context;
}

static uint64_t profile_begin(void)
{
    return write_profile != NULL ? profile_clock(profile_context) : 0U;
}

static void profile_elapsed(mt_sd_profile_sample_t *sample, uint64_t start)
{
    sample->ticks += profile_clock(profile_context) - start;
    ++sample->calls;
}

void multitini_sd_profile_event(unsigned event, unsigned begin, unsigned sectors)
{
    if(event<MT_SD_BSP_EVENT_COUNT)
        trace_event(event,begin!=0,(uint64_t)sectors*512U);
    if (active_sync == NULL) return;
    if (event == MT_SD_BSP_READ_WAIT || event == MT_SD_BSP_WRITE_WAIT || event == MT_SD_BSP_COMMAND_WAIT) {
        if (!active_io || io_event == MT_SD_BSP_CTRL_SYNC) return;
        if (event == MT_SD_BSP_READ_WAIT && io_event != MT_SD_BSP_DISK_READ) return;
        if (event == MT_SD_BSP_WRITE_WAIT && io_event == MT_SD_BSP_DISK_READ) return;
        if (begin) {
            wait_event = event;
            wait_start = profile_begin();
        } else if (wait_event == event) {
            const uint64_t duration = profile_begin() - wait_start;
            if (event == MT_SD_BSP_COMMAND_WAIT) {
                active_io->cmd_ticks += duration;
                ++active_io->cmd_calls;
            } else {
                active_io->wait_ticks += duration;
                ++active_io->wait_calls;
            }
            wait_event = MT_SD_BSP_EVENT_COUNT;
        }
        return;
    }

    static const unsigned kind[] = {
        [MT_SD_BSP_DISK_READ] = MT_SD_SYNC_DISK_READ,
        [MT_SD_BSP_DIR_WRITE] = MT_SD_SYNC_DIR_WRITE,
        [MT_SD_BSP_OTHER_WRITE] = MT_SD_SYNC_OTHER_WRITE,
        [MT_SD_BSP_CTRL_SYNC] = MT_SD_SYNC_CTRL_SYNC
    };
    if (event >= sizeof kind / sizeof kind[0]) return;
    if (begin) {
        active_io = &active_sync->io[kind[event]];
        io_event = event;
        wait_event = MT_SD_BSP_EVENT_COUNT;
        io_start = profile_begin();
    } else if (active_io && io_event == event) {
        active_io->ticks += profile_begin() - io_start;
        ++active_io->calls;
        active_io->sectors += sectors;
        active_io = NULL;
    }
}

#endif

/* Patched CPU0 FatFs exports this alongside f_sync. Older BSPs retain the
 * full filesystem sync for every write. */
#if defined(__ELF__) && (defined(__GNUC__) || defined(__clang__))
extern FRESULT mt_fatfs_sync_data(FIL *file) __attribute__((weak));
static FRESULT journal_data_sync(FIL *file)
{
    return mt_fatfs_sync_data != NULL ? mt_fatfs_sync_data(file) : f_sync(file);
}
#else
extern FRESULT mt_fatfs_sync_data(FIL *file);
#define journal_data_sync mt_fatfs_sync_data
#endif

#if MT_SD_SYNC_PROFILE
enum sync_target { SYNC_TEMP, SYNC_JOURNAL, SYNC_IMAGE, SYNC_UNMEASURED };

static FRESULT profiled_sync(FRESULT (*sync)(FIL *), FIL *file, enum sync_target target)
{
    if (write_profile == NULL || target == SYNC_UNMEASURED) return sync(file);
    mt_sd_profile_sample_t *sample;
    switch (target) {
    case SYNC_TEMP:
        active_sync = &write_profile->temp_detail;
        sample = &write_profile->temp_sync;
        break;
    case SYNC_JOURNAL:
        active_sync = &write_profile->journal_detail;
        sample = &write_profile->journal_sync;
        break;
    default:
        active_sync = &write_profile->image_detail;
        sample = &write_profile->image_sync;
        break;
    }
    const uint64_t start = profile_begin();
    const FRESULT r = sync(file);
    active_sync = NULL;
    active_io = NULL;
    profile_elapsed(sample, start);
    return r;
}

#define SD_PROFILE_START(name) const uint64_t name = profile_begin()
#define SD_PROFILE_END(sample, start) do { \
    if (write_profile != NULL) profile_elapsed((sample), (start)); \
} while (0)
static FRESULT traced_sync(FRESULT (*sync)(FIL *),FIL *file,enum sync_target target)
{
    const unsigned event=sync==journal_data_sync ? MT_TRACE_DATA_SYNC:MT_TRACE_FULL_SYNC;
    trace_event(event,true,0U);
    const FRESULT result=profiled_sync(sync,file,target);
    trace_event(event,false,0U);
    return result;
}
#define SD_SYNC(function, file, target) traced_sync(function, file, target)
#else
#define MT_TRACE_EVENT(event,begin,bytes) ((void)0)
#define SD_PROFILE_START(name) ((void)0)
#define SD_PROFILE_END(sample, start) ((void)0)
#define SD_SYNC(function, file, target) function(file)
#endif

#define MT_SD_OPEN_FILES 24U
struct mt_sd_file {
    FIL native;
    char path[512];
    uint64_t position;
    uint64_t valid_bytes_at_open;
    BYTE access;
    bool active, append, eof, is_journal;
    uint32_t creation_tag;
};
static mt_sd_file_t open_files[MT_SD_OPEN_FILES];
struct mt_sd_directory { DIR native; bool active; };
static mt_sd_directory_t open_directories[4];
static mt_sd_result_t result(mt_sd_status_t status, FRESULT backend_status,
                             size_t size)
{
    mt_sd_result_t value;
    value.status = status;
    value.backend_status = (unsigned)backend_status;
    value.size = size;
    return value;
}

static size_t fsize_to_size_saturated(FSIZE_t value)
{
    return value > (FSIZE_t)SIZE_MAX ? SIZE_MAX : (size_t)value;
}

mt_sd_result_t mt_sd_storage_mount(void)
{
    FRESULT backend_status;
    if (sd_external_owned) return result(MT_SD_EXTERNAL_ACCESS, FR_OK, 0U);
    if (sd_mounted) return result(MT_SD_OK, FR_OK, 0U);

    backend_status = f_mount(&sd_file_system, MT_SD_VOLUME, 1U);
    if (backend_status != FR_OK) {
        return result(MT_SD_MOUNT_FAILED, backend_status, 0U);
    }
    sd_mounted = true;
    return result(MT_SD_OK, FR_OK, 0U);
}

static mt_sd_result_t read_open_file(FIL *file, uint8_t *dst,
                                     size_t file_size)
{
    size_t total = 0U;
    while (total < file_size) {
        const size_t remaining = file_size - total;
        const UINT request = remaining > (size_t)UINT_MAX ? UINT_MAX :
                             (UINT)remaining;
        UINT received = 0U;
        const FRESULT backend_status =
            f_read(file, dst + total, request, &received);
        total += (size_t)received;
        if (backend_status != FR_OK || received != request) {
            return result(MT_SD_READ_FAILED, backend_status, total);
        }
    }
    return result(MT_SD_OK, FR_OK, total);
}

static mt_sd_result_t close_read_file(FIL *file, mt_sd_result_t read_result)
{
    const FRESULT close_status = f_close(file);
    if (read_result.status == MT_SD_OK && close_status != FR_OK) {
        return result(MT_SD_CLOSE_FAILED, close_status, read_result.size);
    }
    return read_result;
}

static mt_sd_result_t write_open_file(FIL *file, const uint8_t *src,
                                      size_t size)
{
    size_t total = 0U;
    while (total < size) {
        const size_t remaining = size - total;
        const UINT request = remaining > (size_t)UINT_MAX ? UINT_MAX :
                             (UINT)remaining;
        UINT written = 0U;
        MT_TRACE_EVENT(MT_TRACE_FWRITE,true,0);
        const FRESULT backend_status =
            f_write(file, src + total, request, &written);
        MT_TRACE_EVENT(MT_TRACE_FWRITE,false,written);
        total += (size_t)written;
        if (backend_status != FR_OK || written != request) {
            return result(MT_SD_WRITE_FAILED, backend_status, total);
        }
    }
    return result(MT_SD_OK, FR_OK, total);
}

static uint32_t load_u32_le(const uint8_t *data)
{
    return (uint32_t)data[0] | ((uint32_t)data[1] << 8) |
           ((uint32_t)data[2] << 16) | ((uint32_t)data[3] << 24);
}

static void store_u32_le(uint8_t *data, uint32_t value)
{
    data[0] = (uint8_t)value;
    data[1] = (uint8_t)(value >> 8);
    data[2] = (uint8_t)(value >> 16);
    data[3] = (uint8_t)(value >> 24);
}

static uint32_t crc32_bytes(const uint8_t *data, size_t size)
{
    uint32_t crc = UINT32_C(0xFFFFFFFF);
    size_t index;
    for (index = 0U; index < size; ++index) {
        unsigned bit;
        crc ^= data[index];
        for (bit = 0U; bit < 8U; ++bit) {
            const uint32_t mask = 0U - (crc & 1U);
            crc = (crc >> 1) ^ (UINT32_C(0xEDB88320) & mask);
        }
    }
    return ~crc;
}

static int paths_equal(const char *left, const char *right)
{
    for (;;) {
        unsigned char a = (unsigned char)*left++;
        unsigned char b = (unsigned char)*right++;
        if (a >= 'A' && a <= 'Z') a = (unsigned char)(a - 'A' + 'a');
        if (b >= 'A' && b <= 'Z') b = (unsigned char)(b - 'A' + 'a');
        if (a != b) return 0;
        if (a == '\0') return 1;
    }
}

static mt_sd_result_t write_file_synced(const char *path,
                                        const uint8_t *src, size_t size)
{
    FIL file;
    SD_PROFILE_START(start);
    FRESULT backend_status = f_open(&file, path,
                                    FA_WRITE | FA_CREATE_ALWAYS);
    FRESULT close_status;
    mt_sd_result_t write_result;
    if (backend_status != FR_OK) {
        SD_PROFILE_END(&write_profile->journal_write, start);
        return result(MT_SD_OPEN_FAILED, backend_status, 0U);
    }
    write_result = write_open_file(&file, src, size);
    SD_PROFILE_END(&write_profile->journal_write, start);
    if (write_result.status == MT_SD_OK) {
        backend_status = SD_SYNC(f_sync, &file, SYNC_JOURNAL);
        if (backend_status != FR_OK) {
            write_result = result(MT_SD_SYNC_FAILED, backend_status,
                                  write_result.size);
        }
    }
    close_status = f_close(&file);
    if (write_result.status == MT_SD_OK && close_status != FR_OK) {
        write_result = result(MT_SD_CLOSE_FAILED, close_status,
                              write_result.size);
    }
    return write_result;
}

mt_sd_result_t mt_sd_storage_read_file_max(const char *path, uint8_t *dst,
                                           size_t capacity)
{
    FIL file;
    FRESULT backend_status;
    FSIZE_t backend_size;
    mt_sd_result_t mount_result;
    mt_sd_result_t read_result;

    if (path == NULL || dst == NULL) {
        return result(MT_SD_INVALID_ARGUMENT, FR_INVALID_PARAMETER, 0U);
    }
    mount_result = mt_sd_storage_mount();
    if (mount_result.status != MT_SD_OK) return mount_result;

    backend_status = f_open(&file, path, FA_READ | FA_OPEN_EXISTING);
    if (backend_status != FR_OK) {
        return result(MT_SD_OPEN_FAILED, backend_status, 0U);
    }

    backend_size = f_size(&file);
    if (backend_size > (FSIZE_t)capacity) {
        read_result = result(MT_SD_TOO_LARGE, FR_OK,
                             fsize_to_size_saturated(backend_size));
        return close_read_file(&file, read_result);
    }
    read_result = read_open_file(&file, dst, (size_t)backend_size);
    return close_read_file(&file, read_result);
}

mt_sd_result_t mt_sd_storage_read_file_prefix(const char *path, uint8_t *dst,
                                              size_t capacity, bool *truncated,
                                              void (*progress)(void *),
                                              void *context)
{
    FIL file;
    FRESULT backend_status;
    FSIZE_t backend_size;
    mt_sd_result_t mount_result;
    size_t target, total = 0U;

    if (truncated != NULL) *truncated = false;
    if (path == NULL || dst == NULL || truncated == NULL)
        return result(MT_SD_INVALID_ARGUMENT, FR_INVALID_PARAMETER, 0U);
    mount_result = mt_sd_storage_mount();
    if (mount_result.status != MT_SD_OK) return mount_result;
    backend_status = f_open(&file, path, FA_READ | FA_OPEN_EXISTING);
    if (backend_status != FR_OK)
        return result(MT_SD_OPEN_FAILED, backend_status, 0U);

    backend_size = f_size(&file);
    *truncated = backend_size > (FSIZE_t)capacity;
    target = *truncated ? capacity : (size_t)backend_size;
    while (total < target) {
        const size_t remaining = target - total;
        const UINT request = remaining > 4096U ? 4096U : (UINT)remaining;
        UINT received = 0U;
        backend_status = f_read(&file, dst + total, request, &received);
        if (received > request)
            return close_read_file(&file, result(MT_SD_READ_FAILED, backend_status, total));
        total += received;
        if (backend_status != FR_OK || received != request)
            return close_read_file(&file, result(MT_SD_READ_FAILED, backend_status, total));
        if (progress != NULL) { ++sd_callback_depth; progress(context); --sd_callback_depth; }
    }
    return close_read_file(&file, result(MT_SD_OK, FR_OK, total));
}

mt_sd_result_t mt_sd_storage_read_file_exact(const char *path, uint8_t *dst,
                                             size_t expected_size)
{
    FIL file;
    FRESULT backend_status;
    FSIZE_t backend_size;
    mt_sd_result_t mount_result;
    mt_sd_result_t read_result;

    if (path == NULL || dst == NULL) {
        return result(MT_SD_INVALID_ARGUMENT, FR_INVALID_PARAMETER, 0U);
    }
    mount_result = mt_sd_storage_mount();
    if (mount_result.status != MT_SD_OK) return mount_result;

    backend_status = f_open(&file, path, FA_READ | FA_OPEN_EXISTING);
    if (backend_status != FR_OK) {
        return result(MT_SD_OPEN_FAILED, backend_status, 0U);
    }

    backend_size = f_size(&file);
    if (backend_size != (FSIZE_t)expected_size) {
        read_result = result(MT_SD_SIZE_MISMATCH, FR_OK,
                             fsize_to_size_saturated(backend_size));
        return close_read_file(&file, read_result);
    }
    read_result = read_open_file(&file, dst, expected_size);
    return close_read_file(&file, read_result);
}

mt_sd_result_t mt_sd_storage_read_file_optional_exact(
    const char *path, uint8_t *dst, size_t expected_size, bool *found)
{
    mt_sd_result_t read_result;
    if (found == NULL) {
        return result(MT_SD_INVALID_ARGUMENT, FR_INVALID_PARAMETER, 0U);
    }
    *found = false;
    SD_PROFILE_START(start);
    read_result = mt_sd_storage_read_file_exact(path, dst, expected_size);
    SD_PROFILE_END(&write_profile->journal_read, start);
    if (read_result.status == MT_SD_OPEN_FAILED &&
        read_result.backend_status == (unsigned)FR_NO_FILE) {
        return result(MT_SD_OK, FR_OK, 0U);
    }
    if (read_result.status == MT_SD_OK) *found = true;
    return read_result;
}

mt_sd_result_t mt_sd_storage_read_file_optional_max(
    const char *path, uint8_t *dst, size_t capacity, bool *found)
{
    mt_sd_result_t read_result;
    if (found == NULL) {
        return result(MT_SD_INVALID_ARGUMENT, FR_INVALID_PARAMETER, 0U);
    }
    *found = false;
    read_result = mt_sd_storage_read_file_max(path, dst, capacity);
    if (read_result.status == MT_SD_OPEN_FAILED &&
        read_result.backend_status == (unsigned)FR_NO_FILE) {
        return result(MT_SD_OK, FR_OK, 0U);
    }
    if (read_result.status == MT_SD_OK) *found = true;
    return read_result;
}

mt_sd_result_t mt_sd_storage_list(const char *path, mt_sd_list_fn callback,
                                  void *context)
{
    DIR directory;
    FILINFO info;
    FRESULT backend_status;
    mt_sd_result_t mount_result;
    size_t count = 0U;

    if (path == NULL || callback == NULL) {
        return result(MT_SD_INVALID_ARGUMENT, FR_INVALID_PARAMETER, 0U);
    }
    mount_result = mt_sd_storage_mount();
    if (mount_result.status != MT_SD_OK) return mount_result;

    backend_status = f_opendir(&directory, path);
    if (backend_status != FR_OK) {
        return result(MT_SD_DIR_OPEN_FAILED, backend_status, 0U);
    }

    for (;;) {
        backend_status = f_readdir(&directory, &info);
        if (backend_status != FR_OK) {
            const mt_sd_result_t read_result =
                result(MT_SD_DIR_READ_FAILED, backend_status, count);
            (void)f_closedir(&directory);
            return read_result;
        }
        if (info.fname[0] == '\0') break;
        ++count;
        ++sd_callback_depth;
        const int callback_result = callback(context, info.fname, fsize_to_size_saturated(info.fsize),
                     (info.fattrib & AM_DIR) != 0U);
        --sd_callback_depth;
        if (callback_result != 0) {
            break;
        }
    }

    backend_status = f_closedir(&directory);
    if (backend_status != FR_OK) {
        return result(MT_SD_DIR_CLOSE_FAILED, backend_status, count);
    }
    return result(MT_SD_OK, FR_OK, count);
}

mt_sd_result_t mt_sd_storage_journal_recover(const char *path,
                                             const char *journal_path,
                                             uint8_t *recovery_buffer,
                                             size_t capacity)
{
    uint8_t header[MT_SD_JOURNAL_HEADER_SIZE];
    uint8_t trailer[MT_SD_JOURNAL_TRAILER_SIZE];
    FIL file;
    FRESULT backend_status;
    FSIZE_t file_size;
    uint32_t payload_size;
    uint32_t payload_crc;
    mt_sd_result_t mount_result;
    mt_sd_result_t read_result;
    mt_sd_result_t write_result;

    if (path == NULL || journal_path == NULL || recovery_buffer == NULL ||
        path[0] == '\0' || journal_path[0] == '\0' ||
        paths_equal(path, journal_path)) {
        return result(MT_SD_INVALID_ARGUMENT, FR_INVALID_PARAMETER, 0U);
    }
    mount_result = mt_sd_storage_mount();
    if (mount_result.status != MT_SD_OK) return mount_result;

    backend_status = f_open(&file, journal_path, FA_READ | FA_OPEN_EXISTING);
    if (backend_status == FR_NO_FILE) {
        return result(MT_SD_OK, FR_OK, 0U);
    }
    if (backend_status != FR_OK) {
        return result(MT_SD_OPEN_FAILED, backend_status, 0U);
    }

    file_size = f_size(&file);
    if (file_size < (FSIZE_t)(MT_SD_JOURNAL_HEADER_SIZE +
                              MT_SD_JOURNAL_TRAILER_SIZE)) {
        return close_read_file(
            &file, result(MT_SD_JOURNAL_INVALID, FR_OK, (size_t)file_size));
    }
    read_result = read_open_file(&file, header, sizeof(header));
    if (read_result.status != MT_SD_OK) {
        return close_read_file(&file, read_result);
    }
    payload_size = load_u32_le(header + 8U);
    payload_crc = load_u32_le(header + 16U);
    if (memcmp(header, journal_magic, sizeof(journal_magic)) != 0 ||
        load_u32_le(header + 12U) != ~payload_size ||
        load_u32_le(header + 20U) != ~payload_crc ||
        file_size != (FSIZE_t)MT_SD_JOURNAL_HEADER_SIZE + payload_size +
                     MT_SD_JOURNAL_TRAILER_SIZE) {
        return close_read_file(
            &file, result(MT_SD_JOURNAL_INVALID, FR_OK, payload_size));
    }
    if (payload_size > capacity) {
        return close_read_file(
            &file, result(MT_SD_TOO_LARGE, FR_OK, payload_size));
    }
    read_result = read_open_file(&file, recovery_buffer, payload_size);
    if (read_result.status == MT_SD_OK) {
        read_result = read_open_file(&file, trailer, sizeof(trailer));
    }
    read_result = close_read_file(&file, read_result);
    if (read_result.status != MT_SD_OK) return read_result;
    if (memcmp(trailer, journal_end_magic, sizeof(journal_end_magic)) != 0 ||
        load_u32_le(trailer + 8U) != payload_size ||
        load_u32_le(trailer + 12U) != payload_crc ||
        crc32_bytes(recovery_buffer, payload_size) != payload_crc) {
        return result(MT_SD_JOURNAL_INVALID, FR_OK, payload_size);
    }
    write_result = write_file_synced(path, recovery_buffer, payload_size);
    if (write_result.status != MT_SD_OK) return write_result;
    SD_PROFILE_START(start);
    backend_status = f_unlink(journal_path);
    SD_PROFILE_END(&write_profile->temp_unlink, start);
    if (backend_status != FR_OK && backend_status != FR_NO_FILE) {
        return result(MT_SD_UNLINK_FAILED, backend_status, payload_size);
    }
    return result(MT_SD_OK, FR_OK, payload_size);
}

mt_sd_result_t mt_sd_storage_journal_replace(const char *path,
                                             const char *journal_path,
                                             const uint8_t *src,
                                             size_t size)
{
    uint8_t header[MT_SD_JOURNAL_HEADER_SIZE];
    uint8_t trailer[MT_SD_JOURNAL_TRAILER_SIZE];
    uint32_t payload_crc;
    FIL file;
    FRESULT backend_status;
    FRESULT close_status;
    mt_sd_result_t write_result;

    if (path == NULL || journal_path == NULL || src == NULL ||
        path[0] == '\0' || journal_path[0] == '\0' ||
        paths_equal(path, journal_path)) {
        return result(MT_SD_INVALID_ARGUMENT, FR_INVALID_PARAMETER, 0U);
    }
    if (size > UINT32_MAX) return result(MT_SD_TOO_LARGE, FR_OK, size);
    write_result = mt_sd_storage_mount();
    if (write_result.status != MT_SD_OK) return write_result;

    payload_crc = crc32_bytes(src, size);
    memcpy(header, journal_magic, sizeof(journal_magic));
    store_u32_le(header + 8U, (uint32_t)size);
    store_u32_le(header + 12U, ~(uint32_t)size);
    store_u32_le(header + 16U, payload_crc);
    store_u32_le(header + 20U, ~payload_crc);
    memcpy(trailer, journal_end_magic, sizeof(journal_end_magic));
    store_u32_le(trailer + 8U, (uint32_t)size);
    store_u32_le(trailer + 12U, payload_crc);

    SD_PROFILE_START(start);
    backend_status = f_open(&file, journal_path,
                            FA_WRITE | FA_CREATE_ALWAYS);
    if (backend_status != FR_OK) {
        SD_PROFILE_END(&write_profile->temp_write, start);
        return result(MT_SD_OPEN_FAILED, backend_status, 0U);
    }
    write_result = write_open_file(&file, header, sizeof(header));
    if (write_result.status == MT_SD_OK)
        write_result = write_open_file(&file, src, size);
    if (write_result.status == MT_SD_OK)
        write_result = write_open_file(&file, trailer, sizeof(trailer));
    SD_PROFILE_END(&write_profile->temp_write, start);
    if (write_result.status == MT_SD_OK) {
        backend_status = SD_SYNC(f_sync, &file, SYNC_TEMP);
        if (backend_status != FR_OK) {
            write_result = result(MT_SD_SYNC_FAILED, backend_status, size);
        }
    }
    close_status = f_close(&file);
    if (write_result.status == MT_SD_OK && close_status != FR_OK) {
        write_result = result(MT_SD_CLOSE_FAILED, close_status, size);
    }
    if (write_result.status != MT_SD_OK) return write_result;

    /* The synced journal remains valid until the ordinary file is complete. */
    write_result = write_file_synced(path, src, size);
    if (write_result.status != MT_SD_OK) return write_result;
    SD_PROFILE_START(unlink_start);
    backend_status = f_unlink(journal_path);
    SD_PROFILE_END(&write_profile->temp_unlink, unlink_start);
    if (backend_status != FR_OK && backend_status != FR_NO_FILE) {
        return result(MT_SD_UNLINK_FAILED, backend_status, size);
    }
    return result(MT_SD_OK, FR_OK, size);
}

mt_sd_result_t mt_sd_storage_unmount(void)
{
    FRESULT backend_status;
    unsigned index;
    for (index = 0U; index < MT_SD_OPEN_FILES; ++index)
        if (open_files[index].active) return result(MT_SD_FILE_BUSY, FR_OK, 0U);
    for(index=0;index<4;index++)
        if(open_directories[index].active)return result(MT_SD_FILE_BUSY,FR_OK,0);
    if (!sd_mounted) return result(MT_SD_OK, FR_OK, 0U);

    /* A NULL filesystem unregisters the volume. opt=1 then tries to mount
     * that missing object and returns FR_NOT_ENABLED after detaching it.
     * opt=0 is the FatFs unmount operation and performs no media I/O. */
    backend_status = f_mount(NULL, MT_SD_VOLUME, 0U);
    if (backend_status != FR_OK) {
        return result(MT_SD_UNMOUNT_FAILED, backend_status, 0U);
    }
    sd_mounted = false;
    return result(MT_SD_OK, FR_OK, 0U);
}

bool mt_sd_storage_external_active(void) { return sd_external_owned; }
mt_sd_result_t mt_sd_storage_external_acquire(void)
{
    if (sd_external_owned) return result(MT_SD_EXTERNAL_ACCESS, FR_OK, 0U);
    if (sd_callback_depth != 0U) return result(MT_SD_FILE_BUSY, FR_OK, 0U);
    const mt_sd_result_t status = mt_sd_storage_unmount();
    if (status.status == MT_SD_OK) sd_external_owned = true;
    return status;
}
mt_sd_result_t mt_sd_storage_external_release(void)
{
    if (!sd_external_owned) return result(MT_SD_INVALID_ARGUMENT, FR_OK, 0U);
    sd_external_owned = false;
    const mt_sd_result_t status = mt_sd_storage_mount();
    if (status.status != MT_SD_OK) sd_external_owned = true;
    return status;
}

const char *mt_sd_status_name(mt_sd_status_t status)
{
    switch (status) {
    case MT_SD_OK: return "ok";
    case MT_SD_INVALID_ARGUMENT: return "invalid argument";
    case MT_SD_MOUNT_FAILED: return "mount failed";
    case MT_SD_OPEN_FAILED: return "open failed";
    case MT_SD_SIZE_MISMATCH: return "size mismatch";
    case MT_SD_TOO_LARGE: return "too large";
    case MT_SD_READ_FAILED: return "read failed";
    case MT_SD_WRITE_FAILED: return "write failed";
    case MT_SD_SYNC_FAILED: return "sync failed";
    case MT_SD_CLOSE_FAILED: return "close failed";
    case MT_SD_UNLINK_FAILED: return "unlink failed";
    case MT_SD_JOURNAL_INVALID: return "journal invalid";
    case MT_SD_DIR_OPEN_FAILED: return "directory open failed";
    case MT_SD_DIR_READ_FAILED: return "directory read failed";
    case MT_SD_DIR_CLOSE_FAILED: return "directory close failed";
    case MT_SD_UNMOUNT_FAILED: return "unmount failed";
    case MT_SD_SEEK_FAILED: return "seek failed";
    case MT_SD_RENAME_FAILED: return "rename failed";
    case MT_SD_FILE_BUSY: return "file busy";
    case MT_SD_FILE_LIMIT: return "too many open files";
    case MT_SD_FILE_EXISTS: return "file exists";
    case MT_SD_CREATE_DIR_FAILED: return "directory creation failed";
    case MT_SD_EXTERNAL_ACCESS: return "SD card exported over USB";
    }
    return "unknown";
}

static bool managed_file_valid(const mt_sd_file_t *file)
{
    unsigned index;
    for (index = 0U; index < MT_SD_OPEN_FILES; ++index)
        if (file == &open_files[index]) return file->active;
    return false;
}

/* Capture immediately after f_open, while the shared directory window still
 * contains this entry. xilffs uses the static (FF_USE_LFN=1) exFAT dirbuf.
 * The FAT creation fields survive in-place image updates and distinguish a
 * newly created image even when FAT reuses its old first cluster. */
static void remember_open_metadata(mt_sd_file_t *file)
{
    uint8_t bytes[9];
    store_u32_le(bytes,(uint32_t)sd_file_system.volbase);
    const uint8_t *dir=file->native.dir_ptr;
    file->valid_bytes_at_open = f_size(&file->native);
#if FF_FS_EXFAT
    if (sd_file_system.fs_type==FS_EXFAT) {
#if FF_USE_LFN != 1
#error "exFAT journal identity requires xilffs static directory storage"
#endif
        dir=sd_file_system.dirbuf;
        /* FatFs exposes the stream's DataLength via f_size. An externally
         * prepared exFAT stream may have a smaller ValidDataLength. */
        file->valid_bytes_at_open = (uint64_t)load_u32_le(dir+40) |
                                    ((uint64_t)load_u32_le(dir+44) << 32);
        memcpy(bytes+4,dir+8,4);
        bytes[8]=dir[20];
    } else
#endif
    {
        memcpy(bytes+4,dir+14,4);
        bytes[8]=dir[13];
    }
    file->creation_tag=crc32_bytes(bytes,sizeof bytes);
}

static bool file_path_busy(const char *path, bool writing)
{
    unsigned index;
    char candidate[512], owner[512];
    bool resolved = false;
    for (index = 0U; index < MT_SD_OPEN_FILES; ++index)
        if (open_files[index].active &&
            (writing || (open_files[index].access & FA_WRITE) != 0U)) {
            if (paths_equal(path, open_files[index].path)) return true;
            /* A long name and its FAT 8.3 alias name the same owner. Fail
             * closed if metadata cannot establish their distinct identities. */
            if (!resolved) {
                if (mt_sd_file_canonical_path(path, candidate, sizeof candidate).status != MT_SD_OK)
                    return true;
                resolved = true;
            }
            if (mt_sd_file_canonical_path(open_files[index].path, owner, sizeof owner).status != MT_SD_OK ||
                paths_equal(candidate, owner)) return true;
        }
    return false;
}

bool mt_sd_file_path_busy(const char *path, bool exclusive)
{
    return path != NULL && file_path_busy(path, exclusive);
}

static void copy_info(mt_sd_info_t *out,const FILINFO *in)
{
    memset(out,0,sizeof(*out));
    size_t n=strlen(in->fname);
    if(n>=sizeof(out->name))n=sizeof(out->name)-1;
    memcpy(out->name,in->fname,n);
#if FF_USE_LFN
    n=strlen(in->altname);
    if(n>=sizeof(out->short_name))n=sizeof(out->short_name)-1;
    memcpy(out->short_name,in->altname,n);
#endif
    out->size=in->fsize;out->date=in->fdate;out->time=in->ftime;out->attributes=in->fattrib;
}
mt_sd_result_t mt_sd_file_stat(const char *path,mt_sd_info_t *info)
{
    if(!path || !info)return result(MT_SD_INVALID_ARGUMENT,FR_INVALID_PARAMETER,0);
    mt_sd_result_t m=mt_sd_storage_mount();if(m.status!=MT_SD_OK)return m;
    FILINFO native;memset(&native,0,sizeof(native));
    FRESULT r=f_stat(path,&native);
    if(r==FR_OK)copy_info(info,&native);
    return result(r==FR_OK?MT_SD_OK:MT_SD_OPEN_FAILED,r,0);
}
bool mt_sd_result_is_missing(mt_sd_result_t r)
{
    return r.status == MT_SD_OPEN_FAILED && r.backend_status == FR_NO_FILE;
}
mt_sd_result_t mt_sd_file_canonical_path(const char *path, char *output, size_t capacity)
{
    char input[512], resolved[512];
    if (!path || !output || strlen(path) >= sizeof input || strlen(path) < 3 ||
        path[1] != ':' || path[2] != '/' || capacity < 4)
        return result(MT_SD_INVALID_ARGUMENT, FR_INVALID_NAME, 0);
    strcpy(input, path);
    /* Validate every component before querying FatFs: its permissive name
     * normalization must never change the identity checked by the caller. */
    const char *scan = input + 3;
    while (*scan) {
        size_t count = strcspn(scan, "/");
        if (!count || count > 255 || scan[count - 1] == '.' || scan[count - 1] == ' ')
            return result(MT_SD_INVALID_ARGUMENT, FR_INVALID_NAME, 0);
        for (size_t i = 0; i < count; ++i) {
            if ((unsigned char)scan[i] < 32 || strchr("<>:\\|?*\"", scan[i]))
                return result(MT_SD_INVALID_ARGUMENT, FR_INVALID_NAME, 0);
        }
        scan += count;
        if (*scan) ++scan;
    }
    memcpy(resolved, input, 3);
    resolved[3] = 0;
    size_t used = 3;
    const char *next = input + 3;
    while (*next) {
        size_t count = strcspn(next, "/");
        size_t start = used;
        if (start > 3) resolved[start++] = '/';
        if (start + count >= sizeof resolved)
            return result(MT_SD_INVALID_ARGUMENT, FR_INVALID_NAME, 0);
        memcpy(resolved + start, next, count);
        resolved[start + count] = 0;
        mt_sd_info_t info;
        mt_sd_result_t stat = mt_sd_file_stat(resolved, &info);
        if (stat.status == MT_SD_OK) {
            size_t actual = strlen(info.name);
            if (!actual || actual > 255 || start + actual >= sizeof resolved ||
                strpbrk(info.name, "/\\:") || info.name[actual - 1] == '.' || info.name[actual - 1] == ' ')
                return result(MT_SD_INVALID_ARGUMENT, FR_INVALID_NAME, 0);
            memcpy(resolved + start, info.name, actual + 1);
            used = start + actual;
        } else if (stat.status == MT_SD_OPEN_FAILED &&
                   (stat.backend_status == FR_NO_FILE || stat.backend_status == FR_NO_PATH)) {
            used = start + count;
        } else return stat;
        next += count;
        if (*next) ++next;
    }
    if (used >= capacity) return result(MT_SD_INVALID_ARGUMENT, FR_INVALID_NAME, 0);
    memcpy(output, resolved, used + 1);
    return result(MT_SD_OK, FR_OK, used);
}
mt_sd_result_t mt_sd_storage_capacity(const char *path, uint64_t *bytes)
{
    if (bytes) *bytes = 0;
    if (!path || !bytes || path[0] != '0')
        return result(MT_SD_INVALID_ARGUMENT, FR_INVALID_PARAMETER, 0);
    if (sd_external_owned || sd_callback_depth)
        return result(MT_SD_EXTERNAL_ACCESS, FR_OK, 0);
    mt_sd_result_t r = mt_sd_storage_mount();
    if (r.status != MT_SD_OK) return r;
    char canonical[512];
    r = mt_sd_file_canonical_path(path, canonical, sizeof canonical);
    if (r.status != MT_SD_OK) return r;
    if (strcmp(canonical, MT_SD_VOLUME)) {
        mt_sd_info_t info;
        r = mt_sd_file_stat(canonical, &info);
        if (r.status != MT_SD_OK) return r;
        if (!(info.attributes & AM_DIR)) return result(MT_SD_DIR_OPEN_FAILED, FR_NO_PATH, 0);
    }
    if (sd_file_system.n_fatent < 2 || !sd_file_system.csize)
        return result(MT_SD_READ_FAILED, FR_DISK_ERR, 0);
#if defined(FF_MAX_SS) && FF_MAX_SS != FF_MIN_SS
    const unsigned sector_size = sd_file_system.ssize;
#elif defined(_MAX_SS) && _MAX_SS != _MIN_SS
    const unsigned sector_size = sd_file_system.ssize;
#elif defined(FF_MAX_SS)
    const unsigned sector_size = FF_MAX_SS;
#elif defined(_MAX_SS)
    const unsigned sector_size = _MAX_SS;
#else
    const unsigned sector_size = 512;
#endif
    *bytes = (uint64_t)(sd_file_system.n_fatent - 2U) * sd_file_system.csize * sector_size;
    return result(MT_SD_OK, FR_OK, 0);
}
mt_sd_result_t mt_sd_file_attributes(const char *path, uint8_t attributes, uint8_t mask)
{
    if (!path || path[0] != '0' || (mask & ~0x23U))
        return result(MT_SD_INVALID_ARGUMENT, FR_INVALID_PARAMETER, 0);
    if (sd_external_owned || sd_callback_depth)
        return result(MT_SD_EXTERNAL_ACCESS, FR_OK, 0);
    char canonical[512];
    mt_sd_result_t r = mt_sd_file_canonical_path(path, canonical, sizeof canonical);
    if (r.status != MT_SD_OK) return r;
    if (file_path_busy(canonical, true)) return result(MT_SD_FILE_BUSY, FR_OK, 0);
    r = mt_sd_storage_mount();
    if (r.status != MT_SD_OK) return r;
    FRESULT status = f_chmod(canonical, attributes, mask);
    return result(status == FR_OK ? MT_SD_OK : MT_SD_WRITE_FAILED, status, 0);
}
mt_sd_result_t mt_sd_directory_open(const char *path,mt_sd_directory_t **directory)
{
    if(directory)*directory=NULL;
    if(!path || !directory)return result(MT_SD_INVALID_ARGUMENT,FR_INVALID_PARAMETER,0);
    mt_sd_result_t m=mt_sd_storage_mount();if(m.status!=MT_SD_OK)return m;
    unsigned i;for(i=0;i<4 && open_directories[i].active;i++){}
    if(i==4)return result(MT_SD_FILE_LIMIT,FR_OK,0);
    FRESULT r=f_opendir(&open_directories[i].native,path);
    if(r==FR_OK){open_directories[i].active=true;*directory=&open_directories[i];}
    return result(r==FR_OK?MT_SD_OK:MT_SD_DIR_OPEN_FAILED,r,0);
}
static bool directory_active(mt_sd_directory_t *d)
{
    for(unsigned i=0;i<4;i++)if(d==&open_directories[i])return d->active;
    return false;
}
mt_sd_result_t mt_sd_directory_next(mt_sd_directory_t *d,mt_sd_info_t *info)
{
    if(!directory_active(d) || !info)return result(MT_SD_INVALID_ARGUMENT,FR_INVALID_PARAMETER,0);
    if(sd_external_owned || sd_callback_depth)return result(MT_SD_EXTERNAL_ACCESS,FR_OK,0);
    FILINFO native;memset(&native,0,sizeof(native));
    FRESULT r=f_readdir(&d->native,&native);
    if(r==FR_OK)copy_info(info,&native);
    return result(r==FR_OK?MT_SD_OK:MT_SD_DIR_READ_FAILED,r,0);
}
mt_sd_result_t mt_sd_directory_close(mt_sd_directory_t *d)
{
    if(!directory_active(d))return result(MT_SD_INVALID_ARGUMENT,FR_INVALID_PARAMETER,0);
    FRESULT r=f_closedir(&d->native);if(r==FR_OK)d->active=false;
    return result(r==FR_OK?MT_SD_OK:MT_SD_DIR_CLOSE_FAILED,r,0);
}
mt_sd_result_t mt_sd_file_open_flags(const char *path,uint8_t flags,mt_sd_file_t **file)
{
    if(file)*file=NULL;
    if(!file || !path || !path[0] || strlen(path)>=512 || !(flags&3) || (flags&~31U))
        return result(MT_SD_INVALID_ARGUMENT,FR_INVALID_PARAMETER,0);
    if(file_path_busy(path,(flags&FA_WRITE)!=0))return result(MT_SD_FILE_BUSY,FR_OK,0);
    unsigned i;for(i=0;i<MT_SD_OPEN_FILES && open_files[i].active;i++){}
    if(i==MT_SD_OPEN_FILES)return result(MT_SD_FILE_LIMIT,FR_OK,0);
    mt_sd_result_t m=mt_sd_storage_mount();if(m.status!=MT_SD_OK)return m;
    memset(&open_files[i],0,sizeof(open_files[i]));
    FRESULT r=f_open(&open_files[i].native,path,flags);
    if(r!=FR_OK)return result(r==FR_EXIST?MT_SD_FILE_EXISTS:MT_SD_OPEN_FAILED,r,0);
    remember_open_metadata(&open_files[i]);
    open_files[i].active=true;open_files[i].access=flags&3;
    memcpy(open_files[i].path,path,strlen(path)+1);*file=&open_files[i];
    return result(MT_SD_OK,FR_OK,0);
}

mt_sd_result_t mt_sd_file_open(const char *path, const char *mode, mt_sd_file_t **file)
{
    BYTE flags;
    bool binary = false, update = false;
    size_t index;
    mt_sd_result_t mounted;
    FRESULT status;
    if (file != NULL) *file = NULL;
    if (file == NULL || path == NULL || path[0] == '\0' || strlen(path) >= 512U ||
        mode == NULL || (mode[0] != 'r' && mode[0] != 'w' && mode[0] != 'a' && mode[0] != 'x'))
        return result(MT_SD_INVALID_ARGUMENT, FR_INVALID_PARAMETER, 0U);
    for (index = 1U; mode[index] != '\0'; ++index) {
        if (mode[index] == 'b' && !binary) binary = true;
        else if (mode[index] == '+' && !update) update = true;
        else return result(MT_SD_INVALID_ARGUMENT, FR_INVALID_PARAMETER, 0U);
    }
    flags = mode[0] == 'r' ? FA_READ : FA_WRITE;
    if (update) flags = FA_READ | FA_WRITE;
    if (file_path_busy(path, (flags & FA_WRITE) != 0U))
        return result(MT_SD_FILE_BUSY, FR_OK, 0U);
    for (index = 0U; index < MT_SD_OPEN_FILES && open_files[index].active; ++index) { }
    if (index == MT_SD_OPEN_FILES) return result(MT_SD_FILE_LIMIT, FR_OK, 0U);
    mounted = mt_sd_storage_mount();
    if (mounted.status != MT_SD_OK) return mounted;
    if (mode[0] == 'w') flags |= FA_CREATE_ALWAYS;
    if (mode[0] == 'x') flags |= FA_CREATE_NEW;
    if (mode[0] == 'a') flags |= FA_OPEN_ALWAYS;
    memset(&open_files[index], 0, sizeof(open_files[index]));
    status = f_open(&open_files[index].native, path, flags);
    if (status != FR_OK) return result(status == FR_EXIST ? MT_SD_FILE_EXISTS : MT_SD_OPEN_FAILED, status, 0U);
    remember_open_metadata(&open_files[index]);
    open_files[index].active = true;
    open_files[index].access = flags & (FA_READ | FA_WRITE);
    open_files[index].append = mode[0] == 'a';
    memcpy(open_files[index].path, path, strlen(path) + 1U);
    /* a+ starts reading at zero; every write still seeks to the current end. */
    if (mode[0] == 'a' && !update)
        open_files[index].position = (uint64_t)f_size(&open_files[index].native);
    *file = &open_files[index];
    return result(MT_SD_OK, FR_OK, 0U);
}

static mt_sd_result_t managed_read(mt_sd_file_t *file, void *data, size_t capacity)
{
    size_t total = 0U;
    FRESULT status;
    if (!managed_file_valid(file) || (file->access & FA_READ) == 0U ||
        (data == NULL && capacity != 0U))
        return result(MT_SD_INVALID_ARGUMENT, FR_INVALID_PARAMETER, 0U);
    if (capacity == 0U) return result(MT_SD_OK, FR_OK, 0U);
    if (file->position >= (uint64_t)f_size(&file->native)) {
        file->eof = true; return result(MT_SD_OK, FR_OK, 0U);
    }
    MT_TRACE_EVENT(MT_TRACE_SEEK,true,0);
    status = f_lseek(&file->native, (FSIZE_t)file->position);
    MT_TRACE_EVENT(MT_TRACE_SEEK,false,0);
    if (status != FR_OK) return result(MT_SD_SEEK_FAILED, status, 0U);
    while (total < capacity) {
        const size_t remaining = capacity - total;
        const UINT request = remaining > UINT_MAX ? UINT_MAX : (UINT)remaining;
        UINT received = 0U;
        MT_TRACE_EVENT(MT_TRACE_FREAD,true,0);
        status = f_read(&file->native, (uint8_t *)data + total, request, &received);
        MT_TRACE_EVENT(MT_TRACE_FREAD,false,received);
        total += received; file->position += received;
        if (status != FR_OK) return result(MT_SD_READ_FAILED, status, total);
        if (received != request) { file->eof = true; break; }
    }
    return result(MT_SD_OK, FR_OK, total);
}
void mt_sd_file_mark_journal(mt_sd_file_t *file)
{
    if (managed_file_valid(file)) file->is_journal=true;
}

mt_sd_result_t mt_sd_file_read(mt_sd_file_t *file, void *data, size_t capacity)
{
#if MT_SD_SYNC_PROFILE
    if (write_profile && managed_file_valid(file) && file->is_journal) {
        const uint64_t start = profile_begin();
        const mt_sd_result_t r = managed_read(file, data, capacity);
        profile_elapsed(&write_profile->journal_read, start);
        return r;
    }
#endif
    return managed_read(file, data, capacity);
}

mt_sd_result_t mt_sd_file_sync(mt_sd_file_t *file)
{
    if (!managed_file_valid(file) || (file->access & FA_WRITE) == 0U)
        return result(MT_SD_INVALID_ARGUMENT, FR_INVALID_PARAMETER, 0U);
    const FRESULT status = SD_SYNC(f_sync, &file->native, SYNC_IMAGE);
    return result(status == FR_OK ? MT_SD_OK : MT_SD_SYNC_FAILED, status, 0U);
}

enum write_mode { WRITE_BUFFERED, WRITE_SYNCED, WRITE_JOURNAL };

static mt_sd_result_t managed_write(mt_sd_file_t *file, const void *data, size_t size,
                                    enum write_mode mode)
{
    mt_sd_result_t written;
    FRESULT status;
    uint64_t end;
    const uint64_t native_limit = (uint64_t)(FSIZE_t)-1;
    static const uint8_t zeroes[512] = {0U};
    if (!managed_file_valid(file) || (file->access & FA_WRITE) == 0U ||
        (data == NULL && size != 0U))
        return result(MT_SD_INVALID_ARGUMENT, FR_INVALID_PARAMETER, 0U);
    if (size == 0U) return result(MT_SD_OK, FR_OK, 0U);
#if MT_SD_SYNC_PROFILE
    const bool journal = mode == WRITE_JOURNAL || file->is_journal;
#endif
    end = (uint64_t)f_size(&file->native);
#if FF_USE_FASTSEEK
    if(file->native.cltbl && (file->position>end || size>end-file->position))
        return result(MT_SD_SIZE_MISMATCH,FR_INVALID_PARAMETER,0U);
#endif
    if (file->append) file->position = end;
    if (file->position > INT64_MAX || size > INT64_MAX - file->position ||
        size > native_limit || file->position > native_limit - size)
        return result(MT_SD_TOO_LARGE, FR_INVALID_PARAMETER, 0U);
    /* Seek itself never changes length. Materialize a zero-filled gap only
     * when a later write goes beyond EOF, matching ordinary file semantics. */
    MT_TRACE_EVENT(MT_TRACE_SEEK,true,0);
    status = f_lseek(&file->native, (FSIZE_t)(file->position > end ? end : file->position));
    MT_TRACE_EVENT(MT_TRACE_SEEK,false,0);
    if (status != FR_OK) return result(MT_SD_SEEK_FAILED, status, 0U);
    while (end < file->position) {
        const size_t gap = file->position - end > sizeof(zeroes) ?
            sizeof(zeroes) : (size_t)(file->position - end);
        written = write_open_file(&file->native, zeroes, gap);
        if (written.status != MT_SD_OK) return result(written.status, (FRESULT)written.backend_status, 0U);
        end += gap;
    }
    SD_PROFILE_START(start);
    written = write_open_file(&file->native, data, size);
    SD_PROFILE_END(journal ? &write_profile->journal_write : &write_profile->image_write, start);
    file->position += written.size;
    if (written.status != MT_SD_OK || mode == WRITE_BUFFERED) return written;
    status = SD_SYNC(f_sync, &file->native, journal ? SYNC_JOURNAL : SYNC_IMAGE);
    return result(status == FR_OK ? MT_SD_OK : MT_SD_SYNC_FAILED, status, written.size);
}

mt_sd_result_t mt_sd_file_write(mt_sd_file_t *file, const void *data, size_t size)
{ return managed_write(file,data,size,WRITE_SYNCED); }
mt_sd_result_t mt_sd_file_write_buffered(mt_sd_file_t *file, const void *data, size_t size)
{ return managed_write(file,data,size,WRITE_BUFFERED); }
mt_sd_result_t mt_sd_file_write_journal(mt_sd_file_t *file, const void *data, size_t size)
{ return managed_write(file,data,size,WRITE_JOURNAL); }

mt_sd_result_t mt_sd_file_overwrite_journal_data(mt_sd_file_t *file, uint64_t allocated_size,
                                                  uint64_t offset, const void *data, size_t size)
{
    /* Only the owner of a reopened, validated, preallocated journal may
     * request this. Provisioning, growth and checkpoint headers use f_sync. */
    if (!managed_file_valid(file) || !file->is_journal || file->append ||
        file->access != (FA_READ | FA_WRITE) || data == NULL || size == 0 ||
        (size % 512U) != 0 || (offset % 512U) != 0 || offset > allocated_size ||
        size > allocated_size - offset)
        return result(MT_SD_INVALID_ARGUMENT, FR_INVALID_PARAMETER, 0U);
    if (file->valid_bytes_at_open != allocated_size || f_size(&file->native) != allocated_size)
        return result(MT_SD_SIZE_MISMATCH, FR_OK, 0U);

    file->position = offset;
    file->eof = false;
    const mt_sd_result_t written = managed_write(file, data, size, WRITE_BUFFERED);
    if (written.status != MT_SD_OK) return written; /* includes short writes */
    const FRESULT synced = SD_SYNC(journal_data_sync, &file->native, SYNC_JOURNAL);
    return result(synced == FR_OK ? MT_SD_OK : MT_SD_SYNC_FAILED, synced, written.size);
}

mt_sd_result_t mt_sd_file_seek(mt_sd_file_t *file, int64_t offset, int origin)
{
    uint64_t base, position;
    if (!managed_file_valid(file) || origin < 0 || origin > 2)
        return result(MT_SD_INVALID_ARGUMENT, FR_INVALID_PARAMETER, 0U);
    base = origin == 0 ? 0U : (origin == 1 ? file->position : (uint64_t)f_size(&file->native));
    if (base > INT64_MAX || (offset >= 0 && (uint64_t)offset > INT64_MAX - base) ||
        (offset < 0 && (uint64_t)(-(offset + 1)) + 1U > base))
        return result(MT_SD_SEEK_FAILED, FR_INVALID_PARAMETER, 0U);
    position = offset >= 0 ? base + (uint64_t)offset : base - ((uint64_t)(-(offset + 1)) + 1U);
    if ((uint64_t)(FSIZE_t)position != position)
        return result(MT_SD_SEEK_FAILED, FR_INVALID_PARAMETER, 0U);
    file->position = position; file->eof = false;
    return result(MT_SD_OK, FR_OK, 0U);
}

mt_sd_result_t mt_sd_file_map_fixed(mt_sd_file_t *file,uint32_t *words,unsigned capacity)
{
    if(!managed_file_valid(file) || words==NULL || capacity<4U || file->append)
        return result(MT_SD_INVALID_ARGUMENT,FR_INVALID_PARAMETER,0U);
#if FF_USE_FASTSEEK
    words[0]=capacity;
    file->native.cltbl=words;
    FRESULT rc=f_lseek(&file->native,CREATE_LINKMAP);
    if(rc==FR_OK)return result(MT_SD_OK,rc,(words[0]-2U)/2U);
    file->native.cltbl=NULL;
    if(rc!=FR_NOT_ENOUGH_CORE)return result(MT_SD_SEEK_FAILED,rc,0U);
#endif
    return result(MT_SD_OK,FR_OK,0U);
}

int64_t mt_sd_file_tell(const mt_sd_file_t *file)
{ return managed_file_valid(file) ? (int64_t)file->position : -1; }
int mt_sd_file_eof(const mt_sd_file_t *file)
{ return managed_file_valid(file) ? (file->eof ? 1 : 0) : -1; }

static mt_sd_result_t close_file(mt_sd_file_t *file, bool keep_on_sync_failure)
{
    FRESULT status, synced = FR_OK;
    if (!managed_file_valid(file)) return result(MT_SD_INVALID_ARGUMENT, FR_INVALID_PARAMETER, 0U);
    if ((file->access & FA_WRITE) != 0U) {
        synced = SD_SYNC(f_sync, &file->native, file->is_journal ? SYNC_JOURNAL : SYNC_UNMEASURED);
    }
    if (synced != FR_OK && keep_on_sync_failure) return result(MT_SD_SYNC_FAILED, synced, 0U);
    status = f_close(&file->native);
    if (status == FR_OK) file->active = false;
    if (synced != FR_OK) return result(MT_SD_SYNC_FAILED, synced, 0U);
    return result(status == FR_OK ? MT_SD_OK : MT_SD_CLOSE_FAILED, status, 0U);
}
mt_sd_result_t mt_sd_file_close(mt_sd_file_t *file) { return close_file(file, false); }
mt_sd_result_t mt_sd_file_close_retryable(mt_sd_file_t *file) { return close_file(file, true); }

static mt_sd_result_t remove_file(const char *path)
{
    FRESULT status;
    mt_sd_result_t mounted;
    if (path == NULL || path[0] == '\0') return result(MT_SD_INVALID_ARGUMENT, FR_INVALID_PARAMETER, 0U);
    if (file_path_busy(path, true)) return result(MT_SD_FILE_BUSY, FR_OK, 0U);
    mounted = mt_sd_storage_mount();
    if (mounted.status != MT_SD_OK) return mounted;
    status = f_unlink(path);
    return result(status == FR_OK ? MT_SD_OK : MT_SD_UNLINK_FAILED, status, 0U);
}

mt_sd_result_t mt_sd_file_remove(const char *path)
{
    SD_PROFILE_START(start);
    const mt_sd_result_t removed = remove_file(path);
    SD_PROFILE_END(&write_profile->journal_unlink, start);
    return removed;
}

mt_sd_result_t mt_sd_file_rename(const char *old_path, const char *new_path)
{
    FRESULT status;
    mt_sd_result_t mounted;
    if (old_path == NULL || new_path == NULL || old_path[0] == '\0' || new_path[0] == '\0')
        return result(MT_SD_INVALID_ARGUMENT, FR_INVALID_PARAMETER, 0U);
    if (file_path_busy(old_path, true) || file_path_busy(new_path, true))
        return result(MT_SD_FILE_BUSY, FR_OK, 0U);
    mounted = mt_sd_storage_mount();
    if (mounted.status != MT_SD_OK) return mounted;
    status = f_rename(old_path, new_path);
    return result(status == FR_OK ? MT_SD_OK : status == FR_EXIST ? MT_SD_FILE_EXISTS : MT_SD_RENAME_FAILED, status, 0U);
}

mt_sd_result_t mt_sd_storage_ensure_directory(const char *path)
{
    mt_sd_result_t mounted;
    FRESULT status;
    DIR directory;
    if(path == NULL || path[0] == '\0') return result(MT_SD_INVALID_ARGUMENT, FR_INVALID_PARAMETER, 0U);
    mounted=mt_sd_storage_mount();
    if(mounted.status != MT_SD_OK) return mounted;
    status=f_mkdir(path);
    if(status == FR_EXIST) {
        status=f_opendir(&directory,path);
        if(status != FR_OK) return result(MT_SD_CREATE_DIR_FAILED,status,0U);
        status=f_closedir(&directory);
        return result(status == FR_OK ? MT_SD_OK : MT_SD_DIR_CLOSE_FAILED,status,0U);
    }
    return result(status == FR_OK ? MT_SD_OK : MT_SD_CREATE_DIR_FAILED,status,0U);
}

/* The installed xilffs header declares MMC_GET_CID. Minimal host fixtures
 * without a card controller intentionally report no identity. */
#include "diskio.h"
bool mt_sd_storage_card_identity(uint8_t identity[16])
{
#if defined(MMC_GET_CID)
    uint8_t aggregate = 0U;
    unsigned i;
    if (identity == NULL || sd_external_owned || sd_callback_depth != 0U ||
        mt_sd_storage_mount().status != MT_SD_OK) return false;
    if (disk_ioctl(0U, MMC_GET_CID, identity) != RES_OK) return false;
    for (i = 0U; i < 16U; ++i) aggregate |= identity[i];
    return aggregate != 0U;
#else
    (void)identity;
    return false;
#endif
}

bool mt_sd_file_identity(const mt_sd_file_t *file, uint8_t id[24])
{
#if defined(FF_MAX_SS) && FF_MAX_SS != FF_MIN_SS
    if (sd_file_system.ssize != 512U) return false;
#elif defined(FF_MAX_SS) && FF_MAX_SS != 512
    return false;
#endif
    if (!managed_file_valid(file) || id == NULL || file->native.obj.sclust < 2U ||
        !mt_sd_storage_card_identity(id)) return false;
    store_u32_le(id + 16, file->creation_tag);
    store_u32_le(id + 20, file->native.obj.sclust);
    return true;
}
