// SPDX-License-Identifier: GPL-3.0-only
`timescale 1ns/1ps
// MiSTer machine logic behind the common Multitini load/input/media services.
module multitini_apple_iigs_adapter #(
    parameter bit SLOT1=0,
    parameter integer AUDIO_SAMPLE_HZ=48000,
    parameter integer MAX_ACCEL_SPEED=7
)(
    output wire slot1_clk,slot1_reset,slot1_valid,printer_valid,
    output wire [21:0] slot1_request,
    output wire [7:0] printer_byte,
    input wire slot1_ready,slot1_reply_valid,
    input wire [7:0] slot1_reply,
    input wire clk28_source=1'b0,
    input wire core_clk,reset,core_reset_request,pause_request,clear_load_error,
    input wire [15:0] input_code,input_value,
    input wire input_valid,output wire input_ready,
    input wire [7:0] load_data,load_kind,
    input wire load_valid,load_first,load_last,load_epoch,load_abort,load_abort_epoch,
    input wire [31:0] load_offset,load_total,output wire load_ready,
    output wire [23:0] memory_addr,output wire memory_write,
    output wire [63:0] memory_wdata,output wire [7:0] memory_wstrb,
    output wire memory_valid,output wire memory_burst,output wire memory_busy,input wire memory_ready,
    input wire [63:0] memory_rdata,input wire memory_rvalid,memory_fault,
    input wire media_mount,media_eject,media_complete,
    input wire [7:0] media_slot,media_kind,
    input wire media_read_only,
    input wire [31:0] media_image_size,media_generation,
    input wire [31:0] media_complete_request_id,media_complete_status,
    input wire [15:0] media_complete_block_count,
    input wire [31:0] media_complete_generation,
    output reg media_request_valid,media_request_write,
    output reg [31:0] media_request_id,media_request_lba,
    output reg [15:0] media_request_block_count,
    output reg [31:0] media_request_generation,
    output reg [7:0] media_write_data,
    output reg media_write_data_valid,media_write_data_last,
    input wire media_write_data_ready,
    output wire media_state_mounted,media_state_dirty,media_state_eject_pending,
    output wire [31:0] core_id,output wire ready,load_error,rom_loaded,
    output wire [7:0] video_r,video_g,video_b,
    output wire video_de,video_hsync,video_vsync,
    output wire video_valid,output wire [9:0] video_x,
    output wire [8:0] video_y,output wire video_pal,
    output reg signed [23:0] audio_l,audio_r,output reg audio_valid
);
    // Seven primary cycles per native peripheral edge. Four of those edges
    // reproduce the former 57.273 MHz enable stream for the legacy CPU rates,
    // virtual floppy timeline and native service hold intervals.
    reg [2:0] phase;
    wire legacy_tick=!phase[0];
    wire clk14,clk28;
    always @(posedge core_clk)begin
        if(reset)phase<=0;
        else phase<=phase==6 ? 0 : phase+1'b1;
    end
    // The synchronous buffer samples CE while the primary clock is low.
    // Native positive edges occur on phase6; high pulse is one primary half-cycle.
    BUFGCE clk14_buffer_i(.I(core_clk),.CE(phase==6),.O(clk14));
    BUFG clk28_buffer_i(.I(clk28_source),.O(clk28));
    wire pixel_ce=phase==6;
    // DIRECT_ENABLE keeps each phase tick on the CE pin of the registers it
    // enables. Control-set reduction must not fold a tick into D logic: the
    // build's phase proof checks publication/configuration CE pins directly.
    (* KEEP="TRUE", DIRECT_ENABLE="yes" *) wire byte_tick=phase==0;
    (* KEEP="TRUE", DIRECT_ENABLE="yes" *) wire lookup_tick=phase==2;
    (* KEEP="TRUE", DIRECT_ENABLE="yes" *) wire request_tick=phase==4;
    reg [10:0] key;
    reg [24:0] mouse;
    reg [15:0] mouse_low,joy,analog_xy;
    assign input_ready=!reset && byte_tick;
    always @(posedge core_clk)begin
        if(reset)begin key<=0;mouse<=0;mouse_low<=0;joy<=0;analog_xy<=16'h8080;end
        else if(input_valid && input_ready)case(input_code[15:8])
            8'h00:key<={~key[10],input_value[0],input_value[1],input_code[7:0]};
            8'h40:if(input_code[7:0]==0)mouse_low<=input_value;
                else if(input_code[7:0]==1)mouse<={input_value[8:0],mouse_low};
            8'h41:if(input_code[7:0]==0)joy<=input_value;else if(input_code[7:0]==1)analog_xy<=input_value;
            default:begin end
        endcase
    end
    wire loader_error,cache_error,config_valid,config_commit,invalidate;
    wire [127:0] config_bytes;
    wire aux_write,sector_write,nv_write;
    wire [15:0] aux_addr;
    wire [8:0] sector_addr,nv_load_addr;
    wire [7:0] aux_data,sector_data,nv_data;
    wire loader_valid,loader_ready,loader_response,loader_write;
    wire [23:0] loader_addr;
    wire [63:0] loader_data;
    wire [7:0] loader_strobe;
    multitini_apple_iigs_loader #(.MAX_ACCEL_SPEED(MAX_ACCEL_SPEED)) loader_i(
        .clk(core_clk),.reset(reset),.core_reset_request(core_reset_request),.clear_error(clear_load_error),
        .byte_tick(byte_tick),.load_abort(load_abort),.load_abort_epoch(load_abort_epoch),.load_epoch(load_epoch),
        .load_kind(load_kind),.load_data(load_data),.load_valid(load_valid),.load_first(load_first),.load_last(load_last),
        .load_offset(load_offset),.load_total(load_total),.load_ready(load_ready),.error(loader_error),
        .rom_loaded(rom_loaded),.config_valid(config_valid),.config_bytes(config_bytes),.config_commit(config_commit),
        .aux_write(aux_write),.aux_addr(aux_addr),.aux_data(aux_data),
        .sector_write(sector_write),.sector_addr(sector_addr),.sector_data(sector_data),
        .nv_write(nv_write),.nv_addr(nv_load_addr),.nv_data(nv_data),.invalidate(invalidate),
        .write_valid(loader_valid),.write_enable(loader_write),.write_addr(loader_addr),.write_data(loader_data),
        .write_strobe(loader_strobe),.write_ready(loader_ready),.write_response(loader_response),.memory_fault(memory_fault));
    reg [11:0] reset_count;
    reg cold;
    reg [32:0] timestamp;
    wire keyboard_reset,keyboard_cold_reset;
    always @(posedge core_clk)begin
        if(reset)begin reset_count<=12'hfff;cold<=1;timestamp<=0;end
        else begin
            if(reset_count!=0 && legacy_tick)reset_count<=reset_count-1'b1;
            if(config_commit)begin
                if(timestamp[31:0]!=config_bytes[63:32])timestamp<={~timestamp[32],config_bytes[63:32]};
                if(config_bytes[65] || config_bytes[66])begin reset_count<=12'hfff;cold<=config_bytes[66];end
            end
            if(keyboard_reset)begin reset_count<=12'hfff;cold<=keyboard_cold_reset;end
        end
    end
    wire machine_reset_raw=reset || core_reset_request || !rom_loaded || cache_error || memory_fault || reset_count!=0;
    reg native_reset_q,native_cold_q;
    // Global assertion is immediate. Publish native reset release and local
    // reset requests only on phase0, six primary periods before CLK_14M.
    always @(posedge core_clk or posedge reset)begin
        if(reset)begin native_reset_q<=1;native_cold_q<=1;end
        else if(byte_tick)begin native_reset_q<=machine_reset_raw;native_cold_q<=core_reset_request || cold;end
    end
    wire machine_reset=native_reset_q;
    wire [23:0] bus_addr;
    wire [1:0] rom_bank;
    wire [7:0] bus_write_data,bus_read_data;
    wire [63:0] bus_read_word;
    wire bus_write,fast_ce,rom_ce,phi2,cpu_valid,cache_disable,cache_stall,hdd_dma;
    wire [2:0] cpu_speed;
    wire cpu_read_cycle,cpu_ddr_read,cpu_ddr_write;
    wire cpu_address_ready,cpu_fast_cycle,cpu_memory_cycle,cpu_local_read;
    wire [23:0] cpu_logical_addr;
    wire cpu_vector_n;
    wire [7:0] cpu_local_data,native_read_data;
    wire native_return_toggle;
    wire cpu_slowram_read,cpu_slowram_write,cpu_slowram_ready,cpu_slowram_pending,cpu_native_two_edge,cpu_native_hold;
    wire fast_floppy_active,floppy_engine_ce,floppy_backend_ce,floppy_iwm_native_pending;
    wire cpu_floppy_access,cpu_floppy_guard,cpu_floppy_slow;
    wire [1:0] floppy_write_pending;
    wire floppy_write_drain;
    wire [7:0] cpu_floppy_data;
    reg floppy_iwm_owned,floppy_iwm_replied;
    reg [7:0] floppy_iwm_addr,floppy_iwm_data,floppy_iwm_response_data;
    reg floppy_iwm_read;
    wire cache_available,write_available,read_available;
    wire [23:3] read_word_addr;
    wire floppy_clock_active=fast_floppy_active || floppy_iwm_owned;
    reg fast_floppy_request;
    // Changing the saved option takes effect only while the guest is reset.
    // Neither the system/native clock nor another peripheral's timebase changes.
    always @(posedge core_clk)begin
        if(reset)fast_floppy_request<=0;
        else if(machine_reset)fast_floppy_request<=config_bytes[31];
    end
    // Real SD service and WOZ RAM/FSM progress independently of virtual time.
    // Stopping both on a cache miss or track load would deadlock the guest.
    wire floppy_backend_wait=floppy_clock_active && (motor35 || motor525) && (|woz_busy);
    // Keep cycle-counted driver delays coupled to the paused disk, including
    // an accepted IWM transaction whose eligibility changes before retirement.
    // Outside those windows, unrelated CPU work can overlap storage service.
    wire floppy_backend_cpu_hold=floppy_backend_wait &&
        (cpu_floppy_guard || cpu_floppy_access || floppy_iwm_owned);
    wire floppy_cpu_stall=!cpu_address_ready || fast_cache_stall || pause_request || machine_reset_raw || machine_reset ||
        hdd_dma || floppy_backend_cpu_hold;
    reg [3:0] native_io_virtual_age;
    // A non-floppy register still traverses the native bridge. Charge its
    // guest-visible 14-tick I/O cycle once, then pause the floppy timeline
    // during the extra physical bridge latency; the bridge itself keeps going.
    wire floppy_virtual_stall=floppy_cpu_stall || floppy_backend_wait ||
        (fast_floppy_active && native_path && native_io_virtual_age>=14);
    always @(posedge core_clk)begin
        if(reset || machine_reset || !fast_floppy_active || !native_path || cpu_ce)native_io_virtual_age<=0;
        else if(floppy_engine_ce && native_io_virtual_age!=15)native_io_virtual_age<=native_io_virtual_age+1'b1;
    end
    reg [3:0] floppy_io_age;
    // A Fast IWM access owns its captured bus until CPU retirement, even if
    // a mode write or compatibility gate changes the selected clock rate.
    // Issue one edge before retirement within the existing 14-tick budget.
    // The response is the exact pre-edge byte observed by the IWM access;
    // the following enabled CEN-low edge acknowledges that same read.
    // HDD DMA starts only on a native SmartPort command edge. The CPU cannot
    // publish that command while an IWM access owns its bus. Preserve the
    // registered IWM issue state without feeding the DMA signal from CLK14
    // through the IWM mode decoder into the WOZ backend.
    wire floppy_iwm_request=floppy_iwm_owned && !floppy_iwm_replied && floppy_io_age>=12 &&
        !pause_request && !machine_reset_raw && !machine_reset;
`ifdef VERILATOR
    always @(posedge core_clk) if(!reset && !machine_reset)begin
        if(floppy_iwm_owned && hdd_dma)
            $fatal(1,"fast IWM and HDD DMA own the bus together");
        if(pixel_ce && native_commit_q && hdd_dma)
            $fatal(1,"native CPU committed on a DMA edge");
    end
`endif
    // An owned IWM reply cannot be a native CPU access (native_path is low).
    // Use the disk tick for that owner directly so the unrelated live CPU
    // address and native I/O age cannot feed back into the 65816 enable.
    wire floppy_iwm_response=floppy_iwm_owned && floppy_iwm_replied &&
        (floppy_iwm_native_pending ? pixel_ce : (legacy_tick && !floppy_cpu_stall && !floppy_backend_wait));
    always @(posedge core_clk)begin
        if(reset || machine_reset || (!cpu_floppy_access && !floppy_iwm_owned) || cpu_ce)floppy_io_age<=0;
        else if(floppy_engine_ce && floppy_io_age!=15)floppy_io_age<=floppy_io_age+1'b1;
        if(reset || machine_reset)begin
            floppy_iwm_owned<=0;floppy_iwm_replied<=0;
            floppy_iwm_addr<=0;floppy_iwm_data<=0;floppy_iwm_read<=1;
            floppy_iwm_response_data<=0;
        end else begin
            if(!floppy_iwm_owned && cpu_floppy_access && !native_pending && !native_commit_q)begin
                floppy_iwm_owned<=1;
                floppy_iwm_addr<=cpu_logical_addr[7:0];
                floppy_iwm_data<=bus_write_data;
                floppy_iwm_read<=!bus_write;
            end
            if(floppy_iwm_request && floppy_engine_ce)begin
                floppy_iwm_response_data<=cpu_floppy_data;
                floppy_iwm_replied<=1;
            end
            if(cpu_ce && floppy_iwm_owned)begin
                floppy_iwm_owned<=0;floppy_iwm_replied<=0;
            end
        end
    end
    wire [7:0] cpu_slowram_data;
    reg native_stall_q;
    // Publish the complete native hold condition on phase4. Lookup/tag/data
    // have settled since phase2; late DDR responses or control requests must
    // not change native EN after the parent samples it on phase6.
    always @(posedge core_clk)begin
        if(reset)native_stall_q<=1;
        else if(request_tick)native_stall_q<=cache_stall || pause_request || machine_reset_raw;
    end
    wire [23:0] physical_addr=rom_ce && !bus_write ?
        (config_bytes[0] ? {6'b111111,rom_bank,bus_addr[15:0]} : {7'b1111100,rom_bank[0],bus_addr[15:0]}) :
        {1'b0,bus_addr[22:0]};
    // Eight coherent asynchronous words remove the synchronous L1 lookup
    // latency from a warm instruction loop. Tags and word data are written
    // together. Raw CPU tags keep the FPI/MMU decode off this data path.
    // Every native CPU retirement invalidates: IO reads also change mapping.
    // Reset, configuration, DMA and cache-disable invalidate all entries.
    // Vector pulls bypass L0: with the language card mapped, ROM vectors can
    // share a raw word with ordinary RAM reads. L1 keeps physical tags throughout.
    (* ram_style="distributed" *) reg [63:0] l0_data[0:7];
    // Compare each registered tag in parallel so the late word index does not
    // traverse an asynchronous tag RAM before the equality comparison.
    reg [7:0][17:0] l0_tags;
    reg [7:0] l0_valid,l0_rom;
    wire [2:0] l0_index=cpu_logical_addr[5:3];
    // All fast RAM aliases retain A[11:0]. A RAM write can therefore
    // change only the indexed word, including a write through another bank.
    // The ROM region (physical A23=1) is written only by the loader.
    wire plain_ram_store=fast_ce && !cpu_logical_addr[23] && cpu_logical_addr[15:12]!=4'hc;
    wire [7:0] l0_match;
    for(genvar l0_line=0;l0_line<8;l0_line++)begin:g_l0_match
        localparam logic [2:0] LINE_INDEX=l0_line;
        assign l0_match[l0_line]=l0_valid[l0_line] &&
            l0_tags[l0_line]==cpu_logical_addr[23:6] && l0_index==LINE_INDEX;
    end
    wire l0_hit=cpu_read_cycle && cpu_vector_n && (|l0_match) &&
        !cache_disable && !hdd_dma && !invalidate && !loader_valid && !config_commit;
    // A stalled CPU holds its bus through the next cache lookup. The
    // native edge can change MMU state, even while the CPU is stopped.
    // Drop the token on that edge and on every change of memory owner.
    // Bytes four or five give the L1 RAM one tick to read the following
    // eight bytes before the CPU crosses the word boundary. The raw-to-
    // physical mapping is constant within each allowed 256-byte page.
    // Speculation reads only the local L1 array. Cxxx and page crossings
    // are excluded because an adjacent byte can be a different device.
    wire cpu_program_read;
    wire ahead_issue=cpu_program_read && l0_hit && cpu_logical_addr[2:1]==2 &&
        cpu_logical_addr[7:3]!=5'h1f && cpu_logical_addr[15:12]!=4'hc;
    reg ahead_pending,ahead_rom;
    wire ahead_available;
    wire [63:0] ahead_data;
    reg [23:3] ahead_logical;
    always @(posedge core_clk)begin
        ahead_pending<=ahead_issue && !reset && !machine_reset && !machine_reset_raw &&
            !pixel_ce && !pause_request && !(cpu_ce && native_pending);
        ahead_rom<=physical_addr[23];
        ahead_logical<={cpu_logical_addr[23:8],cpu_logical_addr[7:3]+5'd1};
    end
    wire ahead_fill=ahead_pending && ahead_available && cache_available && !pause_request && !fill_from_held;
    reg cpu_lookup_held;
    always @(posedge core_clk)begin
        if(reset || machine_reset_raw || machine_reset || pixel_ce || hdd_dma ||
           loader_valid || config_commit || invalidate || pause_request)
            cpu_lookup_held<=0;
        else cpu_lookup_held<=!cpu_ce && cpu_read_cycle;
    end
    wire fast_l1_hit=cpu_lookup_held && read_available;
    // The token represents the unchanged, stalled CPU bus which produced
    // the registered L1 tag and read word. Capture its eligibility on the
    // same lookup edge, before the MMU can change on a native edge.
    reg cpu_fill_eligible;
    reg [23:3] lookup_logical;
    always @(posedge core_clk)begin
        cpu_fill_eligible<=cpu_ddr_read && !l0_hit && cpu_vector_n;
        lookup_logical<=cpu_logical_addr[23:3];
    end
    wire fill_from_held=fast_l1_hit && cache_available && cpu_fill_eligible && !pause_request;
`ifdef VERILATOR
    always @(posedge core_clk)begin
        if(fill_from_held && !reset && !machine_reset_raw && !machine_reset &&
           !invalidate && !loader_valid && !config_commit && !cache_disable &&
           !hdd_dma && !(cpu_ce && native_pending) && !bus_write &&
           (!cpu_valid || !cpu_memory_cycle || !cpu_vector_n ||
            read_word_addr!=physical_addr[23:3] || lookup_logical!=cpu_logical_addr[23:3] || cache_stall))
            $fatal(1,"L0 refill disagrees with live memory lookup at %h",cpu_logical_addr);
    end
`endif
`ifdef VERILATOR
    always @(posedge core_clk)begin
        if(fast_l1_hit && !hdd_dma && !bus_write && !pause_request &&
           !machine_reset && !machine_reset_raw && !invalidate && !config_commit &&
           cpu_valid && cpu_memory_cycle && read_word_addr!=physical_addr[23:3])
            $fatal(1,"Held L1 response changed physical word for CPU %h",cpu_logical_addr);
    end
`endif
    // These enables already stop on pause and reset. The public cache stall
    // also handles native shadow-write commitment through those controls.
    wire fast_cache_stall=!cache_available || (cpu_ddr_write && !write_available) ||
        (cpu_ddr_read && !l0_hit && !fast_l1_hit);
    // A native write's slow-RAM and peripheral side effects land on the
    // phase6 CLK14 edge. Post its DDR copy on that same edge, so a reset or
    // pause before the CPU retires cannot leave the two copies different.
    // Match the registered L1 response to its original logical word. A
    // concurrent flush only needs to clear validity. Keep that high-fanout
    // control out of the tag and data write ports.
    wire [23:3] refill_word=ahead_fill ? ahead_logical : lookup_logical;
    always @(posedge core_clk)begin
        if(!bus_write && (fill_from_held || ahead_fill))begin
            l0_data[refill_word[5:3]]<=ahead_fill ? ahead_data : bus_read_word;
            l0_tags[refill_word[5:3]]<=refill_word[23:6];
            l0_rom[refill_word[5:3]]<=ahead_fill ? ahead_rom : read_word_addr[23];
        end
    end
    reg native_commit_q;
    wire native_write_commit=pixel_ce && native_commit_q && !hdd_dma && !machine_reset && bus_write;
    wire access_valid=cpu_memory_cycle && !l0_hit &&
        (native_write_commit || (!machine_reset_raw && !machine_reset && !pause_request));
    always @(posedge core_clk)begin
        // Retire after native_read_data was captured, not on the parent edge
        // that raises CLK14: native memory may still be reading this L0 word.
        if(reset || machine_reset_raw || machine_reset || invalidate || loader_valid || config_commit ||
           cache_disable || hdd_dma || (cpu_ce && native_pending))
            l0_valid<=0;
        else if(bus_write)begin
            if(!plain_ram_store)l0_valid<=0;
            else for(integer line=0;line<8;line=line+1)begin
                if(l0_index==3'(line) && !l0_rom[line] &&
                   l0_tags[line][5:0]==cpu_logical_addr[11:6])
                    l0_valid[line]<=0;
            end
        end else if(fill_from_held || ahead_fill)begin
            l0_valid[refill_word[5:3]]<=1;
        end
    end
    reg native_pending,native_return_seen;
    reg native_prepare_q,native_prepared,native_prepared2;
    reg [4:0] cpu_cooldown;
    wire native_path=cpu_address_ready && !floppy_iwm_owned && (!cpu_fast_cycle || cpu_speed==0);
    wire native_response=native_pending && native_return_toggle!=native_return_seen;
    // Direct Mega II RAM reads complete from the machine's registered
    // slow-RAM read (ready and data are flops, set three edges after the bus
    // appears). Slow-RAM writes (E0/E1 or a shadow copy) are staged in the
    // machine and written on the next non-phase6 edge, which may stage the
    // next store. A phase6 edge defers a staged write, so no write retires on
    // it while one is pending. Both terms are registers, so neither deepens
    // CPU CE. A shadow write also waits for the cache's DDR copy.
    wire fast_response=!native_pending && !native_path && !floppy_iwm_owned && !cpu_floppy_access &&
        (cpu_slowram_read ? cpu_slowram_ready : (!cpu_valid || cpu_local_read || l0_hit || !fast_cache_stall)) &&
        !(bus_write && cpu_slowram_pending && pixel_ce);
    wire cpu_ce=cpu_address_ready && !machine_reset && !machine_reset_raw && !pause_request && !hdd_dma &&
        !(floppy_clock_active && floppy_cpu_stall) &&
        (native_response || floppy_iwm_response || (fast_response && cpu_cooldown==0 && (legacy_tick ||
            (cpu_speed==7 && !cpu_floppy_guard && !cpu_floppy_access))));
    // A valid raw hit cannot overlap a local IO register: every mapping or
    // native IO transaction retires before the CPU can consume another hit.
    // Invalid internal cycles retain L1's floating-bus value via cpu_valid.
    // Select the peripheral data in parallel with the L1 BRAM byte.
    // Keep the raw CPU lane even while DMA owns the physical bus.
    wire [7:0] peripheral_byte=floppy_iwm_owned ? floppy_iwm_response_data :
        native_pending ? native_read_data : cpu_slowram_ready ? cpu_slowram_data : cpu_local_data;
    wire use_peripheral=floppy_iwm_owned || native_pending || cpu_slowram_ready || cpu_local_read;
    wire [7:0] cpu_read_other=use_peripheral ? peripheral_byte : bus_read_word[cpu_logical_addr[2:0]*8+:8];
    wire cpu_read_l0=l0_hit && !native_pending && !cpu_slowram_ready && !floppy_iwm_owned;
    wire [7:0] cpu_read_data=cpu_read_l0 ? l0_data[l0_index][cpu_logical_addr[2:0]*8+:8] : cpu_read_other;
    wire [7:0] native_memory_data=l0_hit ? l0_data[l0_index][cpu_logical_addr[2:0]*8+:8] : bus_read_data;
    // A native request is published two primary edges before CLK14 rises.
    // Its bus stays held until the response toggle is observed on core_clk.
    always @(posedge core_clk)begin
        if(reset || machine_reset)begin
            native_commit_q<=0;native_pending<=0;native_return_seen<=0;cpu_cooldown<=0;
            native_prepare_q<=0;native_prepared<=0;native_prepared2<=0;
        end else begin
            // A held native bus is identified at phase2, before its phase6
            // BRAM/HDD read-preparation edge. Publish readiness at phase0 only
            // after that edge; never commit a first-edge stale native read.
            // Slot reads from a twice-registered device need a second edge.
            if(lookup_tick)native_prepare_q<=native_path && !native_pending && !hdd_dma;
            if(byte_tick)begin
                native_commit_q<=0;native_prepared<=native_prepare_q && native_path && !native_pending;
                native_prepared2<=native_prepared && native_prepare_q && native_path && !native_pending;
            end
            // A busy native peripheral (the sound GLU between host accesses)
            // keeps the prepared access waiting for a later request_tick.
            if(request_tick)native_commit_q<=(cpu_native_two_edge ? native_prepared2 : native_prepared) &&
                native_path && !native_pending && !hdd_dma && phi2 && !cpu_native_hold &&
                !cache_stall && !pause_request && !machine_reset_raw;
            if(pixel_ce && native_commit_q && !hdd_dma)native_pending<=1;
            if(hdd_dma)begin native_prepare_q<=0;native_prepared<=0;native_prepared2<=0;end
            // Independent CPU cycles keep their configured pacing while the
            // disk timeline waits for storage. Protected driver cycles still
            // count only enabled disk ticks, preserving their IWM bit timing.
            if(cpu_cooldown!=0 && legacy_tick && (!floppy_clock_active || floppy_engine_ce ||
                (floppy_backend_wait && !floppy_cpu_stall)))cpu_cooldown<=cpu_cooldown-1'b1;
            if(cpu_ce)begin
                native_prepare_q<=0;native_prepared<=0;native_prepared2<=0;
                if(native_pending)begin native_pending<=0;native_return_seen<=native_return_toggle;end
                if(cpu_floppy_guard || cpu_floppy_access)
                    cpu_cooldown<=cpu_floppy_slow ? 13 : 4;
                else case(cpu_speed)
                    1:cpu_cooldown<=15;
                    2:cpu_cooldown<=11;
                    3:cpu_cooldown<=7;
                    4:cpu_cooldown<=3;
                    5:cpu_cooldown<=1;
                    default:cpu_cooldown<=0;
                endcase
            end
        end
    end
    reg committed_bus;
    // Retire only after the generated CLK_14M rising edge has consumed data.
    // Clearing a completion on the parent edge that raises CLK_14M would
    // change RDY before the CPU edge (and violate its physical hold time).
    always @(posedge core_clk)begin
        if(reset)committed_bus<=0;
        else if(pixel_ce)committed_bus<=hdd_dma && phi2 && !native_stall_q && !machine_reset;
    end
    // A native-path write already posted on its native edge; its later CPU
    // retirement must not post it again.
    wire bus_commit=(cpu_ce && !(native_pending && bus_write)) || native_write_commit || (phase==0 && committed_bus);
    multitini_apple_iigs_cache cache_i(
        .clk(core_clk),.reset(reset),.invalidate(invalidate),
        .ahead_available(ahead_available),.ahead_data(ahead_data),.lookup_tick(hdd_dma ? lookup_tick : 1'b1),.request_tick(hdd_dma ? request_tick : 1'b1),
        .bus_addr(physical_addr),.bus_wdata(bus_write_data),.bus_valid(access_valid),
        // HDD DMA's sector-to-bus byte is a native registered pipeline.
        // Capture its writes only once the native PH2 data window arrives.
        // DMA retires on the phase0 after its native edge; its write was
        // staged at the PH2 request_tick before the bus moved on.
        .bus_write(bus_write),.bus_commit(bus_commit),.commit_staged(phase==0 && committed_bus),
        .write_launch(!hdd_dma || phi2),.bypass(cache_disable),
        .cache_available(cache_available),.write_available(write_available),
        .read_available(read_available),.read_word_addr(read_word_addr),
        .bus_rdata(bus_read_data),.bus_rword(bus_read_word),.stall(cache_stall),.fault(cache_error),.hits(),.misses(),.wait_cycles(),
        .loader_valid(loader_valid),.loader_write(loader_write),.loader_addr(loader_addr),
        .loader_wdata(loader_data),.loader_wstrb(loader_strobe),.loader_ready(loader_ready),
        .loader_response(loader_response),.loader_rdata(),
        .memory_addr(memory_addr),.memory_write(memory_write),.memory_wdata(memory_wdata),.memory_wstrb(memory_wstrb),
        .memory_burst(memory_burst),.memory_valid(memory_valid),.memory_ready(memory_ready),.memory_rdata(memory_rdata),
        .memory_rvalid(memory_rvalid),.memory_fault(memory_fault),.memory_busy(memory_busy));
    assign core_id=32'h49494753;
    assign load_error=loader_error || cache_error || media_error;
    assign ready=rom_loaded && !loader_error && !cache_error && !memory_fault &&
        reset_count==0 && !core_reset_request && !native_reset_q;
    wire [9:0] raw_x;
    wire [8:0] raw_y;
    wire hb,vb,hs,vs,raw_pal;
    wire [6:0] raw_left;
    wire [11:0] raw_border;
    wire [7:0] raw_r,raw_g,raw_b;
    // The VGC registers RGB on pixel_ce. Carry the same pixel's coordinates
    // and mode through that edge even if the guest commits C029 there.
    reg sample_valid,sample_pal;
    reg [9:0] sample_x;
    reg [8:0] sample_y;
    reg [6:0] sample_left;
    always @(posedge core_clk)begin
        sample_valid<=pixel_ce && !reset;
        if(pixel_ce)begin
            sample_x<=raw_x;sample_y<=raw_y;sample_pal<=raw_pal;sample_left<=raw_left;
        end
    end
    multitini_apple_iigs_crt crt(
        .clk(core_clk),.reset(reset),.valid(sample_valid),.x(sample_x),.y(sample_y),
        .left(sample_left),.pal(sample_pal),.de(!hb && !vb),.hs(hs),.vs(vs),
        .rgb({raw_r[7:4],raw_g[7:4],raw_b[7:4]}),.border_rgb(raw_border),
        .out_valid(video_valid),.out_x(video_x),.out_y(video_y),.out_pal(video_pal),
        .out_de(video_de),.out_hs(video_hsync),.out_vs(video_vsync),
        .out_rgb({video_r,video_g,video_b}));
    wire [15:0] chip_audio_l,chip_audio_r;
    reg [31:0] audio_phase;
    always @(posedge core_clk)begin
        if(reset)begin audio_phase<=0;audio_valid<=0;audio_l<=0;audio_r<=0;end
        else begin
            audio_valid<=0;
            if(audio_phase>=100227273-AUDIO_SAMPLE_HZ)begin
                audio_phase<=audio_phase+AUDIO_SAMPLE_HZ-100227273;
                audio_l<=machine_reset || pause_request ? 24'd0 : {chip_audio_l,8'd0};
                audio_r<=machine_reset || pause_request ? 24'd0 : {chip_audio_r,8'd0};
                audio_valid<=1;
            end else audio_phase<=audio_phase+AUDIO_SAMPLE_HZ;
        end
    end
    // Wire slots0/1 are HDD0/1,2/3 are floppy,4 is PRAM;5..10 are HDD2..7.
    // Floppy/PRAM retain dirty writes for retry. HDD errors complete with an
    // explicit SmartPort result, leaving durability recovery to the ARM journal.
    reg [10:0] mounted,eject_pending,sd_ack;
    reg [31:0] sizes[0:10],generations[0:10];
    reg [10:0] readonly;
    reg [7:0] hdd_mount_pulse;
    reg [7:0] hdd_metadata_pending,hdd_block32;
    reg [4:0] mount_hold;
    reg [63:0] mount_size;
    reg mount_readonly;
    reg pending,media_error;
    reg [3:0] selected;
    reg [7:0] hdd_error;
    reg [4:0] completion_delay,retry_delay;
    reg [8:0] send_addr;
    reg [4:0] send_delay;
    reg send_done;
    reg pram_read,pram_write;
    wire [7:0] hdd_read,hdd_write;
    wire [31:0] hdd_sector;
    wire [31:0] woz_lba[0:1];
    wire [1:0] woz_read,woz_write,woz_ready,woz_mounted,woz_busy,woz_dirty;
    wire native_eject35;
    reg [4:0] woz_reset_hold;
    always @(posedge core_clk)begin
        if(reset)woz_reset_hold<=31;
        else if(woz_reset_hold!=0 && legacy_tick)woz_reset_hold<=woz_reset_hold-1'b1;
    end
    // The divider is stopped during global reset. Keep WOZ-only reset high
    // through several native edges after its clock restarts. CPU warm reset
    // never resets controller metadata or retained dirty tracks.
    wire woz_reset=reset || woz_reset_hold!=0;
    wire [7:0] sd_data[0:10];
    wire [10:0] reads={hdd_read[7:2],pram_read,woz_read & {2{!woz_reset}},hdd_read[1:0]};
    wire [10:0] writes={hdd_write[7:2],pram_write,woz_write & {2{!woz_reset}},hdd_write[1:0]};
    wire mount_is_hdd=media_slot<2 || (media_slot>=5 && media_slot<11);
    wire selected_is_hdd=selected<2 || selected>=5;
    wire [2:0] mount_hdd_unit=media_slot<2 ? media_slot[2:0] : media_slot[2:0]-3'd3;
    wire mount_valid=media_slot<11 &&
        (mount_is_hdd ? (media_image_size!=0 && (media_kind==8'h43 ||
            (media_kind==8'h40 && media_image_size[8:0]==0 && media_image_size<=33554432))) :
         media_slot<4 ? (media_kind==8'h41 && media_image_size>=80) :
         (media_kind==8'h42 && media_image_size==1024));
    wire [8:0] sd_addr=pending && media_request_write ? send_addr : sector_addr;
    wire [7:0] hdd_unmount_pending=hdd_metadata_pending & ~{mounted[10:5],mounted[1:0]};
    wire mount_waits_for_eject=mount_is_hdd && (eject_pending[media_slot] ||
        hdd_unmount_pending[mount_hdd_unit] ||
        (mount_hold!=0 && mount_size==0 && hdd_mount_pulse[mount_hdd_unit]));
    reg [7:0] hdd_eject_ready;
    always @*begin
        hdd_eject_ready=0;
        for(integer disk=0;disk<8;disk=disk+1)begin
            if(eject_pending[disk<2 ? disk : disk+3] && !hdd_dma &&
                !(pending && selected==(disk<2 ? disk : disk+3)) &&
                !reads[disk<2 ? disk : disk+3] && !writes[disk<2 ? disk : disk+3])
                hdd_eject_ready[disk]=1;
        end
    end
    assign media_state_mounted=|mounted;
    assign media_state_dirty=(!woz_reset && |woz_dirty) || (pending && media_request_write) || media_error || pram_write;
    // A host eject is complete only after the held native unmount tuple has
    // crossed phase0 and several CLK14 edges. Keep its file open until then.
    assign media_state_eject_pending=(|eject_pending) || (|hdd_unmount_pending) ||
        (mount_hold!=0 && mount_size==0 && (|hdd_mount_pulse));
    integer slot;
    always @(posedge core_clk)begin
        if(reset)begin
            mounted<=0;eject_pending<=0;sd_ack<=0;readonly<=0;pending<=0;media_error<=0;
            // Clear retained native metadata when the whole adapter resets;
            // warm CPU resets do not enter this branch or remove media.
            hdd_mount_pulse<=8'hff;mount_hold<=16;mount_size<=0;mount_readonly<=0;hdd_error<=0;
            hdd_metadata_pending<=0;hdd_block32<=0;
            media_request_valid<=0;media_request_write<=0;media_request_id<=0;media_request_lba<=0;
            media_request_block_count<=0;media_request_generation<=0;
            media_write_data<=0;media_write_data_valid<=0;media_write_data_last<=0;
            selected<=0;completion_delay<=0;retry_delay<=0;send_addr<=0;send_delay<=0;send_done<=0;
            pram_read<=0;pram_write<=0;
            for(slot=0;slot<11;slot=slot+1)begin sizes[slot]<=0;generations[slot]<=0;end
        end else begin
            if(clear_load_error)media_error<=0;
            if(mount_hold==0)hdd_mount_pulse<=0;else if(legacy_tick)mount_hold<=mount_hold-1'b1;
            if(retry_delay!=0 && legacy_tick)retry_delay<=retry_delay-1'b1;
            if(media_mount && (!mount_valid || mount_waits_for_eject || (pending && selected==media_slot)))media_error<=1;
            if(media_mount && mount_valid && !mount_waits_for_eject && (!pending || selected!=media_slot))begin
                mounted[media_slot]<=media_image_size!=0;readonly[media_slot]<=media_read_only;
                sizes[media_slot]<=media_image_size;generations[media_slot]<=media_generation;eject_pending[media_slot]<=0;
                if(mount_is_hdd)begin
                    hdd_metadata_pending[mount_hdd_unit]<=1;
                    hdd_block32[mount_hdd_unit]<=media_kind==8'h43;
                end
            end
            if(config_commit)begin
                if(config_bytes[67] && mounted[4])pram_write<=1;
                if(config_bytes[68] && mounted[4])pram_read<=1;
            end
            if(media_eject && media_slot<11)begin
                eject_pending[media_slot]<=1;
                if(media_slot==4 && mounted[4])pram_write<=1;
            end
            // Normal Sony pulses last a native period; Fast can pulse for
            // one primary edge. Capture either, and retain the image until
            // every dirty block has received a successful file-service ACK.
            // ARM keeps its file open until a later menu eject/reinsert.
            if(native_eject35_q && mounted[2])eject_pending[2]<=1;
            for(slot=0;slot<11;slot=slot+1)begin
                if(eject_pending[slot] && !(pending && selected==slot) && !reads[slot] && !writes[slot] &&
                    !((slot<2 || slot>=5) && hdd_dma) &&
                    !(slot==2 && (woz_busy[0] || woz_dirty[0] || bit_we35 || (floppy_write_drain && floppy_write_pending[0]))) &&
                    !(slot==3 && (woz_busy[1] || woz_dirty[1] || bit_we525 || (floppy_write_drain && floppy_write_pending[1]))))begin
                    mounted[slot]<=0;eject_pending[slot]<=0;
                    if(slot<2 || slot>=5)begin
                        hdd_metadata_pending[slot<2 ? slot : slot-3]<=1;sizes[slot]<=0;
                    end
                end
            end
            // Never overwrite a live pulse's size/readonly tuple. Pending
            // mounts coalesce by unit to the latest complete metadata. Zero
            // sized unmounts can share one mask and are delivered together.
            // Event sets dominate: defer publication on any mount/eject event.
            if(mount_hold==0 && !media_mount && !(|hdd_eject_ready))begin
                if(|hdd_unmount_pending)begin
                    hdd_mount_pulse<=hdd_unmount_pending;mount_hold<=16;mount_size<=0;mount_readonly<=0;
                    hdd_metadata_pending<=hdd_metadata_pending & ~hdd_unmount_pending;
                end else if(|hdd_metadata_pending)begin
                    for(slot=7;slot>=0;slot=slot-1)if(hdd_metadata_pending[slot])begin
                        hdd_mount_pulse<=8'b1<<slot;mount_hold<=16;
                        mount_size<=hdd_block32[slot] ? {23'd0,sizes[slot<2 ? slot : slot+3],9'd0} :
                            {32'd0,sizes[slot<2 ? slot : slot+3]};
                        mount_readonly<=readonly[slot<2 ? slot : slot+3];
                    end
                    // Lowest pending unit wins the priority loop above.
                    for(slot=7;slot>=0;slot=slot-1)if(hdd_metadata_pending[slot])
                        hdd_metadata_pending<=hdd_metadata_pending & ~(8'b1<<slot);
                end
            end
            if(!pending && retry_delay==0 && (|(reads|writes)))begin
                // Fixed priority is bounded: each request releases on ACK;
                // track seeks cannot erase another client's request.
                for(slot=10;slot>=0;slot=slot-1)if(reads[slot] || writes[slot])selected<=slot[3:0];
                pending<=1;completion_delay<=0;media_request_valid<=0;send_addr<=0;send_delay<=20;
            end else if(pending && !media_request_valid && completion_delay==0 && retry_delay==0)begin
                sd_ack[selected]<=1;
                media_request_write<=writes[selected];
                media_request_lba<=selected_is_hdd ? hdd_sector : selected<4 ? woz_lba[selected-2] : {31'd0,!config_bytes[0]};
                media_request_generation<=generations[selected];
                media_request_block_count<={4'd0,selected,8'd2};media_request_id<=media_request_id+1'b1;
                if(selected_is_hdd)hdd_error<=0;
                media_request_valid<=1;media_write_data_valid<=0;send_addr<=0;send_delay<=20;send_done<=0;
                if(selected==4)begin pram_read<=0;pram_write<=0;end
            end
            if(pending && media_request_valid && media_request_write && !send_done && retry_delay==0)begin
                if(send_delay!=0)begin if(legacy_tick)send_delay<=send_delay-1'b1;end
                else if(!media_write_data_valid)begin
                    media_write_data<=sd_data[selected];media_write_data_valid<=1;media_write_data_last<=send_addr==511;
                end
                if(media_write_data_valid && media_write_data_ready)begin
                    media_write_data_valid<=0;
                    if(send_addr!=511)begin send_addr<=send_addr+1'b1;send_delay<=20;end
                    else send_done<=1;
                end
            end
            if(media_complete && pending && media_request_valid && media_complete_request_id==media_request_id &&
                media_complete_generation==media_request_generation &&
                (media_complete_status!=0 || media_complete_block_count==media_request_block_count))begin
                media_write_data_valid<=0;
                if(media_complete_status==0 || selected_is_hdd)begin
                    media_request_valid<=0;completion_delay<=16;media_error<=0;
                    if(selected_is_hdd)hdd_error<=media_complete_status==0 ? 8'd0 :
                        media_complete_status==32'h28 ? 8'h28 : media_complete_status==32'h2b ? 8'h2b :
                        media_complete_status==32'h2d ? 8'h2d : media_complete_status==32'h2f ? 8'h2f : 8'h27;
                end
                else begin
                    // Preserve the original operation/LBA and retry the same
                    // retained buffer using a fresh ID. ACK stays asserted.
                    media_request_id<=media_request_id+1'b1;media_error<=1;
                    retry_delay<=31;send_addr<=0;send_delay<=20;send_done<=0;
                end
            end
            if(completion_delay!=0 && legacy_tick)begin
                completion_delay<=completion_delay-1'b1;
                if(completion_delay==1)begin sd_ack[selected]<=0;pending<=0;retry_delay<=16;end
            end
            // A machine reset abandons only HDD commands. Old completion IDs
            // cannot satisfy a subsequent request; dirty WOZ/PRAM stay intact.
            if(machine_reset && pending && selected_is_hdd)begin
                pending<=0;sd_ack[selected]<=0;media_request_valid<=0;media_write_data_valid<=0;
                media_request_id<=media_request_id+1'b1;completion_delay<=0;retry_delay<=16;hdd_error<=8'h27;
            end
        end
    end
    wire [7:0] track35,track35_data_in,track525_data_in;
    wire [5:0] track525;
    wire [8:0] qtrack;
    wire [15:0] bit_addr35,bit_addr525,bit_wr_addr35,bit_wr_addr525;
    wire bit_we35,bit_we525,stable_side,motor35,motor525;
    reg native_eject35_q;
    always @(posedge core_clk)begin
        if(reset)native_eject35_q<=0;
        else if(fast_floppy_request)begin
            if(native_eject35)native_eject35_q<=1;
            else if(lookup_tick)native_eject35_q<=0;
        end else begin
            native_eject35_q<=0;
            if(lookup_tick)native_eject35_q<=native_eject35;
        end
    end
    wire [1:0] track_valid,load_complete,flux,wp;
    wire [65:0] track_length_sources[0:1];
    wire [31:0] bit_count[0:1],flux_size[0:1],flux_ticks[0:1];
    wire [7:0] bit_data[0:1];
    reg [8:0] woz_sd_addr_q;
    reg [7:0] woz_sd_data_q;
    reg [1:0] woz_sd_ack_q,woz_sd_write_q,woz_mount_q,woz_readonly_q;
    reg [31:0] woz_size_q[0:1];
    reg [8:0] hdd_sd_addr_q;
    reg [7:0] hdd_sd_data_q,hdd_sd_ack_q,hdd_sd_error_q,hdd_mount_q;
    reg hdd_sd_write_q,hdd_readonly_q;
    reg [63:0] hdd_size_q;
    // Publish complete ARM/file-service tuples on phase0. Held loader bytes
    // are observed once at the next native edge, and all tuple fields have
    // six primary periods of setup. Twenty legacy send-delay ticks cover this
    // publication plus the native RAM and save-data register read latency.
    always @(posedge core_clk)begin
        if(reset)begin
            woz_sd_addr_q<=0;woz_sd_data_q<=0;woz_sd_ack_q<=0;woz_sd_write_q<=0;
            woz_mount_q<=0;woz_readonly_q<=0;woz_size_q[0]<=0;woz_size_q[1]<=0;
            hdd_sd_addr_q<=0;hdd_sd_data_q<=0;hdd_sd_ack_q<=0;hdd_sd_error_q<=0;
            hdd_sd_write_q<=0;hdd_mount_q<=0;hdd_readonly_q<=0;hdd_size_q<=0;
        end else if(byte_tick)begin
            woz_sd_addr_q<=sd_addr;woz_sd_data_q<=sector_data;woz_sd_ack_q<=sd_ack[3:2];
            woz_sd_write_q<={2{sector_write}} & sd_ack[3:2];
            woz_mount_q<=mounted[3:2];woz_readonly_q<=readonly[3:2];
            woz_size_q[0]<=sizes[2];woz_size_q[1]<=sizes[3];
            hdd_sd_addr_q<=sd_addr;hdd_sd_data_q<=sector_data;
            hdd_sd_ack_q<={sd_ack[10:5],sd_ack[1:0]};hdd_sd_error_q<=hdd_error;
            hdd_sd_write_q<=sector_write && (|{sd_ack[10:5],sd_ack[1:0]});
            hdd_mount_q<=hdd_mount_pulse;hdd_readonly_q<=mount_readonly;hdd_size_q<=mount_size;
        end
    end
    wire [7:0] track525_id=qtrack>=2 ? qtrack[7:0]-8'd2 : 0;
    genvar drive;
    generate for(drive=0;drive<2;drive=drive+1)begin:g_woz
`ifdef VERILATOR
        // The registered flux write strobe is itself one of the pending bits.
        // Fast mode always drains a pending write. Outside drain mode the
        // backend and bit clock use the same native edge.
        wire drive_write=drive==0 ? bit_we35 : bit_we525;
        always @(posedge core_clk) if(!reset && drive_write)begin
            if(!floppy_write_pending[drive])
                $fatal(1,"WOZ write strobe lacks a pending drive operation");
            if(floppy_backend_ce && !(floppy_engine_ce ||
               (floppy_write_drain && floppy_write_pending[drive])))
                $fatal(1,"backend WOZ write without a qualified bit clock");
        end
`endif
        // Normal CE keeps the original phase6 controller/RAM sequence. Fast
        // port A/backend service continues while virtual time waits for SD;
        // port B follows virtual steps plus any pending bit's RMW drain.
        woz_floppy_controller #(.IS_35_INCH(drive==0),.CLOCK_MULTIPLIER(1),.DRAINED_BIT_WRITES(1)) floppy_i(
            .clk(core_clk),.CLOCK_ENABLE(floppy_backend_ce),.BIT_CLOCK_ENABLE(floppy_engine_ce || (floppy_write_drain && floppy_write_pending[drive])),
            .WRITE_PENDING(floppy_write_drain && floppy_write_pending[drive]),.reset(woz_reset),.sd_lba(woz_lba[drive]),.sd_rd(woz_read[drive]),.sd_wr(woz_write[drive]),
            .sd_ack(woz_sd_ack_q[drive]),.sd_buff_addr(woz_sd_addr_q),.sd_buff_dout(woz_sd_data_q),.sd_buff_din(sd_data[drive+2]),
            .sd_buff_wr(woz_sd_write_q[drive] && pixel_ce),
            .img_mounted(woz_mount_q[drive]),.img_readonly(woz_readonly_q[drive]),.img_size({32'd0,woz_size_q[drive]}),
            .track_id(drive==0 ? track35 : track525_id),.ready(woz_ready[drive]),.disk_mounted(woz_mounted[drive]),
            .busy(woz_busy[drive]),.dirty(woz_dirty[drive]),.force_flush(eject_pending[drive+2]),
            .active(drive==0 ? motor35 : motor525),.bit_count(bit_count[drive]),.track_length_sources(track_length_sources[drive]),
            .bit_addr(drive==0 ? bit_addr35 : bit_addr525),.stable_side(drive==0 ? stable_side : 1'b0),
            .bit_data(bit_data[drive]),.bit_data_in(drive==0 ? track35_data_in : track525_data_in),
            // Both track RAM and dirty state sample only on floppy_backend_ce.
            // Such an edge is either a drain edge or an enabled native edge.
            // Using the drive strobe directly keeps CPU/cache stall off the
            // track RAM's read/write address mux, even in Fast mode.
            .bit_we(drive==0 ? bit_we35 : bit_we525),.bit_wr_addr(drive==0 ? bit_wr_addr35 : bit_wr_addr525),
            .track_load_complete(load_complete[drive]),.is_flux_track(flux[drive]),
            .flux_data_size(flux_size[drive]),.flux_total_ticks(flux_ticks[drive]),
            .track_data_valid(track_valid[drive]),.disk_type_mismatch(),.disk_write_protected(wp[drive]),
            .dbg_load_sum(),.dbg_load_bytes(),.dbg_load_blocks());
    end endgenerate
    wire [8:0] nv_address=nv_write ? nv_load_addr : sd_addr;
    assign sd_data[1]=sd_data[0];
    generate for(genvar disk=5;disk<11;disk=disk+1)begin:g_hdd_data
        assign sd_data[disk]=sd_data[0];
    end endgenerate
    assign slot1_clk=clk14;
    assign slot1_reset=machine_reset;
    iigs #(.SLOT1(SLOT1),.RAMSIZE(128),.EXTERNAL_CPU(1),.STAGE_CPU_ADDRESS(1),.EXCLUSIVE_IWM_BUS(1),.SPLIT_READ(1),.MAX_ACCEL_SPEED(MAX_ACCEL_SPEED),.SPLIT_TRACK_LENGTH(1)) machine_i(
        .slot1_request(slot1_request),.slot1_valid(slot1_valid),.slot1_ready(slot1_ready),
        .slot1_reply_valid(slot1_reply_valid),.slot1_reply(slot1_reply),
        .printer_valid(printer_valid),.printer_byte(printer_byte),
        .CPU_CLK(core_clk),.CPU_CE(cpu_ce),.CPU_PUBLISH(byte_tick),.CPU_DIN(cpu_read_data),.CPU_DIN_L0(l0_data[l0_index][cpu_logical_addr[2:0]*8+:8]),.CPU_DIN_OTHER(cpu_read_other),.CPU_DIN_USE_L0(cpu_read_l0),.NATIVE_COMMIT(native_commit_q),
        .CPU_FAST_CE(cpu_ce && !native_pending),.NATIVE_EDGE(pixel_ce),
        .fast_floppy_request(fast_floppy_request),.fast_floppy_stall(floppy_virtual_stall || !legacy_tick),
        .fast_floppy_active(fast_floppy_active),.floppy_engine_ce(floppy_engine_ce),.floppy_backend_ce(floppy_backend_ce),
        .floppy_iwm_native_pending(floppy_iwm_native_pending),
        .cpu_floppy_access(cpu_floppy_access),.cpu_floppy_guard(cpu_floppy_guard),.cpu_floppy_slow(cpu_floppy_slow),
        .CPU_FLOPPY_PENDING(floppy_iwm_owned),.CPU_FLOPPY_REQUEST(floppy_iwm_request),
        .CPU_FLOPPY_ADDR(floppy_iwm_addr),.CPU_FLOPPY_DATA(floppy_iwm_data),.CPU_FLOPPY_READ(floppy_iwm_read),
        .cpu_floppy_data(cpu_floppy_data),
        .floppy_write_pending(floppy_write_pending),
        .floppy_write_drain(floppy_write_drain),
        .cpu_slowram_read(cpu_slowram_read),.cpu_slowram_write(cpu_slowram_write),
        .cpu_slowram_ready(cpu_slowram_ready),.cpu_slowram_data(cpu_slowram_data),.cpu_slowram_pending(cpu_slowram_pending),
        .cpu_native_two_edge(cpu_native_two_edge),.cpu_native_hold(cpu_native_hold),
        .cpu_speed(cpu_speed),.cpu_address_ready(cpu_address_ready),.cpu_program_read(cpu_program_read),.cpu_fast_cycle(cpu_fast_cycle),.cpu_local_read(cpu_local_read),.cpu_local_data(cpu_local_data),
        .cpu_read_cycle(cpu_read_cycle),.cpu_ddr_read(cpu_ddr_read),.cpu_ddr_write(cpu_ddr_write),
        .cpu_memory_cycle(cpu_memory_cycle),.cpu_logical_addr(cpu_logical_addr),.cpu_vector_n(cpu_vector_n),
        .native_read_data(native_read_data),.native_return_toggle(native_return_toggle),
        .load_rom_clk(core_clk),.load_rom_we(aux_write),.load_rom_addr(aux_addr),.load_rom_data(aux_data),
        .cpu_valid(cpu_valid),.video_x(raw_x),.video_y(raw_y),.video_pal(raw_pal),.video_left(raw_left),
        .video_border(raw_border),
        .reset(machine_reset),.cold_reset(native_cold_q),.CLK_28M(clk28),.CLK_14M(clk14),
        .clk_vid(core_clk),.ce_pix(pixel_ce),.timestamp(timestamp),
        .R(raw_r),.G(raw_g),.B(raw_b),.HBlank(hb),.VBlank(vb),.HS(hs),.VS(vs),
        .AUDIO_L(chip_audio_l),.AUDIO_R(chip_audio_r),.phi2(phi2),.phi0(),.clk_7M(),
        .top_addr(bus_addr),.rom_bankaddr(rom_bank),.top_dout(bus_write_data),.top_din(native_memory_data),
        .we(bus_write),.fastram_ce(fast_ce),.rom_ce(rom_ce),.rom_select(!config_bytes[0]),
        .ps2_key(key),.ps2_mouse(mouse),.selftest_override(config_bytes[64]),
        .host_speed(config_bytes[10:8]),.accel_capable(1'b1),.zip_regs_en(config_bytes[23:16]==0),
        .osd_spkr_delay(!config_bytes[24]),.osd_pdl_delay(!config_bytes[25]),.osd_ctr_delay(!config_bytes[26]),
        .osd_cps_follow(config_bytes[27]),.osd_irq_delay(!config_bytes[28]),.osd_twgs_gfx(1'b0),.osd_twgs_snd(1'b0),
        .twgs_present(1'b0),.accel_cfg_speed(),.accel_spkr_delay(),.accel_pdl_delay(),.accel_ctr_delay(),
        .accel_cps_follow(),.accel_irq_delay(),.accel_twgs_gfx(),.accel_twgs_snd(),
        .nv_addr(nv_address),.nv_wr(nv_write || (sector_write && sd_ack[4])),
        .nv_din(nv_write ? nv_data : sector_data),.nv_dout(sd_data[4]),
        .accel_active(),.mem_stall(native_stall_q),.dbg_hdd_dma(hdd_dma),.floppy_wp(1'b0),
        // The transport uses unsigned paddle bytes (center 128); MiSTer axes
        // are signed bytes (center 0). The machine converts them back to paddles.
        .joystick_0({16'd0,joy}),.joystick_1(32'd0),.joystick_l_analog_0(analog_xy ^ 16'h8080),.joystick_l_analog_1(16'd0),
        .paddle_0(analog_xy[7:0]),.paddle_1(analog_xy[15:8]),.paddle_2(8'h80),.paddle_3(8'h80),
        .HDD_SECTOR(hdd_sector),.HDD_READ(hdd_read),.HDD_WRITE(hdd_write),.HDD_MOUNTED(hdd_mount_q),
        .img_readonly(hdd_readonly_q),.img_size(hdd_size_q),.HDD_RAM_ADDR(hdd_sd_addr_q),.HDD_RAM_DI(hdd_sd_data_q),
        .HDD_RAM_DO(sd_data[0]),.HDD_RAM_WE(hdd_sd_write_q),.HDD_ACK(hdd_sd_ack_q),.HDD_ERROR(hdd_sd_error_q),
        .WOZ_TRACK3(track35),.WOZ_TRACK3_BIT_ADDR(bit_addr35),.WOZ_TRACK3_STABLE_SIDE(stable_side),
        .WOZ_TRACK3_BIT_DATA(bit_data[0]),.WOZ_TRACK3_BIT_COUNT(bit_count[0]),.WOZ_TRACK3_LENGTH_SOURCES(track_length_sources[0]),.WOZ_TRACK3_READY(woz_ready[0]),
        .WOZ_TRACK3_DATA_VALID(track_valid[0]),.WOZ_TRACK3_LOAD_COMPLETE(load_complete[0]),
        .WOZ_TRACK3_IS_FLUX(flux[0]),.WOZ_TRACK3_FLUX_SIZE(flux_size[0]),.WOZ_TRACK3_FLUX_TOTAL_TICKS(flux_ticks[0]),
        .WOZ_TRACK3_WP(wp[0] || woz_readonly_q[0]),.WOZ_TRACK3_BIT_DATA_IN(track35_data_in),.WOZ_TRACK3_BIT_WE(bit_we35),.WOZ_TRACK3_BIT_WR_ADDR(bit_wr_addr35),
        .WOZ_TRACK1(track525),.WOZ_TRACK1_QTRACK(qtrack),.WOZ_TRACK1_DATA_VALID(track_valid[1]),
        .WOZ_TRACK1_BIT_ADDR(bit_addr525),.WOZ_TRACK1_BIT_DATA(bit_data[1]),.WOZ_TRACK1_BIT_COUNT(bit_count[1]),
        .WOZ_TRACK1_LENGTH_SOURCES(track_length_sources[1]),
        .WOZ_TRACK1_LOAD_COMPLETE(load_complete[1]),.WOZ_TRACK1_IS_FLUX(flux[1]),.WOZ_TRACK1_FLUX_SIZE(flux_size[1]),
        .WOZ_TRACK1_FLUX_TOTAL_TICKS(flux_ticks[1]),.WOZ_TRACK1_WP(wp[1] || woz_readonly_q[1]),
        .WOZ_TRACK1_BIT_DATA_IN(track525_data_in),.WOZ_TRACK1_BIT_WE(bit_we525),.WOZ_TRACK1_BIT_WR_ADDR(bit_wr_addr525),
        .DISK_READY({1'b0,woz_mounted[0],1'b0,woz_mounted[1]}),.FLOPPY_WP(1'b0),
        .UART_TXD(),.UART_RXD(1'b1),.UART_RTS(),.UART_CTS(1'b0),.serial_loopback(1'b0),
        .floppy_motor_on(motor525),.floppy35_motor_on(motor35),.drive35_eject_req(native_eject35),
        .keyboard_reset(keyboard_reset),.keyboard_cold_reset(keyboard_cold_reset),.capslock(),.cache_disable(cache_disable));
endmodule
