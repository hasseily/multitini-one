/* SPDX-License-Identifier: GPL-3.0-only */
/* Exercise the production service through real file/native fixture boundaries. */
#define main amiga_service_existing_regressions
#define mt_sd_file_read fixture_file_read
#define mt_sd_file_overwrite_journal_data fixture_append
#define mt_sd_file_write_buffered fixture_buffered
#define mt_sd_file_sync fixture_sync
#define mt_sd_file_write_journal fixture_header
#include "test_amiga_service.c"
#undef mt_sd_file_read
#undef mt_sd_file_overwrite_journal_data
#undef mt_sd_file_write_buffered
#undef mt_sd_file_sync
#undef mt_sd_file_write_journal
#undef main

static struct { file_t *file;size_t offset,bytes; } reads[2048];
static unsigned read_count,drain_left;
static bool fail_read,short_fill;
static bool reset_on_fill,reset_on_recheck,after_floppy_deselect;
static unsigned reads_after_deselect;
static uint64_t read_clock;
mt_sd_result_t mt_sd_file_overwrite_journal_data(mt_sd_file_t *f,uint64_t size,uint64_t offset,const void *data,size_t n)
{
    read_clock+=13U;
    return fixture_append(f,size,offset,data,n);
}
mt_sd_result_t mt_sd_file_write_buffered(mt_sd_file_t *f,const void *data,size_t n)
{
    read_clock+=17U;
    return fixture_buffered(f,data,n);
}
mt_sd_result_t mt_sd_file_sync(mt_sd_file_t *f)
{
    read_clock+=23U;
    return fixture_sync(f);
}
mt_sd_result_t mt_sd_file_write_journal(mt_sd_file_t *f,const void *data,size_t n)
{
    read_clock+=29U;
    return fixture_header(f,data,n);
}
mt_sd_result_t mt_sd_file_read(mt_sd_file_t *f,void *data,size_t bytes)
{
    assert(read_count<2048U);
    reads[read_count].file=f->file;reads[read_count].offset=f->pos;reads[read_count++].bytes=bytes;
    read_clock+=100U;
    if(fail_read || short_fill) {
        const size_t prefix=bytes>512U ? 512U:128U;
        memcpy(data,f->file->data+f->pos,prefix);f->pos+=prefix;
        return result(fail_read ? MT_SD_READ_FAILED:MT_SD_OK,prefix);
    }
    const mt_sd_result_t r=fixture_file_read(f,data,bytes);
    if(reset_on_fill) { reset_on_fill=false;ide_request=6U; }
    return r;
}
static uint64_t timer(void *context) { assert(context==&read_clock);return read_clock; }
static uint32_t timed_rd(void *context,uint32_t address)
{
    ++read_clock;
    /* The fixture completes SELECT0 with one read, then ATA takes its initial
     * request snapshot; the third read is the shared pre-FIFO resample. */
    if(reset_on_recheck && after_floppy_deselect && address==MT_AMIGA_HOST_PORT && ++reads_after_deselect==3U) {
        reset_on_recheck=false;after_floppy_deselect=false;ide_request=6U;
    }
    return rd(context,address);
}
static void timed_wr(void *context,uint32_t address,uint32_t value)
{
    read_clock+=2U;
    if(reset_on_recheck && address==MT_AMIGA_HOST_PORT && value==0U && select_pins==1U) {
        after_floppy_deselect=true;reads_after_deselect=0U;
    }
    wr(context,address,value);
}
static void progress_reads(void *context)
{
    if(drain_left!=0U && ide_request==0U && native_config[1]==0U) { ide_request=5U;--drain_left; }
    progress(context);
}
static void check_sector(file_t *f,unsigned lba)
{
    assert(!amiga_content_service_faulted() && ide_request==0U);
    for(unsigned i=0U;i<256U;++i)assert(transmitted[i]==(uint16_t)((uint16_t)f->data[lba*512U+2U*i]|((uint16_t)f->data[lba*512U+2U*i+1U]<<8U)));
}
static void read_command(unsigned drive,file_t *f,unsigned lba,unsigned count)
{
    command(0x20U,drive,lba,count==256U ? 0U:count);
    for(unsigned i=0U;i<count;++i) { if(i!=0U)ide_request=5U;amiga_content_service_poll();check_sector(f,lba+i); }
}
int main(void)
{
    (void)create("0:/multitini/cores/amiga/roms/kick.rom",524288U);
    file_t *a=create(ROOT "/ReadAhead.hdf",260U*512U),*b=create(ROOT "/Other.hdf",260U*512U);
    file_t *adf=create(ROOT "/ReadAhead.adf",901120U);
    for(unsigned i=0U;i<a->size;++i) { a->data[i]^=0x17U;b->data[i]^=0xc3U; }
    mt_core_link_t link;mt_core_link_init(&link,NULL,timed_rd,timed_wr);bulk_capable=true;fast_ide_capable=true;
    amiga_content_service_init(&link,ROOT,false,progress_reads,NULL);assert(amiga_content_service_boot()==0);
    assert(amiga_content_service_mount(2U,"ReadAhead.hdf")==0 && amiga_content_service_mount(3U,"Other.hdf")==0);
    assert(amiga_content_service_mount(0U,"ReadAhead.adf")==0);
    const unsigned counts[]={1U,31U,32U,33U,127U,128U,129U,256U};
    for(unsigned c=0U;c<sizeof(counts)/sizeof(counts[0]);++c) {
        const unsigned count=counts[c],before=read_count,blocks=bulk_commands;
        uint32_t logical_before,logical_after;amiga_content_service_activity(2U,&logical_before,NULL);
        assert(amiga_content_service_profile_start(timer,&read_clock)==0);read_command(0U,a,0U,count);
        amiga_content_service_profile_stop();mt_amiga_ide_profile_t p;amiga_content_service_profile_snapshot(&p);
        const unsigned fills=(count+127U)/128U;
        assert(read_count-before==fills && bulk_commands-blocks==count);
        for(unsigned n=0U;n<fills;++n) {
            const unsigned expected=count-n*128U<128U ? count-n*128U:128U;
            assert(reads[before+n].file==a && reads[before+n].offset==n*128U*512U && reads[before+n].bytes==expected*512U);
        }
        amiga_content_service_activity(2U,&logical_after,NULL);assert(logical_after-logical_before==count);
        assert(p.valid && p.sd_read_calls==fills && p.read_bytes==(uint64_t)count*512U && p.sd_read_ticks==(uint64_t)fills*100U);
        assert(p.read_sectors==count && p.read_window_bytes==(uint64_t)count*512U && p.fifo_calls==count);
        assert(p.service_ticks==p.sd_read_ticks+p.fifo_ticks+p.ata_other_ticks+p.fdd_ticks);
    }
    /* A fresh command must neither reuse a prior command's cache nor leak
     * another drive's data. Tail fills stop at the explicit ATA count/EOF. */
    unsigned before=read_count;command(0x20U,0U,0U,33U);amiga_content_service_poll();check_sector(a,0U);
    a->data[512U]^=0x55U;read_command(0U,a,1U,1U);assert(read_count==before+2U && reads[before+1U].bytes==512U);
    read_command(1U,b,1U,1U);assert(reads[read_count-1U].file==b);
    before=read_count;read_command(0U,a,257U,3U);assert(read_count==before+1U && reads[before].bytes==1536U);
    const unsigned blocks=bulk_commands;before=read_count;command(0x20U,0U,259U,2U);amiga_content_service_poll();
    assert(read_count==before && bulk_commands==blocks && (ide_regs[5]&0xff00U)==0x5500U);
    /* IDENTIFY reads no disk bytes. FDD stays a single-sector MFM read and
     * cannot consume or replace cached HDF data at the same LBA. */
    command(0xecU,0U,0U,1U);amiga_content_service_poll();assert(read_count==before);
    command(0x20U,0U,0U,3U);amiga_content_service_poll();check_sector(a,0U);before=read_count;
    floppy_read=true;floppy_track=0U;transmitted_count=0U;amiga_content_service_poll();floppy_read=false;
    uint8_t decoded[512];unsigned sector_number=99U;
    assert(mt_amiga_mfm_decode(transmitted,0U,&sector_number,decoded) && memcmp(decoded,adf->data,512U)==0);
    assert(read_count==before+1U && reads[before].file==adf && reads[before].bytes==512U);
    ide_request=5U;amiga_content_service_poll();check_sector(a,1U);assert(read_count==before+1U);
    /* Starting profiling during a cache hit still has a first READ timestamp
     * and logical bytes, with no invented physical backend reads. */
    assert(amiga_content_service_profile_start(timer,&read_clock)==0);
    ide_request=5U;amiga_content_service_poll();check_sector(a,2U);amiga_content_service_profile_stop();
    mt_amiga_ide_profile_t p;amiga_content_service_profile_snapshot(&p);
    assert(p.valid && p.read_window_started && p.read_window_bytes==512U && p.read_sectors==1U && p.sd_read_calls==0U && p.read_bytes==0U);
    /* Quiesce invalidates the outstanding cache before draining the command.
     * Remaining32 sectors are refilled from LBA1, rather than using cached sectors. */
    command(0x20U,0U,0U,33U);amiga_content_service_poll();before=read_count;drain_left=32U;
    assert(amiga_content_service_prepare_reset()==0 && drain_left==0U);
    assert(read_count==before+1U && reads[before].offset==512U && reads[before].bytes==16384U);
    assert(amiga_content_service_resume_after_reset()==0);
    /* Writes retain durable journal replay and cannot expose stale reads. */
    command(0x20U,0U,0U,33U);amiga_content_service_poll();
    command(0x30U,0U,1U,1U);amiga_content_service_poll();
    for(unsigned i=0U;i<256U;++i)fifo[i]=0xabcdU;ide_request=5U;fail_write=true;amiga_content_service_poll();
    const unsigned captured=bulk_commands;assert(amiga_content_service_faulted() && ide_request==5U);
    fail_write=false;assert(amiga_content_service_retry()==0);amiga_content_service_poll();assert(bulk_commands==captured && ide_request==0U);
    command(0x20U,0U,0U,3U);amiga_content_service_poll();check_sector(a,0U);
    ide_request=5U;amiga_content_service_poll();
    assert(a->data[512U]!=0xcdU && fifo[0]==0xabcdU && fifo[255]==0xabcdU);
    ide_request=5U;amiga_content_service_poll();check_sector(a,2U);
    command(0xe7U,0U,0U,0U);amiga_content_service_poll();
    assert(a->data[512U]==0xcdU && a->data[513U]==0xabU);
    /* A short or failed batch aborts before the current sector/FIFO/ACK, even
     * when its returned prefix happens to contain a full current sector. */
    for(unsigned failure=0U;failure<2U;++failure) {
        fail_read=failure==0U;short_fill=failure==1U;before=read_count;const unsigned old_blocks=bulk_commands;
        assert(amiga_content_service_profile_start(timer,&read_clock)==0);command(0x20U,0U,0U,33U);amiga_content_service_poll();
        amiga_content_service_profile_snapshot(&p);
        assert(amiga_content_service_faulted() && ide_request==4U && read_count==before+1U && bulk_commands==old_blocks);
        assert(!p.valid && p.reason==MT_AMIGA_PROFILE_IO_ERROR && p.read_bytes==512U && p.read_sectors==0U && p.read_window_bytes==0U && p.fifo_calls==0U);
        fail_read=false;short_fill=false;assert(amiga_content_service_retry()==0);amiga_content_service_poll();check_sector(a,0U);
        assert(read_count==before+2U && reads[before+1U].offset==0U && reads[before+1U].bytes==33U*512U);
        command(0xecU,0U,0U,1U);amiga_content_service_poll();
    }
    /* Reset during a batch or at the cache-hit resample must remain pending
     * without any old sector FIFO, status ACK or ATA progression. */
    before=read_count;const unsigned before_reset_blocks=bulk_commands;
    assert(amiga_content_service_profile_start(timer,&read_clock)==0);reset_on_fill=true;
    command(0x20U,0U,0U,33U);amiga_content_service_poll();amiga_content_service_profile_snapshot(&p);
    assert(!reset_on_fill && ide_request==6U && ide_regs[5]==0x20e0U && bulk_commands==before_reset_blocks && read_count==before+1U);
    assert(!p.valid && p.reason==MT_AMIGA_PROFILE_LIFECYCLE && p.fifo_calls==0U && p.read_window_bytes==0U);
    amiga_content_service_poll();assert(ide_request==0U && (ide_regs[5]&0xff00U)==0x5000U);
    command(0x20U,0U,0U,33U);amiga_content_service_poll();before=read_count;
    const unsigned cached_blocks=bulk_commands;const uint16_t old_status=ide_regs[5];
    reset_on_recheck=true;ide_request=5U;amiga_content_service_poll();
    assert(!reset_on_recheck && ide_request==6U && ide_regs[5]==old_status && bulk_commands==cached_blocks && read_count==before);
    amiga_content_service_poll();assert(ide_request==0U && (ide_regs[5]&0xff00U)==0x5000U);
    read_command(1U,b,0U,1U);
    assert(amiga_content_service_eject(2U)==0);a->data[0]^=0x4aU;
    assert(amiga_content_service_mount(2U,"ReadAhead.hdf")==0);read_command(0U,a,0U,1U);
    assert(amiga_content_service_shutdown()==0 && amiga_content_service_resume_after_reset()==0);read_command(0U,a,0U,1U);
    /* Simulate power loss after the guest saw success but before an image
     * checkpoint. Only persistent file bytes survive the fresh boot. */
    command(0x30U,0U,200U,1U);amiga_content_service_poll();
    for(unsigned i=0U;i<256U;++i)fifo[i]=0x2389U;
    ide_request=5U;amiga_content_service_poll();
    assert(ide_request==0U && a->data[200U*512U]!=0x89U);
    memset(handles,0,sizeof(handles));
    amiga_content_service_init(&link,ROOT,MT_AMIGA_ECS,progress_reads,NULL);
    assert(amiga_content_service_boot()==0);
    assert(a->data[200U*512U]==0x89U && a->data[200U*512U+1U]==0x23U);
    read_command(0U,a,200U,1U);
    unsigned records=durable_records,images=image_batch_writes,image_bytes=image_batch_bytes;
    amiga_content_service_profile_frequency(1000U);
    assert(amiga_content_service_profile_start(timer,&read_clock)==0);
    command(0x30U,0U,0U,128U);amiga_content_service_poll();
    for(unsigned lba=0U;lba<128U;++lba) {
        for(unsigned word=0U;word<256U;++word)fifo[word]=(uint16_t)(lba*256U+word);
        ide_request=5U;amiga_content_service_poll();assert(ide_request==0U && !amiga_content_service_faulted());
        assert((ide_regs[5]&0xff00U)==(lba==127U ? 0x5400U:0x5c00U));
        if(lba<63U)assert(durable_records==records);
    }
    assert(durable_records-records==128U && image_batch_writes-images==1U);
    command(0xe7U,0U,0U,0U);amiga_content_service_poll();
    command(0xe7U,0U,0U,0U);amiga_content_service_poll(); /* Empty flush. */
    amiga_content_service_profile_stop();amiga_content_service_profile_snapshot(&p);
    /* Two earlier single-sector writes shifted the circular journal by two.
     * Each 64-sector batch splits into 62+2 across that physical boundary. */
    assert(p.valid && p.journal[MT_HDD_APPEND].calls==4U && p.journal[MT_HDD_APPEND].ticks==8U*13U);
    assert(p.journal[MT_HDD_APPEND].max_ticks==26U && p.journal[MT_HDD_APPEND].bytes==128U*1024U);
    assert(p.journal[MT_HDD_PAYLOAD_CRC].calls==128U && p.journal[MT_HDD_RECORD_SEAL].calls==256U);
    assert(p.journal[MT_HDD_APPEND_IO].ticks==8U*13U && p.journal[MT_HDD_RAM_PUBLISH].bytes==65536U);
    assert(p.append_latency[3]==4U && p.checkpoint_latency[3]==2U && p.flush_commands==2U);
    assert(p.write_command_hist[7]==1U && p.fifo_direction[1].bytes==65536U);
    assert(p.journal[MT_HDD_CHECKPOINT].calls==2U && p.journal[MT_HDD_CHECKPOINT].ticks==2U*69U);
    assert(p.journal[MT_HDD_CHECKPOINT].max_ticks==69U && p.journal[MT_HDD_CHECKPOINT].bytes==65536U);
    assert(p.journal[MT_HDD_IMAGE_WRITE].ticks==2U*17U && p.journal[MT_HDD_IMAGE_SYNC].ticks==2U*23U);
    assert(p.journal[MT_HDD_HEADER_SYNC].ticks==2U*29U && p.journal[MT_HDD_PREPARE].calls==0U);
    assert(p.ata_other_ticks==p.ata_control_ticks+8U*13U+2U*69U && p.ata_control_ticks>0U);
    assert(p.service_ticks==p.fdd_ticks+p.sd_read_ticks+p.fifo_ticks+p.ata_other_ticks);
    assert(image_batch_writes-images==2U && image_batch_bytes-image_bytes==65536U);
    for(unsigned lba=0U;lba<128U;++lba)for(unsigned word=0U;word<256U;++word) {
        const unsigned offset=lba*512U+word*2U;
        assert(a->data[offset]==(uint8_t)word && a->data[offset+1U]==(uint8_t)lba);
    }
    /* Reset before the final sector discards only the unfinished command. */
    command(0x30U,0U,0U,2U);amiga_content_service_poll();
    for(unsigned i=0;i<256U;i++)fifo[i]=0x1234;
    ide_request=5U;amiga_content_service_poll();assert((ide_regs[5]&0xff00U)==0x5c00U);
    ide_request=6U;amiga_content_service_poll();read_command(0U,a,0U,1U);
    /* Refuse command success until the journal succeeds. Retry with exactly
     * the bytes captured from the FIFO on both guest transfers. */
    command(0x30U,0U,9U,2U);amiga_content_service_poll();
    for(unsigned i=0;i<256;i++)fifo[i]=0xc123;
    ide_request=5U;amiga_content_service_poll();
    for(unsigned i=0;i<256;i++)fifo[i]=0xd456;
    fail_write=true;ide_request=5U;amiga_content_service_poll();
    assert(amiga_content_service_faulted() && ide_request==5U && (ide_regs[5]&0xff00U)!=0x5400U);
    unsigned transfers=bulk_commands;
    fail_write=false;assert(amiga_content_service_retry()==0);amiga_content_service_poll();
    assert(bulk_commands==transfers && (ide_regs[5]&0xff00U)==0x5400U);
    memset(handles,0,sizeof(handles));amiga_content_service_init(&link,ROOT,MT_AMIGA_ECS,progress_reads,NULL);
    assert(amiga_content_service_boot()==0);
    assert(a->data[9*512]==0x23 && a->data[9*512+1]==0xc1);
    assert(a->data[10*512]==0x56 && a->data[10*512+1]==0xd4);
    puts("PASS ATA read-ahead, grouped journal writes, command completion, reset, retry and recovery");return 0;
}
