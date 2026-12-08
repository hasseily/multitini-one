/* SPDX-License-Identifier: GPL-3.0-only */
#include "iigs_hdd_journal.h"
#include "multitini_core_package.h"
#include <stdio.h>
#include <string.h>

enum { SECTOR=512, SLOT=MT_IIGS_HDD_JOURNAL_SLOT_BYTES, SLOTS=MT_IIGS_HDD_JOURNAL_ENTRIES,
       CRC_AT=508, SUPER_PATH=84, RECORD_DATA=40, GROUP_SIZE=296, GROUP_INDEX=300 };
_Static_assert(MT_HDD_JOURNAL_MAX_PATH==CRC_AT-SUPER_PATH,"Journal path must fit the on-disk header");
static const uint8_t super_magic[8]={'M','T','G','S','W','A','L','1'};
static const uint8_t record_magic[8]={'M','T','G','S','R','E','D','1'};

/* CPU0 is the sole synchronous owner of this filesystem. The SD backend
 * checks card status after every physical write in this scope, including
 * metadata writes made while creating, replaying or closing the journal. */
static unsigned durable_operations;

int mt_smartport_durable_write_active(void)
{
    return durable_operations != 0;
}

static mt_sd_result_t status(mt_sd_status_t code)
{ return (mt_sd_result_t){code,0U,0U}; }
static uint64_t stage_start(const mt_iigs_hdd_journal_t *j)
{ return j->observer!=NULL ? j->observer->now():0U; }
#if MT_SD_SYNC_PROFILE
#define TRACE_SCOPE(j,s) do { if((j)->observer)(j)->observer->scope(s); } while(0)
#define TRACE_START(j,l,n,t) do { if((j)->observer)(j)->observer->operation_start(l,n,t); } while(0)
#else
#define TRACE_SCOPE(j,s) ((void)0)
#define TRACE_START(j,l,n,t) ((void)0)
#endif
static void stage_end(const mt_iigs_hdd_journal_t *j,mt_hdd_journal_stage_t stage,
                      uint64_t start,mt_sd_result_t result,size_t bytes)
{
    if(j->observer!=NULL) {
        const uint64_t ticks=j->observer->now()-start;
        j->observer->record(stage,ticks,result.status==MT_SD_OK ? bytes:0U);
#if MT_SD_SYNC_PROFILE
        if(stage==MT_HDD_APPEND || stage==MT_HDD_CHECKPOINT)
            j->observer->operation_end(stage==MT_HDD_CHECKPOINT,ticks);
#endif
    }
}
static uint32_t get32(const uint8_t *p)
{ return (uint32_t)p[0]|((uint32_t)p[1]<<8)|((uint32_t)p[2]<<16)|((uint32_t)p[3]<<24); }
static uint64_t get64(const uint8_t *p)
{ return get32(p)|((uint64_t)get32(p+4)<<32); }
static void put32(uint8_t *p,uint32_t v)
{ for(unsigned i=0;i<4;++i)p[i]=(uint8_t)(v>>(8U*i)); }
static void put64(uint8_t *p,uint64_t v)
{ put32(p,(uint32_t)v); put32(p+4,(uint32_t)(v>>32)); }
static void seal(uint8_t sector[SECTOR])
{ put32(sector+CRC_AT,mt_core_package_crc32(sector,CRC_AT)); }
static bool sealed(const uint8_t sector[SECTOR])
{ return get32(sector+CRC_AT)==mt_core_package_crc32(sector,CRC_AT); }

static mt_sd_result_t exact(mt_sd_result_t result,size_t size,mt_sd_status_t short_io)
{ return result.status==MT_SD_OK && result.size!=size ? status(short_io):result; }
static mt_sd_result_t read_at(mt_sd_file_t *file,uint64_t offset,uint8_t *data,size_t size)
{
    mt_sd_result_t r=mt_sd_file_seek(file,(int64_t)offset,SEEK_SET);
    return r.status==MT_SD_OK ? exact(mt_sd_file_read(file,data,size),size,MT_SD_READ_FAILED):r;
}
static mt_sd_result_t write_at(mt_sd_file_t *file,uint64_t offset,const uint8_t *data,size_t size,bool journal)
{
    mt_sd_result_t r=mt_sd_file_seek(file,(int64_t)offset,SEEK_SET);
    if(r.status==MT_SD_OK)
        r=journal ? mt_sd_file_write_journal(file,data,size):mt_sd_file_write_buffered(file,data,size);
    return exact(r,size,MT_SD_WRITE_FAILED);
}
static mt_sd_result_t release_file(mt_iigs_hdd_journal_t *j)
{
    if(j->file==NULL)return status(MT_SD_OK);
    mt_sd_result_t r=mt_sd_file_close_retryable(j->file);
    if(r.status==MT_SD_OK)j->file=NULL;
    return r;
}
static void sidecar(const mt_iigs_hdd_journal_t *j,const char *suffix,char out[512])
{
    /* open bounds the canonical path against the smaller superblock field. */
    size_t n=strlen(j->path);
    memcpy(out,j->path,n); memcpy(out+n,suffix,strlen(suffix)+1U);
}

static void make_super(const mt_iigs_hdd_journal_t *j,unsigned slot,uint64_t watermark,uint8_t data[SECTOR])
{
    memset(data,0,SECTOR); memcpy(data,super_magic,8);
    put32(data+8,slot); put32(data+12,SLOTS); put64(data+16,watermark); put64(data+24,~watermark);
    put64(data+32,j->file_size); put64(data+40,j->data_offset); put64(data+48,j->data_size);
    memcpy(data+56,j->identity,sizeof(j->identity));
    size_t n=strlen(j->path); put32(data+80,(uint32_t)n); memcpy(data+SUPER_PATH,j->path,n);
    seal(data);
}
static bool bind_image(mt_iigs_hdd_journal_t *j)
{
    uint8_t data[SECTOR];
    if(!mt_sd_file_identity(j->image,j->identity))return false;
    make_super(j,0,0,data);
    j->binding=mt_core_package_crc32(data+32,CRC_AT-32U);
    return true;
}
static void make_record(const mt_iigs_hdd_journal_t *j,uint64_t seq,uint32_t lba,
                        const uint8_t sector[SECTOR],uint8_t wire[SLOT],unsigned group,unsigned index)
{
    uint64_t start=stage_start(j);
    const uint32_t payload_crc=mt_core_package_crc32(sector,SECTOR);
    stage_end(j,MT_HDD_PAYLOAD_CRC,start,status(MT_SD_OK),SECTOR);
    for(unsigned half=0;half<2;++half) {
        start=stage_start(j);
        uint8_t *p=wire+half*SECTOR;
        memset(p,0,SECTOR); memcpy(p,record_magic,8);
        put64(p+8,seq); put64(p+16,~seq); put32(p+24,lba); put32(p+28,j->binding);
        put32(p+32,half); put32(p+36,payload_crc);
        memcpy(p+RECORD_DATA,sector+half*256U,256);
        if(group>1U) { put32(p+GROUP_SIZE,group); put32(p+GROUP_INDEX,index); }
        stage_end(j,MT_HDD_RECORD_PACK,start,status(MT_SD_OK),256U);
        start=stage_start(j);
        seal(p);
        stage_end(j,MT_HDD_RECORD_SEAL,start,status(MT_SD_OK),CRC_AT);
    }
}

static mt_sd_result_t scan(mt_iigs_hdd_journal_t *j)
{
    mt_sd_result_t r=mt_sd_file_seek(j->file,0,SEEK_END);
    if(r.status!=MT_SD_OK)return r;
    if(mt_sd_file_tell(j->file)!=MT_IIGS_HDD_JOURNAL_BYTES)return status(MT_SD_JOURNAL_INVALID);
    uint8_t wire[SLOT],expected[SECTOR];
    uint64_t marks[2]={0,0};
    bool valid[2]={false,false};
    for(unsigned i=0;i<2;++i) {
        r=read_at(j->file,(uint64_t)i*SLOT,wire,SECTOR);
        if(r.status!=MT_SD_OK)return r;
        if(!sealed(wire))continue; /* An interrupted watermark update can tear one copy. */
        marks[i]=get64(wire+16); make_super(j,i,marks[i],expected);
        if(memcmp(expected,wire,SECTOR)!=0)return status(MT_SD_JOURNAL_INVALID);
        valid[i]=true;
    }
    if(!valid[0] && !valid[1])return status(MT_SD_JOURNAL_INVALID);
    unsigned active=!valid[0] || (valid[1] && marks[1]>marks[0]) ? 1U:0U;
    if(valid[1U-active] && marks[active]-marks[1U-active]>SLOTS)return status(MT_SD_JOURNAL_INVALID);
    j->watermark=marks[active]; j->superblock=active; j->count=0;
    bool gap=false;
    unsigned group_size=0,group_index=0;
    uint32_t first_lba=0;
    for(unsigned i=0;i<SLOTS;++i) {
        unsigned slot=(unsigned)((j->watermark+i)%SLOTS);
        r=read_at(j->file,(uint64_t)(slot+2U)*SLOT,wire,SLOT);
        if(r.status!=MT_SD_OK)return r;
        bool current[2]={false,false};
        for(unsigned half=0;half<2;++half) {
            const uint8_t *p=wire+half*SECTOR;
            if(!sealed(p))continue; /* zero-filled, obsolete or interrupted half */
            uint64_t seq=get64(p+8);
            if(memcmp(p,record_magic,8)!=0 || seq==0 || get64(p+16)!=~seq ||
               get32(p+32)!=half || get32(p+28)!=j->binding || (seq-1U)%SLOTS!=slot ||
               (uint64_t)get32(p+24)>=j->data_size/SECTOR)
                return status(MT_SD_JOURNAL_INVALID);
            if(seq>j->watermark) {
                if(seq-j->watermark!=i+1U)return status(MT_SD_JOURNAL_INVALID);
                current[half]=true;
            }
        }
        if(!current[0] || !current[1] || get32(wire+24)!=get32(wire+SECTOR+24) ||
           get32(wire+36)!=get32(wire+SECTOR+36) ||
           memcmp(wire+GROUP_SIZE,wire+SECTOR+GROUP_SIZE,8U)!=0) {
            if(group_index)return status(MT_SD_JOURNAL_INVALID);
            gap=true; continue;
        }
        const unsigned members=get32(wire+GROUP_SIZE),index=get32(wire+GROUP_INDEX);
        const uint32_t lba=get32(wire+24);
        if((members || index) && (!j->amiga || members<2 || members>SLOTS || index>=members))
            return status(MT_SD_JOURNAL_INVALID);
        if(group_index) {
            if(members!=group_size || index!=group_index || (uint64_t)first_lba+index!=lba)
                return status(MT_SD_JOURNAL_INVALID);
            if(++group_index==group_size)group_index=0;
        } else if(index) {
            /* A power cut before the leader was published can leave any
             * subset of followers. They are never independent writes. */
            gap=true; continue;
        } else {
            if(gap || members>SLOTS-i)return status(MT_SD_JOURNAL_INVALID);
            group_size=members;group_index=members ? 1U:0U;first_lba=lba;
        }
        uint8_t *out=j->sectors[i];
        memcpy(out,wire+RECORD_DATA,256); memcpy(out+256,wire+SECTOR+RECORD_DATA,256);
        if(mt_core_package_crc32(out,SECTOR)!=get32(wire+36))return status(MT_SD_JOURNAL_INVALID);
        j->lbas[i]=get32(wire+24); ++j->count;
    }
    return status(group_index ? MT_SD_JOURNAL_INVALID:MT_SD_OK);
}

static mt_sd_result_t open_existing(mt_iigs_hdd_journal_t *j)
{
    char path[512]; sidecar(j,j->amiga ? ".amwal":".gswal",path);
    mt_sd_info_t info;
    mt_sd_result_t r=mt_sd_file_stat(path,&info);
    if(mt_sd_result_is_missing(r))return status(j->published ? MT_SD_JOURNAL_INVALID:MT_SD_OK);
    if(r.status!=MT_SD_OK)return r;
    if(!bind_image(j))return status(MT_SD_JOURNAL_INVALID);
    r=mt_sd_file_open(path,j->writable ? "r+b":"rb",&j->file);
    if(r.status!=MT_SD_OK)return r;
    mt_sd_file_mark_journal(j->file);
    j->published=true;
    return scan(j);
}

/* A staging file can never contain an acknowledged write. A power cut may
 * persist its new length or some sectors before both headers reach the card.
 * Only reconstruct missing/zero bytes of the intended empty journal; preserve
 * any nonzero content belonging to another image or outside that format. */
static void empty_slot(const mt_iigs_hdd_journal_t *j,unsigned slot,uint8_t wire[SLOT])
{
    memset(wire,0,SLOT);
    if(slot<2)make_super(j,slot,0,wire);
}
static mt_sd_result_t create_journal(mt_iigs_hdd_journal_t *j)
{
    if(!bind_image(j))return status(MT_SD_JOURNAL_INVALID);
    char temp[512],path[512];
    sidecar(j,j->amiga ? ".amwal.tmp":".gswal.tmp",temp);
    sidecar(j,j->amiga ? ".amwal":".gswal",path);
    mt_sd_info_t info;
    mt_sd_result_t r=mt_sd_file_stat(temp,&info);
    const bool fresh=mt_sd_result_is_missing(r);
    if(!fresh && r.status!=MT_SD_OK)return r;
    if(!fresh && info.size>MT_IIGS_HDD_JOURNAL_BYTES)return status(MT_SD_JOURNAL_INVALID);
    r=mt_sd_file_open(temp,fresh ? "xb":"r+b",&j->file);
    if(r.status!=MT_SD_OK)return r;
    mt_sd_file_mark_journal(j->file);
    const uint64_t previous=fresh ? 0U:info.size;
    uint8_t wire[SLOT],saved[SLOT];
    unsigned first_incomplete=(unsigned)(previous/SLOT);
    /* Validate the whole existing file before changing a single byte. */
    for(unsigned i=0;(uint64_t)i*SLOT<previous;++i) {
        const uint64_t offset=(uint64_t)i*SLOT;
        size_t present=(size_t)(previous-offset<SLOT ? previous-offset:SLOT);
        empty_slot(j,i,wire);
        r=read_at(j->file,offset,saved,present);
        if(r.status!=MT_SD_OK)return r;
        for(size_t pos=0;pos<present;++pos)if(saved[pos]!=wire[pos]) {
            if(saved[pos]!=0)return status(MT_SD_JOURNAL_INVALID);
            if(i<first_incomplete)first_incomplete=i;
        }
    }
    for(unsigned i=first_incomplete;i<SLOTS+2U;++i) {
        empty_slot(j,i,wire);
        r=write_at(j->file,(uint64_t)i*SLOT,wire,SLOT,false);
        if(r.status!=MT_SD_OK)return r;
    }
    r=release_file(j); /* checked sync + close before publication */
    if(r.status!=MT_SD_OK)return r;
    r=mt_sd_file_rename(temp,path);
    if(r.status!=MT_SD_OK)return r;
    j->published=true;
    return open_existing(j);
}

static mt_sd_result_t resolve_uncertain(mt_iigs_hdd_journal_t *j)
{
    if(!j->uncertain)return status(MT_SD_OK);
    const uint64_t start=stage_start(j);
    TRACE_SCOPE(j,MT_TRACE_PREPARE);
    mt_sd_result_t r=release_file(j);
    if(r.status==MT_SD_OK)r=open_existing(j);
    if(r.status==MT_SD_OK)j->uncertain=false;
    TRACE_SCOPE(j,MT_TRACE_SCOPE_COUNT);
    stage_end(j,MT_HDD_PREPARE,start,r,0U);
    return r;
}

static mt_sd_result_t write_checkpoint(mt_iigs_hdd_journal_t *j)
{
    /* Preserve sequence order across overlapping LBAs. Contiguous sectors
     * use one FatFs write, with one image sync for the complete batch. */
    for(unsigned i=0;i<j->count;) {
        const uint64_t scan_start=stage_start(j);
        unsigned end=i+1U;
        while(end<j->count && (uint64_t)j->lbas[end]==(uint64_t)j->lbas[i]+end-i)++end;
        uint64_t offset=j->data_offset+(uint64_t)j->lbas[i]*SECTOR;
        stage_end(j,MT_HDD_RUN_SCAN,scan_start,status(MT_SD_OK),(size_t)(end-i)*SECTOR);
        TRACE_SCOPE(j,MT_TRACE_IMAGE_WRITE);
        const uint64_t start=stage_start(j);
        const size_t bytes=(size_t)(end-i)*SECTOR;
        mt_sd_result_t r=write_at(j->image,offset,(const uint8_t *)j->sectors+(size_t)i*SECTOR,bytes,false);
        TRACE_SCOPE(j,MT_TRACE_SCOPE_COUNT);
        stage_end(j,MT_HDD_IMAGE_WRITE,start,r,bytes);
        if(r.status!=MT_SD_OK)return r;
        i=end;
    }
    const uint64_t sync_start=stage_start(j);
    TRACE_SCOPE(j,MT_TRACE_IMAGE_SYNC);
    mt_sd_result_t r=mt_sd_file_sync(j->image);
    TRACE_SCOPE(j,MT_TRACE_SCOPE_COUNT);
    stage_end(j,MT_HDD_IMAGE_SYNC,sync_start,r,0U);
    if(r.status!=MT_SD_OK)return r;
    uint64_t mark=j->watermark+j->count;
    unsigned slot=1U-j->superblock;
    const uint64_t header_start=stage_start(j);
    uint8_t data[SECTOR]; make_super(j,slot,mark,data);
    stage_end(j,MT_HDD_HEADER_ENCODE,header_start,status(MT_SD_OK),SECTOR);
    const uint64_t io_start=stage_start(j);
    TRACE_SCOPE(j,MT_TRACE_HEADER);
    r=write_at(j->file,(uint64_t)slot*SLOT,data,SECTOR,true);
    TRACE_SCOPE(j,MT_TRACE_SCOPE_COUNT);
    stage_end(j,MT_HDD_HEADER_IO,io_start,r,SECTOR);
    stage_end(j,MT_HDD_HEADER_SYNC,header_start,r,SECTOR);
    if(r.status==MT_SD_OK) { j->watermark=mark; j->superblock=slot; j->count=0; }
    return r;
}

static mt_sd_result_t checkpoint(mt_iigs_hdd_journal_t *j)
{
    const uint64_t start=stage_start(j);
    const size_t bytes=(size_t)j->count*SECTOR;
    TRACE_START(j,j->lbas[0],j->count,start);
    const mt_sd_result_t r=write_checkpoint(j);
    stage_end(j,MT_HDD_CHECKPOINT,start,r,bytes);
    return r;
}

static mt_sd_result_t journal_checkpoint(mt_iigs_hdd_journal_t *j)
{
    if(j==NULL || !j->opened)return status(MT_SD_INVALID_ARGUMENT);
    mt_sd_result_t r=resolve_uncertain(j);
    if(r.status==MT_SD_OK && j->count!=0)r=checkpoint(j);
    if(r.status!=MT_SD_OK)j->uncertain=true;
    return r;
}

static mt_sd_result_t journal_open(mt_iigs_hdd_journal_t *j,mt_sd_file_t *image,
    const char *canonical_path,uint64_t file_size,uint64_t data_offset,uint64_t data_size,bool writable,bool amiga)
{
    if(j==NULL || j->opened || j->file!=NULL || image==NULL || canonical_path==NULL ||
       canonical_path[0]=='\0' || strlen(canonical_path)>CRC_AT-SUPER_PATH ||
       file_size>INT64_MAX || data_offset>file_size || data_size>file_size-data_offset ||
       data_size==0 || (data_offset%SECTOR)!=0 || (data_size%SECTOR)!=0 ||
       data_size/SECTOR>UINT32_MAX)return status(MT_SD_INVALID_ARGUMENT);
    memset(j,0,sizeof(*j)); j->image=image; j->writable=writable; j->amiga=amiga;
    j->file_size=file_size; j->data_offset=data_offset; j->data_size=data_size;
    memcpy(j->path,canonical_path,strlen(canonical_path)+1U);
    mt_sd_result_t r=open_existing(j);
    if(r.status==MT_SD_OK && j->count!=0)
        r=writable ? checkpoint(j):status(MT_SD_JOURNAL_INVALID);
    if(r.status!=MT_SD_OK) {
        /* Recovery is repeatable. Unmount an invalid/RO-dirty log without
         * modifying it; a failed close remains retriable via public close. */
        mt_sd_result_t cleanup=release_file(j);
        return cleanup.status==MT_SD_OK ? r:cleanup;
    }
    j->opened=true;
    return r;
}

static mt_sd_result_t append_group(mt_iigs_hdd_journal_t *j,uint32_t lba,const uint8_t *data,
                                   unsigned n,uint64_t seq,unsigned slot)
{
    /* One synchronous owner. Keep record data off the ARM stack. */
    static _Alignas(32) uint8_t wire[SLOTS*SLOT];
    const uint64_t append_start=stage_start(j);
    TRACE_START(j,lba,n,append_start);
    for(unsigned i=0;i<n;++i)make_record(j,seq+i,lba+i,data+i*SECTOR,wire+i*SLOT,n,i);
    const uint64_t offset=(uint64_t)(slot+2U)*SLOT;
    const uint64_t io_start=stage_start(j);
    TRACE_SCOPE(j,MT_TRACE_APPEND);
    mt_sd_result_t r=status(MT_SD_OK);
    if(n>1U) {
        const size_t followers=(n-1U)*SLOT;
        r=exact(mt_sd_file_overwrite_journal_data(j->file,MT_IIGS_HDD_JOURNAL_BYTES,
                                                  offset+SLOT,wire+SLOT,followers),followers,MT_SD_WRITE_FAILED);
    }
    if(r.status==MT_SD_OK)
        r=exact(mt_sd_file_overwrite_journal_data(j->file,MT_IIGS_HDD_JOURNAL_BYTES,
                                                  offset,wire,SLOT),SLOT,MT_SD_WRITE_FAILED);
    TRACE_SCOPE(j,MT_TRACE_SCOPE_COUNT);
    stage_end(j,MT_HDD_APPEND_IO,io_start,r,n*SLOT);
    if(r.status==MT_SD_OK) {
        const uint64_t publish_start=stage_start(j);
        memcpy((uint8_t *)j->sectors+j->count*SECTOR,data,n*SECTOR);
        for(unsigned i=0;i<n;++i)j->lbas[j->count++]=lba+i;
        stage_end(j,MT_HDD_RAM_PUBLISH,publish_start,r,n*SECTOR);
    } else j->uncertain=true;
    stage_end(j,MT_HDD_APPEND,append_start,r,n*SLOT);
    return r;
}

static mt_sd_result_t journal_write(mt_iigs_hdd_journal_t *j,uint32_t lba,const uint8_t *data,unsigned sectors)
{
    if(j==NULL || !j->opened || !j->writable || data==NULL || !sectors || sectors>SLOTS ||
       (uint64_t)lba+sectors>j->data_size/SECTOR)
        return status(MT_SD_INVALID_ARGUMENT);
    mt_sd_result_t r=resolve_uncertain(j);
    if(r.status==MT_SD_OK && j->file==NULL) {
        const uint64_t start=stage_start(j);
        TRACE_SCOPE(j,MT_TRACE_PREPARE);
        r=create_journal(j);
        TRACE_SCOPE(j,MT_TRACE_SCOPE_COUNT);
        stage_end(j,MT_HDD_PREPARE,start,r,0U);
    }
    if(r.status!=MT_SD_OK) { j->uncertain=true; return r; }
    while(sectors) {
        if(j->count==SLOTS) {
            r=checkpoint(j);
            if(r.status!=MT_SD_OK) { j->uncertain=true; return r; }
        }
        unsigned n=sectors<SLOTS-j->count ? sectors:SLOTS-j->count;
        if(j->watermark>UINT64_MAX-j->count-n)return status(MT_SD_JOURNAL_INVALID);
        const uint64_t seq=j->watermark+j->count+1U;
        const unsigned slot=(unsigned)((seq-1U)%SLOTS);
        if(n>SLOTS-slot)n=SLOTS-slot;
        r=append_group(j,lba,data,n,seq,slot);
        if(r.status!=MT_SD_OK)return r;
        sectors-=n;
        lba+=n;
        data+=n*SECTOR;
    }
    return status(MT_SD_OK);
}

mt_sd_result_t iigs_hdd_journal_read(mt_iigs_hdd_journal_t *j,uint32_t lba,uint8_t data[SECTOR],bool *found)
{
    if(found!=NULL)*found=false;
    if(j==NULL || !j->opened || found==NULL || data==NULL || lba>=j->data_size/SECTOR)
        return status(MT_SD_INVALID_ARGUMENT);
    if(j->uncertain) {
        ++durable_operations;
        mt_sd_result_t r=resolve_uncertain(j);
        --durable_operations;
        if(r.status!=MT_SD_OK)return r;
    }
    for(unsigned i=j->count;i>0;--i)if(j->lbas[i-1U]==lba) {
        memcpy(data,j->sectors[i-1U],SECTOR); *found=true; break;
    }
    return status(MT_SD_OK);
}

mt_sd_result_t iigs_hdd_journal_close(mt_iigs_hdd_journal_t *j)
{
    if(j==NULL)return status(MT_SD_INVALID_ARGUMENT);
    ++durable_operations;
    mt_sd_result_t r=j->opened ? journal_checkpoint(j):status(MT_SD_OK);
    if(r.status==MT_SD_OK)r=release_file(j);
    if(r.status==MT_SD_OK)memset(j,0,sizeof(*j));
    --durable_operations;
    return r;
}

mt_sd_result_t iigs_hdd_journal_open(mt_iigs_hdd_journal_t *j,mt_sd_file_t *image,
    const char *canonical_path,uint64_t file_size,uint64_t data_offset,uint64_t data_size,bool writable)
{
    ++durable_operations;
    mt_sd_result_t r=journal_open(j,image,canonical_path,file_size,data_offset,data_size,writable,false);
    --durable_operations;
    return r;
}

mt_sd_result_t amiga_hdd_journal_open(mt_iigs_hdd_journal_t *j,mt_sd_file_t *image,
    const char *canonical_path,uint64_t file_size,bool writable)
{
    ++durable_operations;
    mt_sd_result_t r=journal_open(j,image,canonical_path,file_size,0,file_size,writable,true);
    --durable_operations;
    return r;
}

mt_sd_result_t iigs_hdd_journal_write(mt_iigs_hdd_journal_t *j,uint32_t lba,const uint8_t data[SECTOR])
{
    ++durable_operations;
    mt_sd_result_t r=journal_write(j,lba,data,1U);
    --durable_operations;
    return r;
}

mt_sd_result_t amiga_hdd_journal_write_many(mt_iigs_hdd_journal_t *j,uint32_t lba,
                                            const uint8_t *data,unsigned sectors)
{
    if(!j || !j->amiga)return status(MT_SD_INVALID_ARGUMENT);
    ++durable_operations;
    mt_sd_result_t r=journal_write(j,lba,data,sectors);
    --durable_operations;
    return r;
}

mt_sd_result_t iigs_hdd_journal_checkpoint(mt_iigs_hdd_journal_t *j)
{
    ++durable_operations;
    mt_sd_result_t r=journal_checkpoint(j);
    --durable_operations;
    return r;
}
