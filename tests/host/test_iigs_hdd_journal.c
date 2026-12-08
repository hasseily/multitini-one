/* SPDX-License-Identifier: GPL-3.0-only */
/* Exercise the firmware WAL with media that can lose dirty buffers and tear
 * sector writes. Drop all open handles and firmware RAM on every power cut. */
#include "iigs_hdd_journal.h"

#include <assert.h>
#include <setjmp.h>
#include <stdio.h>
#include <string.h>

#define IMAGE "0:/cores/appleiigs/media/BenchTest.po"
#define BLOCKS 70U
#define CAP MT_IIGS_HDD_JOURNAL_BYTES
#define OK(call) assert((call).status == MT_SD_OK)

struct bytes {
    char path[256];
    size_t size;
    uint8_t data[CAP];
};
struct mt_sd_file {
    struct bytes cached, durable;
    size_t pos;
    bool owned;
};
static mt_sd_file_t files[3], before_files[3];
static mt_iigs_hdd_journal_t wal, before_wal;
static uint8_t expected[BLOCKS][512], before_expected[BLOCKS][512], id[24];
static jmp_buf reset;
static unsigned event, stop_event, tear, cuts, syncs, data_syncs, writes, unlinks;
static bool reject_next_sync;
static bool amiga_media;

static mt_sd_result_t result(mt_sd_status_t status, size_t size)
{
    return (mt_sd_result_t){status, status == MT_SD_OPEN_FAILED ? 4U : 0U, size};
}

/* Simulate either side of a durability barrier. A controller may already
 * have written any part of its dirty data before reporting sync success. */
static void media_event(mt_sd_file_t *f, size_t start, size_t size)
{
    if (++event != stop_event) return;
    size_t skip=0, take=0;
    switch (tear) {
    case 0: break;
    case 1: take=size; break;
    case 2: take=size < 512U ? size/2U : 512U; break;
    case 3: skip=size < 512U ? size/2U : 512U; take=size-skip; break;
    case 4: skip=size/4U; take=size/2U; break;
    }
    if (take) {
        memcpy(f->durable.data+start+skip,f->cached.data+start+skip,take);
        if (f->durable.size < start+skip+take) f->durable.size=start+skip+take;
    }
    longjmp(reset,1);
}

static mt_sd_file_t *lookup(const char *path)
{
    for (unsigned i=0;i<3U;++i) if (!strcmp(files[i].cached.path,path)) return &files[i];
    return NULL;
}

mt_sd_result_t mt_sd_file_open(const char *path,const char *mode,mt_sd_file_t **out)
{
    mt_sd_file_t *f=lookup(path);
    *out=NULL;
    if (f && mode[0]=='x') return result(MT_SD_FILE_EXISTS,0);
    if (!f && mode[0]=='r') return result(MT_SD_OPEN_FAILED,0);
    if (f && f->owned) return result(MT_SD_FILE_BUSY,0);
    if (!f) {
        for (unsigned i=0;i<3U && !f;++i) if (!files[i].cached.path[0]) f=&files[i];
        assert(f && strlen(path)<sizeof f->cached.path);
        memset(f,0,sizeof *f);
        strcpy(f->cached.path,path);
        strcpy(f->durable.path,path);
        media_event(f,0,0);
    }
    f->owned=true; f->pos=0; *out=f;
    return result(MT_SD_OK,0);
}

mt_sd_result_t mt_sd_file_seek(mt_sd_file_t *f,int64_t offset,int origin)
{
    assert(f && f->owned);
    int64_t base=origin==2 ? (int64_t)f->cached.size : origin==1 ? (int64_t)f->pos : 0;
    assert(offset >= -base && offset+base <= (int64_t)CAP);
    f->pos=(size_t)(offset+base);
    return result(MT_SD_OK,0);
}

int64_t mt_sd_file_tell(const mt_sd_file_t *f) { return (int64_t)f->pos; }

mt_sd_result_t mt_sd_file_read(mt_sd_file_t *f,void *data,size_t size)
{
    assert(f && f->owned);
    size_t left=f->pos < f->cached.size ? f->cached.size-f->pos : 0;
    if (size>left) size=left;
    memcpy(data,f->cached.data+f->pos,size); f->pos+=size;
    return result(MT_SD_OK,size);
}

mt_sd_result_t mt_sd_file_write_buffered(mt_sd_file_t *f,const void *data,size_t size)
{
    assert(f && f->owned && f->pos+size<=CAP);
    assert(mt_smartport_durable_write_active());
    ++writes;
    size_t start=f->pos;
    memcpy(f->cached.data+start,data,size);
    f->pos+=size;
    if (f->cached.size < f->pos) f->cached.size=f->pos;
    media_event(f,start,size);
    return result(MT_SD_OK,size);
}

mt_sd_result_t mt_sd_file_sync(mt_sd_file_t *f)
{
    assert(f && f->owned);
    assert(mt_smartport_durable_write_active());
    ++syncs;
    media_event(f,0,f->cached.size);
    if (reject_next_sync) { reject_next_sync=false; return result(MT_SD_SYNC_FAILED,0); }
    f->durable=f->cached;
    return result(MT_SD_OK,0);
}

mt_sd_result_t mt_sd_file_write_journal(mt_sd_file_t *f,const void *data,size_t size)
{
    assert(f->pos < 2U*MT_IIGS_HDD_JOURNAL_SLOT_BYTES && size==512U);
    mt_sd_result_t r=mt_sd_file_write_buffered(f,data,size);
    if (r.status==MT_SD_OK) r=mt_sd_file_sync(f);
    r.size=size;
    return r;
}

mt_sd_result_t mt_sd_file_overwrite_journal_data(mt_sd_file_t *f,uint64_t allocated_size,
                                                 uint64_t offset,const void *data,size_t size)
{
    assert(!strcmp(f->durable.path,amiga_media ? IMAGE ".amwal":IMAGE ".gswal"));
    assert(f->cached.size==allocated_size && f->durable.size==allocated_size);
    assert(size && size%MT_IIGS_HDD_JOURNAL_SLOT_BYTES==0 && offset%MT_IIGS_HDD_JOURNAL_SLOT_BYTES==0);
    assert(offset>=2U*MT_IIGS_HDD_JOURNAL_SLOT_BYTES && offset<=allocated_size-size);
    f->pos=(size_t)offset;
    mt_sd_result_t r=mt_sd_file_write_buffered(f,data,size);
    assert(r.status==MT_SD_OK && r.size==size);
    ++data_syncs;
    /* A data-only barrier persists just the slot. Directory contents and
     * allocation stay exactly as they were before this successful write. */
    media_event(f,(size_t)offset,size);
    if (reject_next_sync) { reject_next_sync=false; return result(MT_SD_SYNC_FAILED,size); }
    memcpy(f->durable.data+offset,f->cached.data+offset,size);
    return r;
}

mt_sd_result_t mt_sd_file_close_retryable(mt_sd_file_t *f)
{
    mt_sd_result_t r=mt_sd_file_sync(f);
    if (r.status==MT_SD_OK) f->owned=false;
    return r;
}

mt_sd_result_t mt_sd_file_remove(const char *path)
{
    mt_sd_file_t *f=lookup(path);
    assert(f && !f->owned);
    memset(f,0,sizeof *f); ++unlinks; media_event(f,0,0);
    return result(MT_SD_OK,0);
}

mt_sd_result_t mt_sd_file_rename(const char *old_path,const char *new_path)
{
    mt_sd_file_t *f=lookup(old_path);
    assert(f && !f->owned && !lookup(new_path));
    strcpy(f->cached.path,new_path); strcpy(f->durable.path,new_path);
    media_event(f,0,0);
    return result(MT_SD_OK,0);
}

mt_sd_result_t mt_sd_file_stat(const char *path,mt_sd_info_t *info)
{
    mt_sd_file_t *f=lookup(path);
    if (!f) return result(MT_SD_OPEN_FAILED,0);
    memset(info,0,sizeof *info); info->size=f->cached.size;
    return result(MT_SD_OK,0);
}

bool mt_sd_result_is_missing(mt_sd_result_t r) { return r.status==MT_SD_OPEN_FAILED && r.backend_status==4U; }
void mt_sd_file_mark_journal(mt_sd_file_t *file) { assert(file && file->owned); }
bool mt_sd_file_identity(const mt_sd_file_t *f,uint8_t identity[24])
{
    assert(f==&files[0]); memcpy(identity,id,24); return true;
}

static mt_sd_result_t mount(bool writable)
{
    if(amiga_media)return amiga_hdd_journal_open(&wal,&files[0],IMAGE,BLOCKS*512U,writable);
    return iigs_hdd_journal_open(&wal,&files[0],IMAGE,BLOCKS*512U,0,BLOCKS*512U,writable);
}

static void cold_boot(void)
{
    stop_event=0;
    memset(&wal,0,sizeof wal);
    for (unsigned i=0;i<3U;++i) {
        files[i].owned=false; files[i].pos=0; files[i].cached=files[i].durable;
    }
    files[0].owned=true;
}

static void initialize(void)
{
    memset(files,0,sizeof files); memset(expected,0,sizeof expected);
    strcpy(files[0].durable.path,IMAGE);
    files[0].durable.size=sizeof expected;
    memset(id,0x5a,sizeof id); cold_boot();
    OK(mount(true));
}

static void payload(unsigned sequence,uint8_t data[512])
{
    for (unsigned i=0;i<512U;++i) data[i]=(uint8_t)(sequence*(i+1U)+i/11U);
}

static void store(unsigned lba,unsigned sequence)
{
    uint8_t data[512]; payload(sequence,data);
    OK(iigs_hdd_journal_write(&wal,lba,data));
    memcpy(expected[lba],data,512);
}

static void save_state(void)
{
    before_wal=wal; memcpy(before_files,files,sizeof files); memcpy(before_expected,expected,sizeof expected);
}

static void restore(void)
{
    wal=before_wal; memcpy(files,before_files,sizeof files); memcpy(expected,before_expected,sizeof expected);
    event=0; stop_event=0;
}

static void check_recovery(unsigned ambiguous_lba,unsigned sequence)
{
    uint8_t possible[512]; payload(sequence,possible);
    cold_boot(); OK(mount(true)); OK(iigs_hdd_journal_close(&wal));
    for (unsigned b=0;b<BLOCKS;++b) {
        const uint8_t *actual=files[0].durable.data+b*512U;
        if (b==ambiguous_lba && !memcmp(actual,possible,512)) continue;
        assert(!memcmp(actual,expected[b],512));
    }
}

static void perform(bool checkpoint,unsigned lba,unsigned seq)
{
    if (checkpoint) OK(iigs_hdd_journal_checkpoint(&wal));
    else store(lba,seq);
}

static void exercise_cuts(bool checkpoint,unsigned lba,unsigned seq)
{
    restore(); perform(checkpoint,lba,seq);
    const unsigned events=event;
    assert(events>0);
    for (unsigned n=1;n<=events;++n) for (tear=0;tear<5U;++tear) {
        restore(); stop_event=n;
        if (setjmp(reset)==0) { perform(checkpoint,lba,seq); assert(0); }
        ++cuts;
        check_recovery(checkpoint ? BLOCKS : lba,seq);
        /* Recovery must also leave a journal in which a new acknowledged
         * write survives the next reboot, including interrupted provisioning. */
        const unsigned next_lba=BLOCKS-1U;
        cold_boot(); OK(mount(true)); store(next_lba,190); OK(iigs_hdd_journal_close(&wal));
        assert(!memcmp(files[0].durable.data+next_lba*512U,expected[next_lba],512));
    }
    restore();
}

/* Reboot in the middle of mount-time replay itself. Each attempt starts
 * from the identical dirty durable bytes, with every old handle gone. */
static void interrupt_recovery(void)
{
    restore(); cold_boot(); event=0; OK(mount(true));
    const unsigned steps=event;
    assert(steps!=0);
    for (unsigned n=1;n<=steps;++n) for (tear=0;tear<5U;++tear) {
        restore(); cold_boot(); event=0; stop_event=n;
        if (setjmp(reset)==0) { OK(mount(true)); assert(0); }
        ++cuts; check_recovery(BLOCKS,0);
    }
    restore();
}

static void reject_corrupt_logs(void)
{
    restore(); cold_boot();
    mt_sd_file_t *log=lookup(IMAGE ".gswal");
    assert(log && log->durable.size==MT_IIGS_HDD_JOURNAL_BYTES);
    /* An invalid interior record followed by a good record cannot be a
     * single torn tail. Never partially checkpoint this ambiguous history. */
    log->durable.data[2048+111]^=1;
    cold_boot();
    const unsigned before=writes;
    assert(mount(true).status==MT_SD_JOURNAL_INVALID && writes==before);
    restore(); cold_boot();
    log->durable.data[7]^=1;
    log->durable.data[1024+7]^=1;
    cold_boot();
    assert(mount(true).status==MT_SD_JOURNAL_INVALID && writes==before);
    restore();
}

static void verify_overlay(unsigned lba)
{
    uint8_t data[512]; bool found=false;
    OK(iigs_hdd_journal_read(&wal,lba,data,&found));
    assert(found && !memcmp(data,expected[lba],512));
}

static void check_amiga_groups(void)
{
    uint8_t batch[8*512];
    for(unsigned i=0;i<8;i++)payload(17U+i,batch+i*512);
    amiga_media=true;
    initialize();store(0,83);save_state();
    restore();OK(amiga_hdd_journal_write_many(&wal,1,batch,8));
    const unsigned steps=event;
    assert(steps==4); /* Write and barrier for followers, then for leader. */
    for(unsigned n=1;n<=steps;n++)for(tear=0;tear<5;tear++) {
        restore();stop_event=n;
        if(setjmp(reset)==0) { OK(amiga_hdd_journal_write_many(&wal,1,batch,8));assert(0); }
        ++cuts;cold_boot();OK(mount(true));
        assert(!memcmp(files[0].durable.data,expected[0],512));
        const uint8_t *actual=files[0].durable.data+512;
        assert(!memcmp(actual,batch,sizeof batch) || !memcmp(actual,expected[1],sizeof batch));
        /* Reuse the tail after a cut with a differently sized command. */
        OK(amiga_hdd_journal_write_many(&wal,5,batch,3));
        cold_boot();OK(mount(true));
        assert(!memcmp(files[0].durable.data+5*512,batch,3*512));
    }
    restore();OK(amiga_hdd_journal_write_many(&wal,1,batch,8));
    cold_boot();OK(mount(true));assert(!memcmp(files[0].durable.data+512,batch,sizeof batch));
    amiga_media=false;
}

int main(void)
{
    initialize(); assert(!mt_smartport_durable_write_active());
    store(1,17); assert(!mt_smartport_durable_write_active());
    cold_boot(); OK(mount(true)); assert(!mt_smartport_durable_write_active());
    assert(!memcmp(files[0].durable.data+512U,expected[1],512));
    initialize(); save_state(); exercise_cuts(false,2,1);
    store(2,1);
    const unsigned initial_syncs=syncs,initial_data_syncs=data_syncs,initial_unlinks=unlinks;
    store(2,2); store(3,3);
    assert(syncs==initial_syncs && data_syncs==initial_data_syncs+2 && unlinks==initial_unlinks);
    verify_overlay(2); save_state();
    interrupt_recovery(); reject_corrupt_logs();
    exercise_cuts(false,2,8);
    exercise_cuts(true,0,0);
    /* Cross a generation boundary, then partially replace a reused slot. */
    for (unsigned n=3;n<MT_IIGS_HDD_JOURNAL_ENTRIES;++n) store(n,n+1U);
    save_state(); exercise_cuts(false,1,95);
    store(1,95); save_state(); exercise_cuts(false,2,96);
    verify_overlay(1);
    /* A changed backing allocation must never receive the old redo. */
    cold_boot(); ++id[23];
    const unsigned prior_writes=writes;
    assert(mount(true).status!=MT_SD_OK && writes==prior_writes);
    --id[23]; check_recovery(BLOCKS,0);
    /* A failed durability barrier must withhold success. After a reset all
     * earlier acknowledged writes survive and recovery can be repeated. */
    cold_boot(); OK(mount(true)); store(9,110);
    uint8_t next[512]; payload(111,next); reject_next_sync=true;
    assert(iigs_hdd_journal_write(&wal,10,next).status!=MT_SD_OK);
    check_recovery(10,111); check_recovery(10,111);
    check_amiga_groups();
    printf("Passed %u simulated power cuts, restart/replay, identity and sync failure checks.\n",cuts);
    return 0;
}
