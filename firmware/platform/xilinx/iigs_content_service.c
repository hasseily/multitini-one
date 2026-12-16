/* SPDX-License-Identifier: GPL-3.0-only */
#include "iigs_content_service.h"
#include "iigs_hdd_journal.h"
#include "pl_loader.h"
#include "sd_storage.h"
#include "multitini_iigs_hid_input.h"
#include <ctype.h>
#include <stdio.h>
#include <string.h>
#define GS_POLLS UINT32_C(100000)
#define GS_PATH 256U
#define GS_NAME (MT_IIGS_MEDIA_NAME_MAX+1U)
#define GS_JOURNAL_BYTES (32U+MT_IIGS_SECTOR_BYTES)
#define GS_SETTINGS_BYTES (24U+MT_IIGS_DRIVE_COUNT*GS_NAME)
#define GS_LEGACY_SETTINGS_BYTES (24U+4U*GS_NAME)
#define GS_RAW_JOURNAL_BYTES (64U+MT_IIGS_FLOPPY_TRACK_BYTES)
typedef struct {
    mt_sd_file_t *file;
    mt_iigs_media_info_t info;
    uint64_t file_size;
    uint32_t generation;
    bool mounted;
    bool eject_drained;
    bool forget_on_eject;
    mt_iigs_hdd_journal_t *wal;
    bool journal_pending;
    bool woz_crc_disabled;
    int cached_track;
    uint32_t raw_received;
    bool raw_pending;
    uint64_t wire_size;
    char name[GS_NAME], path[GS_PATH], journal[GS_PATH], recovery[GS_PATH];
    char raw_journal[GS_PATH], raw_recovery[GS_PATH];
} gs_drive_t;
static mt_core_link_t *link;
static mt_link_progress_fn progress;
static void *progress_context;
static gs_drive_t drives[MT_IIGS_DRIVE_COUNT];
static mt_iigs_hdd_journal_t hdd_journals[MT_IIGS_HDD_COUNT],floppy_handoff;
static char root[128], rom_root[128], error[128];
static uint8_t rom_buffer[MT_SIZE_IIGS_ROM3], pram[1024], sector[512];
static uint8_t journal_wire[GS_JOURNAL_BYTES], settings_wire[GS_SETTINGS_BYTES];
static uint8_t raw_tracks[2][MT_IIGS_FLOPPY_TRACK_BYTES];
static uint8_t raw_wire[GS_RAW_JOURNAL_BYTES],raw_decoded[MT_IIGS_FLOPPY_RAW_TRACK_BYTES];
static uint8_t raw_header[MT_IIGS_FLOPPY_HEADER_BYTES],staged_sector[512];
static char remembered[MT_IIGS_DRIVE_COUNT][GS_NAME];
static mt_iigs_config_t config;
static uint16_t mouse_sensitivity;
static uint8_t slot1_options;
static uint8_t border_color; /* 0 follows PRAM, 1..16 select GS colors 0..15. */
static bool flood, border_supported;
static uint8_t rom_defaults[0x5a], applied_border, system_border;
static uint32_t accel_caps;
static uint32_t next_generation, pram_generation, seen_id, seen_generation;
static uint32_t completion_id, completion_status, completion_blocks, completion_generation;
static unsigned completion_slot;
static bool completion_writing;
static uint32_t pram_completions[2];
static uint32_t pram_operation_before;
static bool pram_operation_pending,pram_operation_save;
static bool ready, faulted, seen, completion_pending, pram_mounted, pram_exists, reset_pending;
static bool media_target_drain_supported;
static bool fast_floppy_supported;
static bool staged_write;
static uint32_t staged_id, staged_generation;
static uint32_t activity_reads[MT_IIGS_DRIVE_COUNT], activity_writes[MT_IIGS_DRIVE_COUNT];
#if MT_SD_SYNC_PROFILE
static mt_iigs_write_profile_t write_profile;
static uint64_t (*write_clock)(void *);
static void *write_clock_context;
static uint64_t write_profile_started;

int iigs_content_service_write_profile_start(unsigned unit,uint64_t (*timer)(void *),void *context)
{
    if(write_profile.running || timer==NULL || unit>MT_IIGS_HDD_COUNT)return -1;
    memset(&write_profile,0,sizeof(write_profile));
    write_clock=timer; write_clock_context=context; write_profile_started=timer(context);
    write_profile.unit=unit; write_profile.running=true;
    return 0;
}
void iigs_content_service_write_profile_stop(void)
{
    if(!write_profile.running)return;
    write_profile.elapsed_ticks=write_clock(write_clock_context)-write_profile_started;
    write_profile.running=false; write_clock=NULL; write_clock_context=NULL;
}
void iigs_content_service_write_profile_get(mt_iigs_write_profile_t *out)
{
    if(out==NULL)return;
    *out=write_profile;
    if(out->running)out->elapsed_ticks=write_clock(write_clock_context)-write_profile_started;
}
static void profile_phase(mt_sd_profile_sample_t *sample,uint64_t start)
{
    sample->ticks+=write_clock(write_clock_context)-start;
    ++sample->calls;
}
#endif
static uint32_t crc32(const uint8_t *p,size_t n)
{
    uint32_t c=UINT32_MAX;
    for(size_t i=0U;i<n;++i) {
        c^=p[i];
        for(unsigned b=0U;b<8U;++b)c=(c>>1)^((0U-(c&1U))&UINT32_C(0xedb88320));
    }
    return ~c;
}
static uint32_t le32(const uint8_t *p)
{ return (uint32_t)p[0]|(uint32_t)p[1]<<8|(uint32_t)p[2]<<16|(uint32_t)p[3]<<24; }
static void store32(uint8_t *p,uint32_t v)
{ for(unsigned i=0U;i<4U;++i)p[i]=(uint8_t)(v>>(i*8U)); }
static void tick(void) { if(progress!=NULL)progress(progress_context); }
static int fail(const char *text)
{ (void)snprintf(error,sizeof(error),"%s",text); faulted=true; return -1; }
static int sd_fail(mt_sd_result_t result)
{ return fail(mt_sd_status_name(result.status)); }
static int require_safe_media(void)
{
    if(media_target_drain_supported)return 0;
    ready=false;
    return fail("Update IIgs core for safe media changes");
}
static bool safe_name(const char *name)
{
    return mt_iigs_media_path_valid(name);
}
static bool path(char *out,const char *name)
{ return snprintf(out,GS_PATH,"%s/%s",root,name)>0 && strlen(root)+strlen(name)+2U<=GS_PATH; }
static mt_link_result_t command(uint32_t opcode,uint32_t a,uint32_t b,uint32_t c,uint32_t d)
{
    const uint32_t args[4]={a,b,c,d};
    for(unsigned attempt=0U;attempt<16U;++attempt) {
        mt_command_response_t response={0};
        mt_link_result_t r=mt_core_link_command(link,opcode,args,GS_POLLS,progress,progress_context,&response);
        if(r!=MT_LINK_REMOTE_ERROR || response.status!=MT_RESPONSE_BUSY)return r;
    }
    return MT_LINK_TIMEOUT;
}
static uint32_t generation(void)
{ uint32_t g=next_generation++; if(g==0U)g=next_generation++; return g; }
static void normalize_config(mt_iigs_config_t *value)
{
    /* None is a stock machine, including older records that stored a turbo
     * speed independently of the software-visible accelerator card. */
    if(value->card==2U)value->speed=0U;
}
static int send_config(const mt_iigs_config_t *c)
{
    uint8_t wire[MT_IIGS_CONFIG_BYTES];
    mt_iigs_config_encode(c,wire);
    /* Keep the saved preference when using an older FPGA, but never transmit
     * its formerly reserved bit unless the active image advertises support. */
    if(!fast_floppy_supported)wire[3]&=(uint8_t)~MT_IIGS_FLAG_FAST_FLOPPY;
    const mt_link_result_t r=mt_core_link_stream(link,MT_LOAD_IIGS_CONFIG,wire,sizeof(wire),GS_POLLS,progress,progress_context);
    return r==MT_LINK_OK ? 0:fail(mt_link_result_name(r));
}
static int settings_save(void)
{
    char target[GS_PATH], journal[GS_PATH];
    if(!path(target,"gs-settings.bin") || !path(journal,"gs-settings.bin.mtj"))return fail("Settings path too long");
    memset(settings_wire,0,sizeof(settings_wire));
    memcpy(settings_wire,"MTGSSET2",8U);
    mt_iigs_config_t saved=config; saved.timestamp=0U; saved.pulses&=1U;
    mt_iigs_config_encode(&saved,settings_wire+8U);
    /* ARM-only setting in a formerly zero byte. Legacy zero means 100%. */
    settings_wire[17]=(uint8_t)(mouse_sensitivity/25U);
    settings_wire[18]=slot1_options;
    settings_wire[19]=(uint8_t)(border_color|(flood ? 0x20U:0U));
    for(unsigned i=0U;i<MT_IIGS_DRIVE_COUNT;++i)
        memcpy(settings_wire+24U+i*GS_NAME,remembered[i],GS_NAME);
    /* Reserved config bytes12..15 carry the enclosing record checksum. */
    store32(settings_wire+20U,crc32(settings_wire,sizeof(settings_wire)));
    mt_sd_result_t r=mt_sd_storage_journal_replace(target,journal,settings_wire,sizeof(settings_wire));
    return r.status==MT_SD_OK ? 0:sd_fail(r);
}
static void settings_load(void)
{
    char target[GS_PATH], journal[GS_PATH]; bool found=false;
    if(!path(target,"gs-settings.bin") || !path(journal,"gs-settings.bin.mtj"))return;
    mt_sd_result_t r=mt_sd_storage_journal_recover(target,journal,settings_wire,sizeof(settings_wire));
    if(r.status!=MT_SD_OK) { (void)sd_fail(r); return; }
    memset(settings_wire,0,sizeof(settings_wire));
    r=mt_sd_storage_read_file_optional_max(target,settings_wire,sizeof(settings_wire),&found);
    if(r.status!=MT_SD_OK) { (void)sd_fail(r); return; }
    if(!found)return;
    const bool legacy=r.size==GS_LEGACY_SETTINGS_BYTES && memcmp(settings_wire,"MTGSSET1",8U)==0;
    const bool current=r.size==sizeof(settings_wire) && memcmp(settings_wire,"MTGSSET2",8U)==0;
    if(!legacy && !current) { (void)fail("Apple IIgs settings size or version invalid"); return; }
    const unsigned saved_drives=legacy ? 4U:MT_IIGS_DRIVE_COUNT;
    uint32_t saved_crc=le32(settings_wire+20U); store32(settings_wire+20U,0U);
    mt_iigs_config_t candidate={settings_wire[8],settings_wire[9],settings_wire[10],settings_wire[11],0U,settings_wire[16]};
    const uint16_t candidate_mouse=settings_wire[17]==0U ? 100U:(uint16_t)((uint16_t)settings_wire[17]*25U);
    if(crc32(settings_wire,r.size)!=saved_crc ||
        !mt_iigs_config_valid(&candidate) || candidate.card==1U || (candidate.pulses&~1U)!=0U ||
        !mt_iigs_mouse_sensitivity_valid(candidate_mouse)) {
        (void)fail("Apple IIgs settings checksum or values invalid"); return;
    }
    for(unsigned i=0U;i<saved_drives;++i) {
        const char *name=(const char *)settings_wire+24U+i*GS_NAME;
        if(memchr(name,0,GS_NAME)==NULL || (name[0]!='\0' && !safe_name(name))) {
            (void)fail("Apple IIgs remembered media name invalid"); return;
        }
    }
    normalize_config(&candidate);
    config=candidate;
    mouse_sensitivity=candidate_mouse;
    if(current) {
        slot1_options=settings_wire[18]&3U;
        if((settings_wire[19]&0xdfU)<=16U) {
            border_color=settings_wire[19]&31U;
            flood=(settings_wire[19]&0x20U)!=0U;
        }
    }
    for(unsigned i=0U;i<saved_drives;++i)memcpy(remembered[i],settings_wire+24U+i*GS_NAME,GS_NAME);
}
/* Legacy single-sector redo, still used by WOZ, raw floppy and 2MG images. */
static int apply_journal(gs_drive_t *d)
{
    bool found=false;
    d->journal_pending=true;
    mt_sd_result_t r=mt_sd_storage_journal_recover(d->journal,d->recovery,journal_wire,sizeof(journal_wire));
    if(r.status!=MT_SD_OK)return sd_fail(r);
    r=mt_sd_storage_read_file_optional_exact(d->journal,journal_wire,sizeof(journal_wire),&found);
    if(r.status!=MT_SD_OK)return sd_fail(r);
    if(!found) { d->journal_pending=false; return 0; }
    const uint32_t checksum=le32(journal_wire+28U); store32(journal_wire+28U,0U);
    const uint64_t offset=(uint64_t)le32(journal_wire+8U)|((uint64_t)le32(journal_wire+12U)<<32);
    const uint64_t image_size=(uint64_t)le32(journal_wire+16U)|((uint64_t)le32(journal_wire+20U)<<32);
    const uint32_t count=le32(journal_wire+24U);
    if(memcmp(journal_wire,"MTGSBLK1",8U)!=0 || crc32(journal_wire,sizeof(journal_wire))!=checksum ||
        image_size!=d->file_size || count==0U || count>512U || offset>d->file_size ||
        count>d->file_size-offset)return fail("Disk sector journal invalid; retained for recovery");
    r=mt_sd_file_seek(d->file,(int64_t)offset,SEEK_SET); if(r.status!=MT_SD_OK)return sd_fail(r);
    r=mt_sd_file_write(d->file,journal_wire+32U,count); if(r.status!=MT_SD_OK)return sd_fail(r);
    r=mt_sd_file_remove(d->journal);
    if(r.status!=MT_SD_OK)return sd_fail(r);
    d->journal_pending=false; return 0;
}
static int write_sector(gs_drive_t *d,uint64_t offset,size_t count)
{
    memset(journal_wire,0,sizeof(journal_wire)); memcpy(journal_wire,"MTGSBLK1",8U);
    store32(journal_wire+8U,(uint32_t)offset); store32(journal_wire+12U,(uint32_t)(offset>>32));
    store32(journal_wire+16U,(uint32_t)d->file_size); store32(journal_wire+20U,(uint32_t)(d->file_size>>32));
    store32(journal_wire+24U,(uint32_t)count); memcpy(journal_wire+32U,sector,count);
    store32(journal_wire+28U,crc32(journal_wire,sizeof(journal_wire)));
    d->journal_pending=true;
    mt_sd_result_t r=mt_sd_storage_journal_replace(d->journal,d->recovery,journal_wire,sizeof(journal_wire));
    if(r.status!=MT_SD_OK)return sd_fail(r);
    return apply_journal(d);
}
static int disable_woz_crc(gs_drive_t *d)
{
    if(d->info.kind!=MT_IIGS_MEDIA_WOZ || d->woz_crc_disabled)return 0;
    uint8_t request_data[512]; memcpy(request_data,sector,sizeof(request_data));
    const size_t count=d->file_size<512U ? (size_t)d->file_size:512U;
    mt_sd_result_t sd=mt_sd_file_seek(d->file,0,SEEK_SET);
    if(sd.status==MT_SD_OK)sd=mt_sd_file_read(d->file,sector,count);
    int result;
    if(sd.status!=MT_SD_OK || sd.size!=count)result=sd_fail(sd);
    else {
        memset(sector+8U,0,4U);
        result=write_sector(d,0U,count);
        if(result==0)d->woz_crc_disabled=true;
    }
    memcpy(sector,request_data,sizeof(request_data)); return result;
}
static uint8_t *raw_track_buffer(const gs_drive_t *d)
{ return raw_tracks[d==&drives[2] ? 0U:1U]; }
/* The FPGA saves a complete track in ascending 512-byte blocks. Every block
 * acknowledgement owns a synced snapshot of the whole bitstream. Keep it
 * until every decoded raw sector has also been journaled and synced. */
static int raw_commit(gs_drive_t *d)
{
    mt_iigs_floppy_track_t t;
    if(d->cached_track<0 || !mt_iigs_floppy_track(d->info.raw_format,(unsigned)d->cached_track,&t) ||
        !mt_iigs_floppy_decode(d->info.raw_format,(unsigned)d->cached_track,raw_track_buffer(d),raw_decoded))
        return fail("Raw floppy track cannot decode; .gsraw retained");
    for(unsigned i=0U;i<t.raw_bytes;i+=512U) {
        const uint64_t offset=d->info.offset+t.raw_offset+i;
        mt_sd_result_t r=mt_sd_file_seek(d->file,(int64_t)offset,SEEK_SET);
        if(r.status==MT_SD_OK)r=mt_sd_file_read(d->file,sector,sizeof(sector));
        if(r.status!=MT_SD_OK)return sd_fail(r);
        if(r.size!=sizeof(sector))return fail("Raw floppy read was short");
        if(memcmp(sector,raw_decoded+i,512U)!=0) {
            memcpy(sector,raw_decoded+i,512U);
            if(write_sector(d,offset,512U)!=0)return -1;
        }
        tick();
    }
    const mt_sd_result_t r=mt_sd_file_remove(d->raw_journal);
    if(r.status!=MT_SD_OK)return sd_fail(r);
    d->raw_pending=false; d->raw_received=0U; return 0;
}
static int raw_recover(gs_drive_t *d)
{
    bool found=false;
    mt_sd_result_t r=mt_sd_storage_journal_recover(d->raw_journal,d->raw_recovery,raw_wire,sizeof(raw_wire));
    if(r.status==MT_SD_OK)r=mt_sd_storage_read_file_optional_exact(d->raw_journal,raw_wire,sizeof(raw_wire),&found);
    if(r.status!=MT_SD_OK)return sd_fail(r);
    if(!found)return 0;
    const uint32_t checksum=le32(raw_wire+44U); store32(raw_wire+44U,0U);
    mt_iigs_floppy_track_t t;
    const uint64_t file_size=(uint64_t)le32(raw_wire+8U)|((uint64_t)le32(raw_wire+12U)<<32U);
    const uint64_t offset=(uint64_t)le32(raw_wire+16U)|((uint64_t)le32(raw_wire+20U)<<32U);
    const uint64_t size=(uint64_t)le32(raw_wire+24U)|((uint64_t)le32(raw_wire+28U)<<32U);
    if(memcmp(raw_wire,"MTGSRAW1",8U)!=0 || crc32(raw_wire,sizeof(raw_wire))!=checksum ||
        file_size!=d->file_size || offset!=d->info.offset || size!=d->info.size ||
        raw_wire[32]!=d->info.raw_format || !mt_iigs_floppy_track(d->info.raw_format,raw_wire[33],&t) ||
        t.bit_count!=le32(raw_wire+36U) || (le32(raw_wire+40U)&~((UINT32_C(1)<<t.block_count)-1U))!=0U)
        return fail("Raw floppy journal invalid; retained for recovery");
    d->cached_track=raw_wire[33]; d->raw_pending=true; d->raw_received=le32(raw_wire+40U);
    memcpy(raw_track_buffer(d),raw_wire+64U,MT_IIGS_FLOPPY_TRACK_BYTES);
    /* A power cut can interrupt the FPGA's track transfer. Replay only a
     * fully decodable snapshot; an incomplete field must never zero a sector. */
    return raw_commit(d);
}
static int raw_select_track(gs_drive_t *d,unsigned track)
{
    if(d->cached_track==(int)track)return 0;
    if(d->raw_pending)return fail("Raw floppy track flush incomplete; .gsraw retained");
    mt_iigs_floppy_track_t t;
    if(!mt_iigs_floppy_track(d->info.raw_format,track,&t))return fail("Invalid raw floppy track");
    mt_sd_result_t r=mt_sd_file_seek(d->file,(int64_t)(d->info.offset+t.raw_offset),SEEK_SET);
    if(r.status==MT_SD_OK)r=mt_sd_file_read(d->file,raw_decoded,t.raw_bytes);
    if(r.status!=MT_SD_OK)return sd_fail(r);
    if(r.size!=t.raw_bytes)return fail("Raw floppy read was short");
    if(!mt_iigs_floppy_encode(d->info.raw_format,track,raw_decoded,raw_track_buffer(d)))
        return fail("Raw floppy track encode failed");
    d->cached_track=(int)track; return 0;
}
static int raw_sector(gs_drive_t *d,uint32_t lba,bool writing)
{
    if(lba<3U) {
        if(writing)return fail("Raw floppy metadata is fixed");
        if(!mt_iigs_floppy_header(d->info.raw_format,d->info.writable,raw_header))return fail("Invalid raw floppy format");
        memcpy(sector,raw_header+lba*512U,512U); return 0;
    }
    const unsigned slots=d->info.raw_format==MT_IIGS_RAW_PRODOS35 ? 20U:13U;
    const unsigned track=(lba-3U)/slots,block=(lba-3U)%slots;
    mt_iigs_floppy_track_t t;
    if(!mt_iigs_floppy_track(d->info.raw_format,track,&t))return fail("Invalid raw floppy track");
    if(block>=t.block_count) {
        if(writing)return fail("Raw floppy padding is read-only");
        memset(sector,0,sizeof(sector)); return 0;
    }
    if(raw_select_track(d,track)!=0)return -1;
    if(!writing) { memcpy(sector,raw_track_buffer(d)+block*512U,512U); return 0; }
    memcpy(raw_track_buffer(d)+block*512U,sector,512U);
    d->raw_received|=UINT32_C(1)<<block;
    memset(raw_wire,0,sizeof(raw_wire)); memcpy(raw_wire,"MTGSRAW1",8U);
    store32(raw_wire+8U,(uint32_t)d->file_size); store32(raw_wire+12U,(uint32_t)(d->file_size>>32U));
    store32(raw_wire+16U,(uint32_t)d->info.offset); store32(raw_wire+20U,(uint32_t)(d->info.offset>>32U));
    store32(raw_wire+24U,(uint32_t)d->info.size); store32(raw_wire+28U,(uint32_t)(d->info.size>>32U));
    raw_wire[32]=d->info.raw_format; raw_wire[33]=(uint8_t)track;
    store32(raw_wire+36U,t.bit_count); store32(raw_wire+40U,d->raw_received);
    memcpy(raw_wire+64U,raw_track_buffer(d),MT_IIGS_FLOPPY_TRACK_BYTES);
    store32(raw_wire+44U,crc32(raw_wire,sizeof(raw_wire)));
    const mt_sd_result_t r=mt_sd_storage_journal_replace(d->raw_journal,d->raw_recovery,raw_wire,sizeof(raw_wire));
    if(r.status!=MT_SD_OK)return sd_fail(r);
    d->raw_pending=true;
    if(d->raw_received==((UINT32_C(1)<<t.block_count)-1U))return raw_commit(d);
    return 0;
}
/* The ROM programs C034 from battery RAM at startup. Override only the
 * transferred copy so later guest writes (including raster effects) are real.
 * The ROM checksum rotates and adds overlapping words from FA down to 00. */
static uint32_t pram_checksum(const uint8_t *p)
{
    uint32_t sum=0U;
    for(int i=0xfa;i>=0;--i) {
        const uint32_t word=(uint32_t)p[i]|((uint32_t)p[i+1]<<8U);
        sum=(((sum<<1U)|(sum>>15U))+word)&0xffffU;
    }
    return sum|((sum^0xaaaaU)<<16U);
}
static void prepare_pram(const uint8_t *saved)
{
    memcpy(sector,saved,sizeof(sector));
    applied_border=0U;
    if(!border_supported || border_color==0U)return;
    if(pram_checksum(saved)!=le32(saved+0xfc)) {
        /* On first boot use the selected ROM's own defaults. Never bless
         * damaged settings by giving them a fresh checksum. */
        memset(sector,0xff,256U);
        memcpy(sector,rom_defaults,sizeof(rom_defaults));
    }
    system_border=sector[0x1c];
    applied_border=border_color;
    sector[0x1c]=(uint8_t)(border_color-1U);
    store32(sector+0xfc,pram_checksum(sector));
}
static void accept_pram(uint8_t *saved)
{
    memcpy(saved,sector,sizeof(sector));
    /* Respect an explicit Control Panel change. A different menu selection
     * may already be queued for next startup, so compare the running value. */
    if(applied_border!=0U && saved[0x1c]==applied_border-1U &&
       pram_checksum(saved)==le32(saved+0xfc)) {
        saved[0x1c]=system_border;
        store32(saved+0xfc,pram_checksum(saved));
    } else applied_border=0U;
}
static int pram_save(void)
{
    char target[GS_PATH], journal[GS_PATH];
    if(!path(target,"pram.bin") || !path(journal,"pram.bin.mtj"))return fail("PRAM path too long");
    mt_sd_result_t r=mt_sd_storage_journal_replace(target,journal,pram,sizeof(pram));
    if(r.status!=MT_SD_OK)return sd_fail(r);
    pram_exists=true;
    return 0;
}
static int complete_pending(void)
{
    if(!completion_pending)return 0;
    const mt_link_result_t r=command(MT_COMMAND_MEDIA_COMPLETE,completion_id,completion_status,completion_blocks,completion_generation);
    if(r==MT_LINK_OK) {
        if(completion_slot==MT_IIGS_PRAM_SLOT && completion_status==MT_RESPONSE_OK &&
            completion_generation==pram_generation)
            ++pram_completions[completion_writing ? 1U:0U];
        completion_pending=false; return 0;
    }
    if((link->read32(link->context,MT_REG_MEDIA_REQUEST)&MT_MEDIA_REQUEST_VALID)==0U ||
        link->read32(link->context,MT_REG_MEDIA_REQUEST_ID)!=completion_id ||
        link->read32(link->context,MT_REG_MEDIA_REQUEST_GENERATION)!=completion_generation) {
        completion_pending=false; return 0;
    }
    return fail(mt_link_result_name(r));
}
static int transfer(bool writing)
{
    if(!writing) {
        const mt_link_result_t r=mt_core_link_stream(link,0x48U,sector,sizeof(sector),GS_POLLS,progress,progress_context);
        return r==MT_LINK_OK ? 0:fail(mt_link_result_name(r));
    }
    for(unsigned i=0U;i<512U;++i) {
        uint32_t polls=0U;
        if(writing) {
            uint32_t word;
            do { word=link->read32(link->context,MT_REG_MEDIA_DATA); tick(); }
            while((word&MT_MEDIA_DATA_VALID)==0U && ++polls<GS_POLLS);
            if((word&MT_MEDIA_DATA_VALID)==0U || ((word&MT_MEDIA_DATA_LAST)!=0U)!=(i==511U))return fail("Disk write stream length or timeout");
            sector[i]=(uint8_t)(word>>MT_MEDIA_DATA_BYTE_SHIFT);
        }
    }
    return 0;
}
void iigs_content_service_poll(void)
{
    if(link==NULL || !media_target_drain_supported)return;
    if(completion_pending) { (void)complete_pending(); return; }
    const uint32_t word=link->read32(link->context,MT_REG_MEDIA_REQUEST);
    if((word&MT_MEDIA_REQUEST_VALID)==0U) { seen=false; return; }
    const uint32_t id=link->read32(link->context,MT_REG_MEDIA_REQUEST_ID);
    const uint32_t gen=link->read32(link->context,MT_REG_MEDIA_REQUEST_GENERATION);
    if(seen && id==seen_id && gen==seen_generation)return;
    const uint32_t blocks=link->read32(link->context,MT_REG_MEDIA_REQUEST_BLOCK_COUNT);
    const unsigned slot=(blocks>>8U)&255U;
    const uint32_t lba=link->read32(link->context,MT_REG_MEDIA_REQUEST_LBA);
    const bool writing=(word&MT_MEDIA_REQUEST_WRITE)!=0U;
    seen=true; seen_id=id; seen_generation=gen;
    uint32_t status=MT_RESPONSE_OK;
    const unsigned drive=mt_iigs_wire_slot_drive(slot);
    gs_drive_t *d=drive<MT_IIGS_DRIVE_COUNT ? &drives[drive]:NULL;
    const unsigned hdd_index=mt_iigs_drive_hdd_unit(drive);
    const bool hdd=hdd_index<MT_IIGS_HDD_COUNT;
#if MT_SD_SYNC_PROFILE
    const bool measure=write_profile.running && writing && hdd &&
        (write_profile.unit==0U || write_profile.unit==hdd_index+1U);
    const uint64_t started=measure ? write_clock(write_clock_context):0U;
#endif
    if(d!=NULL) { if(writing)++activity_writes[drive]; else ++activity_reads[drive]; }
    /* The shared shell accepts only generic transport responses. SmartPort
     * unit/protection/range errors are validated in the HDD controller. */
    const uint32_t io_error=MT_RESPONSE_IO_ERROR;
    const bool valid_slot=d!=NULL ? d->mounted && d->generation==gen:
        slot==MT_IIGS_PRAM_SLOT && pram_mounted && pram_generation==gen;
    if(!valid_slot) {
        (void)fail("Apple IIgs media request slot or generation invalid");
        status=MT_RESPONSE_INVALID_ARGUMENT;
    } else if((blocks&255U)!=2U || (blocks>>16U)!=0U) {
        (void)fail("Apple IIgs media request descriptor invalid");
        status=MT_RESPONSE_INVALID_ARGUMENT;
    } else if(slot==MT_IIGS_PRAM_SLOT && lba>=2U) {
        (void)fail("Apple IIgs PRAM request exceeds image");
        status=MT_RESPONSE_INVALID_ARGUMENT;
    }
    const uint64_t offset=(uint64_t)lba*512U;
    size_t count=512U;
    if(status==MT_RESPONSE_OK && d!=NULL) {
        if(offset>=d->wire_size) {
            (void)fail("Apple IIgs disk request exceeds image");
            status=io_error;
        } else if(writing && !d->info.writable) {
            (void)fail("Apple IIgs disk is read-only");
            status=io_error;
        }
        else if(d->wire_size-offset<512U)count=(size_t)(d->wire_size-offset);
        /* HDD errors finish the SmartPort call. Repair a prior durable write
         * before a later call can observe a partially updated sector. */
        if(status==MT_RESPONSE_OK && hdd && d->journal_pending) {
#if MT_SD_SYNC_PROFILE
            if(measure)mt_sd_storage_write_profile(&write_profile.fs,write_clock,write_clock_context);
#endif
            if(apply_journal(d)!=0)status=io_error;
#if MT_SD_SYNC_PROFILE
            if(measure)mt_sd_storage_write_profile(NULL,NULL,NULL);
#endif
        }
    }
    if(status==MT_RESPONSE_OK && !writing) {
        memset(sector,0,sizeof(sector));
        if(d==NULL)prepare_pram(pram+offset);
        else if(d->info.raw_format!=MT_IIGS_RAW_NONE) {
            if(raw_sector(d,lba,false)!=0)status=io_error;
        } else {
            bool found=false;
            mt_sd_result_t r={MT_SD_OK,0U,0U};
            if(d->wal!=NULL)r=iigs_hdd_journal_read(d->wal,lba,sector,&found);
            if(r.status==MT_SD_OK && !found) {
                r=mt_sd_file_seek(d->file,(int64_t)(d->info.offset+offset),SEEK_SET);
                if(r.status==MT_SD_OK)r=mt_sd_file_read(d->file,sector,count);
                if(r.status==MT_SD_OK && r.size!=count)r.status=MT_SD_SIZE_MISMATCH;
            }
            if(r.status!=MT_SD_OK) { (void)sd_fail(r); status=io_error; }
        }
    }
    const bool staged=writing && staged_write && staged_id==id && staged_generation==gen;
    if(staged)memcpy(sector,staged_sector,sizeof(sector));
    if(status==MT_RESPONSE_OK && !staged) {
#if MT_SD_SYNC_PROFILE
        const uint64_t start=measure ? write_clock(write_clock_context):0U;
#endif
        if(transfer(writing)!=0)status=io_error;
#if MT_SD_SYNC_PROFILE
        if(measure)profile_phase(&write_profile.fifo,start);
#endif
    }
    if(status==MT_RESPONSE_OK && writing && !staged) {
        staged_write=true; staged_id=id; staged_generation=gen; memcpy(staged_sector,sector,sizeof(sector));
    }
    if(status==MT_RESPONSE_OK && writing) {
        if(d==NULL) { accept_pram(pram+offset); if(pram_save()!=0)status=io_error; }
        else if(d->info.raw_format!=MT_IIGS_RAW_NONE) {
            if(raw_sector(d,lba,true)!=0)status=io_error;
        }
        else if(disable_woz_crc(d)!=0)status=io_error;
        else {
            if(d->info.kind==MT_IIGS_MEDIA_WOZ && lba==0U)memset(sector+8U,0,4U);
#if MT_SD_SYNC_PROFILE
            if(measure)mt_sd_storage_write_profile(&write_profile.fs,write_clock,write_clock_context);
#endif
            if(d->wal!=NULL) {
                const mt_sd_result_t r=iigs_hdd_journal_write(d->wal,lba,sector);
                if(r.status!=MT_SD_OK) { (void)sd_fail(r); status=io_error; }
            } else if(write_sector(d,d->info.offset+offset,count)!=0)status=io_error;
#if MT_SD_SYNC_PROFILE
            if(measure)mt_sd_storage_write_profile(NULL,NULL,NULL);
#endif
        }
        if(status==MT_RESPONSE_OK)staged_write=false;
    }
    completion_id=id; completion_status=status; completion_blocks=status==MT_RESPONSE_OK ? blocks:0U;
    completion_generation=gen; completion_slot=slot; completion_writing=writing; completion_pending=true;
    if(hdd && status!=MT_RESPONSE_OK)staged_write=false;
    if(status!=MT_RESPONSE_OK)faulted=true;
#if MT_SD_SYNC_PROFILE
    const uint64_t completion_start=measure ? write_clock(write_clock_context):0U;
#endif
    (void)complete_pending();
#if MT_SD_SYNC_PROFILE
    if(measure) {
        profile_phase(&write_profile.completion,completion_start);
        const uint64_t duration=write_clock(write_clock_context)-started;
        write_profile.total_ticks+=duration;
        if(duration>write_profile.max_ticks)write_profile.max_ticks=duration;
        if(status==MT_RESPONSE_OK)++write_profile.writes_ok; else ++write_profile.writes_error;
    }
#endif
}
static int drain_state(unsigned slot,bool flush,const uint32_t *completed,uint32_t before)
{
    unsigned idle=0U;
    for(uint32_t poll=0U;poll<GS_POLLS;++poll) {
        iigs_content_service_poll(); tick();
        const bool all=slot==MT_IIGS_MEDIA_SLOT_COUNT;
        const bool requested=(link->read32(link->context,MT_REG_MEDIA_REQUEST)&MT_MEDIA_REQUEST_VALID)!=0U &&
            (all || ((link->read32(link->context,MT_REG_MEDIA_REQUEST_BLOCK_COUNT)>>8U)&255U)==slot);
        if(!(completion_pending && (all || completion_slot==slot)) && !requested &&
            (completed==NULL || *completed!=before) &&
            (!flush || (link->read32(link->context,MT_REG_MEDIA_STATE)&MT_MEDIA_STATE_EJECT_PENDING)==0U)) {
            /* Allow the config/eject request to cross into the machine clock
             * and back before treating the target as drained. Other mounted
             * drives keep receiving service without restarting this guard. */
            if(++idle>=16U)return 0;
        } else idle=0U;
    }
    return fail("Apple IIgs media did not finish flushing");
}
static int drain(void) { return drain_state(MT_IIGS_MEDIA_SLOT_COUNT,true,NULL,0U); }
static int finish_pram_operation(void)
{
    if(!pram_operation_pending)return 0;
    const uint32_t *const completed=&pram_completions[pram_operation_save ? 1U:0U];
    if(drain_state(MT_IIGS_PRAM_SLOT,false,completed,pram_operation_before)!=0)return -1;
    pram_operation_pending=false;
    return 0;
}
static int mount_wire(unsigned slot,uint8_t kind,uint64_t bytes,uint32_t gen,bool ro)
{
    if(require_safe_media()!=0)return -1;
    const uint32_t flags=slot|((uint32_t)kind<<MT_MEDIA_KIND_SHIFT)|(ro ? MT_MEDIA_MOUNT_READ_ONLY:0U);
    const uint64_t size=kind==MT_IIGS_MEDIA_BLOCK32 ? bytes/512U:bytes;
    if(size>UINT32_MAX || (kind==MT_IIGS_MEDIA_BLOCK32 && (bytes&511U)!=0U))
        return fail("Apple IIgs disk capacity is not representable");
    const mt_link_result_t r=command(MT_COMMAND_MEDIA_MOUNT,flags,(uint32_t)size,gen,0U);
    if(r==MT_LINK_REMOTE_ERROR && kind==MT_IIGS_MEDIA_BLOCK32)
        return fail("Update IIgs core/ROM for SmartPort disks");
    return r==MT_LINK_OK ? 0:fail(mt_link_result_name(r));
}
typedef enum { GS_MOUNT_OK,GS_MOUNT_FILE_ERROR,GS_MOUNT_LINK_ERROR } gs_mount_result_t;
static int close_media(gs_drive_t *d)
{
    if(d->wal!=NULL) {
        const mt_sd_result_t r=iigs_hdd_journal_close(d->wal);
        if(r.status!=MT_SD_OK)return sd_fail(r);
        d->wal=NULL;
    }
    if(d->file!=NULL) {
        const mt_sd_result_t r=mt_sd_file_close_retryable(d->file);
        if(r.status!=MT_SD_OK)return sd_fail(r);
        d->file=NULL;
    }
    return 0;
}
static int file_present(const char *name,bool *present)
{
    mt_sd_info_t info;
    const mt_sd_result_t r=mt_sd_file_stat(name,&info);
    *present=r.status==MT_SD_OK;
    return *present || mt_sd_result_is_missing(r) ? 0:sd_fail(r);
}
static int probe_pair(const char *image,const char *suffix,char *record,char *recovery,bool *present)
{
    const size_t length=strlen(image)+strlen(suffix);
    if(length+sizeof(".mtj")>GS_PATH)return fail("Disk recovery path too long");
    strcpy(record,image); strcat(record,suffix);
    memcpy(recovery,record,length); memcpy(recovery+length,".mtj",5U);
    bool primary=false,staged=false;
    if(file_present(record,&primary)!=0 || file_present(recovery,&staged)!=0)return -1;
    *present=primary || staged;
    return 0;
}
static int select_legacy_pair(const char *image,const char *alias,const char *suffix,
    char *record,char *recovery,bool *present)
{
    if(probe_pair(image,suffix,record,recovery,present)!=0)return -1;
    if(alias[0]!='\0') {
        char alt_record[GS_PATH],alt_recovery[GS_PATH];
        bool alt=false;
        if(probe_pair(alias,suffix,alt_record,alt_recovery,&alt)!=0)return -1;
        if(alt && *present)return fail("Multiple sector journals; retained for recovery");
        if(alt) {
            strcpy(record,alt_record); strcpy(recovery,alt_recovery); *present=true;
        }
    }
    return 0;
}
static bool same_fat_name(const char *left,const char *right)
{
    while(*left!='\0' && toupper((unsigned char)*left)==toupper((unsigned char)*right)) {
        ++left; ++right;
    }
    return *left==*right;
}
static int recover_media_journals(gs_drive_t *d,unsigned unit)
{
    /* Older firmware appended .gsj/.gsraw to the supplied FAT spelling. A
     * short alias can therefore have a distinct legacy sidecar in this directory. */
    mt_sd_info_t info;
    mt_sd_result_t r=mt_sd_file_stat(d->path,&info);
    if(r.status!=MT_SD_OK)return sd_fail(r);
    char alias[GS_PATH]="";
    if(info.short_name[0]!='\0' && !same_fat_name(info.name,info.short_name)) {
        const size_t prefix=(size_t)(strrchr(d->path,'/')+1-d->path);
        const size_t length=strlen(info.short_name);
        if(prefix+length+1U>sizeof(alias))return fail("Disk alias too long");
        memcpy(alias,d->path,prefix); memcpy(alias+prefix,info.short_name,length+1U);
    }
    bool legacy=false,raw=false;
    if(select_legacy_pair(d->path,alias,".gsj",d->journal,d->recovery,&legacy)!=0 ||
       select_legacy_pair(d->path,alias,".gsraw",d->raw_journal,d->raw_recovery,&raw)!=0)return -1;
    if(raw && d->info.raw_format==MT_IIGS_RAW_NONE)
        return fail("Mount in original floppy drive for raw track recovery");
    if(!d->info.writable && legacy)return fail("Disk requires writable journal recovery");
    if(!d->info.writable && raw)return fail("Raw floppy requires writable journal recovery");

    const bool hdd=unit<MT_IIGS_HDD_COUNT;
    const bool aligned=(d->info.offset%MT_IIGS_SECTOR_BYTES)==0U;
    if(hdd && aligned)d->wal=&hdd_journals[unit];
    else {
        char path_name[GS_PATH];
        bool existing=false;
        /* probe_pair already checked room for .gsraw.mtj. */
        strcpy(path_name,d->path); strcat(path_name,".gswal");
        if(file_present(path_name,&existing)!=0)return -1;
        if(existing) {
            if(!aligned || d->info.raw_format==MT_IIGS_RAW_NONE)
                return fail("Disk geometry changed; SmartPort journal retained");
            if(floppy_handoff.image!=NULL)return fail("Previous floppy journal cleanup pending");
            d->wal=&floppy_handoff;
        }
    }
    if(d->wal!=NULL && (legacy || raw)) {
        /* There is no common sequence number across formats. Inspection in
         * read-only mode refuses a dirty WAL before either record can replay. */
        r=iigs_hdd_journal_open(d->wal,d->file,d->path,d->file_size,d->info.offset,d->info.size,false);
        if(r.status!=MT_SD_OK)return sd_fail(r);
        r=iigs_hdd_journal_close(d->wal);
        if(r.status!=MT_SD_OK)return sd_fail(r);
    }
    if(legacy && apply_journal(d)!=0)return -1;
    if(raw && raw_recover(d)!=0)return -1;
    if(d->wal!=NULL) {
        r=iigs_hdd_journal_open(d->wal,d->file,d->path,d->file_size,d->info.offset,d->info.size,d->info.writable);
        if(r.status!=MT_SD_OK)return sd_fail(r);
        if(!hdd) {
            r=iigs_hdd_journal_close(d->wal);
            if(r.status!=MT_SD_OK)return sd_fail(r);
            d->wal=NULL;
        }
    }
    return 0;
}
static gs_mount_result_t mount_internal(unsigned drive,const char *name)
{
    if(drive>=MT_IIGS_DRIVE_COUNT || !safe_name(name)) {
        (void)fail("Invalid Apple IIgs disk name");
        return GS_MOUNT_FILE_ERROR;
    }
    if(require_safe_media()!=0)return GS_MOUNT_LINK_ERROR;
    gs_drive_t *d=&drives[drive];
    if(d->mounted && iigs_content_service_eject(drive)!=0)return GS_MOUNT_LINK_ERROR;
    if(close_media(d)!=0)return GS_MOUNT_FILE_ERROR;
    if(!path(d->path,name) || strlen(d->path)+9U>GS_PATH) {
        (void)fail("Disk path too long");
        return GS_MOUNT_FILE_ERROR;
    }
    const unsigned unit=mt_iigs_drive_hdd_unit(drive);
    mt_sd_result_t r=mt_sd_file_canonical_path(d->path,d->path,sizeof(d->path));
    if(r.status!=MT_SD_OK) { (void)sd_fail(r); return GS_MOUNT_FILE_ERROR; }
    d->cached_track=-1; d->raw_pending=false; d->raw_received=0U;
    d->journal_pending=false;
    d->eject_drained=false;
    gs_mount_result_t failure=GS_MOUNT_FILE_ERROR;
    r=mt_sd_file_open(d->path,"r+b",&d->file);
    bool ro=false;
    if(r.status!=MT_SD_OK) { ro=true; r=mt_sd_file_open(d->path,"rb",&d->file); }
    if(r.status!=MT_SD_OK) { (void)sd_fail(r); return GS_MOUNT_FILE_ERROR; }
    r=mt_sd_file_seek(d->file,0,SEEK_END);
    const int64_t end=mt_sd_file_tell(d->file);
    if(r.status!=MT_SD_OK)goto failed;
    if(end<=0) { (void)fail("Invalid Apple IIgs disk size"); goto close_failed; }
    d->file_size=(uint64_t)end;
    r=mt_sd_file_seek(d->file,0,SEEK_SET); if(r.status!=MT_SD_OK)goto failed;
    r=mt_sd_file_read(d->file,sector,sizeof(sector)); if(r.status!=MT_SD_OK)goto failed;
    const mt_content_validation_t v=mt_iigs_media_inspect(drive,name,sector,r.size,d->file_size,&d->info);
    if(v!=MT_CONTENT_VALID) { (void)fail(mt_content_validation_name(v)); goto close_failed; }
    ro=ro || d->info.woz1;
    if(ro)d->info.writable=false;
    d->woz_crc_disabled=d->info.kind!=MT_IIGS_MEDIA_WOZ || le32(sector+8U)==0U;
    if(recover_media_journals(d,unit)!=0)goto close_failed;
    d->wire_size=d->info.raw_format==MT_IIGS_RAW_NONE ? d->info.size:mt_iigs_floppy_woz_size(d->info.raw_format);
    d->generation=generation();
    failure=GS_MOUNT_LINK_ERROR;
    if(mount_wire(mt_iigs_drive_wire_slot(drive),d->info.kind,d->wire_size,d->generation,!d->info.writable)!=0)goto close_failed;
    d->mounted=true; (void)snprintf(d->name,sizeof(d->name),"%s",name);
    return GS_MOUNT_OK;
failed:
    (void)sd_fail(r);
close_failed:
    (void)close_media(d); return failure;
}
int iigs_content_service_mount(unsigned drive,const char *name)
{
    faulted=false; error[0]='\0';
    if(mount_internal(drive,name)!=GS_MOUNT_OK)return -1;
    (void)snprintf(remembered[drive],GS_NAME,"%s",name);
    return settings_save();
}
static int eject_internal(unsigned drive,bool forget)
{
    gs_drive_t *d=&drives[drive];
    if(d->mounted) {
        if(require_safe_media()!=0)return -1;
        /* Retire a staged completion before issuing another command. Eject
         * keeps the target mounted until its current transfer, dirty tracks
         * and native unmount finish; its file remains open throughout. */
        if(!d->eject_drained) {
            if(completion_pending && complete_pending()!=0)return -1;
            if(d->journal_pending && apply_journal(d)!=0)return -1;
            const unsigned slot=mt_iigs_drive_wire_slot(drive);
            const mt_link_result_t r=command(MT_COMMAND_MEDIA_EJECT,slot,generation(),0U,0U);
            if(r!=MT_LINK_OK)return fail(mt_link_result_name(r));
            if(drain_state(slot,true,NULL,0U)!=0)return -1;
            if(d->raw_pending)return fail("Raw floppy track flush incomplete; .gsraw retained");
            d->eject_drained=true;
            d->forget_on_eject=forget;
        }
        /* close_media checkpoints the WAL only after target admission has
         * stopped and every last accepted guest write has completed. */
        if(close_media(d)!=0)return -1;
        forget=forget || d->forget_on_eject;
        d->mounted=false; d->name[0]='\0';
    } else if(close_media(d)!=0) {
        return -1;
    }
    if(forget) { remembered[drive][0]='\0'; return settings_save(); }
    return 0;
}
int iigs_content_service_eject(unsigned drive)
{
    if(drive>=MT_IIGS_DRIVE_COUNT)return fail("Invalid disk drive");
    return require_safe_media()==0 ? eject_internal(drive,true):-1;
}
int iigs_content_service_pram(bool save)
{
    if(require_safe_media()!=0)return -1;
    if(!ready)return fail("System ROMs required");
    /* A timed-out pulse may still be queued in the adapter without a visible
     * request. Finish that exact operation before sending another pulse. */
    if(finish_pram_operation()!=0)return -1;
    if(!save && !pram_exists)return fail("No saved Apple IIgs PRAM yet");
    /* Retire prior eject work and any visible PRAM transfer even if it did
     * not originate here, so neither can acknowledge the new pulse. */
    if(drain_state(MT_IIGS_PRAM_SLOT,true,NULL,0U)!=0)return -1;
    if(completion_pending && complete_pending()!=0)return -1;
    const uint32_t *const completed=&pram_completions[save ? 1U:0U];
    const uint32_t before=*completed;
    mt_iigs_config_t pulse=config; pulse.pulses|=save ? 8U:16U;
    /* The loader can commit the pulse before STREAM_END acknowledges it.
     * Retain even an uncertain operation after a transport failure: if it
     * never committed, only full service initialization can clear the wait. */
    pram_operation_before=before; pram_operation_save=save; pram_operation_pending=true;
    if(send_config(&pulse)!=0)return -1;
    /* PRAM may queue behind another drive. An idle target snapshot alone
     * cannot prove that the requested save/load has reached the machine. */
    if(finish_pram_operation()!=0)return -1;
    if(!save) {
        /* Reset only after the selected PRAM sector has reached the machine. */
        pulse=config; pulse.pulses|=2U;
        if(send_config(&pulse)!=0)return -1;
    }
    return 0;
}
int iigs_content_service_prepare_reset(void)
{
    if(link==NULL)return 0;
    if(ready && iigs_content_service_pram(true)!=0)return -1;
    for(unsigned i=0U;i<MT_IIGS_DRIVE_COUNT;++i)if(eject_internal(i,false)!=0)return -1;
    if(pram_mounted) {
        if(completion_pending && complete_pending()!=0)return -1;
        if(command(MT_COMMAND_MEDIA_EJECT,MT_IIGS_PRAM_SLOT,generation(),0U,0U)!=MT_LINK_OK)
            return fail("PRAM could not eject");
        if(drain_state(MT_IIGS_PRAM_SLOT,true,NULL,0U)!=0)return -1;
        pram_mounted=false;
    }
    reset_pending=true; return 0;
}
int iigs_content_service_resume_after_reset(void)
{
    if(!reset_pending)return 0;
    faulted=false; error[0]='\0';
    /* A remembered image can fail validation or journal recovery before it
     * is handed to the FPGA. Leave it ejected and retain its path and error
     * so the other drives and the IIgs can still start. */
    for(unsigned i=0U;i<MT_IIGS_DRIVE_COUNT;++i)
        if(!drives[i].mounted && remembered[i][0]!='\0' &&
            mount_internal(i,remembered[i])==GS_MOUNT_LINK_ERROR)return -1;
    pram_generation=generation();
    if(mount_wire(MT_IIGS_PRAM_SLOT,MT_IIGS_MEDIA_PRAM,sizeof(pram),pram_generation,false)!=0)return -1;
    pram_mounted=true;
    reset_pending=false; return 0;
}
int iigs_content_service_shutdown(void)
{
    const int r=iigs_content_service_prepare_reset();
    if(r==0) {
        ready=false;
#if MT_SD_SYNC_PROFILE
        iigs_content_service_write_profile_stop();
#endif
    }
    return r;
}
void iigs_content_service_init(mt_core_link_t *l,const char *content_root,mt_link_progress_fn p,void *ctx)
{
#if MT_SD_SYNC_PROFILE
    iigs_content_service_write_profile_stop();
#endif
    link=l; progress=p; progress_context=ctx;
    memset(drives,0,sizeof(drives)); memset(hdd_journals,0,sizeof(hdd_journals));
    memset(&floppy_handoff,0,sizeof(floppy_handoff));
    memset(remembered,0,sizeof(remembered)); memset(pram,0,sizeof(pram));
    root[0]='\0'; rom_root[0]='\0'; error[0]='\0'; ready=false; faulted=false; seen=false;
    completion_pending=false; pram_mounted=false; pram_exists=false; reset_pending=false; next_generation=1U;
    memset(pram_completions,0,sizeof(pram_completions));
    pram_operation_pending=false;
    media_target_drain_supported=false;
    fast_floppy_supported=false;
    staged_write=false;
    /* ZipGS SW1/3 powers up with AppleTalk/IRQ delay disabled. A valid saved
     * configuration below replaces this default, including an explicit On. */
    config=(mt_iigs_config_t){1U,0U,0U,UINT8_C(0x10),0U,0U};
    mouse_sensitivity=100U;
    slot1_options=0U;
    border_supported=false; flood=false; border_color=0U; applied_border=0U;
    accel_caps=MT_IIGS_ACCEL_LEGACY_SPEED_MASK;
    if(link!=NULL && link->read32!=NULL) {
        const uint32_t abi=link->read32(link->context,MT_REG_ABI_VERSION);
        if((abi>>16U)==MT_ABI_MAJOR && (abi&UINT32_C(0xffff))>=MT_IIGS_ACCEL_MIN_ABI_MINOR) {
            const uint32_t caps=link->read32(link->context,MT_REG_IIGS_ACCEL_CAPS);
            if((caps&MT_IIGS_ACCEL_CAPS_VALID)!=0U) {
                accel_caps=caps|UINT32_C(1);
                media_target_drain_supported=(caps&MT_IIGS_MEDIA_TARGET_DRAIN_SUPPORTED)!=0U;
                fast_floppy_supported=(caps&MT_IIGS_FAST_FLOPPY_SUPPORTED)!=0U;
                border_supported=(caps&MT_IIGS_BORDER_SUPPORTED)!=0U;
            }
        }
    }
    if(content_root==NULL || strlen(content_root)>=sizeof(root) || strlen(content_root)<3U ||
        content_root[1]!=':' || content_root[2]!='/' || strstr(content_root,"..")!=NULL) {
        (void)fail("Invalid Apple IIgs content folder"); return;
    }
    const char *const media_folder=strrchr(content_root,'/');
    if(media_folder==NULL || strcmp(media_folder,"/media")!=0) {
        (void)fail("Apple IIgs content folder must end in /media"); return;
    }
    const size_t parent_length=(size_t)(media_folder-content_root);
    memcpy(rom_root,content_root,parent_length);
    memcpy(rom_root+parent_length,"/roms",6U);
    memcpy(root,content_root,strlen(content_root)+1U); settings_load();
    /* Clamp a saved faster setting to the image's advertised speed range. */
    while(config.speed!=0U && (accel_caps&(UINT32_C(1)<<config.speed))==0U)--config.speed;
}
static int load_rom(const char *name,uint8_t kind,size_t bytes)
{
    char filename[GS_PATH];
    const int length=snprintf(filename,sizeof(filename),"%s/%s",rom_root,name);
    if(length<0 || (size_t)length>=sizeof(filename))return fail("ROM path too long");
    mt_sd_result_t sd=mt_sd_storage_read_file_exact(filename,rom_buffer,bytes);
    if(sd.status!=MT_SD_OK) {
        if(kind==MT_LOAD_IIGS_HDD_ROM && sd.status==MT_SD_SIZE_MISMATCH)
            return fail("Update IIgs core/ROM for SmartPort disks");
        char message[128];
        (void)snprintf(message,sizeof(message),"ROM %s: %s",name,mt_sd_status_name(sd.status));
        return fail(message);
    }
    uint8_t difference=0U;
    for(size_t i=1U;i<bytes;++i)difference|=(uint8_t)(rom_buffer[i]^rom_buffer[0]);
    if(difference==0U)return fail("System ROM is blank");
    /* ROM 01 copies $52 bytes at FF/898A. ROM 03 copies $5A at FF/83C5.
     * The rest of the initial battery RAM is FF before checksumming. */
    if(kind==MT_LOAD_IIGS_ROM1 || kind==MT_LOAD_IIGS_ROM3) {
        memset(rom_defaults,0xff,sizeof(rom_defaults));
        if(kind==MT_LOAD_IIGS_ROM3)memcpy(rom_defaults,rom_buffer+0x383c5U,0x5aU);
        else memcpy(rom_defaults,rom_buffer+0x1898aU,0x52U);
    }
    /* Patch only our marked C7 page, in RAM. Older slot ROMs can have
     * executable code here. Never write the model back to the SD card. */
    if(kind==MT_LOAD_IIGS_HDD_ROM && bytes==MT_SIZE_IIGS_HDD_ROM &&
       memcmp(rom_buffer+0xb0U,"MTSPID01",8U)==0)
        rom_buffer[0xb8U]=mt_pl_board_model();
    mt_link_result_t r=mt_core_link_stream(link,kind,rom_buffer,bytes,GS_POLLS,progress,progress_context);
    if(r==MT_LINK_REMOTE_ERROR && kind==MT_LOAD_IIGS_HDD_ROM)
        return fail("Update IIgs core/ROM for SmartPort disks");
    return r==MT_LINK_OK ? 0:fail(mt_link_result_name(r));
}
int iigs_content_service_boot(void)
{
    if(link==NULL || root[0]=='\0')return fail("Apple IIgs service unavailable");
    if(require_safe_media()!=0)return -1;
    normalize_config(&config);
    bool mounted=pram_mounted;
    for(unsigned i=0U;i<MT_IIGS_DRIVE_COUNT;++i)mounted=mounted||drives[i].mounted;
    if((ready || mounted) && iigs_content_service_prepare_reset()!=0)return -1;
    ready=false; faulted=false;
    if(command(MT_COMMAND_CORE_RESET,1U,0U,0U,0U)!=MT_LINK_OK)return fail("Apple IIgs reset failed");
    link->write32(link->context,MT_REG_ERROR,MT_ERROR_CORE_LOAD);
    if(send_config(&config)!=0 ||
        load_rom(config.rom3 ? "rom3.rom":"rom1.rom",config.rom3 ? MT_LOAD_IIGS_ROM3:MT_LOAD_IIGS_ROM1,
            config.rom3 ? MT_SIZE_IIGS_ROM3:MT_SIZE_IIGS_ROM1)!=0 ||
        load_rom("char.rom",MT_LOAD_IIGS_CHARACTER,MT_SIZE_IIGS_CHARACTER)!=0 ||
        load_rom(config.rom3 ? "adb3.rom":"adb1.rom",config.rom3 ? MT_LOAD_IIGS_ADB3:MT_LOAD_IIGS_ADB1,MT_SIZE_IIGS_ADB)!=0 ||
        load_rom("hdd.rom",MT_LOAD_IIGS_HDD_ROM,MT_SIZE_IIGS_HDD_ROM)!=0)return -1;
    char target[GS_PATH], journal[GS_PATH]; bool found=false;
    if(!path(target,"pram.bin") || !path(journal,"pram.bin.mtj"))return fail("PRAM path too long");
    mt_sd_result_t sd=mt_sd_storage_journal_recover(target,journal,pram,sizeof(pram));
    if(sd.status==MT_SD_OK)sd=mt_sd_storage_read_file_optional_exact(target,pram,sizeof(pram),&found);
    if(sd.status!=MT_SD_OK)return sd_fail(sd);
    pram_exists=found;
    if(border_supported)link->write32(link->context,MT_REG_IIGS_FLOOD,flood ? 1U:0U);
    applied_border=0U;
    if(!found)memset(pram,0,sizeof(pram));
    if(found || (border_supported && border_color!=0U)) {
        prepare_pram(pram+(config.rom3 ? 0U:512U));
        if(mt_core_link_stream(link,MT_LOAD_IIGS_PRAM,sector,sizeof(sector),GS_POLLS,progress,progress_context)!=MT_LINK_OK)
            return fail("PRAM restore transfer failed");
    }
    reset_pending=true;
    if(iigs_content_service_resume_after_reset()!=0)return -1;
    if(command(MT_COMMAND_CORE_RESET,0U,0U,0U,0U)!=MT_LINK_OK)return fail("Apple IIgs reset release failed");
    for(uint32_t poll=0U;poll<GS_POLLS;++poll) {
        tick(); const uint32_t status=link->read32(link->context,MT_REG_STATUS);
        if((status&MT_STATUS_CORE_LOAD_ERROR)!=0U)return fail("Apple IIgs ROM load rejected");
        if((status&MT_STATUS_CORE_READY)!=0U) { ready=true; return 0; }
    }
    return fail("Apple IIgs ready timeout");
}
static int apply_configuration(const mt_iigs_config_t *next,bool restart)
{
    if(restart) {
        /* PRAM save itself sends CONFIG. Retire all dirty work using the old
         * timing before publishing the new flag, including during rollback. */
        if(iigs_content_service_prepare_reset()!=0)return -1;
        ready=false;
    }
    config=*next;
    return restart ? iigs_content_service_boot():send_config(&config);
}
static int restore_configuration(const mt_iigs_config_t *previous,bool restart)
{
    char original_error[sizeof(error)];
    memcpy(original_error,error,sizeof(original_error));
    const int restored=apply_configuration(previous,restart);
    if(restored!=0) {
        char message[sizeof(error)];
        (void)snprintf(message,sizeof(message),"Config rollback failed: %.96s",error);
        return fail(message);
    }
    /* A successful restart clears its error state; retain the failure that
     * made the original settings change fail so the menu can report it. */
    return fail(original_error);
}
int iigs_content_service_configure(const mt_iigs_config_t *candidate)
{
    if(!mt_iigs_config_valid(candidate) || candidate->card==1U || (candidate->pulses&~1U)!=0U)
        return fail("Unsupported Apple IIgs configuration");
    mt_iigs_config_t next=*candidate;
    normalize_config(&next);
    if((accel_caps&(UINT32_C(1)<<next.speed))==0U)return fail("Unsupported Apple IIgs configuration");
    const mt_iigs_config_t previous=config;
    const bool fast_changed=((previous.flags^next.flags)&MT_IIGS_FLAG_FAST_FLOPPY)!=0U;
    if(fast_changed && !fast_floppy_supported)return fail("Update IIgs core for Fast floppy");
    const bool restart=previous.rom3!=next.rom3 || previous.card!=next.card || fast_changed;
    /* The existing boot path saves PRAM, drains/ejects disks and holds the
     * machine in reset while loading ROMs/remounting. Card changes need that
     * reset to clear ZipGS speed, enable, unlock, cache and delay/slot state. */
    const int r=apply_configuration(&next,restart);
    if(r!=0)return restore_configuration(&previous,restart);
    if(settings_save()!=0)return restore_configuration(&previous,restart);
    return 0;
}
const mt_iigs_config_t *iigs_content_service_config(void) { return &config; }
bool iigs_content_service_border_supported(void) { return border_supported; }
uint8_t iigs_content_service_border(void) { return border_color; }
bool iigs_content_service_flood(void) { return flood; }
int iigs_content_service_set_border(uint8_t color,bool fill)
{
    if(!border_supported || color>16U)return fail("Invalid IIgs border option");
    const uint8_t previous=border_color;
    const bool old_fill=flood;
    border_color=color; flood=fill;
    if(settings_save()!=0) { border_color=previous; flood=old_fill; return -1; }
    if(fill!=old_fill)link->write32(link->context,MT_REG_IIGS_FLOOD,fill ? 1U:0U);
    return 0;
}
uint8_t iigs_content_service_slot1(void) { return slot1_options; }
int iigs_content_service_set_slot1(uint8_t options)
{
    if(options>3U)return fail("Invalid slot 1 options");
    const uint8_t previous=slot1_options;
    slot1_options=options;
    if(settings_save()!=0) { slot1_options=previous;return -1; }
    return 0;
}
uint16_t iigs_content_service_mouse_sensitivity(void) { return mouse_sensitivity; }
int iigs_content_service_set_mouse_sensitivity(uint16_t percent)
{
    if(!mt_iigs_mouse_sensitivity_valid(percent))return fail("Unsupported Apple IIgs mouse sensitivity");
    const uint16_t previous=mouse_sensitivity;
    mouse_sensitivity=percent;
    if(settings_save()!=0) { mouse_sensitivity=previous; return -1; }
    return 0;
}
uint32_t iigs_content_service_accel_caps(void) { return accel_caps; }
uint32_t iigs_content_service_speed_mask(void) { return accel_caps&MT_IIGS_ACCEL_SPEED_MASK; }
bool iigs_content_service_fast_floppy_supported(void) { return fast_floppy_supported; }
void iigs_content_service_set_timestamp(uint32_t timestamp) { config.timestamp=timestamp; }
const char *iigs_content_service_name(unsigned d) { return d<MT_IIGS_DRIVE_COUNT && drives[d].mounted ? drives[d].name:NULL; }
bool iigs_content_service_read_only(unsigned d)
{ return d<MT_IIGS_DRIVE_COUNT && drives[d].mounted && !drives[d].info.writable; }
const char *iigs_content_service_error(void) { return error; }
void iigs_content_service_activity(unsigned d,uint32_t *reads,uint32_t *writes)
{
    if(reads!=NULL)*reads=d<MT_IIGS_DRIVE_COUNT ? activity_reads[d]:0U;
    if(writes!=NULL)*writes=d<MT_IIGS_DRIVE_COUNT ? activity_writes[d]:0U;
}
bool iigs_content_service_ready(void) { return ready; }
bool iigs_content_service_faulted(void) { return faulted; }
int iigs_content_service_retry(void)
{
    if(require_safe_media()!=0)return -1;
    faulted=false; error[0]='\0';
    if(completion_pending && complete_pending()!=0)return -1;
    /* HDD errors complete the guest call. A retry must never consume a
     * second FIFO or append again for an already serviced HDD request. */
    if(mt_iigs_drive_hdd_unit(mt_iigs_wire_slot_drive(completion_slot))>=MT_IIGS_HDD_COUNT)seen=false;
    for(unsigned i=0U;i<MT_IIGS_DRIVE_COUNT;++i) {
        gs_drive_t *d=&drives[i];
        if(d->mounted && d->eject_drained) {
            if(eject_internal(i,d->forget_on_eject)!=0)return -1;
        } else if(!d->mounted) {
            if(close_media(d)!=0)return -1;
        } else {
            if(d->journal_pending && apply_journal(d)!=0)return -1;
            if(d->wal!=NULL) {
                const mt_sd_result_t r=iigs_hdd_journal_checkpoint(d->wal);
                if(r.status!=MT_SD_OK)return sd_fail(r);
            }
        }
    }
    iigs_content_service_poll();
    const int r=drain();
    return r==0 && faulted ? -1:r;
}
