/* SPDX-License-Identifier: GPL-3.0-only */
/* Execute extracted production command handlers. Every unrelated machine
 * mutation fails this fixture, including retained C64 state after a switch. */
#include <assert.h>
#include <stdarg.h>
#include <stdio.h>
#include <string.h>
#include "c64_d64_service.h"
#include "c64_content_service.h"
#include "c64_iec_service.h"
#include "supervisor_settings.h"
#include "genesis_content_service.h"
#include "multitini_nes_interface.h"
#include "gameboy_content_service.h"
#include "iigs_content_service.h"
#include "multitini_c64_interface.h"
#include "multitini_c64_debug.h"
#include "multitini_gameboy_interface.h"
#define MT_EXTENDED_COMMAND_CAPACITY 256U
static bool golden_update_worker_held;
static bool c64_iec_initialized;
static mt_supervisor_settings_t persistent_settings;
static bool c64_retry_case; /* Only the C64 disk9retry check may touch drive 9. */
static const char *outcome_text;
static mt_c64_debug_t c64_debug;
static bool dispatch_c64_debug(const char *line) { (void)line; return false; }
static bool dispatch_c64_title(const char *line) { (void)line; return false; }
static bool supervisor_serial_command(const char *line) { (void)line;return false; }
static bool amiga_serial_command(const char *line) { (void)line;return false; }
static void network_console(void *context, const char *text)
{ (void)context; (void)text; }
static bool mt_net_service_command(const char *text, void (*output)(void *, const char *), void *context)
{ (void)text; (void)output; (void)context; return false; }
static const char *test_command;
static unsigned forbidden,retries,warnings,statuses;
static int retry_c64_uci(void) { ++forbidden; return 0; }
static bool c64_uci_service_reload_required(void) { ++forbidden; return false; }
static unsigned unknown_commands;
static unsigned hid_snapshots;
static unsigned status_drive_mask;
static uint32_t active_core=MT_IIGS_CORE_ID;
static bool hidden=true;
static mt_iigs_config_t gs_config={1U,4U,0U,0U,0U,0U};
static uint32_t shell_read(uint32_t offset) { (void)offset;return active_core; }
static bool shell_is_c64(void) { return active_core==MT_C64_CORE_ID; }
#if MT_SD_SYNC_PROFILE
static char profile_output[4096];
#endif
static int xil_printf(const char *format,...)
{
    if(strncmp(format,"unknown extended command",24U)==0)++unknown_commands;
#if MT_SD_SYNC_PROFILE
    if(strncmp(format,"[gswrite]",9U)==0) {
        const size_t used=strlen(profile_output);
        va_list args;va_start(args,format);
        const int n=vsnprintf(profile_output+used,sizeof(profile_output)-used,format,args);
        va_end(args);
        assert(n>=0 && (size_t)n<sizeof(profile_output)-used);
    }
#endif
    return 0;
}
static bool read_extended_command(char *out,size_t n,bool recovery)
{ (void)recovery;assert(strlen(test_command)<n);strcpy(out,test_command);return true; }
static void leave_core_in_reset(void) { ++forbidden; }
static void reboot_to_golden(bool recovery) { (void)recovery;++forbidden; }
static void self_update_golden(bool recovery) { (void)recovery;++forbidden; }
static void change_display_mode(size_t mode) { (void)mode;++forbidden; }
static void print_read_only_diagnostics(const char *where) { (void)where; }
static void usb_hid_service_dump_descriptors(void) { ++hid_snapshots; }
static void set_supervisor_error(const char *message) { (void)message;++warnings; }
static void set_supervisor_warning(const char *message)
{ assert(strcmp(message,"Use the Apple IIgs Media menu")==0);++warnings; }
static void set_supervisor_status(const char *message) { (void)message;++statuses; }
static void set_supervisor_outcome(bool success,const char *yes,const char *no)
{ if(!c64_retry_case)++forbidden;outcome_text=success?yes:no; }
static bool hide_menu_for_core_action(void) { return hidden; }
static void handle_c64_rx_command(const char *text) { (void)text;++forbidden; }
static void handle_nes_cart_detach(void) { ++forbidden; }
static void handle_nes_content_load(const char *text) { (void)text;++forbidden; }
int nes_content_service_retry_save(void) { ++forbidden;return 0; }
static void handle_genesis_cart_detach(void) { ++forbidden; }
static void handle_c64_cart_detach(void) { ++forbidden; }
static void handle_genesis_content_load(const char *text) { (void)text;++forbidden; }
static void handle_c64_content_load(const char *text) { (void)text;++forbidden; }
static bool remember_active_drive8(const char *text) { (void)text;++forbidden;return true; }
static void print_c64_content_result(const char *operation,const char *name,const mt_c64_content_service_result_t *result)
{ (void)operation;(void)name;(void)result;++forbidden; }
static void print_help(void) {}
void c64_d64_service_list(void) { ++forbidden; }
void c64_d64_service_dump_status(void) { ++forbidden; }
int c64_d64_service_retry(void) { ++forbidden;return 0; }
int c64_d64_service_resume_after_reset(void) { ++forbidden;return 0; }
int c64_d64_service_eject(void) { ++forbidden;return 0; }
int c64_d64_service_mount(const char *name) { (void)name;++forbidden;return 0; }
static int mount_c64_disk(const char *name) { return c64_d64_service_mount(name); }
bool c64_iec_service_active(void) { ++forbidden;return false; }
bool c64_iec_service_available(void) { if(!c64_retry_case)++forbidden;return c64_retry_case; }
const char *c64_iec_service_cwd(void) { ++forbidden;return ""; }
const char *c64_iec_service_status(void) { if(!c64_retry_case)++forbidden;return ""; }
int c64_iec_service_reset(void) { if(!c64_retry_case)++forbidden;return 0; }
static int resume_c64_directory(void) { if(!c64_retry_case)++forbidden;return 0; }
bool c64_content_service_prg_staged(void) { ++forbidden;return true; }
mt_c64_content_service_result_t c64_content_service_run_staged_prg(void)
{ mt_c64_content_service_result_t r={0};++forbidden;return r; }
int genesis_content_service_retry_save(void) { ++forbidden;return 0; }
int gameboy_content_service_retry_save(void) { ++forbidden;return 0; }
int iigs_content_service_retry(void) { ++retries;return 0; }
bool iigs_content_service_ready(void) { return true; }
bool iigs_content_service_faulted(void) { return false; }
const mt_iigs_config_t *iigs_content_service_config(void) { return &gs_config; }
const char *iigs_content_service_error(void) { return ""; }
const char *iigs_content_service_name(unsigned d)
{ assert(d<MT_IIGS_DRIVE_COUNT);status_drive_mask|=1U<<d;return "disk"; }
static bool c64_drive_ready=true; /* Retained state must not be used by GS. */
/* Match the selected BSP: division inside this macro is not parenthesized. */
typedef uint64_t XTime;
#define TEST_CPU_FREQ UINT32_C(666666687)
#define TEST_SLEEP_FREQ TEST_CPU_FREQ/2
#define COUNTS_PER_SECOND TEST_SLEEP_FREQ
static XTime clock_ticks;
static unsigned clock_reads,usb_due_calls;
static uint32_t usb_due_interval_us;
static void XTime_GetTime(XTime *value) { ++clock_reads;*value=clock_ticks; }
static void usb_hid_service_poll_deferred_if_due(uint32_t minimum_interval_us)
{ usb_due_interval_us=minimum_interval_us;++usb_due_calls; }
#if MT_SD_SYNC_PROFILE
static bool sync_probes_present=true;
#define mt_sd_bsp_profile_available() (sync_probes_present)
#endif
#include "iigs_serial_handlers.inc"
#if MT_SD_SYNC_PROFILE
#undef mt_sd_bsp_profile_available
static mt_iigs_write_profile_t sample;
static unsigned timer_starts,timer_stops;
int iigs_content_service_write_profile_start(unsigned unit,uint64_t (*timer)(void *),void *context)
{
    assert(timer!=NULL && context==NULL && timer(context)==clock_ticks);
    if(sample.running)return -1;
    memset(&sample,0,sizeof(sample));sample.unit=unit;sample.running=true;
    ++timer_starts;return 0;
}
void iigs_content_service_write_profile_stop(void) { sample.running=false;++timer_stops; }
void iigs_content_service_write_profile_get(mt_iigs_write_profile_t *out) { *out=sample; }
static void profile_command(const char *command)
{
    profile_output[0]='\0';test_command=command;handle_extended_command(false);
}
static void test_write_profile_commands(FILE *transcript)
{
    profile_command("gswrite start 2");
    if(transcript)assert(fputs(profile_output,transcript)>=0);
    assert(strstr(profile_output,"[gswrite] started unit=2 speed=4 card=0 flags=0x00 timer_hz=333333343\r\n"));
    assert(sample.running && timer_starts==1U && strstr(profile_output,"phase=")==NULL);
    sample.elapsed_ticks=UINT64_C(15000000000);sample.total_ticks=UINT64_C(9000000000);
    sample.fifo.ticks=UINT64_C(5000000000);sample.fifo.calls=UINT64_MAX;
    sample.fs.image_sync.ticks=COUNTS_PER_SECOND;sample.fs.image_sync.calls=3U;
    sample.fs.image_detail.io[MT_SD_SYNC_DIR_WRITE]=(mt_sd_sync_io_t){
        .ticks=200000000U,.calls=2U,.sectors=3U,.wait_ticks=100000000U,.wait_calls=2U,
        .cmd_ticks=15000000U,.cmd_calls=2U};
    sample.fs.image_detail.io[MT_SD_SYNC_OTHER_WRITE]=(mt_sd_sync_io_t){
        .ticks=20000000U,.calls=1U,.sectors=1U,.wait_ticks=10000000U,.wait_calls=1U,
        .cmd_ticks=3000000U,.cmd_calls=1U};
    sample.fs.image_detail.io[MT_SD_SYNC_DISK_READ]=(mt_sd_sync_io_t){
        .ticks=30000000U,.calls=3U,.sectors=4U,.wait_ticks=5000000U,.wait_calls=3U,
        .cmd_ticks=2000000U,.cmd_calls=3U};
    sample.fs.image_detail.io[MT_SD_SYNC_CTRL_SYNC]=(mt_sd_sync_io_t){.ticks=1000000U,.calls=3U};
    sample.fs.journal_sync.ticks=3U*(uint64_t)(COUNTS_PER_SECOND);sample.fs.journal_sync.calls=4U;
    sample.fs.journal_detail.io[MT_SD_SYNC_DIR_WRITE]=(mt_sd_sync_io_t){
        .ticks=800000000U,.calls=4U,.sectors=4U,.wait_ticks=400000000U,.wait_calls=4U,
        .cmd_ticks=10000000U,.cmd_calls=4U};
    sample.writes_ok=UINT64_MAX;sample.writes_error=2U;
    profile_command("gswrite start");
    assert(strstr(profile_output,"already running") && sample.unit==2U && timer_starts==1U);
    profile_command("gswrite status");
    if(transcript)assert(fputs(profile_output,transcript)>=0);
    assert(strstr(profile_output,"[gswrite] state=running unit=2") &&
           strstr(profile_output,"outside_service_ticks=6000000000") &&
           strstr(profile_output,"phase=fifo ticks=5000000000") &&
           strstr(profile_output,"calls=18446744073709551615") &&
           strstr(profile_output,"phase=image_sync ticks=333333343 us=1000000 calls=3") &&
           strstr(profile_output,"[gswrite] sync_probes=1\r\n") &&
           strstr(profile_output,"writes_ok=18446744073709551615 writes_error=2 other_service_ticks=2666666628") &&
           strstr(profile_output,"sync=journal_sync detail=dir_write ticks=800000000 calls=4 sectors=4 wait_ticks=400000000 wait_calls=4") &&
           strstr(profile_output,"sync=image_sync detail=disk_read ticks=30000000 calls=3 sectors=4 wait_ticks=5000000 wait_calls=3 cmd_ticks=2000000 cmd_calls=3"));
    const char *end=strstr(profile_output,"[gswrite] end");
    assert(end && strcmp(end,"[gswrite] end\r\n")==0 && timer_stops==0U);
    profile_command("gswrite stop");assert(!sample.running && timer_stops==1U);
    if(transcript)assert(fputs(profile_output,transcript)>=0);
    assert(strstr(profile_output,"state=stopped unit=2") && strstr(profile_output,"[gswrite] end\r\n"));
    sync_probes_present=false;
    profile_command("gswrite");assert(strstr(profile_output,"state=stopped unit=2") && timer_stops==1U);
    assert(strstr(profile_output,"[gswrite] sync_probes=0\r\n") && strstr(profile_output," detail=")==NULL);
    if(transcript)assert(fputs(profile_output,transcript)>=0);
    sync_probes_present=true;
    profile_command("gswrite start 9");assert(strstr(profile_output,"usage:") && timer_starts==1U);
    profile_command("gswrite start");assert(sample.unit==0U && timer_starts==2U && sample.writes_ok==0U);
    profile_command("gswrite stop");
    active_core=MT_C64_CORE_ID;profile_command("gswrite start");
    assert(profile_output[0]=='\0' && timer_starts==2U);
    active_core=MT_IIGS_CORE_ID;test_command="gswrite start";handle_extended_command(true);
    assert(timer_starts==2U && profile_output[0]=='\0');
}
#endif
static void set_clock_us(uint64_t microseconds)
{
    const uint64_t frequency=(uint64_t)COUNTS_PER_SECOND;
    clock_ticks=(microseconds/UINT64_C(1000000))*frequency+
        ((microseconds%UINT64_C(1000000))*frequency+UINT64_C(999999))/UINT64_C(1000000);
}
static void test_clock_and_progress(void)
{
    static const uint64_t microseconds[]={0U,1U,999U,1000U,999999U,1000000U,
        1999999U,2000000U,2000001U,7999999U,8000000U,
        UINT64_C(86400000000),UINT64_C(2000000000000)};
    for(size_t i=0U;i<sizeof(microseconds)/sizeof(microseconds[0]);++i) {
        set_clock_us(microseconds[i]);assert(monotonic_ms(NULL)==microseconds[i]/1000U);
    }
    usb_due_calls=0U;
    const unsigned before=clock_reads;
    /* The USB service owns the shared timestamp, including normal runtime
     * polling. The IIgs wrapper delegates every paced call with a 1 ms budget. */
    static const uint64_t progress_times[]={500U,500U,1499U,1500U,100000U};
    for(size_t i=0U;i<sizeof(progress_times)/sizeof(progress_times[0]);++i) {
        set_clock_us(progress_times[i]);iigs_transfer_progress(NULL);
        assert(usb_due_calls==i+1U && usb_due_interval_us==1000U);
        assert(clock_reads==before);
    }
    iigs_transfer_progress(NULL);
    assert(usb_due_calls==6U && usb_due_interval_us==1000U && clock_reads==before);
}
int main(int argc,char **argv)
{
    test_clock_and_progress();
#if MT_SD_SYNC_PROFILE
    FILE *transcript=argc==2 ? fopen(argv[1],"wb") : NULL;
    assert(argc==1 || (argc==2 && transcript));
    test_write_profile_commands(transcript);
    if(transcript)assert(fclose(transcript)==0);
#else
    (void)argc; (void)argv;
    test_command="gswrite start 2";
    handle_extended_command(false);
    assert(unknown_commands==1U && forbidden==0U);
#endif
    test_command="hid";handle_extended_command(false);
    assert(hid_snapshots==1U && forbidden==0U);
    const unsigned unknown_before=unknown_commands;
    handle_extended_command(true);
    assert(hid_snapshots==1U && unknown_commands==unknown_before+1U && forbidden==0U);
    golden_update_worker_held=true;handle_extended_command(false);
    assert(hid_snapshots==1U && forbidden==0U);
    golden_update_worker_held=false;
    static const char *const legacy[]={"mount OLD.D64","mount\tOLD.G64","mount","eject","cartoff",
        "load OLD.PRG","load\tOLD.CRT","load","c64rx 20480 0x1234","c64rx"};
    for(unsigned i=0U;i<sizeof(legacy)/sizeof(legacy[0]);++i) {
        test_command=legacy[i];const unsigned before=warnings;
        handle_extended_command(false);assert(warnings==before+1U && forbidden==0U && retries==0U);
    }
    test_command="disk";handle_extended_command(false);
    assert(forbidden==0U && status_drive_mask==(1U<<MT_IIGS_DRIVE_COUNT)-1U);
    status_drive_mask=0U;test_command="dir";handle_extended_command(false);
    assert(forbidden==0U && status_drive_mask==(1U<<MT_IIGS_DRIVE_COUNT)-1U);
    test_command="diskretry";handle_extended_command(false);assert(retries==1U && statuses==1U && forbidden==0U);
    test_command="saveretry";handle_extended_command(false);assert(retries==2U && statuses==2U && forbidden==0U);
    hidden=false;test_command="diskretry";handle_extended_command(false);assert(retries==2U && forbidden==0U);
    static const char *const removed_commands[]={"gsprofile stop","gsprofile start",
        "gsprofile boot 6","gsprofile boot 0","gsprofile boot 4","gsprofile"};
    for(unsigned i=0U;i<sizeof(removed_commands)/sizeof(removed_commands[0]);++i) {
        test_command=removed_commands[i];const unsigned before=unknown_commands;
        handle_extended_command(false);
        assert(unknown_commands==before+1U);
        assert(forbidden==0U && retries==2U);
    }
    for(unsigned i=0U;i<sizeof(removed_commands)/sizeof(removed_commands[0]);++i) {
        test_command=removed_commands[i];const unsigned before=unknown_commands;
        handle_extended_command(true);
        assert(unknown_commands==before+1U && forbidden==0U);
    }
    static const uint32_t other_cores[]={MT_C64_CORE_ID,MT_NES_CORE_ID,0U};
    for(unsigned core=0U;core<sizeof(other_cores)/sizeof(other_cores[0]);++core) {
        active_core=other_cores[core];
        for(unsigned i=0U;i<sizeof(removed_commands)/sizeof(removed_commands[0]);++i) {
            test_command=removed_commands[i];const unsigned before=unknown_commands;
            handle_extended_command(false);
            assert(unknown_commands==before+1U && forbidden==0U);
        }
    }
    active_core=MT_IIGS_CORE_ID;test_command="gsprofiles start";
    const unsigned before=unknown_commands;handle_extended_command(false);
    assert(unknown_commands==before+1U && forbidden==0U);
    /* The drive 9 retry reports whether the saved Off setting kept it off. */
    active_core=MT_C64_CORE_ID;hidden=true;c64_iec_initialized=true;c64_retry_case=true;
    test_command="disk9retry";handle_extended_command(false);
    assert(strcmp(outcome_text,"Directory drive ready at media root")==0);
    persistent_settings.c64_directory_drive_off=true;handle_extended_command(false);
    assert(strcmp(outcome_text,"SD directory recovered; drive remains Off")==0);
    c64_retry_case=false;c64_iec_initialized=false;active_core=MT_IIGS_CORE_ID;
    assert(forbidden==0U);
    puts("PASS Apple IIgs serial routing, guarded HID snapshot, exact BSP clock boundaries, shared USB progress delegation and C64 drive 9 retry outcomes");return 0;
}
