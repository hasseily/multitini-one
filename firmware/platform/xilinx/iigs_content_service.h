/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef MULTITINI_IIGS_CONTENT_SERVICE_H
#define MULTITINI_IIGS_CONTENT_SERVICE_H
#include "multitini_core_link.h"
#include "multitini_iigs_content.h"
#include "sd_storage.h"
#if MT_SD_SYNC_PROFILE
typedef struct {
    bool running;
    unsigned unit;
    uint64_t elapsed_ticks,total_ticks,max_ticks,writes_ok,writes_error;
    mt_sd_profile_sample_t fifo,completion;
    mt_sd_write_profile_t fs;
} mt_iigs_write_profile_t;
/* Unit 0 covers all SmartPort HDDs, units 1..8 select one. Times are raw
 * ticks from the supplied monotonic clock. total_ticks sums active service
 * through the first completion submission; counters reflect the media result.
 * A deferred completion retry and guest time between requests are outside it. */
int iigs_content_service_write_profile_start(unsigned unit,uint64_t (*timer)(void *),void *context);
void iigs_content_service_write_profile_stop(void);
void iigs_content_service_write_profile_get(mt_iigs_write_profile_t *out);
#endif
/* content_root is the package's /media folder; ROMs use sibling /roms. */
void iigs_content_service_init(mt_core_link_t *, const char *content_root, mt_link_progress_fn, void *);
int iigs_content_service_boot(void);
void iigs_content_service_set_timestamp(uint32_t timestamp);
void iigs_content_service_poll(void);
int iigs_content_service_mount(unsigned drive, const char *name);
int iigs_content_service_eject(unsigned drive);
int iigs_content_service_prepare_reset(void);
int iigs_content_service_resume_after_reset(void);
int iigs_content_service_shutdown(void);
int iigs_content_service_retry(void);
int iigs_content_service_configure(const mt_iigs_config_t *config);
int iigs_content_service_pram(bool save);
const mt_iigs_config_t *iigs_content_service_config(void);
uint32_t iigs_content_service_speed_mask(void);
uint32_t iigs_content_service_accel_caps(void);
bool iigs_content_service_fast_floppy_supported(void);
bool iigs_content_service_border_supported(void);
uint8_t iigs_content_service_border(void);
bool iigs_content_service_flood(void);
int iigs_content_service_set_border(uint8_t color,bool flood);
uint8_t iigs_content_service_slot1(void);
int iigs_content_service_set_slot1(uint8_t options);
uint16_t iigs_content_service_mouse_sensitivity(void);
int iigs_content_service_set_mouse_sensitivity(uint16_t percent);
const char *iigs_content_service_name(unsigned drive);
bool iigs_content_service_read_only(unsigned drive);
const char *iigs_content_service_error(void);
/* Cumulative serviced block reads and writes for one drive. */
void iigs_content_service_activity(unsigned drive,uint32_t *reads,uint32_t *writes);
bool iigs_content_service_ready(void);
bool iigs_content_service_faulted(void);
#endif
