/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef MULTITINI_IIGS_HDD_JOURNAL_H
#define MULTITINI_IIGS_HDD_JOURNAL_H

#include "sd_storage.h"

#define MT_IIGS_HDD_JOURNAL_ENTRIES 64U
#define MT_IIGS_HDD_JOURNAL_SLOT_BYTES 1024U
#define MT_IIGS_HDD_JOURNAL_BYTES ((2U+MT_IIGS_HDD_JOURNAL_ENTRIES)*MT_IIGS_HDD_JOURNAL_SLOT_BYTES)

/* CPU0 owns one zero-initialized instance per HDD. The image handle stays
 * owned by the caller until journal close succeeds. */
typedef struct {
    mt_sd_file_t *image,*file;
    char path[512];
    uint64_t file_size,data_offset,data_size,watermark;
    uint8_t identity[24];
    uint32_t binding;
    unsigned count,superblock;
    bool writable,opened,uncertain,published;
    uint32_t lbas[MT_IIGS_HDD_JOURNAL_ENTRIES];
    uint8_t sectors[MT_IIGS_HDD_JOURNAL_ENTRIES][512];
} mt_iigs_hdd_journal_t;

/* Storage BSP callback. All physical writes within these synchronous
 * operations require checked card completion before any later command. */
int mt_smartport_durable_write_active(void);

mt_sd_result_t iigs_hdd_journal_open(mt_iigs_hdd_journal_t *j,mt_sd_file_t *image,
    const char *canonical_path,uint64_t file_size,uint64_t data_offset,uint64_t data_size,bool writable);
mt_sd_result_t iigs_hdd_journal_write(mt_iigs_hdd_journal_t *j,uint32_t lba,const uint8_t data[512]);
/* A successful miss leaves the destination alone: read the image normally. */
mt_sd_result_t iigs_hdd_journal_read(mt_iigs_hdd_journal_t *j,uint32_t lba,uint8_t data[512],bool *found);
mt_sd_result_t iigs_hdd_journal_checkpoint(mt_iigs_hdd_journal_t *j);
/* Failed open leaves records untouched. Close retries any unreleased handle.
 * Failed close after a successful open retains the journal for another try. */
mt_sd_result_t iigs_hdd_journal_close(mt_iigs_hdd_journal_t *j);

#endif
