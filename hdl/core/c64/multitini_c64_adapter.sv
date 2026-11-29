// SPDX-License-Identifier: GPL-3.0-only
`timescale 1ns / 1ps

// PAL/NTSC build-time adapter around the pinned FPGA64 machine core. The first
// drive boundary implements one transactional-D64/read-only-G64 serial-IEC
// 1541.
module multitini_c64_adapter #(
    parameter bit NTSC_MODE = 1'b0,
    parameter integer CORE_CLOCK_HZ = NTSC_MODE ?
        multitini_c64_defs_pkg::MT_C64_NTSC_HZ : multitini_c64_defs_pkg::MT_C64_PAL_HZ,
    parameter integer AUDIO_SAMPLE_HZ = 48000,
    parameter bit ENABLE_EXTENSIONS = 1'b0,
    parameter integer SID_COUNT = 2,
    // Early and most classic C64 software targets the MOS 6581. Keep the
    // MiSTer core's power-on model at 6581 unless a build explicitly selects
    // another model for both emulated SID instances.
    parameter logic [1:0] SID_VERSION = 2'b00
) (
    input  logic        core_clk,
    input  logic        cpu_clk,
    input  logic [31:0] cpu_config,
    output logic [31:0] cpu_status,
    input  logic ua_enable, debug_enable,
    input  logic uci_enable,
    input  logic uci_config_epoch,
    input  logic [31:0] cart_erase_request,
    output wire [31:0] cart_erase_status,
    input  logic drive_power_off,
    // EasyFlash boot jumper in its Disable position (C64_PERIPHERAL_CONTROL).
    input  tri0  ef_boot_disable,
    output wire [31:0] drive_status,
    input  logic [10:0] uci_control,
    input  logic [31:0] uci_op,uci_ram_request,
    input  logic uci_op_valid,
    output wire uci_op_ready,
    output wire [31:0] uci_status,uci_status2,
    output wire [10:0] uci_buffer_addr,
    output wire uci_buffer_write,
    output wire [7:0] uci_buffer_wdata,
    input  logic [7:0] uci_buffer_rdata,
    input  logic sid_map_enable,
    input  logic [255:0] sid_slot_masks,sid_params,
    input  logic [31:0] sid_write_inhibit,sid_output_config,
    input  logic [95:0] sid_owners,
    input  logic [127:0] sid_io_masks,
    output wire sid_ce_1m,sid_paused,
    input  logic [31:0] peek_word, reu_host_word,
    output logic [31:0] peek_status, reu_host_status,
    output logic [31:0] ua_status, ua_fetches, reu_misses,
    output logic [23:0] ua_memory_addr,
    output logic ua_memory_valid, ua_memory_busy,
    input  logic ua_memory_ready, ua_memory_rvalid, ua_memory_fault,
    input  logic [63:0] ua_memory_rdata,
    input  logic        reset,
    input  logic        core_reset_request,
    input  logic        iec9_run, iec9_quiesce,
    input  tri0 [4:0]    iec9_address,
    output logic        iec9_guest_reset, iec9_busy, iec9_quiescent,
    output logic [15:0] iec9_token,
    output logic [31:0] iec9_event_data,
    output logic        iec9_event_valid,
    input  logic        iec9_event_ready,
    input  logic [31:0] iec9_reply_data,
    input  logic        iec9_reply_valid,
    output logic        iec9_reply_ready,
    input  logic        pause_request,
    input  logic        cpu_turbo_enable,
    input  logic        drive_parallel_enable,
    input  logic [2:0]  sid_mode,
    input  logic        reu_enable,
    input  logic        load_abort,
    input  logic        load_abort_epoch,
    input  logic        clear_load_error,

    input  logic [15:0] input_code,
    input  logic [15:0] input_value,
    input  logic        input_valid,
    output logic        input_ready,

    input  logic [7:0]  load_data,
    input  logic        load_valid,
    output logic        load_ready,
    input  logic        load_first,
    input  logic        load_last,
    input  logic [7:0]  load_kind,
    input  logic [31:0] load_offset,
    input  logic [31:0] load_total,
    input  logic        load_epoch,

    output logic [23:0] memory_addr,
    output logic        memory_write,
    output logic [63:0] memory_wdata,
    output logic [7:0]  memory_wstrb,
    output logic        memory_valid,
    input  logic        memory_ready,
    input  logic [63:0] memory_rdata,
    input  logic        memory_rvalid,
    input  logic        memory_fault,

    // Cartridge traffic above remains on PSRAM; REU has an independent DDR
    // aperture and cannot consume or overwrite cartridge storage.
    output logic [23:0] reu_memory_addr,
    output logic        reu_memory_write,
    output logic [63:0] reu_memory_wdata,
    output logic [7:0]  reu_memory_wstrb,
    output logic        reu_memory_valid,
    output logic        reu_memory_burst,
    output logic        reu_memory_busy,
    input  logic        reu_memory_ready,
    input  logic [63:0] reu_memory_rdata,
    input  logic        reu_memory_rvalid,
    input  logic        reu_memory_fault,

    input  logic        media_mount,
    input  logic        media_eject,
    input  logic        media_complete,
    input  logic [7:0]  media_slot,
    input  logic [7:0]  media_kind,
    input  logic        media_read_only,
    input  logic [31:0] media_image_size,
    input  logic [31:0] media_generation,
    input  logic [31:0] media_complete_request_id,
    input  logic [31:0] media_complete_status,
    input  logic [15:0] media_complete_block_count,
    input  logic [31:0] media_complete_generation,

    output logic        media_request_valid,
    output logic        media_request_write,
    output logic [31:0] media_request_id,
    output logic [31:0] media_request_lba,
    output logic [15:0] media_request_block_count,
    output logic [31:0] media_request_generation,

    output logic [7:0]  media_write_data,
    output logic        media_write_data_valid,
    output logic        media_write_data_last,
    input  logic        media_write_data_ready,

    output logic        media_state_mounted,
    output logic        media_state_dirty,
    output logic        media_state_eject_pending,

    output logic [31:0] core_id,
    output logic        ready,
    output logic        load_error,
    output logic [2:0]  rom_loaded,
    output logic        prg_loaded,
    output logic        cart_loaded,
    output logic [7:0]  cart_hardware_type,
    // EasyFlash flash operations for firmware, in acceptance order.
    output wire  [30:0] ef_journal_data,
    output wire         ef_journal_valid,
    input  tri1         ef_journal_ready,
    output logic        prg_run_busy,

    output logic [7:0]  video_r,
    output logic [7:0]  video_g,
    output logic [7:0]  video_b,
    output logic        video_de,
    output logic        video_hsync,
    output logic        video_vsync,
    output logic        video_valid,

    output logic signed [23:0] audio_l,
    output logic signed [23:0] audio_r,
    output logic               audio_valid
);
    import multitini_c64_defs_pkg::*;


    logic        rom_wr;
    logic        rom_bank;
    logic [13:0] rom_addr;
    logic [7:0]  rom_data;
    logic        roms_ready;
    logic        rom_load_active;
    logic        content_load_active;
    logic        system_rom_load_valid;
    logic        content_load_valid;
    logic        rom_load_valid;
    logic        rom_load_ready;
    logic        rom_load_error;
    logic        content_load_ready;
    logic        content_load_error;
    logic        fatal_load_error;
    logic        content_core_reset_hold;
    logic        content_load_resets_run_injector;
    logic        prg_install_pause;
    logic        core_paused;
    logic        d64_load_valid;
    logic        d64_load_ready;
    logic        g64_load_valid;
    logic        g64_load_ready;
    logic        drive_media_error;
    logic        drive_rom_wr;
    logic [13:0] drive_rom_addr;
    logic [7:0]  drive_rom_data;
    logic        drive_rom_loaded;
    logic        core_enable;
    logic        core_reset_n;
    logic        drive_soft_reset;

    logic        prg_ram_wr;
    logic [15:0] prg_ram_addr;
    logic [7:0]  prg_ram_data;
    logic        prg_run_request;

    logic [23:0] loader_memory_addr;
    logic        loader_memory_write;
    logic [63:0] loader_memory_wdata;
    logic [7:0]  loader_memory_wstrb;
    logic        loader_memory_valid;
    logic        loader_memory_ready;
    logic        cart_loading;
    logic        cart_exrom_header;
    logic        cart_game_header;
    logic        cart_bank_hi;
    logic        cart_bank_16k;
    logic [7:0]  cart_bank_num;
    logic [7:0]  cart_bank_addr;
    logic        cart_bank_wr;
    logic        cart_memory_fault;
    logic        cart_memory_busy;
    logic        cart_loader_busy;
    logic [7:0]  loader_cart_id;

    logic        c64_iec_data;
    logic        c64_iec_clk;
    logic        c64_iec_atn;
    logic        drive_iec_data;
    logic        drive_iec_clk;
    wire iec9_data, iec9_clk;
    wire peripheral_iec_data=drive_iec_data && iec9_data;
    wire peripheral_iec_clk=drive_iec_clk && iec9_clk;
    assign iec9_guest_reset=!core_reset_n;
    multitini_c64_iec9 #(.CLOCK_HZ(CORE_CLOCK_HZ)) iec9_i(
        .clk(core_clk),.hard_reset(reset),
        .device_address(iec9_address),
        .run((iec9_run===1'b1) && core_reset_n),.quiesce(iec9_quiesce===1'b1),
        .atn(c64_iec_atn),.bus_clk(c64_iec_clk && peripheral_iec_clk),
        .bus_data(c64_iec_data && peripheral_iec_data),
        .data_o(iec9_data),.clk_o(iec9_clk),
        .event_data(iec9_event_data),.event_valid(iec9_event_valid),
        .event_ready(iec9_event_ready),.reply_data(iec9_reply_data),
        .reply_valid(iec9_reply_valid),.reply_ready(iec9_reply_ready),
        .busy(iec9_busy),.quiescent(iec9_quiescent),.token(iec9_token));
    logic        drive_mounted;
    logic        drive_led;
    logic        drive_motor;
    logic        ef_led;
    logic        cpu_turbo_active;
    logic [7:0]  c64_pb_o;
    logic [7:0]  c64_pb_oe;
    logic        c64_pc2_n;
    logic [7:0]  drive_par_data_out;
    logic        drive_par_stb_out;

    logic [10:0] host_ps2_key;
    logic        host_input_ready;
    logic [10:0] ps2_key;
    logic [6:0]  joy_a;
    logic [6:0]  joy_b;

    logic [15:0] ram_addr;
    wire [7:0]   main_ram_din;
    logic [7:0]  core_ram_din;
    logic [7:0]  ram_dout;
    logic        ram_ce;
    logic        ram_we;

    logic        cart_game;
    logic        cart_exrom;
    logic        cart_rom_l;
    logic        cart_rom_h;
    logic        cart_umax_rom_h;
    logic [7:0] loader_cart_subtype;
    logic [2:0] loader_cart_expansion_policy;
    logic [31:0] reu_host_transport_status;
    logic        cart_ioe;
    logic        cart_iof;
    logic        cart_io_rom;
    logic        cart_io_read;
    logic [7:0]  cart_io_data;
    logic        cart_nmi;
    logic        cart_nmi_ack;
    logic        cart_mem_ce;
    logic        cart_mem_we;
    logic [7:0]  cart_mem_in;
    logic [7:0]  cart_mem_out;
    logic [7:0]  cart_data_out;
    logic [24:0] cart_mem_addr;
    logic [5:0]  ef_bank;
    logic        ef_read_override;
    logic [7:0]  ef_read_data;
    logic        ef_mem_valid, ef_mem_write, ef_mem_accept, ef_mem_done;
    logic [23:0] ef_mem_addr;
    logic [7:0]  ef_mem_wdata, ef_mem_rdata;
    logic        ef_erase_valid, ef_erase_high, ef_erase_accept, ef_erase_done;
    logic [2:0]  ef_erase_group;
    logic [7:0]  cart_runtime_data;
    logic        cart_external_select;
    logic        cart_runtime_request;
    logic        cart_stall;
    logic [23:0] cart_memory_addr;
    logic cart_memory_write;
    logic [63:0] cart_memory_wdata;
    logic [7:0] cart_memory_wstrb;
    logic cart_memory_valid;
    logic cart_memory_ready;
    logic cart_memory_rvalid;
    logic reu_active, reu_irq, reu_busy, reu_fault;
    logic reu_cache_busy, reu_cache_fault;
    logic [23:0] reu_request_addr, reu_hint_addr;
    logic reu_request_write, reu_request_valid, reu_request_ready, reu_response_valid, reu_hint_read;
    logic [63:0] reu_request_wdata, reu_response_rdata;
    logic [7:0] reu_request_wstrb;
    logic reu_fault_latched;
    logic reu_dma_req, reu_dma_valid, reu_dma_ack, reu_dma_write;
    logic reu_dma_idle, reu_dma_peek, reu_dma_last_write;
    logic [15:0] reu_dma_addr, cpu_bus_addr;
    logic [7:0] reu_dma_wdata, reu_dma_rdata, cpu_bus_wdata, reu_io_rdata;
    logic cpu_bus_valid, cpu_bus_write;
    logic reu_io_select;
    logic ua_active, ua_io_select, ua_irq, ua_held;
    logic [7:0] ua_io_rdata;
    logic signed [17:0] ua_audio_l, ua_audio_r;
    logic [83:0] cache_pending_addr;
    logic [3:0] cache_pending_valid;
    logic [20:0] cache_inflight_write_addr, cache_write_done_addr, cache_write_snoop_addr;
    logic cache_inflight_write_valid, cache_write_done, cache_write_snoop_valid;
    logic cache_invalidate, cache_invalidate_done;
    wire reu_invalidate_done,ua_invalidate_done;
    reg reu_invalidated=0,ua_invalidated=0,invalidate_pending=0;
    wire map_enabled=ENABLE_EXTENSIONS && sid_map_enable;
    // Ultimate 3.15 cartridge software can explicitly claim the UCI aperture
    // with $D038=$AB, then $D036=$CD. Keep the runtime claim across a warm
    // guest reset, like Ultimate's host-owned CMD_IF_SLOT_ENABLE register.
    // Starting new content or reloading the FPGA restores configured policy.
    logic uci_unlock_key, uci_unlocked, uci_config_epoch_seen;
    // EasyFlash RAM fills $DF00-$DFFF. Like Ultimate's CART_UCI_DE1C, its
    // policy allows UCI and the decode below moves the block to $DE18.
    wire ef_attached=ENABLE_EXTENSIONS && cart_loaded && loader_cart_id==MT_CRT_EASYFLASH;
    wire uci_suspended=cart_loading ||
                       (cart_loaded && !loader_cart_expansion_policy[1] && !uci_unlocked);
    // Activity lights for the supervisor: drive A LED8, spindle9 and the
    // EasyFlash LED10. Bits4:0 carry drive A's effective IEC address.
    assign drive_status[31:5] = {1'b1,20'd0,ef_attached && ef_led,drive_motor,drive_led,3'd0};
    wire uci_active=ENABLE_EXTENSIONS && (uci_enable || uci_unlocked) && !uci_suspended;
    wire uci_hold=ENABLE_EXTENSIONS && uci_control[10];
    wire uci_freeze,uci_irq,uci_io_select;
    wire [7:0] uci_rdata,sid_io_data;
    wire sid_io_select;
    wire [143:0] sid_chip_audio;
    wire signed [23:0] sid_mixed_l,sid_mixed_r;
    wire sid_clip;
    wire uci_load_valid=ENABLE_EXTENSIONS && load_valid && load_kind==multitini_regs_pkg::MT_C64_UCI_LOAD_KIND[7:0];
    wire uci_load_ready,uci_load_error,uci_ram_write,uci_peek_request,uci_buffer_owned;
    wire [15:0] uci_ram_address,uci_peek_address;
    wire [7:0] uci_ram_data;
    wire [3:0] uci_read_done;
    wire [10:0] endpoint_buffer_addr,dma_buffer_addr;
    wire endpoint_buffer_write,dma_buffer_write;
    wire [7:0] endpoint_buffer_wdata,dma_buffer_wdata;
    // An FF00 write can start both REU DMA and a deferred UCI freeze. Drain
    // the DMA before stopping the native scheduler so neither waits forever.
    wire extension_pause=(uci_hold || uci_freeze || cart_erase_status[16]) && !reu_busy;
    assign sid_paused=core_paused || !core_reset_n;
    assign uci_buffer_addr=uci_buffer_owned?dma_buffer_addr:endpoint_buffer_addr;
    assign uci_buffer_write=uci_buffer_owned?dma_buffer_write:endpoint_buffer_write;
    assign uci_buffer_wdata=uci_buffer_owned?dma_buffer_wdata:endpoint_buffer_wdata;
    logic peek_request, peek_valid;
    logic [15:0] peek_address;
    logic [7:0] peek_data;
    logic reu_memory_waiting, reu_sample_slot, diagnostics_was_armed;
    logic [15:0] reu_miss_count;
    // The CPU island and the native machine have related clocks. The proxy
    // owns every native request until its retire edge; local accesses use
    // the independent falling-edge BRAM port.
    localparam integer FIO_DEPTH = 4;
    localparam integer FIO_PTR_WIDTH = $clog2(FIO_DEPTH) + 1;
    logic ext_reset, ext_cpu_enable, ext_irq_n, ext_nmi_n, ext_rdy;
    logic ext_port_tick, ext_frame_run, ext_cpu_bus_valid, ext_cs_vic;
    logic ext_cpu_ioown, ext_dma_hold, ext_cpu_we, ext_cpu_ioonly, ext_nmi_ack;
    logic [15:0] ext_cpu_addr, isl_x_req_addr;
    logic [7:0] ext_cpu_do, ext_cpu_io, ext_cpu_di, ext_last_vic_di;
    logic [4:0] ext_phase;
    logic [9:0] ext_color_addr;
    logic ext_color_we;
    logic [3:0] ext_color_do, ext_color_di;
    logic [7:0] isl_x_req_wdata, isl_x_req_port;
    logic isl_x_req_we, isl_x_req_exact, isl_x_req_ioonly, isl_x_req_seq, isl_x_req_valid;
    logic [7:0] b0_data;
    logic b0_irq_n, b0_nmi_n, b0_rdy, b0_toggle, b0_exact, b0_seq;
    logic b1_toggle, b1_dma_hold, b1_turbo, b1_badline, b1_pause, b1_c64u_top;
    logic [3:0] b1_index;
    logic port_tick_toggle, irq_safe_toggle;
    logic cpu_mem_ce, cpu_mem_ram_we, cpu_mem_colour_we;
    logic [15:0] cpu_mem_addr;
    logic [7:0] cpu_mem_wdata, ram_low_q, ram_high_q, rom_q, char_q;
    logic [3:0] colour_q;
    logic [FIO_DEPTH*22-1:0] fio_entries;
    logic [FIO_PTR_WIDTH-1:0] fio_wp, fio_done;
    logic [9:0] fio_rd_addr, fio_u64_a;
    logic fio_rd_sid, fio_vic_busy, fio_u64_wr;
    logic [7:0] fio_rd_data, fio_u64_d, island_fio_data, proxy_native_data;
    logic policy_turbo, policy_blocked, policy_badline, policy_c64u_top;
    logic [3:0] policy_index, island_active_index;
    logic island_turbo, island_badline, island_c64u_top;
    logic guard_request, guard_static_release;
    logic [1:0] guard_holdoff, guard_cause;
    logic native_rd_override, fast_rd_override;
    logic [7:0] native_rd_data, fast_rd_data;
    logic diag_deadline_miss, diag_nmi_used;
    logic [17:0] raw_audio_l;
    logic [17:0] raw_audio_r;
    integer unsigned audio_phase;
    wire ua_audio_tick = core_reset_n && audio_phase + AUDIO_SAMPLE_HZ >= CORE_CLOCK_HZ;
    wire signed [24:0] board_sum_l =
        $signed({raw_audio_l, 6'b000000}) + $signed({ua_audio_l, 6'b000000});
    wire signed [24:0] board_sum_r =
        $signed({raw_audio_r, 6'b000000}) + $signed({ua_audio_r, 6'b000000});
    wire board_clip = map_enabled ? sid_clip : ua_audio_tick &&
        (board_sum_l[24] != board_sum_l[23] || board_sum_r[24] != board_sum_r[23]);
    function automatic logic signed [23:0] sat24(input logic signed [24:0] value);
        if (value > 25'sd8388607) return 24'sh7FFFFF;
        if (value < -25'sd8388608) return -24'sh800000;
        return value[23:0];
    endfunction

    logic        raw_hsync;
    logic        raw_vsync;
    logic [7:0]  raw_r;
    logic [7:0]  raw_g;
    logic [7:0]  raw_b;
    logic        sync_hsync;
    logic        sync_vsync;
    logic        hblank;
    logic        vblank;
    logic        sync_pixel_tick;
    logic        sync_pixel_tick_d;
    logic        video_advance_q;


    assign core_id = MT_C64_CORE_ID;
    assign system_rom_load_valid = load_valid &&
        (load_kind == MT_LOAD_C64_BASIC ||
         load_kind == MT_LOAD_C64_KERNAL ||
         load_kind == MT_LOAD_C64_CHARACTER ||
         load_kind == MT_LOAD_C64_1541_ROM);
    assign content_load_valid = load_valid &&
        (load_kind == MT_LOAD_C64_PRG ||
         load_kind == MT_LOAD_C64_PRG_STAGE ||
         load_kind == MT_LOAD_C64_PRG_RUN ||
         load_kind == MT_LOAD_C64_CRT ||
         load_kind == MT_LOAD_C64_CRT_DETACH);
    assign content_load_resets_run_injector =
        content_load_valid && load_first &&
        load_kind != MT_LOAD_C64_PRG_RUN;
    assign rom_load_valid = system_rom_load_valid;
    assign d64_load_valid = load_valid && load_kind == MT_LOAD_C64_D64;
    assign g64_load_valid = load_valid && load_kind == MT_LOAD_C64_G64;
    // The asynchronous mailbox presents its payload while valid is stalled, so
    // D64 bytes can apply drive-buffer backpressure without blocking a later
    // ROM object whose kind selects the ordinary loader instead.
    always_comb begin
        case (load_kind)
            multitini_regs_pkg::MT_C64_UCI_LOAD_KIND[7:0]: load_ready=ENABLE_EXTENSIONS && uci_load_ready;
            MT_LOAD_C64_D64: load_ready = d64_load_ready;
            MT_LOAD_C64_G64: load_ready = g64_load_ready;
            MT_LOAD_C64_PRG,
            MT_LOAD_C64_PRG_STAGE,
            MT_LOAD_C64_PRG_RUN,
            MT_LOAD_C64_CRT,
            MT_LOAD_C64_CRT_DETACH: load_ready = content_load_ready;
            default: load_ready = rom_load_ready;
        endcase
    end
    assign load_error = rom_load_error || content_load_error ||
                        drive_media_error || cart_memory_fault || reu_fault_latched || uci_load_error;
    assign fatal_load_error = rom_load_error || content_load_error ||
                              cart_memory_fault || reu_fault_latched;
    assign ready = core_enable && !reset && !core_reset_request &&
                   !system_rom_load_valid && !content_load_valid &&
                   !rom_load_active && !content_load_active &&
                   !fatal_load_error &&
                   !cart_loader_busy && !prg_run_request && !prg_run_busy;
    assign core_reset_n = core_enable && !reset && !core_reset_request &&
                          !system_rom_load_valid && !rom_load_active &&
                          !content_core_reset_hold &&
                          !cart_loader_busy && !fatal_load_error;
    assign drive_soft_reset = core_reset_request || !core_enable;
    assign cart_hardware_type = cart_loaded ? loader_cart_id : 8'hff;

    multitini_c64_loader loader_i (
        .clk(core_clk), .reset(reset), .clear_error(clear_load_error),
        .load_data(load_data), .load_valid(rom_load_valid),
        .load_ready(rom_load_ready),
        .load_first(load_first), .load_last(load_last), .load_kind(load_kind),
        .load_offset(load_offset), .load_total(load_total),
        .rom_wr(rom_wr), .rom_bank(rom_bank), .rom_addr(rom_addr),
        .rom_data(rom_data), .rom_loaded(rom_loaded),
        .drive_rom_wr(drive_rom_wr), .drive_rom_addr(drive_rom_addr),
        .drive_rom_data(drive_rom_data),
        .drive_rom_loaded(drive_rom_loaded),
        .roms_ready(roms_ready), .active(rom_load_active),
        .error(rom_load_error)
    );

    multitini_c64_content_loader content_loader_i (
        .clk(core_clk), .reset(reset), .load_abort(load_abort),
        .load_abort_epoch(load_abort_epoch),
        .clear_error(clear_load_error),
        .load_data(load_data), .load_valid(content_load_valid),
        .load_ready(content_load_ready), .load_first(load_first),
        .load_last(load_last), .load_kind(load_kind),
        .load_offset(load_offset), .load_total(load_total),
        .load_epoch(load_epoch),
        .core_addr(ram_addr),
        .prg_ram_wr(prg_ram_wr), .prg_ram_addr(prg_ram_addr),
        .prg_ram_data(prg_ram_data), .prg_loaded(prg_loaded),
        .prg_run_request(prg_run_request),
        .loader_memory_addr(loader_memory_addr),
        .loader_memory_write(loader_memory_write),
        .loader_memory_wdata(loader_memory_wdata),
        .loader_memory_wstrb(loader_memory_wstrb),
        .loader_memory_valid(loader_memory_valid),
        .loader_memory_ready(loader_memory_ready),
        .memory_fault(cart_memory_fault),
        .cart_loading(cart_loading), .cart_loaded(cart_loaded),
        .cart_id(loader_cart_id), .cart_subtype(loader_cart_subtype),
        .cart_expansion_policy(loader_cart_expansion_policy), .cart_exrom(cart_exrom_header),
        .cart_game(cart_game_header), .cart_bank_hi(cart_bank_hi),
        .cart_bank_16k(cart_bank_16k), .cart_bank_num(cart_bank_num),
        .cart_bank_addr(cart_bank_addr), .cart_bank_wr(cart_bank_wr),
        .core_reset_hold(content_core_reset_hold),
        .prg_install_pause(prg_install_pause),
        .active(content_load_active), .error(content_load_error)
    );

    multitini_c64_input input_i (
        .clk(core_clk), .reset(!core_reset_n),
        .input_code(input_code), .input_value(input_value),
        .input_valid(input_valid && !prg_run_busy),
        .input_ready(host_input_ready),
        .ps2_key(host_ps2_key), .joy_a(joy_a), .joy_b(joy_b)
    );
    assign input_ready = host_input_ready && !prg_run_busy;

    multitini_c64_run_injector run_injector_i (
        .clk(core_clk),
        .reset(reset || core_reset_request ||
               content_load_resets_run_injector || load_abort),
        .pause_request(pause_request || core_paused),
        .start(prg_run_request), .host_ps2_key(host_ps2_key),
        .ps2_key(ps2_key), .busy(prg_run_busy)
    );

    // Delay reset release until the final registered ROM write has reached
    // the VHDL memory. Any replacement ROM object immediately stops the core.
    always_ff @(posedge core_clk) begin
        if (reset || core_reset_request || !roms_ready || rom_load_active ||
            content_core_reset_hold || system_rom_load_valid ||
            rom_wr || drive_rom_wr)
            core_enable <= 1'b0;
        else
            core_enable <= 1'b1;
    end

    // C903 only. Sample the existing diagnostic arm while the guest is held
    // in reset. Changing the diagnostic register during a live transaction
    // cannot switch the CPU's memory response or retirement schedule.
    logic allow_high = 1'b0;
    logic high_mode, mem_opportunity, mem_hit, mem_available;
    logic raw_cpu_write, main_read_accepted;
    always_ff @(posedge cpu_clk) if (ext_reset) allow_high <= cpu_config[19];

    // systemWe can only select the external CPU write or the REU write.
    // The native colour pulse is registered one native edge after that
    // selection. Reserving both intervals keeps the PLA and cartridge
    // decode on the native RAM port, away from fast CPU retirement.
    wire native_bus_write = ext_cpu_we || reu_dma_write;
    logic previous_native_bus_write = 1'b0;
    always_ff @(posedge core_clk) previous_native_bus_write <= native_bus_write;
    wire native_write_reservation = native_bus_write || previous_native_bus_write ||
                                    prg_ram_wr || uci_ram_write;

    multitini_c64_island_memory #(.USE_NATIVE_WRITE_RESERVATION(1'b1)) main_ram_i (
        .clk_cpu(cpu_clk), .clk_native(core_clk),
        .native_write_reservation(native_write_reservation),
        .high_mode(high_mode), .mem_opportunity(mem_opportunity),
        .mem_hit(mem_hit), .mem_available(mem_available), .cache_reset(ext_reset),
        .raw_cpu_write(raw_cpu_write), .main_read_accepted(main_read_accepted),
        .cpu_ce(cpu_mem_ce), .cpu_ram_we(cpu_mem_ram_we),
        .cpu_colour_we(cpu_mem_colour_we), .cpu_addr(cpu_mem_addr),
        .cpu_wdata(cpu_mem_wdata), .ram_low_q(ram_low_q), .ram_high_q(ram_high_q),
        .rom_q(rom_q), .char_q(char_q), .colour_q(colour_q),
        .loader_we(prg_ram_wr || uci_ram_write), .loader_addr(uci_ram_write?uci_ram_address:prg_ram_addr),
        .loader_data(uci_ram_write?uci_ram_data:prg_ram_data),
        .machine_ce(ram_ce), .machine_we(ram_we),
        .machine_store(cart_mem_we && !cart_external_select),
        .machine_addr(ram_addr), .machine_data(ram_dout),
        .machine_q(main_ram_din),
        .peek_request(uci_buffer_owned?uci_peek_request:peek_request && debug_enable), .machine_paused(core_paused),
        .peek_addr(uci_buffer_owned?uci_peek_address:peek_address), .peek_valid(peek_valid), .peek_data(peek_data),
        .native_colour_addr(ext_color_addr), .native_colour_we(ext_color_we),
        .native_colour_data(ext_color_do), .native_colour_q(ext_color_di),
        .rom_load_addr(rom_addr), .rom_load_data(rom_data),
        .rom_load_basic_kernal(rom_wr && !rom_bank), .rom_load_char(rom_wr && rom_bank)
    );

    assign proxy_native_data = ext_cs_vic && native_rd_override ? native_rd_data : ext_cpu_di;
    assign island_fio_data = !fio_rd_sid && fast_rd_override ? fast_rd_data : fio_rd_data;
    multitini_c64_cpu_island #(.FIO_DEPTH(FIO_DEPTH)) cpu_island_i (
        .clk_cpu(cpu_clk), .c64_aresetn(!reset), .ext_reset(ext_reset),
        .allow_high(allow_high), .high_mode(high_mode), .mem_opportunity(mem_opportunity),
        .mem_hit(mem_hit), .mem_available(mem_available),
        .raw_cpu_write(raw_cpu_write), .main_read_accepted(main_read_accepted),
        .ext_phase(ext_phase), .ext_frame_run(ext_frame_run),
        .ext_irq_n(ext_irq_n), .ext_nmi_n(ext_nmi_n), .ext_rdy(ext_rdy),
        .ext_dma_hold(ext_dma_hold), .pause_request(prg_install_pause || pause_request || extension_pause),
        .ext_last_vic_di(ext_last_vic_di), .external_port_input(8'h17),
        .b0_data(b0_data), .b0_irq_n(b0_irq_n), .b0_nmi_n(b0_nmi_n),
        .b0_rdy(b0_rdy), .b0_toggle(b0_toggle), .b0_exact(b0_exact), .b0_seq(b0_seq),
        .b1_toggle(b1_toggle), .b1_dma_hold(b1_dma_hold), .b1_turbo(b1_turbo),
        .b1_badline(b1_badline), .b1_pause(b1_pause), .b1_c64u_top(b1_c64u_top),
        .b1_index(b1_index), .port_tick_toggle(port_tick_toggle), .irq_safe_toggle(irq_safe_toggle),
        .isl_x_req_addr(isl_x_req_addr), .isl_x_req_wdata(isl_x_req_wdata),
        .isl_x_req_port(isl_x_req_port), .isl_x_req_we(isl_x_req_we),
        .isl_x_req_exact(isl_x_req_exact), .isl_x_req_ioonly(isl_x_req_ioonly),
        .isl_x_req_seq(isl_x_req_seq), .isl_x_req_valid(isl_x_req_valid),
        .cpu_mem_ce(cpu_mem_ce), .cpu_mem_ram_we(cpu_mem_ram_we),
        .cpu_mem_colour_we(cpu_mem_colour_we), .cpu_mem_addr(cpu_mem_addr),
        .cpu_mem_wdata(cpu_mem_wdata), .ram_low_q(ram_low_q), .ram_high_q(ram_high_q),
        .rom_q(rom_q), .char_q(char_q), .colour_q(colour_q),
        .fio_rd_addr(fio_rd_addr), .fio_rd_sid(fio_rd_sid), .fio_rd_data(island_fio_data),
        .fio_vic_busy(fio_vic_busy), .fio_done(fio_done), .fio_entries(fio_entries), .fio_wp(fio_wp),
        .nmi_ack(ext_nmi_ack), .cpu_address(), .cpu_wdata(), .cpu_port(),
        .cpu_write(), .cpu_enable(), .turbo_active(island_turbo),
        .active_index(island_active_index), .active_badline(island_badline),
        .active_c64u_top(island_c64u_top), .fast_slot(),
        .diag_armed(cpu_config[19]), .diag_nmi_used(diag_nmi_used)
    );
    multitini_c64_cpu_proxy cpu_proxy_i (
        .clk_native(core_clk), .reset(ext_reset), .ext_phase(ext_phase),
        .ext_frame_run(ext_frame_run), .ext_cpu_enable(ext_cpu_enable),
        .ext_cpu_bus_valid(ext_cpu_bus_valid), .ext_cpu_di(proxy_native_data),
        .ext_irq_n(ext_irq_n), .ext_nmi_n(ext_nmi_n), .ext_rdy(ext_rdy),
        .ext_port_tick(ext_port_tick), .ext_dma_hold(ext_dma_hold),
        .policy_turbo(policy_turbo), .policy_blocked(policy_blocked),
        .policy_badline(policy_badline), .policy_c64u_top(policy_c64u_top), .policy_index(policy_index),
        .pause_request(prg_install_pause || pause_request || extension_pause), .cart_present(cart_loaded),
        .isl_x_req_addr(isl_x_req_addr), .isl_x_req_wdata(isl_x_req_wdata), .isl_x_req_port(isl_x_req_port),
        .isl_x_req_we(isl_x_req_we), .isl_x_req_exact(isl_x_req_exact),
        .isl_x_req_ioonly(isl_x_req_ioonly), .isl_x_req_seq(isl_x_req_seq), .isl_x_req_valid(isl_x_req_valid),
        .ext_cpu_addr(ext_cpu_addr), .ext_cpu_do(ext_cpu_do), .ext_cpu_io(ext_cpu_io),
        .ext_cpu_we(ext_cpu_we), .ext_cpu_ioonly(ext_cpu_ioonly),
        .b0_data(b0_data), .b0_irq_n(b0_irq_n), .b0_nmi_n(b0_nmi_n), .b0_rdy(b0_rdy),
        .b0_toggle(b0_toggle), .b0_exact(b0_exact), .b0_seq(b0_seq),
        .b1_toggle(b1_toggle), .b1_dma_hold(b1_dma_hold), .b1_turbo(b1_turbo),
        .b1_badline(b1_badline), .b1_pause(b1_pause), .b1_c64u_top(b1_c64u_top), .b1_index(b1_index),
        .port_tick_toggle(port_tick_toggle), .irq_safe_toggle(irq_safe_toggle),
        .frame_valid(), .frame_exact(), .done_seq(), .diag_deadline_miss(diag_deadline_miss)
    );
    multitini_c64_turbo_regs #(.CORE_CLOCK_HZ(CORE_CLOCK_HZ)) turbo_regs_i (
        .clk_native(core_clk), .reset(ext_reset), .config_valid(1'b1), .config_word(cpu_config),
        .legacy_turbo_request(cpu_turbo_enable), .native_tick(ext_port_tick),
        .cart_present(cart_loaded), .loader_active(content_load_active || rom_load_active || cart_loading),
        // STATUS must acknowledge the boundary-safe pause, not merely its
        // request: UART peek/preload waits for this before touching memory.
        .pause_request(core_paused), .guard_active(cpu_turbo_active),
        .guard_cause(guard_cause),
        .native_wr(cpu_bus_valid && ext_cs_vic && cpu_bus_write),
        .native_addr(cpu_bus_addr[9:0]), .native_data(cpu_bus_wdata),
        .fio_wr(fio_u64_wr), .fio_addr(fio_u64_a), .fio_data(fio_u64_d),
        .native_rd_addr(ext_cpu_addr[9:0]), .fast_rd_addr(fio_rd_addr),
        .active_turbo(island_turbo), .active_index(island_active_index), .active_c64u_top(island_c64u_top),
        .diag_deadline_miss(diag_deadline_miss),
        .diag_ioonly_done(ext_cpu_bus_valid && ext_cpu_ioown), .diag_nmi_used(diag_nmi_used),
        .native_rd_override(native_rd_override), .native_rd_data(native_rd_data),
        .fast_rd_override(fast_rd_override), .fast_rd_data(fast_rd_data),
        .policy_turbo(policy_turbo), .policy_blocked(policy_blocked), .policy_badline(policy_badline),
        .policy_c64u_top(policy_c64u_top), .policy_index(policy_index),
        .guard_request(guard_request), .guard_holdoff(guard_holdoff),
        .guard_static_release(guard_static_release), .status(cpu_status), .live_d031()
    );

    wire uci_key_write = fio_u64_wr || (cpu_bus_valid && ext_cs_vic && cpu_bus_write);
    wire [9:0] uci_key_address = fio_u64_wr ? fio_u64_a : cpu_bus_addr[9:0];
    wire [7:0] uci_key_data = fio_u64_wr ? fio_u64_d : cpu_bus_wdata;
    always_ff @(posedge core_clk) begin
        uci_config_epoch_seen <= uci_config_epoch;
        if (reset || !ENABLE_EXTENSIONS || rom_load_active || content_load_active || cart_loading ||
            uci_config_epoch_seen != uci_config_epoch) begin
            uci_unlock_key <= 0;
            uci_unlocked <= 0;
        end else if (!core_reset_n) begin
            // A reset must not splice together two halves of a key sequence.
            uci_unlock_key <= 0;
        end else if (uci_key_write) begin
            if (uci_key_address == 10'h038)
                uci_unlock_key <= uci_key_data == 8'hab;
            else if (uci_key_address == 10'h036) begin
                if (uci_unlock_key && uci_key_data == 8'hcd)
                    uci_unlocked <= 1;
                uci_unlock_key <= 0;
            end else
                uci_unlock_key <= 0;
        end
    end

    // Mapping must outlive the one-cycle request strobe: VIC3/CPUF consume
    // the cached response after VIC0/CPUC issued it. Gating the data mux by
    // CE returns ordinary RAM at retirement even when the cartridge hit.
    assign cart_external_select = cart_loaded &&
                                  cart_mem_addr[24:16] != 9'd0;
    assign cart_runtime_request = core_reset_n && cart_mem_ce && cart_external_select;
    assign cart_mem_in = cart_external_select ?
                         cart_runtime_data : main_ram_din;
    // A busy or autoselected EasyFlash chip answers reads itself.
    assign core_ram_din = ef_read_override ? ef_read_data :
                          cart_loaded ? cart_data_out : main_ram_din;

    multitini_c64_cart_memory cart_memory_i (
        .clk(core_clk), .reset(reset), .loader_active(cart_loading),
        .erase_request(ENABLE_EXTENSIONS ? cart_erase_request : 32'd0),
        .erase_allowed(uci_hold && core_paused && !cart_loading && !content_load_active),
        .erase_status(cart_erase_status),
        .loader_addr(loader_memory_addr),
        .loader_write(loader_memory_write),
        .loader_wdata(loader_memory_wdata),
        .loader_wstrb(loader_memory_wstrb),
        .loader_valid(loader_memory_valid),
        .loader_ready(loader_memory_ready),
        .core_request(cart_runtime_request), .core_write(cart_mem_we),
        .core_addr(cart_mem_addr[23:0]), .core_wdata(cart_mem_out),
        .core_rdata(cart_runtime_data),
        .core_stall(cart_stall), .busy(cart_memory_busy),
        .loader_busy(cart_loader_busy),
        .fault(cart_memory_fault), .clear_fault(clear_load_error),
        .memory_addr(cart_memory_addr), .memory_write(cart_memory_write),
        .memory_wdata(cart_memory_wdata), .memory_wstrb(cart_memory_wstrb),
        .memory_valid(cart_memory_valid), .memory_ready(cart_memory_ready),
        .memory_rdata(memory_rdata), .memory_rvalid(cart_memory_rvalid),
        .memory_fault(memory_fault),
        .flash_valid(ef_mem_valid), .flash_write(ef_mem_write), .flash_addr(ef_mem_addr),
        .flash_wdata(ef_mem_wdata), .flash_accept(ef_mem_accept), .flash_done(ef_mem_done),
        .flash_rdata(ef_mem_rdata),
        .flash_erase_valid(ef_erase_valid), .flash_erase_group(ef_erase_group),
        .flash_erase_high(ef_erase_high), .flash_erase_accept(ef_erase_accept),
        .flash_erase_done(ef_erase_done)
    );

    // Guest reset leaves an accepted flash operation to finish, so cartridge
    // memory always matches the journal firmware has already been sent.
    // A cartridge access that misses the cache stalls on its request clock
    // and is issued again once the line arrives. Only the retiring issue
    // reaches the flash, so each CPU write steps a command sequence once and
    // each status read toggles DQ6 once.
    multitini_c64_ef_flash ef_flash_i (
        .clk(core_clk), .reset(reset), .enable(ef_attached),
        .ultimax(cart_exrom && !cart_game),
        .access_ce(ram_ce && !cart_stall), .access_we(ram_we), .rom_l(cart_rom_l), .rom_h(cart_rom_h),
        .address(ram_addr[12:0]), .write_data(ram_dout), .bank(ef_bank),
        .read_override(ef_read_override), .read_data(ef_read_data),
        .mem_valid(ef_mem_valid), .mem_write(ef_mem_write), .mem_addr(ef_mem_addr),
        .mem_wdata(ef_mem_wdata), .mem_accept(ef_mem_accept), .mem_done(ef_mem_done),
        .mem_rdata(ef_mem_rdata),
        .erase_valid(ef_erase_valid), .erase_group(ef_erase_group), .erase_high(ef_erase_high),
        .erase_accept(ef_erase_accept), .erase_done(ef_erase_done),
        .journal_data(ef_journal_data), .journal_valid(ef_journal_valid),
        .journal_ready(ef_journal_ready), .busy()
    );

    // Keep requested settings intact. Cartridge-specific permits suppress only
    // conflicting peripherals and release them automatically on detach.
    assign reu_active = reu_enable && !cart_loading &&
                        (!cart_loaded || loader_cart_expansion_policy[0]);
    // MAME releases the REU register aperture during its own DMA. A transfer
    // reading $DFxx observes the machine's floating bus, not REU status.
    assign ua_active = ua_enable && reu_active && !reu_host_word[13] &&
                       (!cart_loaded || loader_cart_expansion_policy[2]);
    // Existing coherent native-to-control snapshot carries effective state;
    // no additional clock crossing or control register is introduced.
    assign reu_host_status = reu_host_transport_status |
        (reu_active ? multitini_regs_pkg::MT_C64_REU_HOST_ACTIVE : 32'd0) |
        (ua_active ? multitini_regs_pkg::MT_C64_REU_HOST_UA_ACTIVE : 32'd0) |
        (uci_active ? multitini_regs_pkg::MT_C64_REU_HOST_UCI_ACTIVE : 32'd0);
    // The five UCI registers sit at offset $1B-$1F of I/O2, or of I/O1 while
    // EasyFlash owns I/O2 (Ultimate's slot base $DE18). There they take
    // priority over the EasyFlash register mirrors $DE1B-$DE1F.
    assign uci_io_select=uci_active && !reu_dma_req && (ef_attached ? cart_ioe : cart_iof) &&
                         cpu_bus_addr[7:3]==5'b00011 && cpu_bus_addr[2:0]>=3;
    assign ua_io_select = ua_active && !reu_dma_req && cart_iof && cpu_bus_addr[7:5] != 0;
    // With a cartridge, use Ultimate's narrow REU aperture: DF00-DF17 reads,
    // DF00-DF1F writes, with the five UCI registers taking priority. In
    // particular FC3's DFFF bank/control register must remain with the cart.
    // Preserve the native REU mirrors when no cartridge is attached.
    assign reu_io_select = reu_active && !reu_dma_req && cart_iof &&
                           (!cart_loaded || (cpu_bus_addr[7:5] == 0 &&
                            (cpu_bus_write || cpu_bus_addr[4:3] != 2'b11))) &&
                           !uci_io_select && (!ua_active || cpu_bus_addr[7:5] == 0);
    assign sid_io_select=map_enabled && !cart_loaded && !cart_loading && !reu_dma_req &&
        (cart_ioe || cart_iof) && (|sid_io_masks[cpu_bus_addr[8:5]*8 +: 8]) &&
        !reu_io_select && !ua_io_select && !uci_io_select;
    multitini_c64_uci uci_i(
        .clk(core_clk),.hard_reset(reset),.block_reset(!core_reset_n || !uci_active),
        .enabled(uci_active),.suspended(uci_suspended),
        .bus_valid(cpu_bus_valid && uci_io_select),.bus_write(cpu_bus_write),
        .ff00_write(uci_active && cpu_bus_valid && cpu_bus_write && !reu_dma_req && cpu_bus_addr==16'hff00),
        .bus_addr(cpu_bus_addr[2:0]),.bus_wdata(cpu_bus_wdata),.rdata(uci_rdata),
        .bus_id(uci_control[4:0]),.freeze_allowed(ENABLE_EXTENSIONS && uci_control[8]),
        .irq_allowed(ENABLE_EXTENSIONS && uci_control[9]),
        .op_data(uci_op),.op_valid(ENABLE_EXTENSIONS && uci_op_valid),.op_ready(uci_op_ready),
        .status(uci_status),.status2(uci_status2),.ram_addr(endpoint_buffer_addr),
        .ram_we(endpoint_buffer_write),.ram_wdata(endpoint_buffer_wdata),.ram_rdata(uci_buffer_rdata),
        .ram_read_done(uci_read_done),.freeze(uci_freeze),.irq(uci_irq));
    multitini_c64_uci_ram uci_ram_i(
        .clk(core_clk),.reset(reset || !core_reset_n),.hold(uci_hold),.paused(core_paused),
        .reu_idle(!reu_memory_busy),.load_valid(uci_load_valid),
        .load_first(load_first),.load_last(load_last),.load_abort(load_abort),
        .clear_error(clear_load_error),.load_data(load_data),.load_offset(load_offset),.load_total(load_total),
        .load_ready(uci_load_ready),.load_error(uci_load_error),
        .ram_write(uci_ram_write),.ram_address(uci_ram_address),.ram_data(uci_ram_data),
        .read_request(ENABLE_EXTENSIONS?uci_ram_request:32'd0),.read_done(uci_read_done),
        .peek_request(uci_peek_request),.peek_address(uci_peek_address),
        .peek_valid(peek_valid && uci_buffer_owned),.peek_data(peek_data),
        .buffer_owned(uci_buffer_owned),.buffer_write(dma_buffer_write),
        .buffer_address(dma_buffer_addr),.buffer_data(dma_buffer_wdata));
    multitini_c64_sid_mix sid_mix_i(
        .clk(core_clk),.reset(!core_reset_n),.ce_1m(sid_ce_1m),.sample_tick(ua_audio_tick),
        .map_enable(map_enabled),.chip_audio(sid_chip_audio),.chip_params(sid_params),
        .output_config(sid_output_config),.ua_audio_l(ua_audio_l),.ua_audio_r(ua_audio_r),
        .audio_l(sid_mixed_l),.audio_r(sid_mixed_r),.clip(sid_clip));
    always_ff @(posedge core_clk) begin
        if (reset || clear_load_error) reu_fault_latched <= 1'b0;
        else if (reu_fault || reu_cache_fault) reu_fault_latched <= 1'b1;
    end
    multitini_c64_reu reu_i (
        .clk(core_clk), .reset(reset || !core_reset_n), .enable(reu_active),
        .io_valid(cpu_bus_valid && reu_io_select), .io_addr(cpu_bus_addr[4:0]),
        .io_write(cpu_bus_write), .io_wdata(cpu_bus_wdata), .io_rdata(reu_io_rdata),
        .ff00_write(cpu_bus_valid && cpu_bus_write && cpu_bus_addr == 16'hff00),
        .dma_req(reu_dma_req), .dma_valid(reu_dma_valid), .dma_addr(reu_dma_addr),
        .dma_idle(reu_dma_idle), .dma_peek(reu_dma_peek), .dma_last_write(reu_dma_last_write),
        .dma_wdata(reu_dma_wdata), .dma_write(reu_dma_write), .dma_ack(reu_dma_ack),
        .dma_rdata(reu_dma_rdata), .irq(reu_irq), .busy(reu_busy), .fault(reu_fault),
        .memory_addr(reu_request_addr), .memory_write(reu_request_write),
        .memory_wdata(reu_request_wdata), .memory_wstrb(reu_request_wstrb),
        .memory_valid(reu_request_valid), .memory_ready(reu_request_ready),
        .memory_hint_addr(reu_hint_addr), .memory_hint_read(reu_hint_read),
        .memory_rdata(reu_response_rdata), .memory_rvalid(reu_response_valid),
        .memory_fault(reu_cache_fault), .memory_waiting(reu_memory_waiting)
    );
    // Guest reset/disable stops speculation, but accepted writes survive and
    // drain before the shell reports DDR quiescence for PCAP or storage handoff.
    multitini_c64_reu_cache reu_cache_i (
        .clk(core_clk), .reset(reset), .enable(reu_active && core_reset_n), .flush(!reu_busy),
        .hint_addr(reu_hint_addr), .hint_read(reu_hint_read),
        .request_addr(reu_request_addr), .request_write(reu_request_write),
        .request_wdata(reu_request_wdata), .request_wstrb(reu_request_wstrb),
        .request_valid(reu_request_valid), .request_ready(reu_request_ready),
        .response_rdata(reu_response_rdata), .response_valid(reu_response_valid),
        .memory_addr(reu_memory_addr), .memory_write(reu_memory_write),
        .memory_wdata(reu_memory_wdata), .memory_wstrb(reu_memory_wstrb),
        .memory_burst(reu_memory_burst), .memory_valid(reu_memory_valid),
        .memory_ready(reu_memory_ready), .memory_rdata(reu_memory_rdata),
        .memory_rvalid(reu_memory_rvalid), .memory_fault(reu_memory_fault),
        .busy(reu_cache_busy), .fault(reu_cache_fault),
        .invalidate(cache_invalidate), .invalidate_done(reu_invalidate_done),
        .pending_addr(cache_pending_addr), .pending_valid(cache_pending_valid),
        .inflight_write_addr(cache_inflight_write_addr), .inflight_write_valid(cache_inflight_write_valid),
        .write_done(cache_write_done), .write_done_addr(cache_write_done_addr),
        .write_snoop_valid(cache_write_snoop_valid), .write_snoop_addr(cache_write_snoop_addr)
    );
    multitini_c64_host host_i (
        .clk(core_clk), .reset(reset), .peek_word(peek_word), .reu_word(reu_host_word),
        .debug_enable(debug_enable && !uci_buffer_owned), .paused(core_paused), .loader_write(prg_ram_wr || uci_ram_write),
        .peek_request(peek_request), .peek_address(peek_address),
        .peek_valid(peek_valid && !uci_buffer_owned), .peek_data(peek_data), .peek_status(peek_status),
        .invalidate(cache_invalidate), .invalidate_done(cache_invalidate_done),
        .reu_busy(reu_memory_busy), .ua_held(ua_held), .reu_status(reu_host_transport_status)
    );
    multitini_c64_ua #(.CORE_CLOCK_HZ(CORE_CLOCK_HZ)) ua_i (
        .clk(core_clk), .hard_reset(reset), .guest_reset(!core_reset_n),
        .enable(ua_active), .paused(core_paused), .hold(reu_host_word[13]),
        .invalidate(cache_invalidate),.invalidate_done(ua_invalidate_done),
        .reg_write(cpu_bus_valid && cpu_bus_write && ua_io_select),
        .reg_addr(cpu_bus_addr[7:0]), .reg_wdata(cpu_bus_wdata), .reg_rdata(ua_io_rdata),
        .diagnostics_armed(cpu_config[19]), .audio_tick(ua_audio_tick), .board_clip(board_clip),
        .cache_pending_addr(cache_pending_addr), .cache_pending_valid(cache_pending_valid),
        .cache_inflight_write_addr(cache_inflight_write_addr), .cache_inflight_write_valid(cache_inflight_write_valid),
        .cache_write_done(cache_write_done), .cache_write_done_addr(cache_write_done_addr),
        .cache_write_snoop_valid(cache_write_snoop_valid), .cache_write_snoop_addr(cache_write_snoop_addr),
        .reu_memory_busy(reu_memory_busy), .irq(ua_irq), .held(ua_held), .status(ua_status),
        .fetch_count(ua_fetches), .audio_l(ua_audio_l), .audio_r(ua_audio_r),
        .memory_addr(ua_memory_addr), .memory_valid(ua_memory_valid), .memory_busy(ua_memory_busy),
        .memory_ready(ua_memory_ready), .memory_rdata(ua_memory_rdata),
        .memory_rvalid(ua_memory_rvalid), .memory_fault(ua_memory_fault)
    );
    assign reu_misses = cpu_config[19] ? {16'd0,reu_miss_count} : 32'd0;
    always @(posedge core_clk) begin
        cache_invalidate_done<=0;
        if(reset)begin reu_invalidated<=0;ua_invalidated<=0;invalidate_pending<=0;end
        else begin
            if(cache_invalidate)begin
                reu_invalidated<=0;ua_invalidated<=0;invalidate_pending<=1;
            end else if(invalidate_pending)begin
                if(reu_invalidate_done)reu_invalidated<=1;
                if(ua_invalidate_done)ua_invalidated<=1;
                if((reu_invalidated || reu_invalidate_done) && (ua_invalidated || ua_invalidate_done))begin
                    cache_invalidate_done<=1;invalidate_pending<=0;
                end
            end
        end
    end
    always_ff @(posedge core_clk) begin
        diagnostics_was_armed <= cpu_config[19];
        if (reset || !cpu_config[19] || !diagnostics_was_armed) reu_miss_count <= 0;
        else if (reu_sample_slot && reu_dma_req && !reu_dma_valid && reu_memory_waiting &&
                 reu_miss_count != 16'hFFFF) reu_miss_count <= reu_miss_count + 16'd1;
    end
    assign memory_addr = cart_memory_addr;
    assign memory_write = cart_memory_write;
    assign memory_wdata = cart_memory_wdata;
    assign memory_wstrb = cart_memory_wstrb;
    assign memory_valid = cart_memory_valid;
    assign cart_memory_ready = memory_ready;
    assign cart_memory_rvalid = memory_rvalid;
    assign reu_memory_busy = reu_busy || reu_cache_busy;

    cartridge cartridge_i (
        .clk32(core_clk), .reset_n(core_reset_n),
        .cart_loading(cart_loading),
        .cart_id(cart_loaded ? loader_cart_id : 8'hff),
        .cart_exrom(cart_exrom_header), .cart_game(cart_game_header),
        .cart_bank_hi(cart_bank_hi), .cart_bank_16k(cart_bank_16k),
        .cart_bank_num(cart_bank_num), .cart_bank_addr(cart_bank_addr),
        .cart_bank_wr(cart_bank_wr), .cart_boot(!ef_boot_disable),
        .exrom(cart_exrom), .game(cart_game), .romL(cart_rom_l),
        .romH(cart_rom_h), .UMAXromH(cart_umax_rom_h),
        .IOE(cart_ioe && !uci_io_select),
        .IOF(cart_iof && !uci_io_select && !reu_io_select && !ua_io_select),
        .mem_write(ram_we),
        .mem_ce(ram_ce), .mem_ce_out(cart_mem_ce),
        .mem_write_out(cart_mem_we), .mem_in(cart_mem_in),
        .mem_out(cart_mem_out), .mem_addr(cart_mem_addr),
        .IO_rom(cart_io_rom), .IO_rd(cart_io_read),
        .IO_data(cart_io_data), .addr_in(ram_addr), .data_in(ram_dout),
        .data_out(cart_data_out), .freeze_key(1'b0),
        .mod_key(1'b0), .nmi(cart_nmi), .nmi_ack(cart_nmi_ack), .ef_bank(ef_bank),
        .ef_led(ef_led)
    );

    fpga64_sid_iec #(.EXTERNAL_CPU(1), .FAST_IO(1), .FIO_DEPTH(FIO_DEPTH),.SID_COUNT(SID_COUNT)) core_i (
        .ext_cpu_addr(ext_cpu_addr), .ext_cpu_do(ext_cpu_do), .ext_cpu_we(ext_cpu_we),
        .ext_cpu_io(ext_cpu_io), .ext_cpu_ioonly(ext_cpu_ioonly), .ext_nmi_ack(ext_nmi_ack),
        .ext_reset(ext_reset), .ext_cpu_enable(ext_cpu_enable), .ext_cpu_di(ext_cpu_di),
        .ext_irq_n(ext_irq_n), .ext_nmi_n(ext_nmi_n), .ext_rdy(ext_rdy), .ext_port_tick(ext_port_tick),
        .ext_phase(ext_phase), .ext_frame_run(ext_frame_run), .ext_cpu_bus_valid(ext_cpu_bus_valid),
        .ext_cs_vic(ext_cs_vic), .ext_last_vic_di(ext_last_vic_di),
        .ext_cpu_ioown(ext_cpu_ioown), .ext_dma_hold(ext_dma_hold),
        .ext_color_addr(ext_color_addr), .ext_color_we(ext_color_we),
        .ext_color_do(ext_color_do), .ext_color_di(ext_color_di),
        .fio_entries(fio_entries), .fio_wp(fio_wp), .fio_done(fio_done),
        .fio_rd_addr(fio_rd_addr), .fio_rd_sid(fio_rd_sid), .fio_rd_data(fio_rd_data),
        .fio_vic_busy(fio_vic_busy), .fio_u64_wr(fio_u64_wr), .fio_u64_a(fio_u64_a), .fio_u64_d(fio_u64_d),
        .clk32(core_clk), .reset_n(core_reset_n),
        .bios({1'b0, rom_bank}),
        // Menu visibility and PRG installation use FPGA64's boundary-safe
        // whole-core pause. The acknowledged pause also stops the drive.
        // Cartridge PSRAM misses instead stretch the active VIC/CPU bus phase
        // until the requested cache line is present.
        .pause(prg_install_pause || pause_request || extension_pause), .memory_wait(cart_stall),
        .pause_out(core_paused),
        .ps2_key(ps2_key), .kbd_reset(!core_reset_n), .shift_mod(2'b11),
        .ramAddr(ram_addr), .ramDin(core_ram_din), .ramDout(ram_dout),
        .ramCE(ram_ce), .ramWE(ram_we),
        .io_cycle(), .ext_cycle(), .refresh(),
        // All acceleration belongs to the external island. Native timing
        // never uses the upstream Smart/C128 extra-cycle scheduler.
        .cia_mode(1'b0), .turbo_mode(2'b00),
        .turbo_speed(2'b00),
        .local_turbo_allowed(1'b0),
        .vic_variant(2'b00), .ntscMode(NTSC_MODE),
        .hsync(raw_hsync), .vsync(raw_vsync), .palette(3'b000),
        .r(raw_r), .g(raw_g), .b(raw_b),
        .game(cart_game), .exrom(cart_exrom), .io_rom(cart_io_rom),
        .io_ext(cart_io_read || reu_io_select || ua_io_select || uci_io_select || sid_io_select),
        .io_data(uci_io_select?uci_rdata:ua_io_select?ua_io_rdata:reu_io_select?reu_io_rdata:
                 sid_io_select?sid_io_data:cart_io_data), .irq_n(1'b1),
        .nmi_n(!cart_nmi), .nmi_ack(cart_nmi_ack),
        .romL(cart_rom_l), .romH(cart_rom_h),
        .UMAXromH(cart_umax_rom_h), .IOE(cart_ioe), .IOF(cart_iof),
        .freeze_key(), .mod_key(),
        .tape_play(), .tape_rew(),
        .tape_stop(), .tape_ff(), .tape_reset_counter(),
        .dma_req(reu_dma_req), .dma_valid(reu_dma_valid), .dma_ack(reu_dma_ack),
        .dma_ready_slot(reu_sample_slot),
        .dma_idle(reu_dma_idle), .dma_peek(reu_dma_peek), .dma_last_write(reu_dma_last_write),
        .cpu_bus_valid(cpu_bus_valid), .cpu_bus_addr(cpu_bus_addr),
        .cpu_bus_wdata(cpu_bus_wdata), .cpu_bus_write(cpu_bus_write),
        .dma_cycle(), .dma_addr(reu_dma_addr),
        .dma_dout(reu_dma_wdata), .dma_din(reu_dma_rdata),
        .dma_we(reu_dma_write), .irq_ext_n(!(reu_irq || ua_irq || uci_irq)),
        .joyA(joy_a), .joyB(joy_b),
        .pot1(8'hFF), .pot2(8'hFF), .pot3(8'hFF), .pot4(8'hFF),
        .audio_l(raw_audio_l), .audio_r(raw_audio_r),
        .sid_filter(2'b11), .sid_ver(SID_VERSION), .sid_mode(sid_mode),
        .sid_map_enable(map_enabled),.sid_slot_masks(sid_slot_masks),.sid_write_inhibit(sid_write_inhibit),
        .sid_owners(sid_owners),.sid_io_masks(sid_io_masks),.sid_io_select(sid_io_select),
        .sid_params(sid_params),.sid_audio(sid_chip_audio),.sid_ce_1m(sid_ce_1m),.sid_io_data(sid_io_data),
        .sid_cfg(4'b0000), .sid_fc_off_l(13'd0), .sid_fc_off_r(13'd0),
        .sid_ld_clk(core_clk), .sid_ld_addr(12'd0), .sid_ld_data(16'd0),
        .sid_ld_wr(1'b0), .sid_digifix(1'b0),
        // User port: the opt-in DolphinDOS-style parallel cable to the drive.
        // The drive strobe is both a FLAG2 edge and a level on PA2.
        .pb_i(drive_par_data_out), .pb_o(c64_pb_o), .pb_oe_o(c64_pb_oe),
        .pa2_i(drive_par_stb_out), .pa2_o(), .pc2_n_o(c64_pc2_n),
        .flag2_n_i(drive_par_stb_out), .sp2_i(1'b1), .sp2_o(),
        .sp1_i(1'b1), .sp1_o(), .cnt2_i(1'b1), .cnt2_o(),
        .cnt1_i(1'b1), .cnt1_o(),
        .iec_data_o(c64_iec_data), .iec_data_i(peripheral_iec_data),
        .iec_clk_o(c64_iec_clk), .iec_clk_i(peripheral_iec_clk),
        .iec_atn_o(c64_iec_atn),
        .c64rom_addr(rom_addr), .c64rom_data(rom_data), .c64rom_wr(rom_wr),
        .cass_motor(), .cass_write(), .cass_sense(1'b1), .cass_read(1'b1)
    );

    multitini_c64_cpu_turbo_guard #(.CORE_CLOCK_HZ(CORE_CLOCK_HZ))
        cpu_turbo_guard_i (
            .clk(core_clk), .reset(reset),
            .turbo_request(guard_request),
            .holdoff_select(guard_holdoff), .static_hold_release(guard_static_release),
            .block_cause(guard_cause),
            .c64_iec_atn(c64_iec_atn), .c64_iec_data(c64_iec_data),
            .c64_iec_clk(c64_iec_clk), .drive_iec_data(peripheral_iec_data),
            .drive_iec_clk(peripheral_iec_clk),
            // Cable strobes count as drive traffic only while the cable is
            // connected; the drive side already idles high otherwise.
            .c64_par_stb(c64_pc2_n || !drive_parallel_enable),
            .drive_par_stb(drive_par_stb_out),
            .turbo_active(cpu_turbo_active)
        );

    multitini_c64_1541 #(.CORE_CLOCK_HZ(CORE_CLOCK_HZ)) drive_i (
        .clk(core_clk), .reset(reset), .soft_reset(drive_soft_reset),
        .power_off(ENABLE_EXTENSIONS && drive_power_off),
        .effective_iec_address(drive_status[4:0]),
        .pause_request(core_paused),
        .clear_error(clear_load_error),
        .drive_rom_write(drive_rom_wr),
        .drive_rom_address(drive_rom_addr),
        .drive_rom_write_data(drive_rom_data),
        .drive_rom_loaded(drive_rom_loaded),
        .c64_iec_atn(c64_iec_atn), .c64_iec_data(c64_iec_data && peripheral_iec_data),
        .c64_iec_clk(c64_iec_clk && peripheral_iec_clk), .drive_iec_data(drive_iec_data),
        .drive_iec_clk(drive_iec_clk),
        .parallel_enable(drive_parallel_enable),
        // A user-port line reads high unless the C64 drives it low as an
        // output; the CIA exports its output register and data direction.
        .par_data_in(c64_pb_o | ~c64_pb_oe), .par_stb_in(c64_pc2_n),
        .par_data_out(drive_par_data_out), .par_stb_out(drive_par_stb_out),
        .media_mount(media_mount), .media_eject(media_eject),
        .media_complete(media_complete), .media_slot(media_slot),
        .media_kind(media_kind), .media_read_only(media_read_only),
        .media_image_size(media_image_size),
        .media_generation(media_generation),
        .media_complete_request_id(media_complete_request_id),
        .media_complete_status(media_complete_status),
        .media_complete_block_count(media_complete_block_count),
        .media_complete_generation(media_complete_generation),
        .media_request_valid(media_request_valid),
        .media_request_write(media_request_write),
        .media_request_id(media_request_id),
        .media_request_lba(media_request_lba),
        .media_request_block_count(media_request_block_count),
        .media_request_generation(media_request_generation),
        .media_write_data(media_write_data),
        .media_write_data_valid(media_write_data_valid),
        .media_write_data_last(media_write_data_last),
        .media_write_data_ready(media_write_data_ready),
        .d64_load_data(load_data), .d64_load_valid(d64_load_valid),
        .d64_load_ready(d64_load_ready), .d64_load_first(load_first),
        .d64_load_last(load_last), .d64_load_offset(load_offset),
        .d64_load_total(load_total),
        .g64_load_data(load_data), .g64_load_valid(g64_load_valid),
        .g64_load_ready(g64_load_ready), .g64_load_first(load_first),
        .g64_load_last(load_last), .g64_load_offset(load_offset),
        .g64_load_total(load_total), .mounted(drive_mounted),
        .media_dirty(media_state_dirty),
        .media_eject_pending(media_state_eject_pending),
        .drive_led(drive_led), .drive_motor(drive_motor), .error(drive_media_error)
    );

    assign media_state_mounted = drive_mounted;

    // The VIC consumes ext_frame_run on the rising edge. Record that completed
    // native step for video_sync's following falling edge; the core's wait
    // register can change on the same rising edge that advances the VIC.
    always_ff @(posedge core_clk) begin
        if (!core_reset_n) video_advance_q <= 1'b0;
        else video_advance_q <= ext_frame_run;
    end

    video_sync sync_i (
        .clk32(core_clk), .pause(!core_reset_n || core_paused),
        .advance(video_advance_q),
        .hsync(raw_hsync), .vsync(raw_vsync), .ntsc(NTSC_MODE),
        .wide(1'b0), .hsync_out(sync_hsync), .vsync_out(sync_vsync),
        .hblank(hblank), .vblank(vblank), .pixel_tick(sync_pixel_tick)
    );

    // video_sync locks its divide-by-four pixel phase to the VIC hsync. Wait
    // one complete core-clock edge after that tick before registering the
    // entire video tuple, so RGB, blanking, and sync all describe one stable
    // source pixel when video_valid is asserted. A queued pixel drains once
    // even if a cartridge wait starts before its output edge.
    always_ff @(posedge core_clk) begin
        if (!core_reset_n) begin
            sync_pixel_tick_d <= 1'b0;
            video_r           <= 8'd0;
            video_g           <= 8'd0;
            video_b           <= 8'd0;
            video_de          <= 1'b0;
            video_hsync       <= 1'b0;
            video_vsync       <= 1'b0;
            video_valid       <= 1'b0;
        end else begin
            sync_pixel_tick_d <= sync_pixel_tick;
            video_valid       <= sync_pixel_tick_d;
            if (sync_pixel_tick_d) begin
                video_r     <= raw_r;
                video_g     <= raw_g;
                video_b     <= raw_b;
                video_de    <= !hblank && !vblank;
                video_hsync <= sync_hsync;
                video_vsync <= sync_vsync;
            end
        end
    end

    // Sample the signed SID outputs at 48 kHz without assuming an integer
    // relationship between the authentic PAL/NTSC core clock and audio rate.
    always_ff @(posedge core_clk) begin
        audio_valid <= 1'b0;
        if (!core_reset_n) begin
            audio_phase <= 0;
            audio_l <= 24'sd0;
            audio_r <= 24'sd0;
        end else if (audio_phase + AUDIO_SAMPLE_HZ >= CORE_CLOCK_HZ) begin
            audio_phase <= audio_phase + AUDIO_SAMPLE_HZ - CORE_CLOCK_HZ;
            // MiSTer consumes bits 17:2 as signed 16-bit PCM. Preserve that
            // full-scale convention at the common 24-bit boundary.
            audio_l <= map_enabled?sid_mixed_l:sat24(board_sum_l);
            audio_r <= map_enabled?sid_mixed_r:sat24(board_sum_r);
            audio_valid <= 1'b1;
        end else begin
            audio_phase <= audio_phase + AUDIO_SAMPLE_HZ;
        end
    end

    wire unused_drive_status = d64_load_ready ^ drive_mounted;
endmodule
