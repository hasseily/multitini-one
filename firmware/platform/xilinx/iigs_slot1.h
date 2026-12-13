/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef MULTITINI_IIGS_SLOT1_H
#define MULTITINI_IIGS_SLOT1_H
#include "multitini_core_link.h"
#include "multitini_text_reader.h"
#include <stdbool.h>

#define MT_IIGS_ETHERNET 1U
#define MT_IIGS_PRINTER 2U
#define MT_PRINTOUTS "0:/printouts"

void mt_slot1_init(mt_core_link_t *link, uint8_t options);
bool mt_slot1_present(void);
void mt_slot1_apply(uint8_t options);
const char *mt_slot1_poll(uint32_t now);
bool mt_slot1_finish(void);
const char *mt_slot1_status(void);
bool mt_printout_name(const char *name);
bool mt_printout_preview(mt_text_reader_t *reader, const char *path);
#endif
