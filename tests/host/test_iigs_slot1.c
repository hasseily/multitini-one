/* SPDX-License-Identifier: GPL-3.0-only */
#ifdef NDEBUG
#undef NDEBUG
#endif
#include <assert.h>
#include <stdio.h>
#include <string.h>
#include "iigs_slot1.h"
#include "sd_storage.h"

struct mt_sd_file { int active; };
static mt_sd_file_t file;
static uint8_t png[1100000];
static size_t length, position;
static char path[64];
static bool short_write, overflow;
static unsigned pages, writes, enabled, run;
static uint32_t caps;
static const char *fifo="";
enum form_mode { NORMAL, RECORD_FORMS, CHECK_FORMS };
static enum form_mode form_mode;
static uint8_t forms[4][998052];
static unsigned mismatches;

static uint32_t read_reg(void *ctx,uint32_t reg)
{
    (void)ctx;
    if(reg==MT_REG_ABI_VERSION)return MT_ABI_VERSION;
    if(reg==MT_REG_NET_CAPS)return caps;
    assert(reg==MT_REG_NET_STATUS);
    return (overflow ? 0x400000U:0U) |
        (*fifo ? 0x200000U | ((uint32_t)strlen(fifo)<<8) | (uint8_t)*fifo:0U);
}
static void write_reg(void *ctx,uint32_t reg,uint32_t word)
{
    (void)ctx;
    ++writes;
    if(reg==MT_REG_NET_CONTROL) { run=word;return; }
    assert(reg==MT_REG_NET_ACCESS);
    switch(word>>28) {
    case 1:enabled=word&1U;break;
    case 2:assert(*fifo);++fifo;break;
    case 3:overflow=false;break;
    default:assert(0);
    }
}
static mt_sd_result_t ok(size_t size)
{ return (mt_sd_result_t){MT_SD_OK,0U,size}; }
mt_sd_result_t mt_sd_storage_ensure_directory(const char *folder)
{ assert(!strcmp(folder,MT_PRINTOUTS));return ok(0); }
mt_sd_result_t mt_sd_storage_list(const char *folder,mt_sd_list_fn callback,void *ctx)
{
    assert(!strcmp(folder,MT_PRINTOUTS));
    callback(ctx,"P00000005.PNG",1024U,false);
    callback(ctx,"P00000100.TMP",100U,false);
    callback(ctx,"P00000999.PNG",100U,true);
    return ok(0);
}
mt_sd_result_t mt_sd_file_open(const char *name,const char *mode,mt_sd_file_t **handle)
{
    assert(!file.active);
    if(!strcmp(mode,"xb")) {
        assert(strstr(name,".TMP"));
        length=0;
    } else {
        assert(!strcmp(mode,"rb") && !strcmp(name,path));
        position=0;
    }
    file.active=1;
    *handle=&file;
    return ok(0);
}
mt_sd_result_t mt_sd_file_write_buffered(mt_sd_file_t *handle,const void *bytes,size_t size)
{
    assert(handle==&file && file.active && length+size<=sizeof(png));
    if(short_write && length>0U)return ok(size-1U);
    memcpy(png+length,bytes,size);
    length+=size;
    return ok(size);
}
mt_sd_result_t mt_sd_file_read(mt_sd_file_t *handle,void *bytes,size_t size)
{
    assert(handle==&file && file.active);
    if(size>length-position)size=length-position;
    memcpy(bytes,png+position,size);
    position+=size;
    return ok(size);
}
mt_sd_result_t mt_sd_file_close(mt_sd_file_t *handle)
{ assert(handle==&file && file.active);file.active=0;return ok(0); }
mt_sd_result_t mt_sd_file_remove(const char *name)
{ assert(!file.active && strstr(name,".TMP"));return ok(0); }
mt_sd_result_t mt_sd_file_rename(const char *old,const char *name)
{
    assert(!file.active && strstr(old,".TMP") && strlen(name)<sizeof(path));
    if(!strcmp(name,MT_PRINTOUTS "/P00000006.PNG"))return (mt_sd_result_t){MT_SD_FILE_EXISTS,0,0};
    strcpy(path,name);
    if(form_mode!=NORMAL) {
        assert(pages<4U && length==sizeof(forms[0]));
        if(form_mode==RECORD_FORMS)memcpy(forms[pages],png,length);
        else if(memcmp(forms[pages],png,length))++mismatches;
    }
    ++pages;
    return ok(0);
}

static void start_job(mt_core_link_t *link,enum form_mode mode,const char *input)
{
    mt_slot1_init(link,MT_IIGS_PRINTER);
    form_mode=mode;
    pages=0U;
    mismatches=0U;
    fifo=input;
}

static void test_short_forms(mt_core_link_t *link)
{
    /* Two pica cells per form. The literal stream produces AH, HH, HH, HZ.
     * Compare every published PNG, including pages written by Finish page. */
    const char *repeat="\033H0024\033L083A\033R006HZ\f";
    start_job(link,RECORD_FORMS,"\033H0024\033L083A" "HHHHHH" "Z\f");
    assert(mt_slot1_finish() && pages==4U && !*fifo);

    start_job(link,CHECK_FORMS,repeat);
    assert(!mt_slot1_poll(0U) && file.active && !pages && !strcmp(fifo,"Z\f"));
    for(unsigned i=1U;i<300U && (file.active || *fifo);++i)
        assert(!mt_slot1_poll(i));
    if(pages!=4U || mismatches)
        fprintf(stderr,"ESC R saved %u pages with %u mismatches against four literal forms\n",pages,mismatches);
    assert(pages==4U && !mismatches && !*fifo && !file.active);

    /* Fail on the second sheet with repeats and subsequent input outstanding. */
    start_job(link,CHECK_FORMS,repeat);
    for(unsigned i=0U;i<66U;++i) {
        assert(!mt_slot1_poll(i) && !strcmp(fifo,"Z\f"));
        assert(pages==(i==65U ? 1U:0U)); /* 1584 rows, 24 per poll */
    }
    short_write=true;
    const char *warning=NULL;
    for(unsigned i=66U;i<132U && !warning;++i)warning=mt_slot1_poll(i);
    assert(warning && !file.active && pages==1U && !strcmp(mt_slot1_status(),"Retry save"));
    assert(!mt_slot1_poll(6000U) && !strcmp(fifo,"Z\f"));
    assert(!mt_slot1_finish() && pages==1U && !strcmp(fifo,"Z\f"));
    short_write=false;
    assert(mt_slot1_finish() && pages==4U && !mismatches && !*fifo && !file.active);
    assert(mt_slot1_finish() && pages==4U);
}

static void test_empty_fifo(mt_core_link_t *link)
{
    char literal[1000];
    memset(literal,'H',999U);
    literal[999]='\0';
    start_job(link,RECORD_FORMS,literal);
    assert(mt_slot1_finish() && pages==1U);

    /* The FIFO empties in the first poll. At 256 steps per poll the run
     * still needs three more polls, even if the idle interval elapses. */
    start_job(link,CHECK_FORMS,"\033R999H");
    for(unsigned i=0U;i<4U;++i) {
        assert(!mt_slot1_poll(i*5000U) && !*fifo && !pages && !file.active);
    }
    assert(!mt_slot1_poll(19999U) && !file.active);
    assert(!mt_slot1_poll(20000U) && file.active && !pages);
    assert(mt_slot1_finish() && pages==1U && !mismatches);

    /* End the poll exactly on the payload byte, before the first glyph. */
    static char command[257];
    memset(command,'\r',250U);
    memcpy(command+250,"\033R999H",7U);
    start_job(link,CHECK_FORMS,command);
    assert(!mt_slot1_poll(0U) && !*fifo);
    assert(!strcmp(mt_slot1_status(),"Printing"));
    assert(mt_slot1_finish() && pages==1U && !mismatches);
}

int main(int argc,char **argv)
{
    mt_core_link_t link={NULL,read_reg,write_reg,0U};
    caps=MT_NET_CAPS_W5100S;
    mt_slot1_init(&link,3U);
    assert(!mt_slot1_present() && writes==0U);
    caps=0x80015331U;
    mt_slot1_init(&link,MT_IIGS_ETHERNET);
    assert(mt_slot1_present() && run && !enabled);
    mt_slot1_apply(3U);
    assert(run && enabled);
    fifo="Apple IIgs\r\n";
    assert(!mt_slot1_poll(1000U) && !*fifo && !file.active);
    assert(!mt_slot1_poll(5999U) && !file.active);
    assert(!mt_slot1_poll(6000U) && file.active && !pages);
    for(unsigned i=0;i<80U;++i)assert(!mt_slot1_poll(6010U+i));
    assert(pages==1 && !strcmp(mt_slot1_status(),"P00000007.PNG"));
    assert(length==998052U && !memcmp(png,"\211PNG\r\n\032\n",8U));
    if(argc==2) {
        FILE *output=fopen(argv[1],"wb");
        assert(output && fwrite(png,1,length,output)==length && !fclose(output));
    }
    mt_text_reader_t reader={0};
    assert(mt_printout_preview(&reader,path) && reader.active && reader.line_count==66U);
    assert(strpbrk(reader.text,".+*#@"));
    mt_text_reader_close(&reader);
    --length;
    assert(!mt_printout_preview(&reader,path) && !file.active);
    short_write=true;
    fifo="Second\fThird";
    assert(!mt_slot1_poll(6100U));
    const char *warning=NULL;
    for(unsigned i=0U;i<80U && !warning;++i)warning=mt_slot1_poll(6110U+i);
    assert(warning && !file.active && pages==1U && !strcmp(fifo,"Third"));
    short_write=false;
    assert(mt_slot1_finish() && !*fifo && pages==3U && !file.active);
    overflow=true;
    assert(mt_slot1_poll(6200U) && !overflow);
    mt_slot1_apply(2U);
    assert(enabled && !run);
    mt_slot1_apply(0U);
    assert(!enabled && !run);
    test_short_forms(&link);
    test_empty_fifo(&link);
    puts("PASS slot 1 capability, FIFO, idle, repeats, page retry, PNG preview and shutdown");
    return 0;
}
