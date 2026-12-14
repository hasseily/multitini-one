/* SPDX-License-Identifier: GPL-3.0-only */
#include "iigs_slot1.h"
#include "imagewriter.h"
#include "multitini_screenshot.h"
#include "sd_storage.h"
#include <stdio.h>
#include <string.h>

/* The guest owns the W5100S. The supervisor only controls its reset and
 * consumes the independent transmit FIFO on this particular NET_CAPS ABI. */
#define SLOT1_CAPS UINT32_C(0x80015331)
#define PORT_ENABLE UINT32_C(0x10000000)
#define PORT_POP UINT32_C(0x20000000)
#define PORT_ACK UINT32_C(0x30000000)
#define PORT_OVERFLOW UINT32_C(0x00400000)
#define PORT_READABLE UINT32_C(0x00200000)
#define PORT_COUNT UINT32_C(0x001fff00)
#define PAGE_PIXELS (IW_PAGE_WIDTH * IW_PAGE_HEIGHT)
#define PAGE_ROWS_PER_POLL 24U
#define PRINT_STEPS_PER_POLL 256U

static mt_core_link_t *bus;
static bool printing, pending, failed;
static uint32_t last_activity;
static unsigned sequence;
static imagewriter_t printer;
static uint8_t sheet[2][PAGE_PIXELS];
static const uint8_t *completed;
static mt_screenshot_png_t png;
static mt_sd_file_t *output;
static char temporary[64], final[64], last_name[20];
static uint8_t block[16384];
static size_t filled;

static void page_done(void *context,const uint8_t *pixels,uint32_t width,uint32_t height)
{
    (void)context;(void)width;(void)height;
    /* Each input or repeat step can complete only one sheet. Stop stepping
     * until this sheet is saved, including across failed SD writes. */
    completed=pixels;
    printer.canvas=pixels==sheet[0] ? sheet[1]:sheet[0];
    pending=true;
}

bool mt_printout_name(const char *name)
{
    if(strlen(name)!=13U || name[0]!='P' || strcmp(name+9,".PNG")!=0)return false;
    for(unsigned i=1U;i<=8U;++i)if(name[i]<'0' || name[i]>'9')return false;
    return true;
}
static int scan_page(void *context,const char *name,size_t size,bool directory)
{
    (void)context;(void)size;
    if(directory || !mt_printout_name(name))return 0;
    unsigned id=0U;
    for(unsigned i=1U;i<=8U;++i)id=id*10U+(unsigned)(name[i]-'0');
    if(sequence<id)sequence=id;
    return 0;
}
static bool flush_block(void)
{
    if(filled==0U)return true;
    mt_sd_result_t r=mt_sd_file_write_buffered(output,block,filled);
    if(r.status!=MT_SD_OK || r.size!=filled)return false;
    filled=0U;
    return true;
}
static bool write_png(void *context,const void *bytes,size_t size)
{
    (void)context;
    if(size>sizeof(block))return false;
    if(size>sizeof(block)-filled && !flush_block())return false;
    memcpy(block+filled,bytes,size);
    filled+=size;
    return true;
}
static bool next_name(void)
{
    if(sequence>=99999999U)return false;
    ++sequence;
    (void)snprintf(final,sizeof(final),MT_PRINTOUTS "/P%08u.PNG",sequence);
    return true;
}
static bool start_page(void)
{
    if(mt_sd_storage_ensure_directory(MT_PRINTOUTS).status!=MT_SD_OK)return false;
    if(sequence==0U && mt_sd_storage_list(MT_PRINTOUTS,scan_page,NULL).status!=MT_SD_OK)return false;
    for(unsigned i=0U;i<1024U && next_name();++i) {
        (void)snprintf(temporary,sizeof(temporary),MT_PRINTOUTS "/P%08u.TMP",sequence);
        mt_sd_status_t status=mt_sd_file_open(temporary,"xb",&output).status;
        if(status==MT_SD_FILE_EXISTS)continue;
        if(status!=MT_SD_OK)return false;
        filled=0U;
        return mt_ink_png_begin(&png,IW_PAGE_WIDTH,IW_PAGE_HEIGHT,IW_PAGE_DPI,write_png,NULL);
    }
    return false;
}
static bool save_step(void)
{
    if(output==NULL && !start_page())return false;
    for(unsigned i=0U;i<PAGE_ROWS_PER_POLL && png.row<IW_PAGE_HEIGHT;++i)
        if(!mt_ink_png_row(&png,completed+png.row*IW_PAGE_WIDTH))return false;
    if(png.row<IW_PAGE_HEIGHT)return true;
    if(!mt_screenshot_png_end(&png) || !flush_block())return false;
    mt_sd_status_t status=mt_sd_file_close(output).status;
    output=NULL;
    if(status!=MT_SD_OK) {
        (void)mt_sd_file_remove(temporary);
        return false;
    }
    /* Never replace an earlier page, even after interrupted saves. */
    for(unsigned i=0U;i<1024U;++i) {
        status=mt_sd_file_rename(temporary,final).status;
        if(status==MT_SD_OK) {
            memcpy(last_name,final+sizeof(MT_PRINTOUTS),14U);
            pending=false;
            return true;
        }
        if(status!=MT_SD_FILE_EXISTS || !next_name())break;
    }
    (void)mt_sd_file_remove(temporary);
    return false;
}
static bool save_page(bool blocking)
{
    while(pending) {
        if(!save_step()) {
            if(output!=NULL) {
                (void)mt_sd_file_close(output);
                output=NULL;
                (void)mt_sd_file_remove(temporary);
            }
            failed=true;
            return false;
        }
        if(!blocking)break;
    }
    return true;
}

static uint32_t port_status(void)
{ return bus->read32(bus->context,MT_REG_NET_STATUS); }
static void port_write(uint32_t value)
{ bus->write32(bus->context,MT_REG_NET_ACCESS,value); }

bool mt_slot1_present(void) { return bus!=NULL; }
void mt_slot1_apply(uint8_t options)
{
    if(bus==NULL)return;
    const bool enable=(options&MT_IIGS_PRINTER)!=0U;
    if(enable && !printing) {
        (void)imagewriter_init(&printer,sheet[0],page_done,NULL);
        port_write(PORT_ACK);
    }
    printing=enable;
    port_write(PORT_ENABLE|(printing ? 1U:0U));
    bus->write32(bus->context,MT_REG_NET_CONTROL,(options&MT_IIGS_ETHERNET)!=0U ? MT_NET_CONTROL_RUN:0U);
}
void mt_slot1_init(mt_core_link_t *link,uint8_t options)
{
    bus=NULL;
    printing=false;
    pending=false;
    failed=false;
    sequence=0U;
    last_name[0]='\0';
    if(!link || !link->read32 || !link->write32)return;
    const uint32_t abi=link->read32(link->context,MT_REG_ABI_VERSION);
    if((abi>>16)!=MT_ABI_MAJOR || (abi&65535U)<MT_NET_MIN_ABI_MINOR ||
       link->read32(link->context,MT_REG_NET_CAPS)!=SLOT1_CAPS)return;
    bus=link;
    mt_slot1_apply(options);
}
static void consume(uint32_t status)
{
    imagewriter_feed_byte(&printer,(uint8_t)status);
    port_write(PORT_POP);
}
const char *mt_slot1_poll(uint32_t now)
{
    if(!printing || failed)return NULL;
    uint32_t status=port_status();
    const bool overflow=(status&PORT_OVERFLOW)!=0U;
    if(overflow)port_write(PORT_ACK);
    for(unsigned i=0U;i<PRINT_STEPS_PER_POLL && !pending;++i) {
        if(!imagewriter_repeat_step(&printer)) {
            if((status&PORT_READABLE)==0U)break;
            consume(status);
            status=port_status();
        }
        last_activity=now;
    }
    if(!pending && !(status&PORT_COUNT) && imagewriter_page_dirty(&printer) &&
       now-last_activity>=5000U && printer.repeat_remaining==0U &&
       printer.graphics_remaining==0U && printer.esc_state==IW_ESC_NONE)
        imagewriter_flush_page(&printer);
    if(!save_page(false))return "Print failed. Check SD and use Finish page to retry.";
    return overflow ? "Printer overflow. Some SCC bytes were lost.":NULL;
}
bool mt_slot1_finish(void)
{
    if(!printing)return true;
    failed=false;
    if(!save_page(true))return false;
    /* Caller has paused or reset the guest. Bound the drain even on stale hardware. */
    for(unsigned i=0U;i<8192U;++i) {
        /* Repeats belong to the byte already popped. Drain them even when
         * the FIFO is empty, without charging them to the hardware limit. */
        while(imagewriter_repeat_step(&printer)) {
            if(!save_page(true))return false;
        }
        const uint32_t status=port_status();
        if((status&PORT_COUNT)==0U) {
            imagewriter_flush_page(&printer);
            return save_page(true);
        }
        if(status&PORT_READABLE) {
            consume(status);
            if(!save_page(true))return false;
        }
    }
    return false;
}
const char *mt_slot1_status(void)
{
    if(failed)return "Retry save";
    if(pending)return "Saving";
    if(printing && (printer.repeat_remaining || imagewriter_page_dirty(&printer)))return "Printing";
    return last_name;
}

/* The OSD is a text grid. Read only our fixed indexed PNG layout, one
 * stored DEFLATE row at a time. A cell covers 17 x 24 print dots. */
static bool read_exact(mt_sd_file_t *file,uint8_t *data,size_t size)
{
    const mt_sd_result_t r=mt_sd_file_read(file,data,size);
    return r.status==MT_SD_OK && r.size==size;
}
bool mt_printout_preview(mt_text_reader_t *reader,const char *path)
{
    enum { COLS=IW_PAGE_WIDTH/17, ROWS=IW_PAGE_HEIGHT/24, ROW_BYTES=IW_PAGE_WIDTH/2+18 };
    static char layout[ROWS*(COLS+1)];
    uint8_t row[ROW_BYTES+4];
    unsigned counts[COLS]={0};
    mt_sd_file_t *file=NULL;
    if(mt_sd_file_open(path,"rb",&file).status!=MT_SD_OK)return false;
    bool ok=read_exact(file,row,114U) && memcmp(row,"\211PNG\r\n\032\n",8U)==0 &&
        memcmp(row+12,"IHDR\0\0\004\310\0\0\006\060\004\003",14U)==0 &&
        memcmp(row+37,"PLTE",4U)==0 && memcmp(row+97,"pHYs",4U)==0;
    for(unsigned y=0U;ok && y<IW_PAGE_HEIGHT;++y) {
        const unsigned size=ROW_BYTES+(y==0U ? 2U : y==IW_PAGE_HEIGHT-1U ? 4U:0U);
        const unsigned first=y==0U ? 16U:14U;
        ok=read_exact(file,row,size) && memcmp(row+4,"IDAT",4U)==0 &&
            row[0]==0U && row[1]==0U && row[2]*256U+row[3]==size-12U &&
            row[first-6U]==(y==IW_PAGE_HEIGHT-1U ? 1U:0U) && row[first-1U]==0U;
        if(!ok)break;
        for(unsigned x=0U;x<IW_PAGE_WIDTH;++x) {
            unsigned pixel=row[first+x/2U];
            if((pixel&((x&1U)!=0U ? 15U:240U))!=0U)++counts[x/17U];
        }
        if(y%24U==23U) {
            char *line=layout+(y/24U)*(COLS+1U);
            for(unsigned x=0U;x<COLS;++x) {
                const unsigned n=counts[x];
                line[x]=n==0U ? ' ':n<20U ? '.':n<64U ? '+':n<140U ? '*':n<270U ? '#':'@';
                counts[x]=0U;
            }
            line[COLS]='\n';
        }
    }
    ok=ok && read_exact(file,row,12U) && memcmp(row+4,"IEND",4U)==0;
    if(mt_sd_file_close(file).status!=MT_SD_OK)return false;
    return ok && mt_text_reader_open(reader,layout,sizeof(layout),false,95U,40U)==MT_TEXT_READER_OK;
}
