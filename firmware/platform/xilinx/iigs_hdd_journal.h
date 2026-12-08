/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef MULTITINI_IIGS_HDD_JOURNAL_H
#define MULTITINI_IIGS_HDD_JOURNAL_H

#include "sd_storage.h"

#define MT_IIGS_HDD_JOURNAL_ENTRIES 64U
#define MT_IIGS_HDD_JOURNAL_SLOT_BYTES 1024U
#define MT_IIGS_HDD_JOURNAL_BYTES ((2U+MT_IIGS_HDD_JOURNAL_ENTRIES)*MT_IIGS_HDD_JOURNAL_SLOT_BYTES)
#define MT_HDD_JOURNAL_MAX_PATH 424U /* Bytes available in a checksummed header. */

typedef enum {
    MT_HDD_PREPARE, MT_HDD_APPEND, MT_HDD_CHECKPOINT,
    MT_HDD_IMAGE_WRITE, MT_HDD_IMAGE_SYNC, MT_HDD_HEADER_SYNC,
    MT_HDD_PAYLOAD_CRC, MT_HDD_RECORD_PACK, MT_HDD_RECORD_SEAL, MT_HDD_APPEND_IO,
    MT_HDD_RAM_PUBLISH, MT_HDD_RUN_SCAN, MT_HDD_HEADER_ENCODE, MT_HDD_HEADER_IO,
    MT_HDD_STAGE_COUNT
} mt_hdd_journal_stage_t;

/* Optional per-drive observer. The last three stages are inside CHECKPOINT.
 * Report attempted operations and successfully completed bytes. */
typedef struct {
    uint64_t (*now)(void);
    void (*record)(mt_hdd_journal_stage_t stage,uint64_t ticks,size_t bytes);
#if MT_SD_SYNC_PROFILE
    void (*scope)(mt_sd_trace_scope_t scope);
    void (*operation_start)(uint32_t lba,unsigned sectors,uint64_t start);
    void (*operation_end)(bool checkpoint,uint64_t ticks);
#endif
} mt_hdd_journal_observer_t;

/* CPU0 owns one zero-initialized instance per HDD. The image handle stays
 * owned by the caller until journal close succeeds. */
typedef struct {
    mt_sd_file_t *image,*file;
    const mt_hdd_journal_observer_t *observer;
    char path[512];
    uint64_t file_size,data_offset,data_size,watermark;
    uint8_t identity[24];
    uint32_t binding;
    unsigned count,superblock;
    bool writable,opened,uncertain,published,amiga;
    uint32_t lbas[MT_IIGS_HDD_JOURNAL_ENTRIES];
    uint8_t sectors[MT_IIGS_HDD_JOURNAL_ENTRIES][512];
} mt_iigs_hdd_journal_t;

/* Storage BSP callback. All physical writes within these synchronous
 * operations require checked card completion before any later command. */
int mt_smartport_durable_write_active(void);

mt_sd_result_t iigs_hdd_journal_open(mt_iigs_hdd_journal_t *j,mt_sd_file_t *image,
    const char *canonical_path,uint64_t file_size,uint64_t data_offset,uint64_t data_size,bool writable);
mt_sd_result_t amiga_hdd_journal_open(mt_iigs_hdd_journal_t *j,mt_sd_file_t *image,
    const char *canonical_path,uint64_t file_size,bool writable);
mt_sd_result_t iigs_hdd_journal_write(mt_iigs_hdd_journal_t *j,uint32_t lba,const uint8_t data[512]);
/* Consecutive sectors from one ATA command. A group becomes recoverable
 * only when its leader is durable, after all follower records. */
mt_sd_result_t amiga_hdd_journal_write_many(mt_iigs_hdd_journal_t *j,uint32_t lba,
                                            const uint8_t *data,unsigned sectors);
/* A successful miss leaves the destination alone: read the image normally. */
mt_sd_result_t iigs_hdd_journal_read(mt_iigs_hdd_journal_t *j,uint32_t lba,uint8_t data[512],bool *found);
mt_sd_result_t iigs_hdd_journal_checkpoint(mt_iigs_hdd_journal_t *j);
/* Failed open leaves records untouched. Close retries any unreleased handle.
 * Failed close after a successful open retains the journal for another try. */
mt_sd_result_t iigs_hdd_journal_close(mt_iigs_hdd_journal_t *j);

#endif
