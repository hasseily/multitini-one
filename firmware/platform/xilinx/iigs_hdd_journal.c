/* SPDX-License-Identifier: GPL-3.0-only */
#include "iigs_hdd_journal.h"
#include "multitini_core_package.h"
#include <stdio.h>
#include <string.h>

enum { SECTOR=512, SLOT=MT_IIGS_HDD_JOURNAL_SLOT_BYTES, SLOTS=MT_IIGS_HDD_JOURNAL_ENTRIES,
       CRC_AT=508, SUPER_PATH=84, RECORD_DATA=40 };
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
                        const uint8_t sector[SECTOR],uint8_t wire[SLOT])
{
    const uint32_t payload_crc=mt_core_package_crc32(sector,SECTOR);
    for(unsigned half=0;half<2;++half) {
        uint8_t *p=wire+half*SECTOR;
        memset(p,0,SECTOR); memcpy(p,record_magic,8);
        put64(p+8,seq); put64(p+16,~seq); put32(p+24,lba); put32(p+28,j->binding);
        put32(p+32,half); put32(p+36,payload_crc);
        memcpy(p+RECORD_DATA,sector+half*256U,256); seal(p);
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
                if(seq-j->watermark!=i+1U || gap)return status(MT_SD_JOURNAL_INVALID);
                current[half]=true;
            }
        }
        if(!current[0] || !current[1] || get32(wire+24)!=get32(wire+SECTOR+24) ||
           get32(wire+36)!=get32(wire+SECTOR+36)) { gap=true; continue; }
        uint8_t *out=j->sectors[i];
        memcpy(out,wire+RECORD_DATA,256); memcpy(out+256,wire+SECTOR+RECORD_DATA,256);
        if(mt_core_package_crc32(out,SECTOR)!=get32(wire+36))return status(MT_SD_JOURNAL_INVALID);
        j->lbas[i]=get32(wire+24); ++j->count;
    }
    return status(MT_SD_OK);
}

static mt_sd_result_t open_existing(mt_iigs_hdd_journal_t *j)
{
    char path[512]; sidecar(j,".gswal",path);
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
    char temp[512],path[512]; sidecar(j,".gswal.tmp",temp); sidecar(j,".gswal",path);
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
    mt_sd_result_t r=release_file(j);
    if(r.status==MT_SD_OK)r=open_existing(j);
    if(r.status==MT_SD_OK)j->uncertain=false;
    return r;
}

static mt_sd_result_t checkpoint(mt_iigs_hdd_journal_t *j)
{
    /* Preserve sequence order across overlapping LBAs. Contiguous sectors
     * use one FatFs write, with one image sync for the complete batch. */
    for(unsigned i=0;i<j->count;) {
        unsigned end=i+1U;
        while(end<j->count && (uint64_t)j->lbas[end]==(uint64_t)j->lbas[i]+end-i)++end;
        uint64_t offset=j->data_offset+(uint64_t)j->lbas[i]*SECTOR;
        mt_sd_result_t r=write_at(j->image,offset,(const uint8_t *)j->sectors+(size_t)i*SECTOR,
                                  (size_t)(end-i)*SECTOR,false);
        if(r.status!=MT_SD_OK)return r;
        i=end;
    }
    mt_sd_result_t r=mt_sd_file_sync(j->image);
    if(r.status!=MT_SD_OK)return r;
    uint64_t mark=j->watermark+j->count;
    unsigned slot=1U-j->superblock;
    uint8_t data[SECTOR]; make_super(j,slot,mark,data);
    r=write_at(j->file,(uint64_t)slot*SLOT,data,SECTOR,true);
    if(r.status==MT_SD_OK) { j->watermark=mark; j->superblock=slot; j->count=0; }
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
    const char *canonical_path,uint64_t file_size,uint64_t data_offset,uint64_t data_size,bool writable)
{
    if(j==NULL || j->opened || j->file!=NULL || image==NULL || canonical_path==NULL ||
       canonical_path[0]=='\0' || strlen(canonical_path)>CRC_AT-SUPER_PATH ||
       file_size>INT64_MAX || data_offset>file_size || data_size>file_size-data_offset ||
       data_size==0 || (data_offset%SECTOR)!=0 || (data_size%SECTOR)!=0 ||
       data_size/SECTOR>UINT32_MAX)return status(MT_SD_INVALID_ARGUMENT);
    memset(j,0,sizeof(*j)); j->image=image; j->writable=writable;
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

static mt_sd_result_t journal_write(mt_iigs_hdd_journal_t *j,uint32_t lba,const uint8_t data[SECTOR])
{
    if(j==NULL || !j->opened || !j->writable || data==NULL || lba>=j->data_size/SECTOR)
        return status(MT_SD_INVALID_ARGUMENT);
    mt_sd_result_t r=resolve_uncertain(j);
    if(r.status==MT_SD_OK && j->file==NULL)r=create_journal(j);
    if(r.status==MT_SD_OK && j->count==SLOTS)r=checkpoint(j);
    if(r.status!=MT_SD_OK) { j->uncertain=true; return r; }
    if(j->watermark>=UINT64_MAX-j->count)return status(MT_SD_JOURNAL_INVALID);
    uint64_t seq=j->watermark+j->count+1U;
    uint8_t wire[SLOT]; make_record(j,seq,lba,data,wire);
    /* create_journal publishes the fully initialized file, reopens it, and
     * scans its header/slots before we can reach this first or later write.
     * Checkpoint markers retain their own full sync before reusing a slot. */
    const uint64_t offset=((seq-1U)%SLOTS+2U)*SLOT;
    r=exact(mt_sd_file_overwrite_journal_data(j->file,MT_IIGS_HDD_JOURNAL_BYTES,
                                               offset,wire,sizeof wire),
            sizeof wire,MT_SD_WRITE_FAILED);
    if(r.status!=MT_SD_OK) { j->uncertain=true; return r; }
    memcpy(j->sectors[j->count],data,SECTOR); j->lbas[j->count++]=lba;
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
    mt_sd_result_t r=journal_open(j,image,canonical_path,file_size,data_offset,data_size,writable);
    --durable_operations;
    return r;
}

mt_sd_result_t iigs_hdd_journal_write(mt_iigs_hdd_journal_t *j,uint32_t lba,const uint8_t data[SECTOR])
{
    ++durable_operations;
    mt_sd_result_t r=journal_write(j,lba,data);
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
