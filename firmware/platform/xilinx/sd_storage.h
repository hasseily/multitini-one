/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef MULTITINI_SD_STORAGE_H
#define MULTITINI_SD_STORAGE_H

#ifndef MT_SD_SYNC_PROFILE
#define MT_SD_SYNC_PROFILE 0
#endif

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef enum {
    MT_SD_OK = 0,
    MT_SD_INVALID_ARGUMENT,
    MT_SD_MOUNT_FAILED,
    MT_SD_OPEN_FAILED,
    MT_SD_SIZE_MISMATCH,
    MT_SD_TOO_LARGE,
    MT_SD_READ_FAILED,
    MT_SD_WRITE_FAILED,
    MT_SD_SYNC_FAILED,
    MT_SD_CLOSE_FAILED,
    MT_SD_UNLINK_FAILED,
    MT_SD_JOURNAL_INVALID,
    MT_SD_DIR_OPEN_FAILED,
    MT_SD_DIR_READ_FAILED,
    MT_SD_DIR_CLOSE_FAILED,
    MT_SD_UNMOUNT_FAILED,
    MT_SD_SEEK_FAILED,
    MT_SD_RENAME_FAILED,
    MT_SD_FILE_BUSY,
    MT_SD_FILE_LIMIT,
    MT_SD_FILE_EXISTS,
    MT_SD_CREATE_DIR_FAILED,
    MT_SD_EXTERNAL_ACCESS
} mt_sd_status_t;

typedef struct {
    mt_sd_status_t status;
    unsigned backend_status;
    size_t size;
} mt_sd_result_t;

typedef int (*mt_sd_list_fn)(void *context, const char *name, size_t size,
                             bool is_directory);

/*
 * One cooperative, non-reentrant FatFs owner for the application. Calls mount
 * lazily. Whole-file operations close each FIL/DIR before returning; the
 * managed file API below retains explicitly owned handles. General reads and listings
 * never mutate the card. Journaled replacement keeps a complete, checksummed
 * write-ahead copy until the ordinary target file has been synced, so an
 * interrupted commit can replay the new complete file on the next mount.
 */
mt_sd_result_t mt_sd_storage_mount(void);
/* Total usable FAT volume bytes, using the existing mounted owner. The path
 * must be an existing directory on volume 0. Refused during USB ownership or
 * from storage callbacks; this does not scan the free-cluster bitmap. */
mt_sd_result_t mt_sd_storage_capacity(const char *path, uint64_t *bytes);
mt_sd_result_t mt_sd_storage_read_file_max(const char *path, uint8_t *dst,
                                           size_t capacity);
/* Read at most capacity bytes, setting truncated when the file is larger.
 * Uses a temporary read-only file and closes it before returning. Successful
 * reads call progress after each chunk of at most 4 KiB. The callback must
 * not reenter storage or initiate core/menu actions. */
mt_sd_result_t mt_sd_storage_read_file_prefix(const char *path, uint8_t *dst,
                                              size_t capacity, bool *truncated,
                                              void (*progress)(void *),
                                              void *context);
mt_sd_result_t mt_sd_storage_read_file_exact(const char *path, uint8_t *dst,
                                             size_t expected_size);
/* A missing file is a successful empty result with *found=false. Other open,
 * size, read, and close failures remain errors. */
mt_sd_result_t mt_sd_storage_read_file_optional_exact(
    const char *path, uint8_t *dst, size_t expected_size, bool *found);
mt_sd_result_t mt_sd_storage_read_file_optional_max(
    const char *path, uint8_t *dst, size_t capacity, bool *found);
/* Directory sizes are display metadata, saturated at SIZE_MAX. Open a managed
 * file and seek/tell for its exact 64-bit size before validating media. */
mt_sd_result_t mt_sd_storage_list(const char *path, mt_sd_list_fn callback,
                                  void *context);
mt_sd_result_t mt_sd_storage_journal_recover(const char *path,
                                             const char *journal_path,
                                             uint8_t *recovery_buffer,
                                             size_t capacity);
mt_sd_result_t mt_sd_storage_journal_replace(const char *path,
                                             const char *journal_path,
                                             const uint8_t *src,
                                             size_t size);
#if MT_SD_SYNC_PROFILE
#include "sd_bsp_profile.h"
typedef enum {
    MT_TRACE_PREPARE, MT_TRACE_APPEND, MT_TRACE_IMAGE_WRITE, MT_TRACE_IMAGE_SYNC,
    MT_TRACE_HEADER, MT_TRACE_READ, MT_TRACE_SCOPE_COUNT
} mt_sd_trace_scope_t;
enum {
    MT_TRACE_SEEK=MT_SD_BSP_EVENT_COUNT, MT_TRACE_FREAD, MT_TRACE_FWRITE,
    MT_TRACE_FULL_SYNC, MT_TRACE_DATA_SYNC, MT_TRACE_PAYLOAD_CRC, MT_TRACE_PACK,
    MT_TRACE_SEAL, MT_TRACE_PUBLISH, MT_TRACE_RUN_SCAN, MT_TRACE_HEADER_ENCODE, MT_TRACE_EVENT_COUNT
};
typedef struct { uint64_t ticks,calls,max_ticks,bytes; } mt_sd_trace_metric_t;
typedef struct {
    uint64_t ticks,start_offset;
    uint32_t lba,sectors,drive;
    mt_sd_trace_metric_t events[MT_TRACE_EVENT_COUNT];
} mt_sd_trace_operation_t;
typedef struct {
    mt_sd_trace_metric_t scope[MT_TRACE_SCOPE_COUNT][MT_TRACE_EVENT_COUNT];
    mt_sd_trace_operation_t worst_append,worst_checkpoint;
    uint64_t timer_pair_min;
    bool valid;
} mt_sd_trace_t;
void mt_sd_trace_start(uint64_t (*clock)(void));
void mt_sd_trace_stop(void);
const mt_sd_trace_t *mt_sd_trace_report(void);
void mt_sd_trace_scope(mt_sd_trace_scope_t scope); /* SCOPE_COUNT ends the scope. */
void mt_sd_trace_operation_start(unsigned drive,uint32_t lba,unsigned sectors,uint64_t start);
void mt_sd_trace_operation_metric(unsigned event,uint64_t ticks,size_t bytes);
void mt_sd_trace_operation_end(bool checkpoint,uint64_t ticks);
typedef struct { uint64_t ticks, calls; } mt_sd_profile_sample_t;
enum {
    MT_SD_SYNC_DIR_WRITE, MT_SD_SYNC_OTHER_WRITE, MT_SD_SYNC_DISK_READ,
    MT_SD_SYNC_CTRL_SYNC, MT_SD_SYNC_IO_COUNT
};
typedef struct {
    uint64_t ticks, calls, sectors;
    /* Time inside the SD driver's transfer-completion poll, included in ticks. */
    uint64_t wait_ticks, wait_calls;
    /* Separate command-response polling before the data/transfer-completion poll. */
    uint64_t cmd_ticks, cmd_calls;
} mt_sd_sync_io_t;
typedef struct { mt_sd_sync_io_t io[MT_SD_SYNC_IO_COUNT]; } mt_sd_sync_detail_t;
/* The two journal write buckets include create/open and payload writes.
 * journal_read covers open/read/close. journal_unlink covers the checked
 * remove including active-file alias lookups. Each counts failed attempts. */
typedef struct {
    mt_sd_profile_sample_t temp_write, temp_sync, journal_write, journal_sync;
    mt_sd_profile_sample_t temp_unlink, journal_read, image_write, image_sync, journal_unlink;
    mt_sd_sync_detail_t temp_detail, journal_detail, image_detail;
} mt_sd_write_profile_t;
/* CPU0's synchronous IIgs sector commit scopes these counters to its own
 * filesystem calls. Pass NULL to end the scope before returning to service. */
void mt_sd_storage_write_profile(mt_sd_write_profile_t *samples,
                                 uint64_t (*timer)(void *), void *context);
#endif
mt_sd_result_t mt_sd_storage_unmount(void);
/* USB export owns the card exclusively. Acquire refuses live files/callbacks
 * and unregisters FatFs. Release follows USB DMA stop and successful CTRL_SYNC;
 * failed remount retains the lease and blocks all local filesystem access. */
mt_sd_result_t mt_sd_storage_external_acquire(void);
mt_sd_result_t mt_sd_storage_external_release(void);
bool mt_sd_storage_external_active(void);
/* Ensure a directory through the existing mount/owner; an existing ordinary
 * file at the path is an error. */
mt_sd_result_t mt_sd_storage_ensure_directory(const char *path);

/* Managed synchronous files share the same FatFs owner. A maximum of 24 may
 * stay open. Unmount refuses open files; callers close them before switching
 * cores. Duplicate access involving a writer, and rename/remove of open files,
 * are rejected. Text and binary modes both preserve bytes on disk.
 * r/w/a with optional b and + follow C stdio creation/access semantics.
 * x (optionally b) creates a new file and never truncates an existing file.
 * Writes sync before returning; they are not journaled atomic replacements. */
typedef struct mt_sd_file mt_sd_file_t;
typedef struct mt_sd_directory mt_sd_directory_t;
typedef struct {
    char name[256];
    char short_name[13];
    uint64_t size;
    uint16_t date,time;
    uint8_t attributes;
} mt_sd_info_t;
/* Bounded directory iteration shares the storage lease with managed files.
 * next returns an empty name at EOF. Callers must close before USB handoff. */
mt_sd_result_t mt_sd_directory_open(const char *,mt_sd_directory_t **);
mt_sd_result_t mt_sd_directory_next(mt_sd_directory_t *,mt_sd_info_t *);
mt_sd_result_t mt_sd_directory_close(mt_sd_directory_t *);
mt_sd_result_t mt_sd_file_stat(const char *,mt_sd_info_t *);
bool mt_sd_result_is_missing(mt_sd_result_t result);
/* Change FAT read-only/hidden/archive flags through the managed owner. */
mt_sd_result_t mt_sd_file_attributes(const char *, uint8_t attributes, uint8_t mask);
/* Resolve existing FAT long/short-name aliases component by component.
 * Input is an absolute one-volume path without dot components. Missing
 * components retain their spelling for creation; I/O failures remain errors.
 * Trailing spaces/dots are rejected before FatFs can silently normalize them.
 * Does not open files or acquire another storage owner. Output may alias input. */
mt_sd_result_t mt_sd_file_canonical_path(const char *,char *,size_t);
/* FatFs-compatible low-five-bit open mode, preserving OPEN_ALWAYS without
 * stdio append semantics. Same ownership/limit checks as ordinary open. */
mt_sd_result_t mt_sd_file_open_flags(const char *,uint8_t,mt_sd_file_t **);
/* Read-only ownership query. exclusive=true detects any managed handle;
 * false detects writers. It neither opens nor modifies the target. */
bool mt_sd_file_path_busy(const char *path, bool exclusive);
mt_sd_result_t mt_sd_file_open(const char *path, const char *mode, mt_sd_file_t **file);
mt_sd_result_t mt_sd_file_read(mt_sd_file_t *file, void *data, size_t capacity);
mt_sd_result_t mt_sd_file_write(mt_sd_file_t *file, const void *data, size_t size);
/* Streaming temporary files may defer synchronization until close. Each
 * write still reports short writes/errors; a successful close is required
 * before renaming the temporary file to its final name. */
mt_sd_result_t mt_sd_file_write_buffered(mt_sd_file_t *file, const void *data, size_t size);
/* Durable preallocated journal write. Uses the journal write and sync buckets
 * of the currently selected SmartPort profile. */
mt_sd_result_t mt_sd_file_write_journal(mt_sd_file_t *file, const void *data, size_t size);
/* Durably overwrite complete sectors inside an exclusively held journal whose
 * full allocation, valid length and directory entry were published before
 * this handle was opened. The caller owns the record layout and replay. */
mt_sd_result_t mt_sd_file_overwrite_journal_data(mt_sd_file_t *file, uint64_t allocated_size,
                                                 uint64_t offset, const void *data, size_t size);
/* Mark the handle as a journal before writing its preallocated record slots. */
void mt_sd_file_mark_journal(mt_sd_file_t *file);
mt_sd_result_t mt_sd_file_sync(mt_sd_file_t *file);
/* SD CID, volume/creation timestamp tag and file start cluster. */
bool mt_sd_file_identity(const mt_sd_file_t *file, uint8_t id[24]);
mt_sd_result_t mt_sd_file_seek(mt_sd_file_t *file, int64_t offset, int origin);
/* Map a fixed-size file for fast seeks. Caller owns the words until close.
 * A fragmented file exceeding capacity keeps ordinary seeking (size=0).
 * On success size is the number of mapped extents. */
mt_sd_result_t mt_sd_file_map_fixed(mt_sd_file_t *file,uint32_t *words,unsigned capacity);
int64_t mt_sd_file_tell(const mt_sd_file_t *file);
int mt_sd_file_eof(const mt_sd_file_t *file); /* 0/1; -1 invalid handle */
mt_sd_result_t mt_sd_file_close(mt_sd_file_t *file);
/* On sync or close failure the caller keeps ownership and may retry. */
mt_sd_result_t mt_sd_file_close_retryable(mt_sd_file_t *file);
mt_sd_result_t mt_sd_file_remove(const char *path);
mt_sd_result_t mt_sd_file_rename(const char *old_path, const char *new_path);

const char *mt_sd_status_name(mt_sd_status_t status);

/* Read the initialized shared SD driver's cached CID; no card command and
 * no second controller instance. Refused during external ownership. */
bool mt_sd_storage_card_identity(uint8_t identity[16]);

#endif
