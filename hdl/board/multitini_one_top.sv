// SPDX-License-Identifier: GPL-3.0-only
`timescale 1ns / 1ps
`default_nettype wire

module multitini_one_top #(
    parameter logic [31:0] SHELL_BUILD_ID = 32'h00000000,
    parameter bit C64_NTSC_MODE = 1'b0,
    parameter logic [7:0] C64_TURBO_TIMING_REVISION = 8'd1,
    parameter bit GENESIS_PAL_MODE = 1'b0,
    parameter bit AMIGA_AGA_PAL = 1'b0,
    parameter bit AMIGA_AP68040 = 1'b0,
    parameter bit ATARI_320XE = 1'b0,
    parameter bit ATARI_VCOUNT_COMPAT = 1'b0,
    // 0 = C64, 1 = GBC, 2 = supervisor, 3 = Vectrex, 4 = Genesis, 5 = Apple IIgs, 6 = NES, 7 = Amiga ECS.
    parameter integer ACTIVE_MACHINE = 2,
    parameter bit ENABLE_GBC_PSRAM = 1'b0
) (
    inout  wire [53:0] MIO,
    inout  wire        PS_CLK,
    inout  wire        PS_PORB,
    inout  wire        PS_SRSTB,
    inout  wire        DDR_VRP,
    inout  wire        DDR_VRN,
    inout  wire [14:0] DDR_Addr,
    inout  wire [2:0]  DDR_BankAddr,
    inout  wire        DDR_CAS_n,
    inout  wire        DDR_Clk,
    inout  wire        DDR_Clk_n,
    inout  wire        DDR_CKE,
    inout  wire        DDR_CS_n,
    inout  wire [3:0]  DDR_DM,
    inout  wire [31:0] DDR_DQ,
    inout  wire [3:0]  DDR_DQS,
    inout  wire [3:0]  DDR_DQS_n,
    inout  wire        DDR_ODT,
    inout  wire        DDR_RAS_n,
    inout  wire        DDR_DRSTB,
    inout  wire        DDR_WEB,

    output logic       a2ctrl_irq_n,
    output logic       a2ctrl_nmi_n,
    output logic       a2ctrl_rdy_n,
    output logic       a2ctrl_dma_n,
    output logic       a2ctrl_inh_n,
    output logic       a2ctrl_reset_n,
    inout  wire        a2fpga_dma_n,
    inout  wire        a2fpga_rdy_n,
    inout  wire        a2fpga_inh_n,
    inout  wire        a2fpga_nmi_n,
    inout  wire        a2fpga_reset_n,
    inout  wire        a2fpga_irq_n,
    input  wire        a2fpga_oe_n,
    input  wire        a2fpga_oe_n_aux,
    output logic       a2fpga_dir_a,
    output logic       a2fpga_dir_d,
    inout  wire [15:0] a2fpga_a,
    inout  wire [7:0]  a2fpga_d,
    inout  wire        a2fpga_rdwr_n,
    input  logic       a2fpga_clk,
    input  logic       a2fpga_7m,
    input  logic       a2fpga_q3,
    input  logic       a2fpga_m2b0,
    input  logic       a2fpga_m2sel,
    input  logic       a2fpga_devsel_n,

    output logic [4:0] dvi_red,
    output logic [5:0] dvi_grn,
    output logic [4:0] dvi_blu,
    output logic       dvi_clk,
    output logic       dvi_de,
    output logic       dvi_hsync,
    output logic       dvi_vsync,
    inout  wire        dvi_scl,
    inout  wire        dvi_sda,
    input  logic       dvi_hpd,

    input  logic       audio_i2s_mclk,
    output logic       audio_i2s_lrck,
    output logic       audio_i2s_sdata,
    output logic       audio_i2s_bick,
    output logic       audio_spdif_out,

    inout  wire [3:0]  psram_a_io,
    inout  wire [3:0]  psram_b_io,
    output logic       psram_ce_n,
    output logic       psram_clk,

    input  logic       i2c0_rtc_int_n,
    input  logic       i2c0_rtc_clkout,
    input  logic       i2c0_temp_alert_n,

    inout  wire [7:0]  eth_d,
    output logic [1:0] eth_a,
    output logic       eth_rd_n,
    output logic       eth_wr_n,
    output logic       eth_cs_n,
    output logic       eth_rst_n,
    input  logic       eth_int_n,
    input  logic       usb_sys_fault_n
);
    import multitini_regs_pkg::*;

    logic control_clk;
    logic idelay_ref_clk;
    logic video_clk;
    logic c64_clk;
    logic c64_capture_clk;
    logic c64_cpu_clk;
    logic control_aresetn;
    logic idelay_aresetn;
    logic video_aresetn;
    logic c64_aresetn;
    logic shell_irq;
    logic [31:0] shell_control;
    logic [31:0] border_config;
    logic [31:0] vectrex_video_config;
    logic [31:0] c64_expansion_config;
    logic [31:0] c64_cpu_config, c64_cpu_status;
    logic [31:0] c64_ua_status, c64_ua_fetches, c64_reu_misses;
    logic [31:0] debug_control, debug_status, audio_capture_data;
    logic audio_capture_pop, capture_tick;
    logic signed [23:0] capture_l, capture_r;
    logic [31:0] c64_ram_peek_request, c64_ram_peek_status;
    logic [31:0] c64_reu_host_request, c64_reu_host_status;
    wire [1:0] c64_iec_control;
    wire [31:0] c64_iec_status,c64_iec_rx,c64_iec_tx;
    wire c64_iec_rx_pop,c64_iec_tx_push;
    wire effect_write, effect_commit, effect_busy, effect_active_valid, effect_rejected;
    wire [9:0] effect_address;
    wire [31:0] effect_data, effect_commit_sequence, effect_active_sequence;
    logic vectrex_overlay_loaded, vectrex_overlay_error;
    logic [1:0] vectrex_overlay_status_control;
    logic [12:0] frame_border_config;
    wire video_running_control;
    logic [11:0] viewport_x, viewport_y, viewport_width, viewport_height;
    logic border_pixel_opaque;
    logic [15:0] border_pixel_rgb565;

    logic [31:0] m_axi_araddr;
    logic [1:0]  m_axi_arburst;
    logic [3:0]  m_axi_arcache;
    logic [11:0] m_axi_arid;
    logic [3:0]  m_axi_arlen;
    logic [1:0]  m_axi_arlock;
    logic [2:0]  m_axi_arprot;
    logic [3:0]  m_axi_arqos;
    logic        m_axi_arready;
    logic [2:0]  m_axi_arsize;
    logic        m_axi_arvalid;
    logic [31:0] m_axi_awaddr;
    logic [1:0]  m_axi_awburst;
    logic [3:0]  m_axi_awcache;
    logic [11:0] m_axi_awid;
    logic [3:0]  m_axi_awlen;
    logic [1:0]  m_axi_awlock;
    logic [2:0]  m_axi_awprot;
    logic [3:0]  m_axi_awqos;
    logic        m_axi_awready;
    logic [2:0]  m_axi_awsize;
    logic        m_axi_awvalid;
    logic [11:0] m_axi_bid;
    logic        m_axi_bready;
    logic [1:0]  m_axi_bresp;
    logic        m_axi_bvalid;
    logic [31:0] m_axi_rdata;
    logic [11:0] m_axi_rid;
    logic        m_axi_rlast;
    logic        m_axi_rready;
    logic [1:0]  m_axi_rresp;
    logic        m_axi_rvalid;
    logic [31:0] m_axi_wdata;
    logic [11:0] m_axi_wid;
    logic        m_axi_wlast;
    logic        m_axi_wready;
    logic [3:0]  m_axi_wstrb;
    logic        m_axi_wvalid;

    wire [31:0] hp0_araddr,hp0_awaddr;
    wire [3:0] hp0_arlen,hp0_awlen;
    wire [2:0] hp0_arsize,hp0_awsize;
    wire [1:0] hp0_arburst,hp0_awburst,hp0_rresp,hp0_bresp;
    wire hp0_arvalid,hp0_arready,hp0_awvalid,hp0_awready;
    wire hp0_rvalid,hp0_rready,hp0_rlast,hp0_wvalid,hp0_wready,hp0_wlast,hp0_bvalid,hp0_bready;
    wire [63:0] hp0_rdata,hp0_wdata;
    wire [7:0] hp0_wstrb;
    wire [31:0] hp1_araddr,hp1_awaddr;
    wire [3:0] hp1_arlen,hp1_awlen;
    wire [2:0] hp1_arsize,hp1_awsize;
    wire [1:0] hp1_arburst,hp1_awburst,hp1_rresp,hp1_bresp;
    wire hp1_arvalid,hp1_arready,hp1_awvalid,hp1_awready;
    wire hp1_rvalid,hp1_rready,hp1_rlast,hp1_wvalid,hp1_wready,hp1_wlast,hp1_bvalid,hp1_bready;
    wire [63:0] hp1_rdata,hp1_wdata;
    wire [7:0] hp1_wstrb;
    wire [31:0] hp2_araddr,hp2_awaddr;
    wire [3:0] hp2_arlen,hp2_awlen;
    wire [2:0] hp2_arsize,hp2_awsize;
    wire [1:0] hp2_arburst,hp2_awburst,hp2_rresp,hp2_bresp;
    wire hp2_arvalid,hp2_arready,hp2_awvalid,hp2_awready;
    wire hp2_rvalid,hp2_rready,hp2_rlast,hp2_wvalid,hp2_wready,hp2_wlast,hp2_bvalid,hp2_bready;
    wire [63:0] hp2_rdata,hp2_wdata;
    wire [7:0] hp2_wstrb;
    wire [31:0] hp3_araddr,hp3_awaddr;
    wire [3:0] hp3_arlen,hp3_awlen;
    wire [2:0] hp3_arsize,hp3_awsize;
    wire [1:0] hp3_arburst,hp3_awburst,hp3_rresp,hp3_bresp;
    wire hp3_arvalid,hp3_arready,hp3_awvalid,hp3_awready;
    wire hp3_rvalid,hp3_rready,hp3_rlast,hp3_wvalid,hp3_wready,hp3_wlast,hp3_bvalid,hp3_bready;
    wire [63:0] hp3_rdata,hp3_wdata;
    wire [7:0] hp3_wstrb;
    wire framebuffer_use;
    wire [15:0] framebuffer_neighbor_rgb565,framebuffer_opposite_rgb565;
    wire [7:0] framebuffer_neighbor_weight;
    wire video_pixel_running;
    wire [15:0] framebuffer_rgb565;
    wire [31:0] framebuffer_rd_data;
    logic        reg_wr_en;
    logic [15:0] reg_wr_addr;
    logic [31:0] reg_wr_data;
    logic [3:0]  reg_wr_strb;
    logic        reg_rd_en;
    logic [15:0] reg_rd_addr;
    logic [31:0] reg_rd_data;
    wire reg_rd_early_en;
    wire [15:0] reg_rd_early_addr;
    wire uci_buffer_rd_select=ACTIVE_MACHINE==0 && reg_rd_addr>=16'hc000 && reg_rd_addr<16'hc800;
    wire uci_buffer_wr_select=ACTIVE_MACHINE==0 && reg_wr_addr>=16'hc000 && reg_wr_addr<16'hc800;
    wire [31:0] uci_buffer_data;
    wire amiga_host_rd_select=ACTIVE_MACHINE==7 && reg_rd_addr==16'hd000;
    wire amiga_host_wr_select=ACTIVE_MACHINE==7 && reg_wr_addr==16'hd000;
    wire [31:0] amiga_host_status;
    wire amiga_features_rd_select=ACTIVE_MACHINE==7 && reg_rd_addr==16'hd004;
    localparam [31:0] AMIGA_FEATURES={28'd0,{2{AMIGA_AGA_PAL && AMIGA_AP68040}},1'b1,1'b0};
    wire amiga_block_rd_select=ACTIVE_MACHINE==7 && reg_rd_addr>=16'hd100 && reg_rd_addr<16'hd400;
    wire amiga_block_wr_select=ACTIVE_MACHINE==7 && reg_wr_addr>=16'hd100 && reg_wr_addr<16'hd400;
    wire [31:0] amiga_block_rdata;
    localparam integer NATIVE_FRAME_WIDTH=ACTIVE_MACHINE==1 ? 160 : ACTIVE_MACHINE==3 ? 540 : ACTIVE_MACHINE==4 ? 320 : ACTIVE_MACHINE==7 ? 640 : ACTIVE_MACHINE==5 ? 832 : ACTIVE_MACHINE==6 ? 256 : ACTIVE_MACHINE==8 ? 344 : ACTIVE_MACHINE==9 ? 384 : C64_NTSC_MODE ? 404 : 382;
    localparam integer NATIVE_FRAME_HEIGHT=ACTIVE_MACHINE==1 ? 144 : ACTIVE_MACHINE==3 ? 720 : ACTIVE_MACHINE==4 ? 240 : ACTIVE_MACHINE==7 ? 512 : ACTIVE_MACHINE==5 ? 496 : ACTIVE_MACHINE==6 ? 240 : ACTIVE_MACHINE==8 ? 280 : ACTIVE_MACHINE==9 ? 240 : C64_NTSC_MODE ? 250 : 270;
    localparam bit NATIVE_SOURCE_DDR=ACTIVE_MACHINE>=4 && ACTIVE_MACHINE<=9;
    wire [1:0] amiga_capture_mode;
    wire amiga_switch_source,amiga_switch_control,amiga_switch_pixel,amiga_quiet_source;
    reg [1:0] amiga_profile_source=0,amiga_profile_control=0,amiga_profile_pixel=0;
    wire [1:0] amiga_profile_control_payload,amiga_profile_pixel_payload;
    wire amiga_profile_control_valid,amiga_profile_pixel_valid;
    wire effective_display_pause=display_pause || amiga_switch_control;
    // Geometry snapshots update during this pixel-only hold. Keep mailbox
    // resets and the HDMI raster alive so accepted AXI traffic can drain.
    wire amiga_video_resetn=video_aresetn && !amiga_switch_pixel;
    // The host BRAM port is shared by reads and byte-strobed writes. Stall a
    // new AXI read address while an already accepted buffer write uses it.
    wire axi_arready;
    // Both dual-clock host RAMs share their control read/write address port.
    // Do not accept an AR prime on the edge that commits an aperture write.
    wire uci_read_port_free=!(reg_wr_en && (uci_buffer_wr_select ||
        (amiga_block_wr_select && reg_wr_addr>=16'hd200)));
    assign m_axi_arready=axi_arready && uci_read_port_free;
    wire slot1_clk,slot1_reset,slot1_valid,slot1_ready,slot1_reply_valid,printer_valid;
    wire [21:0] slot1_request;
    wire [7:0] slot1_reply,printer_byte;
    wire [31:0] net_status,net_access_word,c64_uci_status,c64_uci_status2;
    wire net_run,net_access_valid,net_access_error,c64_uci_op_ready,c64_uci_op_valid;
    wire [31:0] c64_uci_op,c64_uci_ram_request,c64_sid_data,c64_sid_status;
    wire [10:0] c64_uci_control;
    wire c64_palette_ready,c64_palette_valid;
    wire [28:0] c64_palette_data;
    wire [31:0] c64_peripheral_control;
    wire [31:0] c64_cart_erase_request,c64_cart_erase_status;
    wire [31:0] c64_drive_status;
    wire [31:0] c64_ef_journal;
    wire c64_ef_journal_pop;
    wire [5:0] c64_sid_index;
    wire [7:0] c64_sid_sequence;
    wire c64_sid_write,c64_sid_commit;
    wire framebuffer_wr_select=reg_wr_addr>=16'h0180 && reg_wr_addr<(ACTIVE_MACHINE==5 ? 16'h01cc : 16'h01c8);
    wire framebuffer_rd_select=reg_rd_addr>=16'h0180 && reg_rd_addr<(ACTIVE_MACHINE==5 ? 16'h01cc : 16'h01c8);
    logic [31:0] control_rd_data;
    logic        control_wr_en;
    logic        control_rd_en;
    logic        ui_vram_wr_en;
    logic        ui_submit;
    logic        ui_submit_ready;
    logic        ui_commit_visible;
    logic        ui_commit_bank;
    logic        ui_commit_dense;
    logic        ui_active_visible_control;
    logic        ui_active_bank_control;
    logic        ui_active_dense_control;
    logic        ui_menu_pause_requested;
    logic        ui_audio_mute;
    logic        ui_pixel_opaque;
    logic [15:0] ui_pixel_rgb565;
    logic        video_enable;
    logic [11:0] video_scan_x;
    logic [11:0] video_scan_y;
    logic        video_vblank_start;
    logic        machine_video_active;
    logic [15:0] machine_video_rgb565;

    logic        c64_core_reset_request;
    logic        core_menu_pause;
    logic        c64_cpu_turbo_enable;
    logic        c64_drive_parallel_enable;
    logic [31:0] c64_core_id;
    logic        c64_ready;
    logic        c64_ready_launch;
    logic        c64_ready_control;
    logic        c64_load_error;
    logic        c64_load_error_launch;
    logic        c64_load_error_control;
    logic [2:0]  c64_rom_loaded;

    logic        load_submit;
    logic        load_submit_ready;
    logic [7:0]  load_kind;
    logic [7:0]  load_data;
    logic [31:0] load_offset;
    logic [31:0] load_total;
    logic        load_first;
    logic        load_last;
    logic        load_epoch;
    logic        load_abort;
    logic        load_abort_epoch;
    logic [7:0]  load_abort_kind;
    logic        load_error_clear;
    logic        c64_load_abort;
    logic        c64_load_abort_epoch;
    logic [7:0]  c64_load_abort_kind;
    logic        load_abort_submit_ready;
    logic        load_abort_pending;
    logic        load_abort_pending_epoch;
    logic [7:0]  load_abort_pending_kind;
    logic [8:0]  load_abort_mailbox_source;
    logic [8:0]  load_abort_mailbox_destination;
    logic        c64_load_error_clear;
    logic [82:0] load_mailbox_source;
    logic [82:0] load_mailbox_destination;
    logic        c64_load_valid;
    logic        c64_load_ready;
    logic [7:0]  c64_load_kind;
    logic [7:0]  c64_load_data;
    logic [31:0] c64_load_offset;
    logic [31:0] c64_load_total;
    logic        c64_load_first;
    logic        c64_load_last;
    logic        c64_load_epoch;

    logic        input_submit;
    logic        input_submit_ready;
    logic [15:0] input_code;
    logic [15:0] input_value;
    logic [31:0] input_mailbox_source;
    logic [31:0] input_mailbox_destination;
    logic        c64_input_valid;
    logic        c64_input_ready;
    logic        c64_input_mailbox_ready;
    logic [15:0] c64_input_code;
    logic [15:0] c64_input_value;

    logic        c64_media_request_valid;
    logic        c64_media_request_write;
    logic [31:0] c64_media_request_id;
    logic [31:0] c64_media_request_lba;
    logic [15:0] c64_media_request_block_count;
    logic [31:0] c64_media_request_generation;
    logic [7:0]  c64_media_write_data;
    logic        c64_media_write_data_valid;
    logic        c64_media_write_data_last;
    logic        c64_media_write_data_ready;
    logic        c64_media_state_mounted;
    logic        c64_media_state_dirty;
    logic        c64_media_state_eject_pending;
    logic        media_request_valid_control;
    logic        media_request_write_control;
    logic [31:0] media_request_id_control;
    logic [31:0] media_request_lba_control;
    logic [15:0] media_request_block_count_control;
    logic [31:0] media_request_generation_control;
    logic        media_mount;
    logic        media_eject;
    logic        media_complete;
    logic [7:0]  media_slot;
    logic [7:0]  media_kind;
    logic        media_read_only;
    logic [31:0] media_image_size;
    logic [31:0] media_generation;
    logic [31:0] media_complete_request_id;
    logic [31:0] media_complete_status;
    logic [15:0] media_complete_block_count;
    logic [31:0] media_complete_generation;
    logic        c64_media_mount;
    logic        c64_media_eject;
    logic        c64_media_complete;
    logic [7:0]  c64_media_slot;
    logic [7:0]  c64_media_kind;
    logic        c64_media_read_only;
    logic [31:0] c64_media_image_size;
    logic [31:0] c64_media_generation;
    logic [31:0] c64_media_complete_request_id;
    logic [31:0] c64_media_complete_status;
    logic [15:0] c64_media_complete_block_count;
    logic [31:0] c64_media_complete_generation;
    logic        media_submit_ready;
    logic [1:0]  media_command_operation;
    logic [194:0] media_command_mailbox_source;
    logic [194:0] media_command_mailbox_destination;
    logic        media_command_submit;
    logic        c64_media_command_valid;
    logic [1:0]  c64_media_command_operation;
    logic [112:0] media_request_mailbox_source;
    logic [112:0] media_request_mailbox_destination;
    logic        media_request_mailbox_src_valid;
    logic        media_request_mailbox_src_ready;
    logic        media_request_mailbox_dst_valid;
    logic        media_request_mailbox_dst_ready;
    logic        c64_media_request_sent;
    logic [31:0] c64_media_request_sent_id;
    logic [31:0] c64_media_request_sent_generation;
    logic [8:0]  media_data_mailbox_destination;
    logic        media_data_valid_control;
    logic [7:0]  media_data_control;
    logic        media_data_last_control;
    logic        media_data_pop;
    logic [2:0]  media_state_mailbox_source;
    logic [2:0]  media_state_mailbox_destination;
    logic [2:0]  c64_media_state_sent;
    logic        media_state_mailbox_src_valid;
    logic        media_state_mailbox_src_ready;
    logic        media_state_mailbox_dst_valid;
    logic        media_state_mounted_control;
    logic        media_state_dirty_control;
    logic        media_state_eject_pending_control;

    (* KEEP = "yes" *) logic [7:0] c64_video_r;
    (* KEEP = "yes" *) logic [7:0] c64_video_g;
    (* KEEP = "yes" *) logic [7:0] c64_video_b;
    (* KEEP = "yes" *) logic       c64_video_de;
    (* KEEP = "yes" *) logic       c64_video_hsync;
    (* KEEP = "yes" *) logic       c64_video_vsync;
    (* KEEP = "yes" *) logic       c64_video_valid;
    (* KEEP = "yes" *) logic signed [23:0] c64_audio_l;
    (* KEEP = "yes" *) logic signed [23:0] c64_audio_r;
    (* KEEP = "yes" *) logic               c64_audio_valid;

    logic [31:0] gbc_cart_size;
    logic        gbc_cart_loaded;
    logic [23:0] c64_memory_addr;
    logic        c64_memory_write;
    logic [63:0] c64_memory_wdata;
    logic [7:0]  c64_memory_wstrb;
    logic        c64_memory_valid;
    logic        c64_memory_ready;
    logic [63:0] c64_memory_rdata;
    logic        c64_memory_rvalid;
    logic        c64_memory_fault;
    logic        c64_prg_loaded;
    logic        c64_cart_loaded;
    logic [7:0]  c64_cart_hardware_type;
    logic        c64_prg_run_busy;
    logic [23:0] gbc_memory_addr;
    logic        gbc_memory_write;
    logic [63:0] gbc_memory_wdata;
    logic [7:0]  gbc_memory_wstrb;
    logic        gbc_memory_valid;
    logic        gbc_memory_ready;
    logic [63:0] gbc_memory_rdata;
    logic        gbc_memory_rvalid;
    logic        gbc_memory_fault;

    wire video_control_resetn;
    wire video_clock_aresetn, pixel_clock_locked, pixel_clock_resetn;
    wire [10:0] pixel_clock_awaddr;
    wire [31:0] pixel_clock_wdata;
    wire [1:0] pixel_clock_bresp;
    wire pixel_clock_awvalid,pixel_clock_awready,pixel_clock_wvalid,pixel_clock_wready;
    wire pixel_clock_bvalid,pixel_clock_bready;

    zynq_ps_bd_wrapper zynq_ps_i (
        .DDR_addr(DDR_Addr), .DDR_ba(DDR_BankAddr),
        .DDR_cas_n(DDR_CAS_n), .DDR_ck_n(DDR_Clk_n), .DDR_ck_p(DDR_Clk),
        .DDR_cke(DDR_CKE), .DDR_cs_n(DDR_CS_n), .DDR_dm(DDR_DM),
        .DDR_dq(DDR_DQ), .DDR_dqs_n(DDR_DQS_n), .DDR_dqs_p(DDR_DQS),
        .DDR_odt(DDR_ODT), .DDR_ras_n(DDR_RAS_n),
        .DDR_reset_n(DDR_DRSTB), .DDR_we_n(DDR_WEB),
        .FIXED_IO_ddr_vrn(DDR_VRN), .FIXED_IO_ddr_vrp(DDR_VRP),
        .FIXED_IO_mio(MIO), .FIXED_IO_ps_clk(PS_CLK),
        .FIXED_IO_ps_porb(PS_PORB), .FIXED_IO_ps_srstb(PS_SRSTB),

        .S_AXI_HP0_0_araddr(hp0_araddr),
        .S_AXI_HP0_0_arlen(hp0_arlen),
        .S_AXI_HP0_0_arsize(hp0_arsize),
        .S_AXI_HP0_0_arburst(hp0_arburst),
        .S_AXI_HP0_0_arvalid(hp0_arvalid),
        .S_AXI_HP0_0_arready(hp0_arready),
        .S_AXI_HP0_0_awaddr(hp0_awaddr),
        .S_AXI_HP0_0_awlen(hp0_awlen),
        .S_AXI_HP0_0_awsize(hp0_awsize),
        .S_AXI_HP0_0_awburst(hp0_awburst),
        .S_AXI_HP0_0_awvalid(hp0_awvalid),
        .S_AXI_HP0_0_awready(hp0_awready),
        .S_AXI_HP0_0_rdata(hp0_rdata),
        .S_AXI_HP0_0_rresp(hp0_rresp),
        .S_AXI_HP0_0_rlast(hp0_rlast),
        .S_AXI_HP0_0_rvalid(hp0_rvalid),
        .S_AXI_HP0_0_rready(hp0_rready),
        .S_AXI_HP0_0_wdata(hp0_wdata),
        .S_AXI_HP0_0_wstrb(hp0_wstrb),
        .S_AXI_HP0_0_wlast(hp0_wlast),
        .S_AXI_HP0_0_wvalid(hp0_wvalid),
        .S_AXI_HP0_0_wready(hp0_wready),
        .S_AXI_HP0_0_bresp(hp0_bresp),
        .S_AXI_HP0_0_bvalid(hp0_bvalid),
        .S_AXI_HP0_0_bready(hp0_bready),
        .S_AXI_HP0_0_arid(6'd0),.S_AXI_HP0_0_awid(6'd0),.S_AXI_HP0_0_wid(6'd0),
        .S_AXI_HP0_0_arcache(4'd0),.S_AXI_HP0_0_awcache(4'd0),
        .S_AXI_HP0_0_arlock(2'd0),.S_AXI_HP0_0_awlock(2'd0),
        .S_AXI_HP0_0_arprot(3'd0),.S_AXI_HP0_0_awprot(3'd0),
        .S_AXI_HP0_0_arqos(4'd0),.S_AXI_HP0_0_awqos(4'd0),
        .S_AXI_HP0_0_rid(),.S_AXI_HP0_0_bid(),
        .S_AXI_HP1_0_araddr(hp1_araddr),
        .S_AXI_HP1_0_arlen(hp1_arlen),
        .S_AXI_HP1_0_arsize(hp1_arsize),
        .S_AXI_HP1_0_arburst(hp1_arburst),
        .S_AXI_HP1_0_arvalid(hp1_arvalid),
        .S_AXI_HP1_0_arready(hp1_arready),
        .S_AXI_HP1_0_awaddr(hp1_awaddr),
        .S_AXI_HP1_0_awlen(hp1_awlen),
        .S_AXI_HP1_0_awsize(hp1_awsize),
        .S_AXI_HP1_0_awburst(hp1_awburst),
        .S_AXI_HP1_0_awvalid(hp1_awvalid),
        .S_AXI_HP1_0_awready(hp1_awready),
        .S_AXI_HP1_0_rdata(hp1_rdata),
        .S_AXI_HP1_0_rresp(hp1_rresp),
        .S_AXI_HP1_0_rlast(hp1_rlast),
        .S_AXI_HP1_0_rvalid(hp1_rvalid),
        .S_AXI_HP1_0_rready(hp1_rready),
        .S_AXI_HP1_0_wdata(hp1_wdata),
        .S_AXI_HP1_0_wstrb(hp1_wstrb),
        .S_AXI_HP1_0_wlast(hp1_wlast),
        .S_AXI_HP1_0_wvalid(hp1_wvalid),
        .S_AXI_HP1_0_wready(hp1_wready),
        .S_AXI_HP1_0_bresp(hp1_bresp),
        .S_AXI_HP1_0_bvalid(hp1_bvalid),
        .S_AXI_HP1_0_bready(hp1_bready),
        .S_AXI_HP1_0_arid(6'd0),.S_AXI_HP1_0_awid(6'd0),.S_AXI_HP1_0_wid(6'd0),
        .S_AXI_HP1_0_arcache(4'd0),.S_AXI_HP1_0_awcache(4'd0),
        .S_AXI_HP1_0_arlock(2'd0),.S_AXI_HP1_0_awlock(2'd0),
        .S_AXI_HP1_0_arprot(3'd0),.S_AXI_HP1_0_awprot(3'd0),
        .S_AXI_HP1_0_arqos(4'd0),.S_AXI_HP1_0_awqos(4'd0),
        .S_AXI_HP1_0_rid(),.S_AXI_HP1_0_bid(),
        .S_AXI_HP2_0_araddr(hp2_araddr),
        .S_AXI_HP2_0_arlen(hp2_arlen),
        .S_AXI_HP2_0_arsize(hp2_arsize),
        .S_AXI_HP2_0_arburst(hp2_arburst),
        .S_AXI_HP2_0_arvalid(hp2_arvalid),
        .S_AXI_HP2_0_arready(hp2_arready),
        .S_AXI_HP2_0_awaddr(hp2_awaddr),
        .S_AXI_HP2_0_awlen(hp2_awlen),
        .S_AXI_HP2_0_awsize(hp2_awsize),
        .S_AXI_HP2_0_awburst(hp2_awburst),
        .S_AXI_HP2_0_awvalid(hp2_awvalid),
        .S_AXI_HP2_0_awready(hp2_awready),
        .S_AXI_HP2_0_rdata(hp2_rdata),
        .S_AXI_HP2_0_rresp(hp2_rresp),
        .S_AXI_HP2_0_rlast(hp2_rlast),
        .S_AXI_HP2_0_rvalid(hp2_rvalid),
        .S_AXI_HP2_0_rready(hp2_rready),
        .S_AXI_HP2_0_wdata(hp2_wdata),
        .S_AXI_HP2_0_wstrb(hp2_wstrb),
        .S_AXI_HP2_0_wlast(hp2_wlast),
        .S_AXI_HP2_0_wvalid(hp2_wvalid),
        .S_AXI_HP2_0_wready(hp2_wready),
        .S_AXI_HP2_0_bresp(hp2_bresp),
        .S_AXI_HP2_0_bvalid(hp2_bvalid),
        .S_AXI_HP2_0_bready(hp2_bready),
        .S_AXI_HP2_0_arid(6'd0),.S_AXI_HP2_0_awid(6'd0),.S_AXI_HP2_0_wid(6'd0),
        .S_AXI_HP2_0_arcache(4'd0),.S_AXI_HP2_0_awcache(4'd0),
        .S_AXI_HP2_0_arlock(2'd0),.S_AXI_HP2_0_awlock(2'd0),
        .S_AXI_HP2_0_arprot(3'd0),.S_AXI_HP2_0_awprot(3'd0),
        .S_AXI_HP2_0_arqos(4'd0),.S_AXI_HP2_0_awqos(4'd0),
        .S_AXI_HP2_0_rid(),.S_AXI_HP2_0_bid(),
        .S_AXI_HP3_0_araddr(hp3_araddr),
        .S_AXI_HP3_0_arlen(hp3_arlen),
        .S_AXI_HP3_0_arsize(hp3_arsize),
        .S_AXI_HP3_0_arburst(hp3_arburst),
        .S_AXI_HP3_0_arvalid(hp3_arvalid),
        .S_AXI_HP3_0_arready(hp3_arready),
        .S_AXI_HP3_0_awaddr(hp3_awaddr),
        .S_AXI_HP3_0_awlen(hp3_awlen),
        .S_AXI_HP3_0_awsize(hp3_awsize),
        .S_AXI_HP3_0_awburst(hp3_awburst),
        .S_AXI_HP3_0_awvalid(hp3_awvalid),
        .S_AXI_HP3_0_awready(hp3_awready),
        .S_AXI_HP3_0_rdata(hp3_rdata),
        .S_AXI_HP3_0_rresp(hp3_rresp),
        .S_AXI_HP3_0_rlast(hp3_rlast),
        .S_AXI_HP3_0_rvalid(hp3_rvalid),
        .S_AXI_HP3_0_rready(hp3_rready),
        .S_AXI_HP3_0_wdata(hp3_wdata),
        .S_AXI_HP3_0_wstrb(hp3_wstrb),
        .S_AXI_HP3_0_wlast(hp3_wlast),
        .S_AXI_HP3_0_wvalid(hp3_wvalid),
        .S_AXI_HP3_0_wready(hp3_wready),
        .S_AXI_HP3_0_bresp(hp3_bresp),
        .S_AXI_HP3_0_bvalid(hp3_bvalid),
        .S_AXI_HP3_0_bready(hp3_bready),
        .S_AXI_HP3_0_arid(6'd0),.S_AXI_HP3_0_awid(6'd0),.S_AXI_HP3_0_wid(6'd0),
        .S_AXI_HP3_0_arcache(4'd0),.S_AXI_HP3_0_awcache(4'd0),
        .S_AXI_HP3_0_arlock(2'd0),.S_AXI_HP3_0_awlock(2'd0),
        .S_AXI_HP3_0_arprot(3'd0),.S_AXI_HP3_0_awprot(3'd0),
        .S_AXI_HP3_0_arqos(4'd0),.S_AXI_HP3_0_awqos(4'd0),
        .S_AXI_HP3_0_rid(),.S_AXI_HP3_0_bid(),
        .M_AXI_GP0_0_araddr(m_axi_araddr), .M_AXI_GP0_0_arburst(m_axi_arburst),
        .M_AXI_GP0_0_arcache(m_axi_arcache), .M_AXI_GP0_0_arid(m_axi_arid),
        .M_AXI_GP0_0_arlen(m_axi_arlen), .M_AXI_GP0_0_arlock(m_axi_arlock),
        .M_AXI_GP0_0_arprot(m_axi_arprot), .M_AXI_GP0_0_arqos(m_axi_arqos),
        .M_AXI_GP0_0_arready(m_axi_arready), .M_AXI_GP0_0_arsize(m_axi_arsize),
        .M_AXI_GP0_0_arvalid(m_axi_arvalid),
        .M_AXI_GP0_0_awaddr(m_axi_awaddr), .M_AXI_GP0_0_awburst(m_axi_awburst),
        .M_AXI_GP0_0_awcache(m_axi_awcache), .M_AXI_GP0_0_awid(m_axi_awid),
        .M_AXI_GP0_0_awlen(m_axi_awlen), .M_AXI_GP0_0_awlock(m_axi_awlock),
        .M_AXI_GP0_0_awprot(m_axi_awprot), .M_AXI_GP0_0_awqos(m_axi_awqos),
        .M_AXI_GP0_0_awready(m_axi_awready), .M_AXI_GP0_0_awsize(m_axi_awsize),
        .M_AXI_GP0_0_awvalid(m_axi_awvalid),
        .M_AXI_GP0_0_bid(m_axi_bid), .M_AXI_GP0_0_bready(m_axi_bready),
        .M_AXI_GP0_0_bresp(m_axi_bresp), .M_AXI_GP0_0_bvalid(m_axi_bvalid),
        .M_AXI_GP0_0_rdata(m_axi_rdata), .M_AXI_GP0_0_rid(m_axi_rid),
        .M_AXI_GP0_0_rlast(m_axi_rlast), .M_AXI_GP0_0_rready(m_axi_rready),
        .M_AXI_GP0_0_rresp(m_axi_rresp), .M_AXI_GP0_0_rvalid(m_axi_rvalid),
        .M_AXI_GP0_0_wdata(m_axi_wdata), .M_AXI_GP0_0_wid(m_axi_wid),
        .M_AXI_GP0_0_wlast(m_axi_wlast), .M_AXI_GP0_0_wready(m_axi_wready),
        .M_AXI_GP0_0_wstrb(m_axi_wstrb), .M_AXI_GP0_0_wvalid(m_axi_wvalid),

        .control_clk(control_clk), .idelay_ref_clk(idelay_ref_clk),
        .video_clk(video_clk), .c64_clk(c64_clk),
        .c64_capture_clk(c64_capture_clk),
        .c64_cpu_clk(c64_cpu_clk),
        .control_aresetn(control_aresetn),
        .idelay_aresetn(idelay_aresetn),
        .video_aresetn(video_clock_aresetn), .c64_aresetn(c64_aresetn),
        .pixel_clock_locked(pixel_clock_locked),.pixel_clock_resetn(pixel_clock_resetn),
        .pixel_clock_awaddr(pixel_clock_awaddr),.pixel_clock_awvalid(pixel_clock_awvalid),.pixel_clock_awready(pixel_clock_awready),
        .pixel_clock_wdata(pixel_clock_wdata),.pixel_clock_wvalid(pixel_clock_wvalid),.pixel_clock_wready(pixel_clock_wready),
        .pixel_clock_bresp(pixel_clock_bresp),.pixel_clock_bvalid(pixel_clock_bvalid),.pixel_clock_bready(pixel_clock_bready),
        .IRQ(shell_irq)
    );

    wire display_busy,display_error,display_pause,display_hold,display_quiescent,display_commit;
    wire framebuffer_display_quiescent,genesis_source_quiescent;
    wire gs_memory_quiescent;
    wire c64_reu_memory_quiescent;
    assign display_quiescent=framebuffer_display_quiescent && genesis_source_quiescent;
    wire [3:0] display_active_mode;
    reg [3:0] display_requested_mode;
    wire [2:0] display_active_multiplier;
    reg [2:0] display_requested_multiplier;
    reg display_request,display_bad_write;
    wire display_locked,display_frame_tick;
    wire display_wr_select=reg_wr_addr>=16'h01d0 && reg_wr_addr<16'h01dc;
    wire display_rd_select=reg_rd_addr>=16'h01d0 && reg_rd_addr<16'h01dc;
    wire atari_sio_wr_select=reg_wr_addr=={4'd0,MT_REG_ATARI_SIO_STATUS} ||
        reg_wr_addr=={4'd0,MT_REG_ATARI_SIO_TX};
    wire atari_sio_rd_select=reg_rd_addr=={4'd0,MT_REG_ATARI_SIO_STATUS} ||
        reg_rd_addr=={4'd0,MT_REG_ATARI_SIO_RX} || reg_rd_addr=={4'd0,MT_REG_ATARI_SIO_TX};
    wire [31:0] atari_sio_rdata;
    wire spectrum_tape_wr_select = ACTIVE_MACHINE == 8 && reg_wr_addr == {4'd0, MT_REG_SPECTRUM_TAPE_CONFIG};
    wire spectrum_tape_rd_select = ACTIVE_MACHINE == 8 && reg_rd_addr == {4'd0, MT_REG_SPECTRUM_TAPE_CONFIG};
    wire [31:0] spectrum_tape_rdata;
    wire [31:0] display_rd_data=reg_rd_addr==16'h01d0 ? {25'd0,display_requested_multiplier,display_requested_mode} :
        reg_rd_addr==16'h01d4 ? {21'd0,display_hold,(display_error || display_bad_write),(display_busy || display_request),1'b0,display_active_multiplier,display_active_mode} :
        reg_rd_addr==16'h01d8 ? 32'h0000003f : 0;
    reg [11:0] display_h_active,display_h_front,display_h_sync,display_h_total;
    reg [11:0] display_v_active,display_v_front,display_v_sync,display_v_total;
    reg display_h_positive,display_v_positive;
    reg [3:0] display_scale_num,display_scale_den;
    wire [3:0] display_filter_scale_num,display_filter_scale_den;
    reg [11:0] display_view_x,display_view_y,display_view_width,display_view_height;
    reg [11:0] capture_display_view_x,capture_display_view_y,capture_display_view_width,capture_display_view_height;
    reg [3:0] capture_display_scale_num,capture_display_scale_den;
    wire [11:0] capture_display_view_x_next,capture_display_view_y_next,capture_display_view_width_next,capture_display_view_height_next;
    wire [3:0] capture_display_scale_num_next,capture_display_scale_den_next;
    reg [9:0] display_source_x0,display_source_y0;
    reg [3:0] display_phase_x0,display_phase_y0;
    wire [9:0] display_source_x0_next,display_source_y0_next;
    wire [3:0] display_phase_x0_next,display_phase_y0_next;
    wire [11:0] display_h_active_next,display_h_front_next,display_h_sync_next,display_h_total_next;
    wire [11:0] display_v_active_next,display_v_front_next,display_v_sync_next,display_v_total_next;
    wire display_h_positive_next,display_v_positive_next;
    wire [3:0] display_scale_num_next,display_scale_den_next;
    wire [11:0] display_view_x_next,display_view_y_next,display_view_width_next,display_view_height_next;
    reg [3:0] display_pixel_mode;
    reg [2:0] display_pixel_multiplier;
    wire [6:0] display_mode_payload;
    wire display_mode_valid,display_geometry_ready;
    reg display_geometry_pending,display_geometry_seen;

    always @(posedge control_clk)begin
        if(!control_aresetn)begin
            display_request<=0;display_requested_mode<=0;display_requested_multiplier<=0;display_bad_write<=0;
            display_geometry_pending<=0;display_geometry_seen<=0;
        end else begin
            display_request<=0;
            if(reg_wr_en && display_wr_select)begin
                if(reg_wr_addr==16'h01d0 && reg_wr_strb==4'hf && reg_wr_data[31:7]==0 &&
                    reg_wr_data[3:0]<6 && reg_wr_data[6:4]<=4 && !display_busy && !display_request)begin
                    display_requested_mode<=reg_wr_data[3:0];display_requested_multiplier<=reg_wr_data[6:4];
                    display_request<=1;display_bad_write<=0;
                end else display_bad_write<=1;
            end
            if(display_commit)begin display_geometry_pending<=1;display_geometry_seen<=0;end
            else if(display_geometry_pending)begin
                if(!display_geometry_ready)display_geometry_seen<=1;
                if(display_geometry_seen && display_geometry_ready)display_geometry_pending<=0;
            end
        end
    end
    multitini_async_mailbox #(.WIDTH(7),.DRAIN_ON_RESET(1'b1)) display_geometry_mailbox(
        .src_clk(control_clk),.src_resetn(control_aresetn),.src_data({display_active_multiplier,display_active_mode}),
        .src_valid(display_commit),.src_ready(display_geometry_ready),
        .dst_clk(video_clk),.dst_resetn(video_control_resetn),.dst_data(display_mode_payload),
        .dst_valid(display_mode_valid),.dst_ready(1'b1));
    always @(posedge video_clk)begin
        if(!video_control_resetn)begin display_pixel_mode<=0;display_pixel_multiplier<=0;end
        else if(display_mode_valid){display_pixel_multiplier,display_pixel_mode}<=display_mode_payload;
    end
    cdc_bit_sync display_lock_sync(.clk(control_clk),.resetn(control_aresetn),
        .din(pixel_clock_locked),.dout(display_locked));
    multitini_cdc_pulse_toggle display_frame_sync(.src_clk(video_clk),.src_resetn(video_control_resetn),
        .src_pulse(video_vblank_start),.dst_clk(control_clk),.dst_resetn(control_aresetn),.dst_pulse(display_frame_tick));
    multitini_display_control display_control(
        .clk(control_clk),.resetn(control_aresetn),.request(display_request),
        .requested_mode(display_requested_mode),.requested_multiplier(display_requested_multiplier),.reader_quiescent(display_quiescent),
        .frame_latched(display_frame_tick),.geometry_ready(display_geometry_ready && !display_geometry_pending),
        .clock_locked(display_locked),.active_mode(display_active_mode),.active_multiplier(display_active_multiplier),.commit(display_commit),
        .busy(display_busy),.error(display_error),.reader_pause(display_pause),.video_hold(display_hold),
        .clock_resetn(pixel_clock_resetn),.clock_awaddr(pixel_clock_awaddr),.clock_awvalid(pixel_clock_awvalid),
        .clock_awready(pixel_clock_awready),.clock_wdata(pixel_clock_wdata),.clock_wvalid(pixel_clock_wvalid),
        .clock_wready(pixel_clock_wready),.clock_bresp(pixel_clock_bresp),.clock_bvalid(pixel_clock_bvalid),.clock_bready(pixel_clock_bready));
    multitini_display_reset display_reset(.clk(video_clk),.clock_resetn(video_clock_aresetn),
        .hold_request(display_hold),.resetn(video_aresetn));
    // Filter coefficients stay in the control domain. Native DDR owners
    // have drained before active_mode changes; no coefficient CDC is needed.
    multitini_display_geometry_pair #(.MACHINE(ACTIVE_MACHINE),.ALT_WIDTH(ACTIVE_MACHINE==7 ? 724 : 0),.ALT_HEIGHT(ACTIVE_MACHINE==7 ? 566 : 0),
        .WIDE_WIDTH(ACTIVE_MACHINE==7 ? 1280 : 0),.WIDE_HEIGHT(ACTIVE_MACHINE==7 ? 512 : 0),
        .WIDTH((ACTIVE_MACHINE==7 || ACTIVE_MACHINE==8 || ACTIVE_MACHINE==9) ? NATIVE_FRAME_WIDTH : 382),
        .HEIGHT((ACTIVE_MACHINE==7 || ACTIVE_MACHINE==8 || ACTIVE_MACHINE==9) ? NATIVE_FRAME_HEIGHT : 270)) display_filter_geometry(
        .source_profile(amiga_profile_control),
        .mode(display_active_mode),.multiplier(3'd0),.scale_num(display_filter_scale_num),.scale_den(display_filter_scale_den));
    // Capture always observes the complete original Auto raster. A wide
    // Amiga image can extend into horizontal blanking on 1024/1200 outputs;
    // every supported total has room for all 1280 native samples. Only the
    // final output reader crops to the physical HDMI active rectangle.
    multitini_display_geometry_pair #(.VIRTUAL_CAPTURE(1'b1),.MACHINE(ACTIVE_MACHINE),.ALT_WIDTH(ACTIVE_MACHINE==7 ? 724 : 0),.ALT_HEIGHT(ACTIVE_MACHINE==7 ? 566 : 0),
        .WIDE_WIDTH(ACTIVE_MACHINE==7 ? 1280 : 0),.WIDE_HEIGHT(ACTIVE_MACHINE==7 ? 512 : 0),
        .WIDTH(NATIVE_FRAME_WIDTH),.HEIGHT(NATIVE_FRAME_HEIGHT)) capture_geometry(
        .source_profile(amiga_profile_pixel),
        .mode(display_pixel_mode),.multiplier(3'd0),
        .scale_num(capture_display_scale_num_next),.scale_den(capture_display_scale_den_next),
        .view_x(capture_display_view_x_next),.view_y(capture_display_view_y_next),
        .view_width(capture_display_view_width_next),.view_height(capture_display_view_height_next));
    multitini_display_geometry_pair #(.ENABLE_MULTIPLIER(1'b1),.MACHINE(ACTIVE_MACHINE),.ALT_WIDTH(ACTIVE_MACHINE==7 ? 724 : 0),.ALT_HEIGHT(ACTIVE_MACHINE==7 ? 566 : 0),
        .WIDE_WIDTH(ACTIVE_MACHINE==7 ? 1280 : 0),.WIDE_HEIGHT(ACTIVE_MACHINE==7 ? 512 : 0),
        .WIDTH(NATIVE_FRAME_WIDTH),.HEIGHT(NATIVE_FRAME_HEIGHT)) display_geometry(
        .source_profile(amiga_profile_pixel),
        .mode(display_pixel_mode),.multiplier(display_pixel_multiplier),.h_active(display_h_active_next),.h_front(display_h_front_next),.h_sync(display_h_sync_next),.h_total(display_h_total_next),
        .v_active(display_v_active_next),.v_front(display_v_front_next),.v_sync(display_v_sync_next),.v_total(display_v_total_next),
        .h_positive(display_h_positive_next),.v_positive(display_v_positive_next),
        .scale_num(display_scale_num_next),.scale_den(display_scale_den_next),
        .view_x(display_view_x_next),.view_y(display_view_y_next),.view_width(display_view_width_next),.view_height(display_view_height_next),
        .source_x0(display_source_x0_next),.source_y0(display_source_y0_next),
        .phase_x0(display_phase_x0_next),.phase_y0(display_phase_y0_next));
    // Register configuration before the high-fanout scanout datapaths. The
    // mode mailbox remains live during pixel reset; its acknowledgement and
    // SETTLE_MODE complete before display_reset releases any pixel consumer.
    always @(posedge video_clk) begin
        {capture_display_view_x,capture_display_view_y,capture_display_view_width,capture_display_view_height,
            capture_display_scale_num,capture_display_scale_den}<=
        {capture_display_view_x_next,capture_display_view_y_next,capture_display_view_width_next,capture_display_view_height_next,
            capture_display_scale_num_next,capture_display_scale_den_next};
        {display_source_x0,display_source_y0,display_phase_x0,display_phase_y0}<=
        {display_source_x0_next,display_source_y0_next,display_phase_x0_next,display_phase_y0_next};
        {display_h_active,display_h_front,display_h_sync,display_h_total,
         display_v_active,display_v_front,display_v_sync,display_v_total,
         display_h_positive,display_v_positive,display_scale_num,display_scale_den,
         display_view_x,display_view_y,display_view_width,display_view_height} <=
        {display_h_active_next,display_h_front_next,display_h_sync_next,display_h_total_next,
         display_v_active_next,display_v_front_next,display_v_sync_next,display_v_total_next,
         display_h_positive_next,display_v_positive_next,display_scale_num_next,display_scale_den_next,
         display_view_x_next,display_view_y_next,display_view_width_next,display_view_height_next};
    end

    multitini_axi3_regs axi_regs (
        .aclk(control_clk), .aresetn(control_aresetn),
        .s_axi_awid(m_axi_awid), .s_axi_awaddr(m_axi_awaddr),
        .s_axi_awlen(m_axi_awlen), .s_axi_awsize(m_axi_awsize),
        .s_axi_awburst(m_axi_awburst), .s_axi_awlock(m_axi_awlock),
        .s_axi_awcache(m_axi_awcache), .s_axi_awprot(m_axi_awprot),
        .s_axi_awqos(m_axi_awqos), .s_axi_awvalid(m_axi_awvalid),
        .s_axi_awready(m_axi_awready), .s_axi_wid(m_axi_wid),
        .s_axi_wdata(m_axi_wdata), .s_axi_wstrb(m_axi_wstrb),
        .s_axi_wlast(m_axi_wlast), .s_axi_wvalid(m_axi_wvalid),
        .s_axi_wready(m_axi_wready), .s_axi_bid(m_axi_bid),
        .s_axi_bresp(m_axi_bresp), .s_axi_bvalid(m_axi_bvalid),
        .s_axi_bready(m_axi_bready), .s_axi_arid(m_axi_arid),
        .s_axi_araddr(m_axi_araddr), .s_axi_arlen(m_axi_arlen),
        .s_axi_arsize(m_axi_arsize), .s_axi_arburst(m_axi_arburst),
        .s_axi_arlock(m_axi_arlock), .s_axi_arcache(m_axi_arcache),
        .s_axi_arprot(m_axi_arprot), .s_axi_arqos(m_axi_arqos),
        .s_axi_arvalid(m_axi_arvalid && uci_read_port_free), .s_axi_arready(axi_arready),
        .s_axi_rid(m_axi_rid), .s_axi_rdata(m_axi_rdata),
        .s_axi_rresp(m_axi_rresp), .s_axi_rlast(m_axi_rlast),
        .s_axi_rvalid(m_axi_rvalid), .s_axi_rready(m_axi_rready),
        .reg_wr_en(reg_wr_en), .reg_wr_addr(reg_wr_addr),
        .reg_wr_data(reg_wr_data), .reg_wr_strb(reg_wr_strb),
        .reg_rd_en(reg_rd_en), .reg_rd_addr(reg_rd_addr),
        .reg_rd_early_en(reg_rd_early_en),.reg_rd_early_addr(reg_rd_early_addr),
        .reg_rd_data(reg_rd_data)
    );

    multitini_control_regs #(.SHELL_BUILD_ID(SHELL_BUILD_ID),
        .IIGS_ACCEL_CAPS(ACTIVE_MACHINE==5 ? 32'h800017ff : 32'd0),
        .C64_EXPANSION_CAPS(ACTIVE_MACHINE==0 ? 32'h807FFF7F : 32'd0),
        .NET_CAPS(ACTIVE_MACHINE==0 ? MT_NET_CAPS_W5100S : ACTIVE_MACHINE==5 ? 32'h80015331 : 32'd0),
        .C64_CPU_CAPS(ACTIVE_MACHINE==0 ? MT_C64_CPU_CAPS_RELEASE : 32'd0),
        .C64_IEC_CAPS(ACTIVE_MACHINE==0 ? (MT_C64_IEC_CAPS_DEVICE9 | MT_C64_IEC_CAPS_ADDRESS) : 32'd0),
        .C64_CPU_CAPS2(ACTIVE_MACHINE==0 ?
            {MT_C64_CPU_CAPS2_RELEASE[31:8],C64_TURBO_TIMING_REVISION} : 32'd0)) control_regs (
        .clk(control_clk), .resetn(control_aresetn),
        .core_id(c64_core_id),
        .core_variant_index((ACTIVE_MACHINE == 0 && C64_NTSC_MODE) ||
                            (ACTIVE_MACHINE == 4 && GENESIS_PAL_MODE) ?
                            32'd1 : 32'd0),
        .core_ready(c64_ready_control),
        .load_submit_ready(load_submit_ready),
        .core_load_error(c64_load_error_control),
        .vectrex_overlay_status(vectrex_overlay_status_control),
        .input_submit_ready(input_submit_ready),
        .media_request_valid(media_request_valid_control),
        .media_request_write(media_request_write_control),
        .media_request_id(media_request_id_control),
        .media_request_lba(media_request_lba_control),
        .media_request_block_count(media_request_block_count_control),
        .media_request_generation(media_request_generation_control),
        .media_data_valid(media_data_valid_control),
        .media_data(media_data_control),
        .media_data_last(media_data_last_control),
        .media_state_mounted(media_state_mounted_control),
        .media_state_dirty(media_state_dirty_control),
        .media_state_eject_pending(media_state_eject_pending_control),
        .media_submit_ready(media_submit_ready),
        .ui_active_visible(ui_active_visible_control),
        .ui_active_bank(ui_active_bank_control),
        .ui_active_dense(ui_active_dense_control),
        .ui_submit_ready(ui_submit_ready),
        .wr_en(control_wr_en), .wr_addr(reg_wr_addr[11:0]),
        .wr_data(reg_wr_data),
        .wr_strb(reg_wr_strb), .rd_en(control_rd_en),
        .rd_addr(reg_rd_addr[11:0]),
        .rd_data(control_rd_data), .control(shell_control),
        .border_config(border_config),
        .vectrex_video_config(vectrex_video_config),
        .c64_expansion_config(c64_expansion_config),
        .c64_cpu_config(c64_cpu_config), .c64_cpu_status(c64_cpu_status),
        .c64_ua_status(c64_ua_status), .c64_ua_fetches(c64_ua_fetches),
        .c64_reu_misses(c64_reu_misses),
        .debug_control(debug_control), .debug_status(debug_status),
        .audio_capture_data(audio_capture_data), .audio_capture_pop(audio_capture_pop),
        .c64_ram_peek_request(c64_ram_peek_request), .c64_ram_peek_status(c64_ram_peek_status),
        .c64_reu_host_request(c64_reu_host_request), .c64_reu_host_status(c64_reu_host_status),
        .c64_iec_control(c64_iec_control),.c64_iec_status(c64_iec_status),
        .c64_iec_rx(c64_iec_rx),.c64_iec_rx_pop(c64_iec_rx_pop),
        .c64_iec_tx(c64_iec_tx),.c64_iec_tx_push(c64_iec_tx_push),
        .net_status(net_status),.net_access_error(net_access_error),
        .net_run(net_run),.net_access_valid(net_access_valid),.net_access_word(net_access_word),
        .c64_uci_status(c64_uci_status),.c64_uci_status2(c64_uci_status2),
        .c64_uci_op_ready(c64_uci_op_ready),.c64_uci_op_valid(c64_uci_op_valid),
        .c64_uci_op(c64_uci_op),.c64_uci_control(c64_uci_control),
        .c64_uci_ram_request(c64_uci_ram_request),
        .c64_palette_ready(c64_palette_ready),.c64_palette_valid(c64_palette_valid),
        .c64_palette_data(c64_palette_data),.c64_peripheral_control(c64_peripheral_control),
        .c64_cart_erase_request(c64_cart_erase_request),.c64_cart_erase_status(c64_cart_erase_status),
        .c64_drive_status(c64_drive_status),
        .c64_ef_journal(c64_ef_journal),.c64_ef_journal_pop(c64_ef_journal_pop),
        .c64_sid_index(c64_sid_index),.c64_sid_data(c64_sid_data),
        .c64_sid_write(c64_sid_write),.c64_sid_commit(c64_sid_commit),
        .c64_sid_sequence(c64_sid_sequence),.c64_sid_status(c64_sid_status),
        .effect_write(effect_write),.effect_address(effect_address),.effect_data(effect_data),
        .effect_commit(effect_commit),.effect_commit_sequence(effect_commit_sequence),
        .effect_busy(effect_busy),.effect_active_valid(effect_active_valid),
        .effect_rejected(effect_rejected),.effect_active_sequence(effect_active_sequence),
        .load_submit(load_submit), .load_kind(load_kind),
        .load_data(load_data), .load_offset(load_offset),
        .load_total(load_total), .load_first(load_first),
        .load_last(load_last), .load_epoch(load_epoch),
        .load_abort(load_abort), .load_abort_epoch(load_abort_epoch),
        .load_abort_kind(load_abort_kind),
        .load_error_clear(load_error_clear),
        .input_submit(input_submit), .input_code(input_code),
        .input_value(input_value),
        .media_mount(media_mount), .media_eject(media_eject),
        .media_complete(media_complete), .media_slot(media_slot),
        .media_kind(media_kind), .media_read_only(media_read_only),
        .media_image_size(media_image_size),
        .media_generation(media_generation),
        .media_complete_request_id(media_complete_request_id),
        .media_complete_status(media_complete_status),
        .media_complete_block_count(media_complete_block_count),
        .media_complete_generation(media_complete_generation),
        .media_data_pop(media_data_pop),
        .ui_submit(ui_submit), .ui_visible(ui_commit_visible),
        .ui_bank(ui_commit_bank),
        .ui_dense(ui_commit_dense),
        .irq(shell_irq)
    );

    // Capture routing alongside the AXI read address, including error responses.
    logic amiga_host_read_bank, amiga_features_read_bank, amiga_block_read_bank, uci_buffer_read_bank, display_read_bank, framebuffer_read_bank, atari_sio_read_bank, spectrum_tape_read_bank, control_read_bank, status_read_bank;
    always_ff @(posedge control_clk) begin
        if (m_axi_arvalid && m_axi_arready) begin
            amiga_host_read_bank <= ACTIVE_MACHINE==7 && reg_rd_early_addr==16'hd000;
            amiga_features_read_bank <= ACTIVE_MACHINE==7 && reg_rd_early_addr==16'hd004;
            amiga_block_read_bank <= ACTIVE_MACHINE==7 && reg_rd_early_addr>=16'hd100 && reg_rd_early_addr<16'hd400;
            uci_buffer_read_bank <= ACTIVE_MACHINE==0 && reg_rd_early_addr>=16'hc000 && reg_rd_early_addr<16'hc800;
            display_read_bank <= reg_rd_early_addr>=16'h01d0 && reg_rd_early_addr<16'h01dc;
            framebuffer_read_bank <= reg_rd_early_addr>=16'h0180 && reg_rd_early_addr<(ACTIVE_MACHINE==5 ? 16'h01cc : 16'h01c8);
            atari_sio_read_bank <= reg_rd_early_addr=={4'd0,MT_REG_ATARI_SIO_STATUS} || reg_rd_early_addr=={4'd0,MT_REG_ATARI_SIO_RX} || reg_rd_early_addr=={4'd0,MT_REG_ATARI_SIO_TX};
            spectrum_tape_read_bank <= ACTIVE_MACHINE == 8 && reg_rd_early_addr == {4'd0, MT_REG_SPECTRUM_TAPE_CONFIG};
            control_read_bank <= reg_rd_early_addr < 16'h1000;
            status_read_bank <= reg_rd_early_addr == MT_REG_VIDEO_FRAME_STATUS;
        end
    end

    always_comb begin
        control_wr_en = reg_wr_en && reg_wr_addr < 16'h1000 && !framebuffer_wr_select &&
            !display_wr_select && !atari_sio_wr_select && !spectrum_tape_wr_select;
        control_rd_en = reg_rd_en && reg_rd_addr < 16'h1000 && !framebuffer_rd_select &&
            !display_rd_select && !atari_sio_rd_select && !spectrum_tape_rd_select;
        ui_vram_wr_en = reg_wr_en &&
            ((reg_wr_addr >= MT_UI_VRAM_BANK0_OFFSET &&
              reg_wr_addr < MT_UI_VRAM_BANK0_OFFSET + MT_UI_VRAM_BANK_BYTES) ||
             (reg_wr_addr >= MT_UI_VRAM_BANK1_OFFSET &&
              reg_wr_addr < MT_UI_VRAM_BANK1_OFFSET + MT_UI_VRAM_BANK_BYTES) ||
             (reg_wr_addr >= MT_UI_LEGACY_VRAM_BANK0_OFFSET &&
              reg_wr_addr < MT_UI_LEGACY_VRAM_BANK0_OFFSET +
                            MT_UI_LEGACY_VRAM_BANK_BYTES) ||
             (reg_wr_addr >= MT_UI_LEGACY_VRAM_BANK1_OFFSET &&
              reg_wr_addr < MT_UI_LEGACY_VRAM_BANK1_OFFSET +
                            MT_UI_LEGACY_VRAM_BANK_BYTES));
        reg_rd_data = amiga_host_read_bank ? amiga_host_status : amiga_features_read_bank ? AMIGA_FEATURES :
                      amiga_block_read_bank ? amiga_block_rdata : uci_buffer_read_bank ? uci_buffer_data : display_read_bank ? display_rd_data : framebuffer_read_bank ? framebuffer_rd_data :
                      atari_sio_read_bank ? atari_sio_rdata :
                      spectrum_tape_read_bank ? spectrum_tape_rdata :
                      control_read_bank ? control_rd_data : 32'd0;
        // Firmware holds the machine reset before PCAP. Its shared DMA
        // quiescence read also drains autonomous source rings, IIgs RAM and
        // C64 REU DDR, even when effects were already off. Each RAM drain
        // level is 1 only after this same request reached the machine domain,
        // stopped the core and every posted write then drained.
        // A running-machine effects suspension keeps the normal status;
        // output-clock changes separately pause/drain the video HP masters.
        if((ACTIVE_MACHINE==0 || NATIVE_SOURCE_DDR) && status_read_bank &&
           |(shell_control & MT_CONTROL_CORE_RESET_REQUEST) &&
           (!genesis_source_quiescent || !gs_memory_quiescent || !c64_reu_memory_quiescent))
            reg_rd_data=framebuffer_rd_data & ~MT_VIDEO_FRAME_STATUS_QUIESCENT;
    end

    assign load_mailbox_source = {load_kind, load_data, load_offset,
                                  load_total, load_first, load_last,
                                  load_epoch};
    assign {c64_load_kind, c64_load_data, c64_load_offset, c64_load_total,
            c64_load_first, c64_load_last, c64_load_epoch} =
        load_mailbox_destination;

    multitini_async_mailbox #(.WIDTH(83)) c64_load_mailbox (
        .src_clk(control_clk), .src_resetn(control_aresetn),
        .src_data(load_mailbox_source), .src_valid(load_submit),
        .src_ready(load_submit_ready),
        .dst_clk(c64_clk), .dst_resetn(c64_aresetn),
        .dst_data(load_mailbox_destination), .dst_valid(c64_load_valid),
        .dst_ready(c64_load_ready)
    );

    assign input_mailbox_source = {input_code, input_value};
    assign {c64_input_code, c64_input_value} = input_mailbox_destination;
    // Consume and discard any already queued event while the machine reset is
    // asserted so a stale key press cannot appear after reset release.
    assign c64_input_mailbox_ready = c64_input_ready ||
                                     c64_core_reset_request;

    multitini_async_mailbox #(.WIDTH(32)) c64_input_mailbox (
        .src_clk(control_clk), .src_resetn(control_aresetn),
        .src_data(input_mailbox_source), .src_valid(input_submit),
        .src_ready(input_submit_ready),
        .dst_clk(c64_clk), .dst_resetn(c64_aresetn),
        .dst_data(input_mailbox_destination), .dst_valid(c64_input_valid),
        .dst_ready(c64_input_mailbox_ready)
    );

    cdc_bit_sync c64_reset_sync (
        .clk(c64_clk), .resetn(c64_aresetn),
        .din(|(shell_control &
               multitini_regs_pkg::MT_CONTROL_CORE_RESET_REQUEST)),
        .dout(c64_core_reset_request)
    );

    cdc_bit_sync c64_cpu_turbo_sync (
        .clk(c64_clk), .resetn(c64_aresetn),
        .din(|(shell_control &
               multitini_regs_pkg::MT_CONTROL_C64_CPU_TURBO_ENABLE)),
        .dout(c64_cpu_turbo_enable)
    );

    cdc_bit_sync c64_drive_parallel_sync (
        .clk(c64_clk), .resetn(c64_aresetn),
        .din(|(shell_control &
               multitini_regs_pkg::MT_CONTROL_C64_DRIVE_PARALLEL_ENABLE)),
        .dout(c64_drive_parallel_enable)
    );

    // Launch status from a machine-clocked register.  Feeding the combinational
    // adapter status directly into a synchronizer creates a CDC-10 hazard.
    always_ff @(posedge c64_clk) begin
        if (!c64_aresetn) begin
            c64_ready_launch <= 1'b0;
            c64_load_error_launch <= 1'b0;
        end else begin
            c64_ready_launch <= c64_ready;
            c64_load_error_launch <= c64_load_error;
        end
    end

    cdc_bit_sync c64_ready_sync (
        .clk(control_clk), .resetn(control_aresetn),
        .din(c64_ready_launch), .dout(c64_ready_control)
    );

    cdc_bit_sync c64_load_error_sync (
        .clk(control_clk), .resetn(control_aresetn),
        .din(c64_load_error_launch), .dout(c64_load_error_control)
    );

    generate
        if (ACTIVE_MACHINE == 3) begin : g_vectrex_overlay_status
            // Both source levels are registered in the Vectrex clock domain.
            cdc_bit_sync loaded_sync (
                .clk(control_clk), .resetn(control_aresetn),
                .din(vectrex_overlay_loaded), .dout(vectrex_overlay_status_control[0])
            );
            cdc_bit_sync error_sync (
                .clk(control_clk), .resetn(control_aresetn),
                .din(vectrex_overlay_error), .dout(vectrex_overlay_status_control[1])
            );
        end else begin : g_no_vectrex_overlay_status
            assign vectrex_overlay_loaded = 1'b0;
            assign vectrex_overlay_error = 1'b0;
            assign vectrex_overlay_status_control = 2'b00;
        end
    endgenerate

    // Carry the abort event, stream kind and epoch through one coherent
    // handshake.  The destination accepts it immediately, so dst_valid is a
    // single core-clock pulse and the epoch cannot lag or lead that pulse.
    always_ff @(posedge control_clk) begin
        if (!control_aresetn) begin
            load_abort_pending <= 1'b0;
            load_abort_pending_epoch <= 1'b0;
            load_abort_pending_kind <= 8'd0;
        end else if (load_abort) begin
            load_abort_pending <= 1'b1;
            load_abort_pending_epoch <= load_abort_epoch;
            load_abort_pending_kind <= load_abort_kind;
        end else if (load_abort_pending && load_abort_submit_ready) begin
            load_abort_pending <= 1'b0;
        end
    end

    assign load_abort_mailbox_source = {load_abort_pending_kind, load_abort_pending_epoch};
    assign c64_load_abort_epoch = load_abort_mailbox_destination[0];
    assign c64_load_abort_kind = load_abort_mailbox_destination[8:1];
    multitini_async_mailbox #(.WIDTH(9)) c64_load_abort_mailbox (
        .src_clk(control_clk), .src_resetn(control_aresetn),
        .src_data(load_abort_mailbox_source),
        .src_valid(load_abort_pending),
        .src_ready(load_abort_submit_ready),
        .dst_clk(c64_clk), .dst_resetn(c64_aresetn),
        .dst_data(load_abort_mailbox_destination),
        .dst_valid(c64_load_abort), .dst_ready(1'b1)
    );

    multitini_cdc_pulse_toggle c64_load_error_clear_sync (
        .src_clk(control_clk), .src_resetn(control_aresetn),
        .src_pulse(load_error_clear), .dst_clk(c64_clk),
        .dst_resetn(c64_aresetn), .dst_pulse(c64_load_error_clear)
    );

    // A request is captured once and held coherently in the control domain
    // until software completes it. The source latch prevents the same core
    // request from being submitted twice. IIgs retains its buffer and VALID
    // after a failed operation, but retries with a fresh ID; that new identity
    // must cross without requiring an intervening deassertion of VALID.
    assign media_request_mailbox_source = {
        c64_media_request_write, c64_media_request_id,
        c64_media_request_lba, c64_media_request_block_count,
        c64_media_request_generation
    };
    assign media_request_mailbox_src_valid =
        // IIgs remounts metadata while guest reset is held. Its retained
        // request must wait until release: the reset clears the sent latch
        // and the destination discards reset-time snapshots, so publishing
        // then could queue a second LBA0 snapshot behind the first completion.
        c64_media_request_valid && (ACTIVE_MACHINE != 5 || !c64_core_reset_request) &&
        (!c64_media_request_sent ||
            (ACTIVE_MACHINE == 5 &&
             (c64_media_request_id != c64_media_request_sent_id ||
              c64_media_request_generation != c64_media_request_sent_generation)));
    // While a soft core reset is asserted, acknowledge and discard any
    // pre-reset mailbox item so it cannot reappear as a stale MMIO request.
    assign media_request_mailbox_dst_ready =
        !media_request_valid_control ||
        |(shell_control & MT_CONTROL_CORE_RESET_REQUEST);

    always_ff @(posedge c64_clk) begin
        if (!c64_aresetn || c64_core_reset_request) begin
            c64_media_request_sent <= 1'b0;
            c64_media_request_sent_id <= 32'd0;
            c64_media_request_sent_generation <= 32'd0;
        end else if (!c64_media_request_valid)
            c64_media_request_sent <= 1'b0;
        else if (media_request_mailbox_src_valid &&
                 media_request_mailbox_src_ready) begin
            c64_media_request_sent <= 1'b1;
            c64_media_request_sent_id <= c64_media_request_id;
            c64_media_request_sent_generation <= c64_media_request_generation;
        end
    end

    multitini_async_mailbox #(.WIDTH(113)) media_request_mailbox (
        .src_clk(c64_clk), .src_resetn(c64_aresetn),
        .src_data(media_request_mailbox_source),
        .src_valid(media_request_mailbox_src_valid),
        .src_ready(media_request_mailbox_src_ready),
        .dst_clk(control_clk), .dst_resetn(control_aresetn),
        .dst_data(media_request_mailbox_destination),
        .dst_valid(media_request_mailbox_dst_valid),
        .dst_ready(media_request_mailbox_dst_ready)
    );

    // Writeback bytes remain stable in the drive domain until software reads
    // MEDIA_DATA. The acknowledgement then backpressures the next byte until
    // this one-entry CDC mailbox has completed its round trip.
    generate if(ACTIVE_MACHINE==4 || ACTIVE_MACHINE==6)begin : g_genesis_media_stream
        multitini_genesis_media_stream stream_i(
            .source_clk(c64_clk),.source_resetn(c64_aresetn),
            .source_data(c64_media_write_data),.source_last(c64_media_write_data_last),
            .source_valid(c64_media_write_data_valid),.source_ready(c64_media_write_data_ready),
            .source_id(c64_media_request_id),.source_generation(c64_media_request_generation),
            .control_clk(control_clk),.control_resetn(control_aresetn),
            .complete(media_complete),.complete_id(media_complete_request_id),.complete_generation(media_complete_generation),
            .data(media_data_control),.last(media_data_last_control),.valid(media_data_valid_control),.pop(media_data_pop));
    end else begin : g_legacy_media_stream
    assign {media_data_last_control, media_data_control} =
        media_data_mailbox_destination;
    multitini_async_mailbox #(.WIDTH(9)) media_data_mailbox (
        .src_clk(c64_clk), .src_resetn(c64_aresetn),
        .src_data({c64_media_write_data_last, c64_media_write_data}),
        .src_valid(c64_media_write_data_valid),
        .src_ready(c64_media_write_data_ready),
        .dst_clk(control_clk), .dst_resetn(control_aresetn),
        .dst_data(media_data_mailbox_destination),
        .dst_valid(media_data_valid_control), .dst_ready(media_data_pop)
    );
    end endgenerate


    // Status is sparse but the three bits form one state machine. Carry each
    // changed snapshot coherently so software never observes a mixed-domain
    // mounted/dirty/eject-pending combination.
    assign media_state_mailbox_source = {
        c64_media_state_eject_pending, c64_media_state_dirty,
        c64_media_state_mounted
    };
    assign media_state_mailbox_src_valid =
        media_state_mailbox_source != c64_media_state_sent;
    always_ff @(posedge c64_clk) begin
        if (!c64_aresetn)
            c64_media_state_sent <= 3'd0;
        else if (media_state_mailbox_src_valid &&
                 media_state_mailbox_src_ready)
            c64_media_state_sent <= media_state_mailbox_source;
    end
    multitini_async_mailbox #(.WIDTH(3)) media_state_mailbox (
        .src_clk(c64_clk), .src_resetn(c64_aresetn),
        .src_data(media_state_mailbox_source),
        .src_valid(media_state_mailbox_src_valid),
        .src_ready(media_state_mailbox_src_ready),
        .dst_clk(control_clk), .dst_resetn(control_aresetn),
        .dst_data(media_state_mailbox_destination),
        .dst_valid(media_state_mailbox_dst_valid), .dst_ready(1'b1)
    );
    always_ff @(posedge control_clk) begin
        if (!control_aresetn) begin
            media_state_mounted_control <= 1'b0;
            media_state_dirty_control <= 1'b0;
            media_state_eject_pending_control <= 1'b0;
        end else if (media_state_mailbox_dst_valid) begin
            {media_state_eject_pending_control, media_state_dirty_control,
             media_state_mounted_control} <=
                media_state_mailbox_destination;
        end
    end

    always_ff @(posedge control_clk) begin
        if (!control_aresetn) begin
            media_request_valid_control <= 1'b0;
            media_request_write_control <= 1'b0;
            media_request_id_control <= 32'd0;
            media_request_lba_control <= 32'd0;
            media_request_block_count_control <= 16'd0;
            media_request_generation_control <= 32'd0;
        end else if (|(shell_control & MT_CONTROL_CORE_RESET_REQUEST)) begin
            media_request_valid_control <= 1'b0;
            media_request_write_control <= 1'b0;
            media_request_id_control <= 32'd0;
            media_request_lba_control <= 32'd0;
            media_request_block_count_control <= 16'd0;
            media_request_generation_control <= 32'd0;
        end else begin
            // IIgs keeps every active transfer until completion, including a
            // read during target eject or an unrelated drive's mount/eject.
            // Preserve its coherent snapshot so ARM can still finish it.
            // Other machines retain their existing cancellation behavior;
            // their dirty eject keeps an outstanding reverse write request.
            if (media_complete || (ACTIVE_MACHINE != 5 &&
                (media_mount || (media_eject && !media_request_write_control))))
                media_request_valid_control <= 1'b0;
            if (media_request_mailbox_dst_valid &&
                media_request_mailbox_dst_ready) begin
                {media_request_write_control, media_request_id_control,
                 media_request_lba_control,
                 media_request_block_count_control,
                 media_request_generation_control} <=
                    media_request_mailbox_destination;
                media_request_valid_control <= 1'b1;
            end
        end
    end

    // Shell media commands and every associated field cross as one atomic
    // mailbox payload. Backpressure reaches the command decoder.
    always_comb begin
        if (media_mount)
            media_command_operation = 2'd1;
        else if (media_eject)
            media_command_operation = 2'd2;
        else if (media_complete)
            media_command_operation = 2'd3;
        else
            media_command_operation = 2'd0;
    end
    assign media_command_submit = media_command_operation != 2'd0;
    assign media_command_mailbox_source = {
        media_command_operation, media_slot, media_kind, media_read_only,
        media_image_size, media_generation, media_complete_request_id,
        media_complete_status, media_complete_block_count,
        media_complete_generation
    };
    assign {c64_media_command_operation, c64_media_slot, c64_media_kind,
            c64_media_read_only, c64_media_image_size,
            c64_media_generation, c64_media_complete_request_id,
            c64_media_complete_status, c64_media_complete_block_count,
            c64_media_complete_generation} =
        media_command_mailbox_destination;
    assign c64_media_mount = c64_media_command_valid &&
                             c64_media_command_operation == 2'd1;
    assign c64_media_eject = c64_media_command_valid &&
                             c64_media_command_operation == 2'd2;
    assign c64_media_complete = c64_media_command_valid &&
                                c64_media_command_operation == 2'd3;

    multitini_async_mailbox #(.WIDTH(195)) media_command_mailbox (
        .src_clk(control_clk), .src_resetn(control_aresetn),
        .src_data(media_command_mailbox_source),
        .src_valid(media_command_submit), .src_ready(media_submit_ready),
        .dst_clk(c64_clk), .dst_resetn(c64_aresetn),
        .dst_data(media_command_mailbox_destination),
        .dst_valid(c64_media_command_valid), .dst_ready(1'b1)
    );

    // Dense-menu visibility is a shared pause request, independent of reset.
    // Its synchronized state comes from the vblank-committed overlay, so a
    // stalled ARM service cannot leave a visible menu over a running game.
    // Legacy firmware does not hide its overlay before synchronous LOADs;
    // retaining its old behavior keeps ABI 0.11 backward compatible.
    // Register combined controls before either clock-domain crossing. A
    // combinational expression at a synchronizer input can carry glitches.
    always_ff @(posedge control_clk) begin
        if (!control_aresetn) begin
            ui_menu_pause_requested <= 1'b0;
            ui_audio_mute <= 1'b1;
        end else begin
            ui_menu_pause_requested <= ui_active_visible_control &&
                                       ui_active_dense_control;
            ui_audio_mute <= (ui_active_visible_control &&
                             ui_active_dense_control) ||
                            |(shell_control & MT_CONTROL_AUDIO_MUTE);
        end
    end
    cdc_bit_sync core_menu_pause_sync (
        .clk(c64_clk), .resetn(c64_aresetn),
        .din(ui_menu_pause_requested), .dout(core_menu_pause)
    );

    // Build one complete machine at a time. Both C64 standards use the same
    // whole-frame ring. The 6569 PAL blanking window is 382x270; the selected
    // 6567R8 NTSC timing is 404x250. Four-times scaling fills PAL vertically
    // and centers the shorter NTSC raster in the 1920x1080 active area.
    generate
        if (ACTIVE_MACHINE == 0) begin : g_c64_machine
            wire [31:0] uci_status,uci_status2,uci_op,uci_ram_request;
            wire [10:0] uci_control,uci_buffer_addr;
            wire uci_op_valid,uci_op_ready,uci_buffer_write;
            wire [7:0] uci_buffer_wdata,uci_buffer_rdata;
            wire sid_ce_1m,sid_paused,sid_active_valid,c64_running_host;
            wire [255:0] sid_slot_masks,sid_params;
            wire [31:0] sid_write_inhibit,sid_output_config;
            wire [95:0] sid_owners;
            wire [127:0] sid_io_masks;
            multitini_c64_sid_transport #(.SHARED_CORE_RUNNING(1'b1)) sid_transport_i(
                .host_clk(control_clk),.host_resetn(control_aresetn),
                .host_index(c64_sid_index),.host_data(c64_sid_data),.host_write(c64_sid_write),
                .host_commit(c64_sid_commit),.host_sequence(c64_sid_sequence),.host_status(c64_sid_status),
                .core_clk(c64_clk),.core_resetn(c64_aresetn),.ce_1m(sid_ce_1m),.paused(sid_paused),
                .core_running_host(c64_running_host),
                .active_valid(sid_active_valid),.slot_masks(sid_slot_masks),.chip_params(sid_params),
                .write_inhibit(sid_write_inhibit),.output_config(sid_output_config),
                .owners(sid_owners),.io_slot_masks(sid_io_masks));
            multitini_c64_uci_transport uci_transport_i(
                .host_clk(control_clk),.host_resetn(control_aresetn),
                .host_op(c64_uci_op),.host_op_valid(c64_uci_op_valid),.host_op_ready(c64_uci_op_ready),
                .host_read_addr(reg_rd_early_en?reg_rd_early_addr[10:2]:reg_rd_addr[10:2]),
                .host_write_addr(reg_wr_addr[10:2]),.host_write_data(reg_wr_data),
                .host_write_strobe(reg_wr_en && uci_buffer_wr_select ? reg_wr_strb:4'd0),
                .host_read_data(uci_buffer_data),.core_clk(c64_clk),.core_resetn(c64_aresetn),
                .core_op(uci_op),.core_op_valid(uci_op_valid),.core_op_ready(uci_op_ready),
                .core_addr(uci_buffer_addr),.core_write(uci_buffer_write),
                .core_write_data(uci_buffer_wdata),.core_read_data(uci_buffer_rdata));
            wire iec9_run,iec9_quiesce,iec9_guest_reset,iec9_busy,iec9_quiescent;
            wire [15:0] iec9_token;
            wire [31:0] iec9_event_data,iec9_reply_data;
            wire [17:0] iec9_control_value,iec9_control_snapshot;
            wire [35:0] iec9_status_value,iec9_status_snapshot;
            wire iec9_event_valid,iec9_event_ready,iec9_reply_valid,iec9_reply_ready;
            multitini_c64_iec_transport iec_transport_i(
                .host_clk(control_clk),.host_resetn(control_aresetn),
                .control(c64_iec_control),.status(c64_iec_status),
                .control_value(iec9_control_value),.control_snapshot(iec9_control_snapshot),
                .status_value(iec9_status_value),.status_snapshot(iec9_status_snapshot),
                .rx_data(c64_iec_rx),.rx_pop(c64_iec_rx_pop),
                .tx_data(c64_iec_tx),.tx_push(c64_iec_tx_push),
                .core_clk(c64_clk),.core_resetn(c64_aresetn),.guest_reset(iec9_guest_reset),
                .run(iec9_run),.quiesce(iec9_quiesce),.endpoint_busy(iec9_busy),
                .endpoint_quiescent(iec9_quiescent),.endpoint_token(iec9_token),
                .event_data(iec9_event_data),.event_valid(iec9_event_valid),.event_ready(iec9_event_ready),
                .reply_data(iec9_reply_data),.reply_valid(iec9_reply_valid),.reply_ready(iec9_reply_ready));
            wire [23:0] reu_memory_addr;
            wire [63:0] reu_memory_wdata, reu_memory_rdata;
            wire [7:0] reu_memory_wstrb;
            wire reu_memory_write, reu_memory_valid, reu_memory_ready;
            wire reu_memory_rvalid, reu_memory_fault, reu_memory_burst, reu_memory_busy;
            wire [6:0] expansion_config;
            wire [31:0] peripheral_control,cart_erase_request,cart_erase_status;
            wire [31:0] drive_status;
            wire [31:0] cpu_config, cpu_status, ua_status, ua_fetches, reu_misses;
            wire [31:0] peek_request, peek_status, reu_host_request, reu_host_status;
            wire debug_enable;
            wire [23:0] ua_memory_addr;
            wire [63:0] ua_memory_rdata;
            wire ua_memory_valid, ua_memory_busy, ua_memory_ready, ua_memory_rvalid, ua_memory_fault;
            wire reu_quiescent, ua_quiescent;
            assign c64_reu_memory_quiescent = reu_quiescent && ua_quiescent;
            // EasyFlash journal: one entry in flight, the adapter queues the rest.
            wire [30:0] ef_journal_data, ef_journal_head;
            wire ef_journal_valid, ef_journal_ready, ef_journal_head_valid;
            multitini_async_mailbox #(.WIDTH(31),.DRAIN_ON_RESET(1)) ef_journal_i(
                .src_clk(c64_clk),.src_resetn(c64_aresetn),.src_data(ef_journal_data),
                .src_valid(ef_journal_valid),.src_ready(ef_journal_ready),
                .dst_clk(control_clk),.dst_resetn(control_aresetn),.dst_data(ef_journal_head),
                .dst_valid(ef_journal_head_valid),.dst_ready(c64_ef_journal_pop));
            assign c64_ef_journal={ef_journal_head_valid,ef_journal_head};
            // One snapshot in each direction also gives each remote reset a
            // single synchronizer. Independent synchronizers for the same
            // reset could release related command channels on different cycles.
            multitini_word_mailbox #(.WIDTH(229),
                .RESET_VALUE({96'd0,11'h01f,18'd0,MT_C64_CPU_CONFIG_DEFAULT,
                              MT_C64_EXPANSION_CONFIG_DEFAULT[6:0],65'd0})) controls_i (
                .src_clk(control_clk), .src_resetn(control_aresetn),
                .value({c64_cart_erase_request,c64_peripheral_control,c64_uci_ram_request,c64_uci_control,iec9_control_value,c64_cpu_config,c64_expansion_config[6:0],debug_control[0],
                        c64_ram_peek_request,c64_reu_host_request}),
                .dst_clk(c64_clk), .dst_resetn(c64_aresetn),
                .destination_running(c64_running_host),
                .snapshot({cart_erase_request,peripheral_control,uci_ram_request,uci_control,iec9_control_snapshot,cpu_config,expansion_config,debug_enable,peek_request,reu_host_request}));
            // The low six cpu_status bits come from the fast island. Stage only
            // their change detection; each submitted payload still comes from
            // one native edge, including IDs, pause acknowledgement and speed.
            multitini_word_mailbox #(.WIDTH(356),
                .SAMPLE_FOR_CHANGE({190'b0, 6'h3f, 160'b0})) status_i (
                .src_clk(c64_clk), .src_resetn(c64_aresetn),
                .value({drive_status,cart_erase_status,uci_status,uci_status2,iec9_status_value,cpu_status,ua_status,ua_fetches,reu_misses,peek_status,reu_host_status}),
                .dst_clk(control_clk), .dst_resetn(control_aresetn),
                .snapshot({c64_drive_status,c64_cart_erase_status,c64_uci_status,c64_uci_status2,iec9_status_snapshot,c64_cpu_status,c64_ua_status,c64_ua_fetches,c64_reu_misses,
                           c64_ram_peek_status,c64_reu_host_status}));
            assign gbc_cart_size = 32'd0;
            assign gbc_cart_loaded = 1'b0;
            assign gbc_memory_fault = 1'b0;
            (* DONT_TOUCH = "yes" *) multitini_c64_adapter #(
                .NTSC_MODE(C64_NTSC_MODE),
                .SID_COUNT(8),.ENABLE_EXTENSIONS(1'b1),
                // Match the physical MMCM plan, including the PAL revision-2
                // fallback. The UA timebase and 48 kHz output use this value.
                .CORE_CLOCK_HZ(C64_NTSC_MODE ? 32727273 :
                               C64_TURBO_TIMING_REVISION == 2 ? 31524725 : 31527954)
            ) machine_adapter (
                .core_clk(c64_clk), .reset(!c64_aresetn),
                .cpu_clk(c64_cpu_clk), .cpu_config(cpu_config), .cpu_status(cpu_status),
                .ua_enable(expansion_config[4]), .ua_status(ua_status),
                .uci_enable(expansion_config[5]),.uci_control(uci_control),
                .cart_erase_request(cart_erase_request),.cart_erase_status(cart_erase_status),
                .ef_journal_data(ef_journal_data),.ef_journal_valid(ef_journal_valid),
                .ef_journal_ready(ef_journal_ready),
                .drive_status(drive_status),
                .drive_power_off(peripheral_control[0]),.uci_config_epoch(peripheral_control[1]),
                .iec9_address(peripheral_control[12:8]),.ef_boot_disable(peripheral_control[16]),
                .uci_status(uci_status),.uci_status2(uci_status2),
                .uci_op(uci_op),.uci_op_valid(uci_op_valid),.uci_op_ready(uci_op_ready),
                .uci_ram_request(uci_ram_request),.uci_buffer_addr(uci_buffer_addr),
                .uci_buffer_write(uci_buffer_write),.uci_buffer_wdata(uci_buffer_wdata),
                .uci_buffer_rdata(uci_buffer_rdata),
                .sid_map_enable(expansion_config[6] && sid_active_valid),
                .sid_slot_masks(sid_slot_masks),.sid_write_inhibit(sid_write_inhibit),
                .sid_owners(sid_owners),.sid_io_masks(sid_io_masks),.sid_params(sid_params),
                .sid_output_config(sid_output_config),.sid_ce_1m(sid_ce_1m),.sid_paused(sid_paused),
                .ua_fetches(ua_fetches), .reu_misses(reu_misses),
                .debug_enable(debug_enable), .peek_word(peek_request), .peek_status(peek_status),
                .reu_host_word(reu_host_request), .reu_host_status(reu_host_status),
                .ua_memory_addr(ua_memory_addr), .ua_memory_valid(ua_memory_valid),
                .ua_memory_busy(ua_memory_busy), .ua_memory_ready(ua_memory_ready),
                .ua_memory_rdata(ua_memory_rdata), .ua_memory_rvalid(ua_memory_rvalid),
                .ua_memory_fault(ua_memory_fault),
                .core_reset_request(c64_core_reset_request),
                .iec9_run(iec9_run),.iec9_quiesce(iec9_quiesce),
                .iec9_guest_reset(iec9_guest_reset),.iec9_busy(iec9_busy),.iec9_quiescent(iec9_quiescent),
                .iec9_token(iec9_token),.iec9_event_data(iec9_event_data),
                .iec9_event_valid(iec9_event_valid),.iec9_event_ready(iec9_event_ready),
                .iec9_reply_data(iec9_reply_data),.iec9_reply_valid(iec9_reply_valid),.iec9_reply_ready(iec9_reply_ready),
                .pause_request(core_menu_pause),
                .cpu_turbo_enable(c64_cpu_turbo_enable),
                .drive_parallel_enable(c64_drive_parallel_enable),
                .sid_mode(expansion_config[2:0]),
                .reu_enable(expansion_config[3]),
                .load_abort(c64_load_abort),
                .load_abort_epoch(c64_load_abort_epoch),
                .clear_load_error(c64_load_error_clear),
                .input_code(c64_input_code), .input_value(c64_input_value),
                .input_valid(c64_input_valid), .input_ready(c64_input_ready),
                .load_data(c64_load_data), .load_valid(c64_load_valid),
                .load_ready(c64_load_ready), .load_first(c64_load_first),
                .load_last(c64_load_last), .load_kind(c64_load_kind),
                .load_offset(c64_load_offset), .load_total(c64_load_total),
                .load_epoch(c64_load_epoch),
                .memory_addr(c64_memory_addr),
                .memory_write(c64_memory_write),
                .memory_wdata(c64_memory_wdata),
                .memory_wstrb(c64_memory_wstrb),
                .memory_valid(c64_memory_valid),
                .memory_ready(c64_memory_ready),
                .memory_rdata(c64_memory_rdata),
                .memory_rvalid(c64_memory_rvalid),
                .memory_fault(c64_memory_fault),
                .reu_memory_addr(reu_memory_addr), .reu_memory_write(reu_memory_write),
                .reu_memory_wdata(reu_memory_wdata), .reu_memory_wstrb(reu_memory_wstrb),
                .reu_memory_valid(reu_memory_valid), .reu_memory_burst(reu_memory_burst),
                .reu_memory_busy(reu_memory_busy), .reu_memory_ready(reu_memory_ready),
                .reu_memory_rdata(reu_memory_rdata), .reu_memory_rvalid(reu_memory_rvalid),
                .reu_memory_fault(reu_memory_fault),
                .media_mount(c64_media_mount),
                .media_eject(c64_media_eject),
                .media_complete(c64_media_complete),
                .media_slot(c64_media_slot), .media_kind(c64_media_kind),
                .media_read_only(c64_media_read_only),
                .media_image_size(c64_media_image_size),
                .media_generation(c64_media_generation),
                .media_complete_request_id(c64_media_complete_request_id),
                .media_complete_status(c64_media_complete_status),
                .media_complete_block_count(c64_media_complete_block_count),
                .media_complete_generation(c64_media_complete_generation),
                .media_request_valid(c64_media_request_valid),
                .media_request_write(c64_media_request_write),
                .media_request_id(c64_media_request_id),
                .media_request_lba(c64_media_request_lba),
                .media_request_block_count(c64_media_request_block_count),
                .media_request_generation(c64_media_request_generation),
                .media_write_data(c64_media_write_data),
                .media_write_data_valid(c64_media_write_data_valid),
                .media_write_data_last(c64_media_write_data_last),
                .media_write_data_ready(c64_media_write_data_ready),
                .media_state_mounted(c64_media_state_mounted),
                .media_state_dirty(c64_media_state_dirty),
                .media_state_eject_pending(c64_media_state_eject_pending),
                .core_id(c64_core_id), .ready(c64_ready),
                .load_error(c64_load_error), .rom_loaded(c64_rom_loaded),
                .prg_loaded(c64_prg_loaded),
                .cart_loaded(c64_cart_loaded),
                .cart_hardware_type(c64_cart_hardware_type),
                .prg_run_busy(c64_prg_run_busy),
                .video_r(c64_video_r), .video_g(c64_video_g),
                .video_b(c64_video_b), .video_de(c64_video_de),
                .video_hsync(c64_video_hsync),
                .video_vsync(c64_video_vsync),
                .video_valid(c64_video_valid), .audio_l(c64_audio_l),
                .audio_r(c64_audio_r), .audio_valid(c64_audio_valid)
            );

            multitini_c64_video_bridge #(
                .DYNAMIC_DISPLAY(1'b1),.PROGRAMMABLE_PALETTE(1'b1),.NTSC_MODE(C64_NTSC_MODE)
            ) video_bridge (
        .display_view_x(capture_display_view_x),.display_view_y(capture_display_view_y),
        .display_view_width(capture_display_view_width),.display_view_height(capture_display_view_height),
        .display_scale_num(capture_display_scale_num),.display_scale_den(capture_display_scale_den),

                .palette_clk(control_clk),.palette_resetn(control_aresetn),
                .palette_valid(c64_palette_valid),.palette_data(c64_palette_data),
                .palette_ready(c64_palette_ready),
                .source_clk(c64_clk), .source_resetn(c64_aresetn),
                .source_ready(c64_ready),
                .source_r(c64_video_r), .source_g(c64_video_g),
                .source_b(c64_video_b), .source_de(c64_video_de),
                .source_vsync(c64_video_vsync),
                .source_valid(c64_video_valid),
                .pixel_clk(video_clk), .pixel_resetn(video_aresetn),
                .diagnostic_request(video_enable),
                .scan_x(video_scan_x), .scan_y(video_scan_y),
                .vblank_start(video_vblank_start),
                .viewport_x(viewport_x), .viewport_y(viewport_y),
                .viewport_width(viewport_width), .viewport_height(viewport_height),
                .machine_active(machine_video_active),
                .machine_rgb565(machine_video_rgb565)
            );
            multitini_gameboy_psram_path psram_path_i (
                .core_clk(c64_clk), .core_resetn(c64_aresetn),
                .control_clk(control_clk),
                .control_resetn(control_aresetn),
                .idelay_ref_clk(idelay_ref_clk),
                .idelay_resetn(idelay_aresetn),
                .core_memory_addr(c64_memory_addr),
                .core_memory_write(c64_memory_write),
                .core_memory_wdata(c64_memory_wdata),
                .core_memory_wstrb(c64_memory_wstrb),
                .core_memory_valid(c64_memory_valid),
                .core_memory_ready(c64_memory_ready),
                .core_memory_rdata(c64_memory_rdata),
                .core_memory_rvalid(c64_memory_rvalid),
                .memory_fault(c64_memory_fault),
                .psram_a_io(psram_a_io), .psram_b_io(psram_b_io),
                .psram_ce_n(psram_ce_n), .psram_clk(psram_clk)
            );
            // Dedicated REU backing: 16 MiB at DDR 0x25000000, HP2 on c64_clk.
            // Guest reset stops the machine while the cache and AXI writes drain.
            multitini_c64_ddr_path reu_ddr_path_i (
                .core_clk(c64_clk), .core_resetn(c64_aresetn),
                .control_clk(control_clk), .control_resetn(control_aresetn),
                .control_reset_request(|(shell_control & MT_CONTROL_CORE_RESET_REQUEST)),
                .core_reset_request(c64_core_reset_request),
                .core_memory_addr(reu_memory_addr), .core_memory_write(reu_memory_write),
                .core_memory_wdata(reu_memory_wdata), .core_memory_wstrb(reu_memory_wstrb),
                .core_memory_valid(reu_memory_valid), .core_memory_burst(reu_memory_burst),
                .core_memory_busy(reu_memory_busy), .core_memory_ready(reu_memory_ready),
                .core_memory_rdata(reu_memory_rdata), .core_memory_rvalid(reu_memory_rvalid),
                .core_memory_fault(reu_memory_fault), .quiescent(reu_quiescent),
                .araddr(hp2_araddr), .arlen(hp2_arlen), .arsize(hp2_arsize), .arburst(hp2_arburst),
                .arvalid(hp2_arvalid), .arready(hp2_arready),
                .rdata(hp2_rdata), .rresp(hp2_rresp), .rlast(hp2_rlast), .rvalid(hp2_rvalid), .rready(hp2_rready),
                .awaddr(hp2_awaddr), .awlen(hp2_awlen), .awsize(hp2_awsize), .awburst(hp2_awburst),
                .awvalid(hp2_awvalid), .awready(hp2_awready),
                .wdata(hp2_wdata), .wstrb(hp2_wstrb), .wlast(hp2_wlast), .wvalid(hp2_wvalid), .wready(hp2_wready),
                .bresp(hp2_bresp), .bvalid(hp2_bvalid), .bready(hp2_bready)
            );
            multitini_c64_ddr_path ua_ddr_path_i (
                .core_clk(c64_clk), .core_resetn(c64_aresetn),
                .control_clk(control_clk), .control_resetn(control_aresetn),
                .control_reset_request(|(shell_control & MT_CONTROL_CORE_RESET_REQUEST)),
                .core_reset_request(c64_core_reset_request),
                .core_memory_addr(ua_memory_addr), .core_memory_write(1'b0),
                .core_memory_wdata(64'd0), .core_memory_wstrb(8'd0),
                .core_memory_valid(ua_memory_valid), .core_memory_burst(1'b0),
                .core_memory_busy(ua_memory_busy), .core_memory_ready(ua_memory_ready),
                .core_memory_rdata(ua_memory_rdata), .core_memory_rvalid(ua_memory_rvalid),
                .core_memory_fault(ua_memory_fault), .quiescent(ua_quiescent),
                .araddr(hp3_araddr), .arlen(hp3_arlen), .arsize(hp3_arsize), .arburst(hp3_arburst),
                .arvalid(hp3_arvalid), .arready(hp3_arready),
                .rdata(hp3_rdata), .rresp(hp3_rresp), .rlast(hp3_rlast), .rvalid(hp3_rvalid), .rready(hp3_rready),
                .awaddr(hp3_awaddr), .awlen(hp3_awlen), .awsize(hp3_awsize), .awburst(hp3_awburst),
                .awvalid(hp3_awvalid), .awready(hp3_awready),
                .wdata(hp3_wdata), .wstrb(hp3_wstrb), .wlast(hp3_wlast), .wvalid(hp3_wvalid), .wready(hp3_wready),
                .bresp(hp3_bresp), .bvalid(hp3_bvalid), .bready(hp3_bready)
            );
        end else if (ACTIVE_MACHINE == 1) begin : g_gameboy_machine
            assign c64_rom_loaded = {2'd0, gbc_cart_loaded};
            (* DONT_TOUCH = "yes" *) multitini_gameboy_adapter machine_adapter (
                .core_clk(c64_clk), .reset(!c64_aresetn),
                .core_reset_request(c64_core_reset_request),
                .pause_request(core_menu_pause),
                .clear_load_error(c64_load_error_clear),
                .input_code(c64_input_code), .input_value(c64_input_value),
                .input_valid(c64_input_valid), .input_ready(c64_input_ready),
                .load_data(c64_load_data), .load_valid(c64_load_valid),
                .load_ready(c64_load_ready), .load_first(c64_load_first),
                .load_last(c64_load_last), .load_kind(c64_load_kind),
                .load_offset(c64_load_offset), .load_total(c64_load_total),
                .memory_addr(gbc_memory_addr),
                .memory_write(gbc_memory_write),
                .memory_wdata(gbc_memory_wdata),
                .memory_wstrb(gbc_memory_wstrb),
                .memory_valid(gbc_memory_valid),
                .memory_ready(gbc_memory_ready),
                .memory_rdata(gbc_memory_rdata),
                .memory_rvalid(gbc_memory_rvalid),
                .memory_fault(gbc_memory_fault),
                .media_mount(c64_media_mount),
                .media_eject(c64_media_eject),
                .media_complete(c64_media_complete),
                .media_slot(c64_media_slot), .media_kind(c64_media_kind),
                .media_read_only(c64_media_read_only),
                .media_image_size(c64_media_image_size),
                .media_generation(c64_media_generation),
                .media_complete_request_id(c64_media_complete_request_id),
                .media_complete_status(c64_media_complete_status),
                .media_complete_block_count(c64_media_complete_block_count),
                .media_complete_generation(c64_media_complete_generation),
                .media_request_valid(c64_media_request_valid),
                .media_request_write(c64_media_request_write),
                .media_request_id(c64_media_request_id),
                .media_request_lba(c64_media_request_lba),
                .media_request_block_count(c64_media_request_block_count),
                .media_request_generation(c64_media_request_generation),
                .media_write_data(c64_media_write_data),
                .media_write_data_valid(c64_media_write_data_valid),
                .media_write_data_last(c64_media_write_data_last),
                .media_write_data_ready(c64_media_write_data_ready),
                .media_state_mounted(c64_media_state_mounted),
                .media_state_dirty(c64_media_state_dirty),
                .media_state_eject_pending(c64_media_state_eject_pending),
                .core_id(c64_core_id), .ready(c64_ready),
                .load_error(c64_load_error), .cart_loaded(gbc_cart_loaded),
                .cart_size(gbc_cart_size),
                .video_r(c64_video_r), .video_g(c64_video_g),
                .video_b(c64_video_b), .video_de(c64_video_de),
                .video_hsync(c64_video_hsync),
                .video_vsync(c64_video_vsync),
                .video_valid(c64_video_valid), .audio_l(c64_audio_l),
                .audio_r(c64_audio_r), .audio_valid(c64_audio_valid)
            );

            multitini_gameboy_video_bridge #(.DYNAMIC_DISPLAY(1'b1)) video_bridge (
        .display_view_x(capture_display_view_x),.display_view_y(capture_display_view_y),
        .display_view_width(capture_display_view_width),.display_view_height(capture_display_view_height),
        .display_scale_num(capture_display_scale_num),.display_scale_den(capture_display_scale_den),

                .source_clk(c64_clk), .source_resetn(c64_aresetn),
                .source_ready(c64_ready),
                .source_r(c64_video_r), .source_g(c64_video_g),
                .source_b(c64_video_b), .source_de(c64_video_de),
                .source_vsync(c64_video_vsync),
                .source_valid(c64_video_valid),
                .pixel_clk(video_clk), .pixel_resetn(video_aresetn),
                .diagnostic_request(video_enable),
                .scan_x(video_scan_x), .scan_y(video_scan_y),
                .vblank_start(video_vblank_start),
                .viewport_x(viewport_x), .viewport_y(viewport_y),
                .viewport_width(viewport_width), .viewport_height(viewport_height),
                .machine_active(machine_video_active),
                .machine_rgb565(machine_video_rgb565)
            );

            if (ENABLE_GBC_PSRAM) begin : g_psram_active
                multitini_gameboy_psram_path psram_path_i (
                    .core_clk(c64_clk), .core_resetn(c64_aresetn),
                    .control_clk(control_clk),
                    .control_resetn(control_aresetn),
                    .idelay_ref_clk(idelay_ref_clk),
                    .idelay_resetn(idelay_aresetn),
                    .core_memory_addr(gbc_memory_addr),
                    .core_memory_write(gbc_memory_write),
                    .core_memory_wdata(gbc_memory_wdata),
                    .core_memory_wstrb(gbc_memory_wstrb),
                    .core_memory_valid(gbc_memory_valid),
                    .core_memory_ready(gbc_memory_ready),
                    .core_memory_rdata(gbc_memory_rdata),
                    .core_memory_rvalid(gbc_memory_rvalid),
                    .memory_fault(gbc_memory_fault),
                    .psram_a_io(psram_a_io), .psram_b_io(psram_b_io),
                    .psram_ce_n(psram_ce_n), .psram_clk(psram_clk)
                );
            end else begin : g_psram_inactive
                assign gbc_memory_ready = 1'b0;
                assign gbc_memory_rdata = 64'd0;
                assign gbc_memory_rvalid = 1'b0;
                assign gbc_memory_fault = 1'b0;
                assign psram_a_io = 4'hz;
                assign psram_b_io = 4'hz;
                assign psram_ce_n = 1'b1;
                assign psram_clk  = 1'b0;
            end
        end else if (ACTIVE_MACHINE == 4) begin : g_genesis_machine
            assign c64_prg_loaded=0,c64_cart_loaded=gbc_cart_loaded,c64_cart_hardware_type=0,c64_prg_run_busy=0;
            assign c64_memory_addr=0,c64_memory_write=0,c64_memory_wdata=0,c64_memory_wstrb=0;
            assign c64_memory_valid=0,c64_memory_ready=0,c64_memory_rdata=0,c64_memory_rvalid=0,c64_memory_fault=0;
            wire video_mode_240;
            assign c64_rom_loaded = {2'd0, gbc_cart_loaded};
            (* DONT_TOUCH = "yes" *) multitini_genesis_adapter #(.PAL_MODE(GENESIS_PAL_MODE)) machine_adapter (
                .core_clk(c64_clk), .reset(!c64_aresetn),
                .core_reset_request(c64_core_reset_request),
                .pause_request(core_menu_pause),
                .clear_load_error(c64_load_error_clear),
                .input_code(c64_input_code), .input_value(c64_input_value),
                .input_valid(c64_input_valid), .input_ready(c64_input_ready),
                .load_data(c64_load_data), .load_valid(c64_load_valid),
                .load_ready(c64_load_ready), .load_first(c64_load_first),
                .load_last(c64_load_last), .load_kind(c64_load_kind),
                .load_offset(c64_load_offset), .load_total(c64_load_total),
                .load_epoch(c64_load_epoch),.load_abort(c64_load_abort),.load_abort_epoch(c64_load_abort_epoch),
                .memory_addr(gbc_memory_addr),
                .memory_write(gbc_memory_write),
                .memory_wdata(gbc_memory_wdata),
                .memory_wstrb(gbc_memory_wstrb),
                .memory_valid(gbc_memory_valid),
                .memory_ready(gbc_memory_ready),
                .memory_rdata(gbc_memory_rdata),
                .memory_rvalid(gbc_memory_rvalid),
                .memory_fault(gbc_memory_fault),
                .media_mount(c64_media_mount),
                .media_eject(c64_media_eject),
                .media_complete(c64_media_complete),
                .media_slot(c64_media_slot), .media_kind(c64_media_kind),
                .media_read_only(c64_media_read_only),
                .media_image_size(c64_media_image_size),
                .media_generation(c64_media_generation),
                .media_complete_request_id(c64_media_complete_request_id),
                .media_complete_status(c64_media_complete_status),
                .media_complete_block_count(c64_media_complete_block_count),
                .media_complete_generation(c64_media_complete_generation),
                .media_request_valid(c64_media_request_valid),
                .media_request_write(c64_media_request_write),
                .media_request_id(c64_media_request_id),
                .media_request_lba(c64_media_request_lba),
                .media_request_block_count(c64_media_request_block_count),
                .media_request_generation(c64_media_request_generation),
                .media_write_data(c64_media_write_data),
                .media_write_data_valid(c64_media_write_data_valid),
                .media_write_data_last(c64_media_write_data_last),
                .media_write_data_ready(c64_media_write_data_ready),
                .media_state_mounted(c64_media_state_mounted),
                .media_state_dirty(c64_media_state_dirty),
                .media_state_eject_pending(c64_media_state_eject_pending),
                .core_id(c64_core_id), .ready(c64_ready),
                .load_error(c64_load_error), .cart_loaded(gbc_cart_loaded),
                .cart_size(gbc_cart_size),
                .video_r(c64_video_r), .video_g(c64_video_g),
                .video_b(c64_video_b), .video_de(c64_video_de),
                .video_hsync(c64_video_hsync),
                .video_vsync(c64_video_vsync),
                .video_mode_240(video_mode_240),.video_valid(c64_video_valid), .audio_l(c64_audio_l),
                .audio_r(c64_audio_r), .audio_valid(c64_audio_valid)
            );

            multitini_genesis_video_bridge video_bridge (
                .source_clk(c64_clk),.source_resetn(c64_aresetn),.source_ready(c64_ready),
                .source_ready_control(c64_ready_control),
                .source_r(c64_video_r),.source_g(c64_video_g),.source_b(c64_video_b),
                .source_de(c64_video_de),.source_vsync(c64_video_vsync),
                .source_valid(c64_video_valid),.source_mode_240(video_mode_240),
                .control_clk(control_clk),.control_resetn(control_aresetn),
                .pixel_clk(video_clk),.pixel_resetn(video_aresetn),.shared_pixel_resetn(video_control_resetn),
                .shared_pixel_running(video_pixel_running),
                .diagnostic_request(video_enable),.scan_x(video_scan_x),.scan_y(video_scan_y),
                .vblank_start(video_vblank_start),
                .display_view_x(capture_display_view_x),.display_view_y(capture_display_view_y),
                .display_view_width(capture_display_view_width),.display_view_height(capture_display_view_height),
                .display_scale_num(capture_display_scale_num),.display_scale_den(capture_display_scale_den),
                .display_pause(display_pause),.display_quiescent(genesis_source_quiescent),
                .display_h_active(display_h_active),.display_v_active(display_v_active),
                .display_h_total(display_h_total),.display_v_total(display_v_total),
                .viewport_x(viewport_x),.viewport_y(viewport_y),
                .viewport_width(viewport_width),.viewport_height(viewport_height),
                .machine_active(machine_video_active),.machine_rgb565(machine_video_rgb565),
                .capture_drops(),.capture_errors(),.read_errors(),.underruns(),
                .araddr(hp2_araddr),
                .arlen(hp2_arlen),
                .arsize(hp2_arsize),
                .arburst(hp2_arburst),
                .arvalid(hp2_arvalid),
                .arready(hp2_arready),
                .rdata(hp2_rdata),
                .rresp(hp2_rresp),
                .rlast(hp2_rlast),
                .rvalid(hp2_rvalid),
                .rready(hp2_rready),
                .awaddr(hp2_awaddr),
                .awlen(hp2_awlen),
                .awsize(hp2_awsize),
                .awburst(hp2_awburst),
                .awvalid(hp2_awvalid),
                .awready(hp2_awready),
                .wdata(hp2_wdata),
                .wstrb(hp2_wstrb),
                .wlast(hp2_wlast),
                .wvalid(hp2_wvalid),
                .wready(hp2_wready),
                .bresp(hp2_bresp),
                .bvalid(hp2_bvalid),
                .bready(hp2_bready)
            );
                multitini_gameboy_psram_path psram_path_i (
                    .core_clk(c64_clk), .core_resetn(c64_aresetn),
                    .control_clk(control_clk),
                    .control_resetn(control_aresetn),
                    .idelay_ref_clk(idelay_ref_clk),
                    .idelay_resetn(idelay_aresetn),
                    .core_memory_addr(gbc_memory_addr),
                    .core_memory_write(gbc_memory_write),
                    .core_memory_wdata(gbc_memory_wdata),
                    .core_memory_wstrb(gbc_memory_wstrb),
                    .core_memory_valid(gbc_memory_valid),
                    .core_memory_ready(gbc_memory_ready),
                    .core_memory_rdata(gbc_memory_rdata),
                    .core_memory_rvalid(gbc_memory_rvalid),
                    .memory_fault(gbc_memory_fault),
                    .psram_a_io(psram_a_io), .psram_b_io(psram_b_io),
                    .psram_ce_n(psram_ce_n), .psram_clk(psram_clk)
                );
        end else if (ACTIVE_MACHINE == 6) begin : g_nes_machine
            assign c64_prg_loaded=0,c64_cart_loaded=gbc_cart_loaded,c64_cart_hardware_type=0,c64_prg_run_busy=0;
            assign c64_memory_addr=0,c64_memory_write=0,c64_memory_wdata=0,c64_memory_wstrb=0;
            assign c64_memory_valid=0,c64_memory_ready=0,c64_memory_rdata=0,c64_memory_rvalid=0,c64_memory_fault=0;
            wire [7:0] nes_video_x,nes_video_y;
            assign c64_rom_loaded = {2'd0, gbc_cart_loaded};
            (* DONT_TOUCH = "yes" *) multitini_nes_adapter machine_adapter (
                .core_clk(c64_clk), .reset(!c64_aresetn),
                .core_reset_request(c64_core_reset_request),
                .pause_request(core_menu_pause),
                .clear_load_error(c64_load_error_clear),
                .input_code(c64_input_code), .input_value(c64_input_value),
                .input_valid(c64_input_valid), .input_ready(c64_input_ready),
                .load_data(c64_load_data), .load_valid(c64_load_valid),
                .load_ready(c64_load_ready), .load_first(c64_load_first),
                .load_last(c64_load_last), .load_kind(c64_load_kind),
                .load_offset(c64_load_offset), .load_total(c64_load_total),
                .load_epoch(c64_load_epoch),.load_abort(c64_load_abort),.load_abort_epoch(c64_load_abort_epoch),
                .memory_addr(gbc_memory_addr),
                .memory_write(gbc_memory_write),
                .memory_wdata(gbc_memory_wdata),
                .memory_wstrb(gbc_memory_wstrb),
                .memory_valid(gbc_memory_valid),
                .memory_ready(gbc_memory_ready),
                .memory_rdata(gbc_memory_rdata),
                .memory_rvalid(gbc_memory_rvalid),
                .memory_fault(gbc_memory_fault),
                .media_mount(c64_media_mount),
                .media_eject(c64_media_eject),
                .media_complete(c64_media_complete),
                .media_slot(c64_media_slot), .media_kind(c64_media_kind),
                .media_read_only(c64_media_read_only),
                .media_image_size(c64_media_image_size),
                .media_generation(c64_media_generation),
                .media_complete_request_id(c64_media_complete_request_id),
                .media_complete_status(c64_media_complete_status),
                .media_complete_block_count(c64_media_complete_block_count),
                .media_complete_generation(c64_media_complete_generation),
                .media_request_valid(c64_media_request_valid),
                .media_request_write(c64_media_request_write),
                .media_request_id(c64_media_request_id),
                .media_request_lba(c64_media_request_lba),
                .media_request_block_count(c64_media_request_block_count),
                .media_request_generation(c64_media_request_generation),
                .media_write_data(c64_media_write_data),
                .media_write_data_valid(c64_media_write_data_valid),
                .media_write_data_last(c64_media_write_data_last),
                .media_write_data_ready(c64_media_write_data_ready),
                .media_state_mounted(c64_media_state_mounted),
                .media_state_dirty(c64_media_state_dirty),
                .media_state_eject_pending(c64_media_state_eject_pending),
                .core_id(c64_core_id), .ready(c64_ready),
                .load_error(c64_load_error), .cart_loaded(gbc_cart_loaded),
                .cart_size(gbc_cart_size),
                .video_r(c64_video_r), .video_g(c64_video_g),
                .video_b(c64_video_b), .video_de(c64_video_de),
                .video_hsync(c64_video_hsync),
                .video_vsync(c64_video_vsync),
                .video_x(nes_video_x),.video_y(nes_video_y),.video_valid(c64_video_valid), .audio_l(c64_audio_l),
                .audio_r(c64_audio_r), .audio_valid(c64_audio_valid)
            );

            multitini_fixed_raster_bridge video_bridge (
                .source_clk(c64_clk),.source_resetn(c64_aresetn),.source_ready(c64_ready),
                .source_ready_control(c64_ready_control),
                .source_r(c64_video_r),.source_g(c64_video_g),.source_b(c64_video_b),
                .source_x(nes_video_x),.source_y(nes_video_y),
                .source_valid(c64_video_valid && c64_video_de),
                .control_clk(control_clk),.control_resetn(control_aresetn),
                .pixel_clk(video_clk),.pixel_resetn(video_aresetn),.shared_pixel_resetn(video_control_resetn),
                .shared_pixel_running(video_pixel_running),
                .diagnostic_request(video_enable),.scan_x(video_scan_x),.scan_y(video_scan_y),
                .vblank_start(video_vblank_start),
                .display_view_x(capture_display_view_x),.display_view_y(capture_display_view_y),
                .display_view_width(capture_display_view_width),.display_view_height(capture_display_view_height),
                .display_scale_num(capture_display_scale_num),.display_scale_den(capture_display_scale_den),
                .display_pause(display_pause),.display_quiescent(genesis_source_quiescent),
                .display_h_active(display_h_active),.display_v_active(display_v_active),
                .display_h_total(display_h_total),.display_v_total(display_v_total),
                .viewport_x(viewport_x),.viewport_y(viewport_y),
                .viewport_width(viewport_width),.viewport_height(viewport_height),
                .machine_active(machine_video_active),.machine_rgb565(machine_video_rgb565),
                .capture_drops(),.capture_errors(),.read_errors(),.underruns(),
                .araddr(hp2_araddr),
                .arlen(hp2_arlen),
                .arsize(hp2_arsize),
                .arburst(hp2_arburst),
                .arvalid(hp2_arvalid),
                .arready(hp2_arready),
                .rdata(hp2_rdata),
                .rresp(hp2_rresp),
                .rlast(hp2_rlast),
                .rvalid(hp2_rvalid),
                .rready(hp2_rready),
                .awaddr(hp2_awaddr),
                .awlen(hp2_awlen),
                .awsize(hp2_awsize),
                .awburst(hp2_awburst),
                .awvalid(hp2_awvalid),
                .awready(hp2_awready),
                .wdata(hp2_wdata),
                .wstrb(hp2_wstrb),
                .wlast(hp2_wlast),
                .wvalid(hp2_wvalid),
                .wready(hp2_wready),
                .bresp(hp2_bresp),
                .bvalid(hp2_bvalid),
                .bready(hp2_bready)
            );
                multitini_gameboy_psram_path psram_path_i (
                    .core_clk(c64_clk), .core_resetn(c64_aresetn),
                    .control_clk(control_clk),
                    .control_resetn(control_aresetn),
                    .idelay_ref_clk(idelay_ref_clk),
                    .idelay_resetn(idelay_aresetn),
                    .core_memory_addr(gbc_memory_addr),
                    .core_memory_write(gbc_memory_write),
                    .core_memory_wdata(gbc_memory_wdata),
                    .core_memory_wstrb(gbc_memory_wstrb),
                    .core_memory_valid(gbc_memory_valid),
                    .core_memory_ready(gbc_memory_ready),
                    .core_memory_rdata(gbc_memory_rdata),
                    .core_memory_rvalid(gbc_memory_rvalid),
                    .memory_fault(gbc_memory_fault),
                    .psram_a_io(psram_a_io), .psram_b_io(psram_b_io),
                    .psram_ce_n(psram_ce_n), .psram_clk(psram_clk)
                );
        end else if (ACTIVE_MACHINE == 5) begin : g_apple_iigs_machine
            wire gs_rom_loaded;
            // Memory interface v2 extensions: 4-beat line reads, and the
            // cache's registered drain level (posted writes or a request).
            wire gs_memory_burst,gs_memory_busy;
            wire [9:0] gs_video_x;
            wire [8:0] gs_video_y;
            wire gs_video_pal;
            assign c64_rom_loaded={2'd0,gs_rom_loaded};
            assign c64_prg_loaded=0,c64_cart_loaded=0,c64_cart_hardware_type=0,c64_prg_run_busy=0;
            assign gbc_cart_size=0,gbc_cart_loaded=0;
            assign gbc_memory_addr=0,gbc_memory_write=0,gbc_memory_wdata=0,gbc_memory_wstrb=0;
            assign gbc_memory_valid=0,gbc_memory_ready=0,gbc_memory_rdata=0,gbc_memory_rvalid=0,gbc_memory_fault=0;
            (* DONT_TOUCH = "yes" *) multitini_apple_iigs_adapter #(.SLOT1(1)) machine_adapter (
                .slot1_clk(slot1_clk),.slot1_reset(slot1_reset),
                .slot1_valid(slot1_valid),.slot1_ready(slot1_ready),.slot1_request(slot1_request),
                .slot1_reply_valid(slot1_reply_valid),.slot1_reply(slot1_reply),
                .printer_valid(printer_valid),.printer_byte(printer_byte),
                .clk28_source(c64_cpu_clk), .core_clk(c64_clk), .reset(!c64_aresetn),
                .core_reset_request(c64_core_reset_request),
                .pause_request(core_menu_pause),
                .clear_load_error(c64_load_error_clear),
                .input_code(c64_input_code), .input_value(c64_input_value),
                .input_valid(c64_input_valid), .input_ready(c64_input_ready),
                .load_data(c64_load_data), .load_valid(c64_load_valid),
                .load_ready(c64_load_ready), .load_first(c64_load_first),
                .load_last(c64_load_last), .load_kind(c64_load_kind),
                .load_offset(c64_load_offset), .load_total(c64_load_total),
                .load_epoch(c64_load_epoch),.load_abort(c64_load_abort),.load_abort_epoch(c64_load_abort_epoch),
                .memory_addr(c64_memory_addr),
                .memory_write(c64_memory_write),
                .memory_wdata(c64_memory_wdata),
                .memory_wstrb(c64_memory_wstrb),
                .memory_valid(c64_memory_valid),
                .memory_burst(gs_memory_burst),
                .memory_busy(gs_memory_busy),
                .memory_ready(c64_memory_ready),
                .memory_rdata(c64_memory_rdata),
                .memory_rvalid(c64_memory_rvalid),
                .memory_fault(c64_memory_fault),
                .media_mount(c64_media_mount),
                .media_eject(c64_media_eject),
                .media_complete(c64_media_complete),
                .media_slot(c64_media_slot), .media_kind(c64_media_kind),
                .media_read_only(c64_media_read_only),
                .media_image_size(c64_media_image_size),
                .media_generation(c64_media_generation),
                .media_complete_request_id(c64_media_complete_request_id),
                .media_complete_status(c64_media_complete_status),
                .media_complete_block_count(c64_media_complete_block_count),
                .media_complete_generation(c64_media_complete_generation),
                .media_request_valid(c64_media_request_valid),
                .media_request_write(c64_media_request_write),
                .media_request_id(c64_media_request_id),
                .media_request_lba(c64_media_request_lba),
                .media_request_block_count(c64_media_request_block_count),
                .media_request_generation(c64_media_request_generation),
                .media_write_data(c64_media_write_data),
                .media_write_data_valid(c64_media_write_data_valid),
                .media_write_data_last(c64_media_write_data_last),
                .media_write_data_ready(c64_media_write_data_ready),
                .media_state_mounted(c64_media_state_mounted),
                .media_state_dirty(c64_media_state_dirty),
                .media_state_eject_pending(c64_media_state_eject_pending),
                .core_id(c64_core_id), .ready(c64_ready),
                .load_error(c64_load_error), .rom_loaded(gs_rom_loaded),
                .video_r(c64_video_r), .video_g(c64_video_g),
                .video_b(c64_video_b), .video_de(c64_video_de),
                .video_hsync(c64_video_hsync),
                .video_vsync(c64_video_vsync),
                .video_x(gs_video_x),.video_y(gs_video_y),.video_pal(gs_video_pal),.video_valid(c64_video_valid), .audio_l(c64_audio_l),
                .audio_r(c64_audio_r), .audio_valid(c64_audio_valid)
            );

            multitini_apple_iigs_video_bridge video_bridge (
                .source_clk(c64_clk),.source_resetn(c64_aresetn),.source_ready(c64_ready),
                .source_ready_control(c64_ready_control),
                .source_r(c64_video_r),.source_g(c64_video_g),.source_b(c64_video_b),
                .source_valid(c64_video_valid),.source_x(gs_video_x),.source_y(gs_video_y),.source_pal(gs_video_pal),
                .control_clk(control_clk),.control_resetn(control_aresetn),
                .pixel_clk(video_clk),.pixel_resetn(video_aresetn),.shared_pixel_resetn(video_control_resetn),
                .shared_pixel_running(video_pixel_running),
                .diagnostic_request(video_enable),.scan_x(video_scan_x),.scan_y(video_scan_y),
                .vblank_start(video_vblank_start),
                .display_view_x(capture_display_view_x),.display_view_y(capture_display_view_y),
                .display_view_width(capture_display_view_width),.display_view_height(capture_display_view_height),
                .display_scale_num(capture_display_scale_num),.display_scale_den(capture_display_scale_den),
                .display_pause(display_pause),.display_quiescent(genesis_source_quiescent),
                .display_h_active(display_h_active),.display_v_active(display_v_active),
                .display_h_total(display_h_total),.display_v_total(display_v_total),
                .viewport_x(viewport_x),.viewport_y(viewport_y),
                .viewport_width(viewport_width),.viewport_height(viewport_height),
                .machine_active(machine_video_active),.machine_rgb565(machine_video_rgb565),
                .capture_drops(),.capture_errors(),.read_errors(),.underruns(),
                .araddr(hp3_araddr),
                .arlen(hp3_arlen),
                .arsize(hp3_arsize),
                .arburst(hp3_arburst),
                .arvalid(hp3_arvalid),
                .arready(hp3_arready),
                .rdata(hp3_rdata),
                .rresp(hp3_rresp),
                .rlast(hp3_rlast),
                .rvalid(hp3_rvalid),
                .rready(hp3_rready),
                .awaddr(hp3_awaddr),
                .awlen(hp3_awlen),
                .awsize(hp3_awsize),
                .awburst(hp3_awburst),
                .awvalid(hp3_awvalid),
                .awready(hp3_awready),
                .wdata(hp3_wdata),
                .wstrb(hp3_wstrb),
                .wlast(hp3_wlast),
                .wvalid(hp3_wvalid),
                .wready(hp3_wready),
                .bresp(hp3_bresp),
                .bvalid(hp3_bvalid),
                .bready(hp3_bready)
            );
            // HP2's ACLK is c64_clk in this image (create_project.tcl), so the
            // AXI master runs in the machine domain. Only the registered
            // drain level crosses to control_clk for gs_memory_quiescent.
            // Quiescence also proves the stop: it needs the control-domain
            // core reset request (the bit the status consumer masks on) and
            // its synchronized machine copy, which holds the adapter in reset.
            multitini_apple_iigs_ddr_path ddr_path_i (
                .core_clk(c64_clk),.core_resetn(c64_aresetn),
                .control_clk(control_clk),.control_resetn(control_aresetn),
                .control_reset_request(|(shell_control & MT_CONTROL_CORE_RESET_REQUEST)),
                .core_reset_request(c64_core_reset_request),
                .core_memory_addr(c64_memory_addr),.core_memory_write(c64_memory_write),
                .core_memory_wdata(c64_memory_wdata),.core_memory_wstrb(c64_memory_wstrb),
                .core_memory_valid(c64_memory_valid),.core_memory_burst(gs_memory_burst),
                .core_memory_busy(gs_memory_busy),.core_memory_ready(c64_memory_ready),
                .core_memory_rdata(c64_memory_rdata),.core_memory_rvalid(c64_memory_rvalid),
                .core_memory_fault(c64_memory_fault),.quiescent(gs_memory_quiescent),
                .araddr(hp2_araddr),.arlen(hp2_arlen),.arsize(hp2_arsize),.arburst(hp2_arburst),
                .arvalid(hp2_arvalid),.arready(hp2_arready),
                .rdata(hp2_rdata),.rresp(hp2_rresp),.rlast(hp2_rlast),.rvalid(hp2_rvalid),.rready(hp2_rready),
                .awaddr(hp2_awaddr),.awlen(hp2_awlen),.awsize(hp2_awsize),.awburst(hp2_awburst),
                .awvalid(hp2_awvalid),.awready(hp2_awready),
                .wdata(hp2_wdata),.wstrb(hp2_wstrb),.wlast(hp2_wlast),.wvalid(hp2_wvalid),.wready(hp2_wready),
                .bresp(hp2_bresp),.bvalid(hp2_bvalid),.bready(hp2_bready)
            );
            assign psram_a_io=4'hz,psram_b_io=4'hz;
            assign psram_ce_n=1'b1,psram_clk=1'b0;
        end else if (ACTIVE_MACHINE == 7) begin : g_amiga_machine
            wire gs_rom_loaded;
            // Memory interface v2 extensions: 4-beat line reads, and the
            // cache's drain level (posted writes or a request).
            wire gs_memory_busy;
            wire gs_memory_burst;
            wire [11:0] gs_video_x;
            wire [11:0] gs_video_y;
            wire amiga_frame_start,amiga_frame_alt,amiga_frame_weave;
            wire [1:0] amiga_frame_profile;
            wire [28:0] amiga_memory_addr;
            wire gs_video_pal;
            assign c64_rom_loaded={2'd0,gs_rom_loaded};
            assign c64_prg_loaded=0,c64_cart_loaded=0,c64_cart_hardware_type=0,c64_prg_run_busy=0;
            assign gbc_cart_size=0,gbc_cart_loaded=0;
            assign gbc_memory_addr=0,gbc_memory_write=0,gbc_memory_wdata=0,gbc_memory_wstrb=0;
            assign gbc_memory_valid=0,gbc_memory_ready=0,gbc_memory_rdata=0,gbc_memory_rvalid=0,gbc_memory_fault=0;
            (* DONT_TOUCH = "yes" *) multitini_amiga_adapter #(
                .AGA_PAL(AMIGA_AGA_PAL), .USE_AP68040(AMIGA_AP68040)) machine_adapter (
                .core_clk(c64_clk), .cpu_clk2x(c64_cpu_clk), .cpu_clk3x(c64_capture_clk), .reset(!c64_aresetn),
                .core_reset_request(c64_core_reset_request),
                .pause_request(core_menu_pause),
                .clear_load_error(c64_load_error_clear),
                .control_clk(control_clk),.control_resetn(control_aresetn),
                .host_write(reg_wr_en && amiga_host_wr_select),.host_command(reg_wr_data),.host_status(amiga_host_status),
                .host_block_write(reg_wr_en && amiga_block_wr_select),.host_block_read(reg_rd_en && amiga_block_rd_select),
                .host_block_address(reg_wr_addr),.host_block_read_address(reg_rd_addr),
                .host_block_ram_read_address(reg_rd_early_en ? reg_rd_early_addr[8:2]:reg_rd_addr[8:2]),
                .host_block_wstrb(reg_wr_strb),.host_block_rdata(amiga_block_rdata),
                .video_quiescent(amiga_quiet_source),.video_switch_pending(amiga_switch_source),.video_capture_mode(amiga_capture_mode),
                .input_code(c64_input_code), .input_value(c64_input_value),
                .input_valid(c64_input_valid), .input_ready(c64_input_ready),
                .load_data(c64_load_data), .load_valid(c64_load_valid),
                .load_ready(c64_load_ready), .load_first(c64_load_first),
                .load_last(c64_load_last), .load_kind(c64_load_kind),
                .load_offset(c64_load_offset), .load_total(c64_load_total),
                .load_epoch(c64_load_epoch),.load_abort(c64_load_abort),.load_abort_epoch(c64_load_abort_epoch),
                .memory_addr(amiga_memory_addr),
                .memory_write(c64_memory_write),
                .memory_wdata(c64_memory_wdata),
                .memory_wstrb(c64_memory_wstrb),
                .memory_burst(gs_memory_burst),
                .memory_valid(c64_memory_valid),
                .memory_busy(gs_memory_busy),
                .memory_ready(c64_memory_ready),
                .memory_rdata(c64_memory_rdata),
                .memory_rvalid(c64_memory_rvalid),
                .memory_fault(c64_memory_fault),
                .core_id(c64_core_id), .ready(c64_ready),
                .load_error(c64_load_error), .rom_loaded(gs_rom_loaded),
                .video_r(c64_video_r), .video_g(c64_video_g),
                .video_b(c64_video_b), .video_de(c64_video_de),
                .video_hsync(c64_video_hsync),
                .video_vsync(c64_video_vsync),
                .video_frame_start(amiga_frame_start),.video_frame_alt(amiga_frame_alt),.video_frame_profile(amiga_frame_profile),.video_frame_weave(amiga_frame_weave),.video_x(gs_video_x),.video_y(gs_video_y),.video_pal(gs_video_pal),.video_valid(c64_video_valid), .audio_l(c64_audio_l),
                .audio_r(c64_audio_r), .audio_valid(c64_audio_valid)
            );

            assign c64_media_request_valid=0,c64_media_request_write=0,c64_media_request_id=0,c64_media_request_lba=0;
            assign c64_media_request_block_count=0,c64_media_request_generation=0;
            assign c64_media_write_data=0,c64_media_write_data_valid=0,c64_media_write_data_last=0;
            assign c64_media_state_mounted=0,c64_media_state_dirty=0,c64_media_state_eject_pending=0;
            multitini_amiga_video_bridge video_bridge (
                .source_clk(c64_clk),.source_resetn(c64_aresetn),.source_ready(c64_ready),
                .source_ready_control(c64_ready_control),
                .source_r(c64_video_r),.source_g(c64_video_g),.source_b(c64_video_b),
                .source_frame_start(amiga_frame_start),.source_frame_alt(amiga_frame_alt),.source_frame_weave(amiga_frame_weave),
                .source_frame_profile(amiga_frame_profile),
                .source_alt(amiga_profile_control==1),.source_profile(amiga_profile_control),.source_alt_control(),.source_profile_control(),.source_valid(c64_video_valid),.source_x(gs_video_x),.source_y(gs_video_y),.source_pal(gs_video_pal),
                .control_clk(control_clk),.control_resetn(control_aresetn),
                .pixel_clk(video_clk),.pixel_resetn(amiga_video_resetn),.shared_pixel_resetn(video_control_resetn),
                .shared_pixel_running(video_pixel_running),
                .diagnostic_request(video_enable),.scan_x(video_scan_x),.scan_y(video_scan_y),
                .vblank_start(video_vblank_start),
                .display_view_x(capture_display_view_x),.display_view_y(capture_display_view_y),
                .display_view_width(capture_display_view_width),.display_view_height(capture_display_view_height),
                .display_scale_num(capture_display_scale_num),.display_scale_den(capture_display_scale_den),
                .display_pause(effective_display_pause),.display_quiescent(genesis_source_quiescent),
                // The intermediate native image includes all 1280 samples,
                // even when the final HDMI view is only 1024/1200 pixels.
                .display_h_active(amiga_profile_pixel==2 && display_h_active<1280 ? 12'd1280:display_h_active),.display_v_active(display_v_active),
                .display_h_total(display_h_total),.display_v_total(display_v_total),
                .viewport_x(viewport_x),.viewport_y(viewport_y),
                .viewport_width(viewport_width),.viewport_height(viewport_height),
                .machine_active(machine_video_active),.machine_rgb565(machine_video_rgb565),
                .capture_drops(),.capture_errors(),.read_errors(),.underruns(),
                .araddr(hp3_araddr),
                .arlen(hp3_arlen),
                .arsize(hp3_arsize),
                .arburst(hp3_arburst),
                .arvalid(hp3_arvalid),
                .arready(hp3_arready),
                .rdata(hp3_rdata),
                .rresp(hp3_rresp),
                .rlast(hp3_rlast),
                .rvalid(hp3_rvalid),
                .rready(hp3_rready),
                .awaddr(hp3_awaddr),
                .awlen(hp3_awlen),
                .awsize(hp3_awsize),
                .awburst(hp3_awburst),
                .awvalid(hp3_awvalid),
                .awready(hp3_awready),
                .wdata(hp3_wdata),
                .wstrb(hp3_wstrb),
                .wlast(hp3_wlast),
                .wvalid(hp3_wvalid),
                .wready(hp3_wready),
                .bresp(hp3_bresp),
                .bvalid(hp3_bvalid),
                .bready(hp3_bready)
            );
            // HP2's ACLK is c64_clk in this image (create_project.tcl), so the
            // AXI master runs in the machine domain. Only the registered
            // drain level crosses to control_clk for gs_memory_quiescent.
            // Quiescence also proves the stop: it needs the control-domain
            // core reset request (the bit the status consumer masks on) and
            // its synchronized machine copy, which holds the adapter in reset.
            multitini_amiga_ddr_path ddr_path_i (
                .core_clk(c64_clk),.core_resetn(c64_aresetn),
                .control_clk(control_clk),.control_resetn(control_aresetn),
                .control_reset_request(|(shell_control & MT_CONTROL_CORE_RESET_REQUEST)),
                .core_reset_request(c64_core_reset_request),
                .core_memory_addr(amiga_memory_addr),.core_memory_write(c64_memory_write),
                .core_memory_wdata(c64_memory_wdata),.core_memory_wstrb(c64_memory_wstrb),
                .core_memory_valid(c64_memory_valid),.core_memory_burst(gs_memory_burst),
                .core_memory_busy(gs_memory_busy),.core_memory_ready(c64_memory_ready),
                .core_memory_rdata(c64_memory_rdata),.core_memory_rvalid(c64_memory_rvalid),
                .core_memory_fault(c64_memory_fault),.quiescent(gs_memory_quiescent),
                .araddr(hp2_araddr),.arlen(hp2_arlen),.arsize(hp2_arsize),.arburst(hp2_arburst),
                .arvalid(hp2_arvalid),.arready(hp2_arready),
                .rdata(hp2_rdata),.rresp(hp2_rresp),.rlast(hp2_rlast),.rvalid(hp2_rvalid),.rready(hp2_rready),
                .awaddr(hp2_awaddr),.awlen(hp2_awlen),.awsize(hp2_awsize),.awburst(hp2_awburst),
                .awvalid(hp2_awvalid),.awready(hp2_awready),
                .wdata(hp2_wdata),.wstrb(hp2_wstrb),.wlast(hp2_wlast),.wvalid(hp2_wvalid),.wready(hp2_wready),
                .bresp(hp2_bresp),.bvalid(hp2_bvalid),.bready(hp2_bready)
            );
            assign psram_a_io=4'hz,psram_b_io=4'hz;
            assign psram_ce_n=1'b1,psram_clk=1'b0;
        end else if (ACTIVE_MACHINE == 3) begin : g_vectrex_machine
            wire [18:0] pixel_address;
            wire [7:0] pixel_intensity;
            wire [9:0] source_x, source_y;
            wire [15:0] overlay_rgba;
            wire [4:0] overlay_frame_config;
            wire overlay_valid, overlay_load_ready, machine_load_ready;
            wire overlay_load_select=c64_load_kind==8'h45;
            assign c64_load_ready=overlay_load_select ? overlay_load_ready : machine_load_ready;
            wire bios_loaded, cart_loaded;
            wire [31:0] drawn_lines, overflow_count;
            multitini_vectrex_machine machine_adapter (
                .clk(c64_clk),.reset(!c64_aresetn),
                .core_reset_request(c64_core_reset_request),.pause_request(core_menu_pause),
                .clear_load_error(c64_load_error_clear),
                .input_code(c64_input_code),.input_value(c64_input_value),
                .input_valid(c64_input_valid),.input_ready(c64_input_ready),
                .load_data(c64_load_data),.load_kind(c64_load_kind),
                .load_valid(c64_load_valid && !overlay_load_select),.load_ready(machine_load_ready),
                .load_first(c64_load_first),.load_last(c64_load_last),
                .load_offset(c64_load_offset),.load_total(c64_load_total),
                .load_abort(c64_load_abort),.load_abort_epoch(c64_load_abort_epoch),
                .load_epoch(c64_load_epoch),
                .ready(c64_ready),.core_id(c64_core_id),.load_error(c64_load_error),
                .bios_loaded(bios_loaded),.cart_loaded(cart_loaded),
                .audio_l(c64_audio_l),.audio_r(c64_audio_r),.audio_valid(c64_audio_valid),
                .pixel_clk(video_clk),.pixel_address(pixel_address),
                .pixel_intensity(pixel_intensity),.drawn_lines(drawn_lines),
                .overflow_count(overflow_count),
                .debug_cpu_address(),.debug_cpu_read(),.debug_cpu_write(),.debug_cpu_data(),
                .debug_beam_x(),.debug_beam_y(),.debug_beam_valid(),
                .debug_beam_intensity(),.debug_beam_blank()
            );
            multitini_vectrex_video_bridge #(.DYNAMIC_DISPLAY(1'b1)) video_bridge (
        .display_view_x(capture_display_view_x),.display_view_y(capture_display_view_y),
        .display_view_width(capture_display_view_width),.display_view_height(capture_display_view_height),
        .display_scale_num(capture_display_scale_num),.display_scale_den(capture_display_scale_den),

                .pixel_clk(video_clk),.pixel_resetn(video_aresetn),.source_ready(c64_ready),
                .scan_x(video_scan_x),.scan_y(video_scan_y),.vblank_start(video_vblank_start),
                .pixel_address(pixel_address),.pixel_intensity(pixel_intensity),
                .overlay_rgba(overlay_rgba),.overlay_valid(overlay_valid),.video_config(overlay_frame_config),
                .source_x(source_x),.source_y(source_y),
                .viewport_x(viewport_x), .viewport_y(viewport_y),
                .viewport_width(viewport_width), .viewport_height(viewport_height),
                .machine_active(machine_video_active),.machine_rgb565(machine_video_rgb565)
            );
            multitini_vectrex_overlay overlay_i (
                .clk(c64_clk),.capture_clk(c64_capture_clk),.resetn(c64_aresetn),
                .control_clk(control_clk),.control_resetn(control_aresetn),.video_config(vectrex_video_config),
                .control_pixel_running(video_running_control),
                .pixel_clk(video_clk),.pixel_resetn(video_aresetn),.vblank_start(video_vblank_start),
                .source_x(source_x),.source_y(source_y),.pixel_rgba(overlay_rgba),.pixel_valid(overlay_valid),
                .frame_config(overlay_frame_config),
                .load_data(c64_load_data),.load_valid(c64_load_valid && overlay_load_select),
                .load_ready(overlay_load_ready),.load_first(c64_load_first),.load_last(c64_load_last),
                .load_offset(c64_load_offset),.load_total(c64_load_total),.load_epoch(c64_load_epoch),
                .load_abort(c64_load_abort && c64_load_abort_kind==8'h45),.load_abort_epoch(c64_load_abort_epoch),
                .transport_abort(c64_load_abort),
                .loaded(vectrex_overlay_loaded),.error(vectrex_overlay_error),
                .psram_a_io(psram_a_io),.psram_b_io(psram_b_io),.psram_ce_n(psram_ce_n),.psram_clk(psram_clk)
            );
            assign c64_rom_loaded={1'b0,cart_loaded,bios_loaded};
            assign c64_cart_loaded=cart_loaded;
            assign c64_prg_loaded=1'b0;
            assign c64_cart_hardware_type=8'd0;
            assign c64_prg_run_busy=1'b0;
            assign c64_video_r=8'd0; assign c64_video_g=8'd0; assign c64_video_b=8'd0;
            assign c64_video_de=1'b0;assign c64_video_hsync=1'b0;
            assign c64_video_vsync=1'b0;assign c64_video_valid=1'b0;
            assign c64_media_request_valid=1'b0;assign c64_media_request_write=1'b0;
            assign c64_media_request_id=32'd0;assign c64_media_request_lba=32'd0;
            assign c64_media_request_block_count=16'd0;assign c64_media_request_generation=32'd0;
            assign c64_media_write_data=8'd0;assign c64_media_write_data_valid=1'b0;
            assign c64_media_write_data_last=1'b0;assign c64_media_state_mounted=1'b0;
            assign c64_media_state_dirty=1'b0;assign c64_media_state_eject_pending=1'b0;
            assign c64_memory_addr=24'd0;assign c64_memory_write=1'b0;
            assign c64_memory_wdata=64'd0;assign c64_memory_wstrb=8'd0;
            assign c64_memory_valid=1'b0;assign c64_memory_ready=1'b0;
            assign c64_memory_rdata=64'd0;assign c64_memory_rvalid=1'b0;
            assign c64_memory_fault=1'b0;
            assign gbc_cart_size=32'd0;assign gbc_cart_loaded=1'b0;
            assign gbc_memory_addr=24'd0;assign gbc_memory_write=1'b0;
            assign gbc_memory_wdata=64'd0;assign gbc_memory_wstrb=8'd0;
            assign gbc_memory_valid=1'b0;assign gbc_memory_ready=1'b0;
            assign gbc_memory_rdata=64'd0;assign gbc_memory_rvalid=1'b0;
            assign gbc_memory_fault=1'b0;
        end else if (ACTIVE_MACHINE == 8 || ACTIVE_MACHINE == 9) begin : g_fixed_raster_machine
            wire [11:0] native_x,native_y;
            if (ACTIVE_MACHINE == 8) begin : g_zx_spectrum
                assign c64_core_id=32'h5a585350;
                reg [2:0] tape_config, tape_config_sent, tape_config_core;
                reg tape_config_sent_valid;
                wire [2:0] tape_config_received;
                wire tape_core_resetn_control, tape_config_ready, tape_config_valid;
                wire tape_config_pending = tape_core_resetn_control &&
                    (!tape_config_sent_valid || tape_config != tape_config_sent);
                assign spectrum_tape_rdata = MT_SPECTRUM_TAPE_SIGNATURE | MT_SPECTRUM_TAPE_TZX |
                    {29'd0, tape_config};
                always @(posedge control_clk) begin
                    if (!control_aresetn) begin
                        tape_config <= 0;
                        tape_config_sent <= 0;
                        tape_config_sent_valid <= 0;
                    end else begin
                        if (reg_wr_en && spectrum_tape_wr_select && reg_wr_strb[0])
                            tape_config <= reg_wr_data[2:0];
                        if (!tape_core_resetn_control) tape_config_sent_valid <= 0;
                        else if (tape_config_pending && tape_config_ready) begin
                            tape_config_sent <= tape_config;
                            tape_config_sent_valid <= 1;
                        end
                    end
                end
                always @(posedge c64_clk) begin
                    if (!c64_aresetn) tape_config_core <= 0;
                    else if (tape_config_valid) tape_config_core <= tape_config_received;
                end
                cdc_bit_sync tape_core_reset_sync (
                    .clk(control_clk), .resetn(control_aresetn),
                    .din(c64_aresetn), .dout(tape_core_resetn_control));
                multitini_async_mailbox #(.WIDTH(3)) tape_config_sync (
                    .src_clk(control_clk), .src_resetn(control_aresetn),
                    .src_data(tape_config), .src_valid(tape_config_pending), .src_ready(tape_config_ready),
                    .dst_clk(c64_clk), .dst_resetn(c64_aresetn),
                    .dst_data(tape_config_received), .dst_valid(tape_config_valid), .dst_ready(1'b1));
                (* DONT_TOUCH = "yes" *) multitini_zx_spectrum_adapter machine_adapter(
                    .core_clk(c64_clk),.reset(!c64_aresetn),
                    .core_reset_request(c64_core_reset_request),.pause_request(core_menu_pause),
                    .clear_load_error(c64_load_error_clear),
                    .tape_speed(tape_config_core[1:0]),.stock_tape_rom(tape_config_core[2]),
                    .input_code(c64_input_code),.input_value(c64_input_value),
                    .input_valid(c64_input_valid),.input_ready(c64_input_ready),
                    .load_kind(c64_load_kind),.load_offset(c64_load_offset),.load_total(c64_load_total),
                    .load_data(c64_load_data),.load_valid(c64_load_valid),.load_ready(c64_load_ready),
                    .load_first(c64_load_first),.load_last(c64_load_last),.load_epoch(c64_load_epoch),
                    .load_abort(c64_load_abort),.load_abort_epoch(c64_load_abort_epoch),
                    .ready(c64_ready),.load_error(c64_load_error),.rom_loaded(c64_rom_loaded),
                    .video_r(c64_video_r),.video_g(c64_video_g),.video_b(c64_video_b),
                    .video_x(native_x),.video_y(native_y),.video_valid(c64_video_valid),
                    .audio_l(c64_audio_l),.audio_r(c64_audio_r),.audio_valid(c64_audio_valid));
            end else begin : g_atari_xt
                assign c64_core_id=32'h41383030;
                wire sio_event_valid,sio_event_ready,sio_reply_valid,sio_reply_ready,sio_reset;
                wire [17:0] sio_event_data;
                wire [16:0] sio_reply_data;
                (* DONT_TOUCH = "yes" *) multitini_atari_xt_adapter #(
                    .EXTENDED_RAM(ATARI_320XE), .VCOUNT_COMPAT(ATARI_VCOUNT_COMPAT)) machine_adapter(
                    .core_clk(c64_clk),.reset(!c64_aresetn),
                    .core_reset_request(c64_core_reset_request),.pause_request(core_menu_pause),
                    .clear_load_error(c64_load_error_clear),
                    .input_code(c64_input_code),.input_value(c64_input_value),
                    .input_valid(c64_input_valid),.input_ready(c64_input_ready),
                    .load_kind(c64_load_kind),.load_offset(c64_load_offset),.load_total(c64_load_total),
                    .load_data(c64_load_data),.load_valid(c64_load_valid),.load_ready(c64_load_ready),
                    .load_first(c64_load_first),.load_last(c64_load_last),.load_epoch(c64_load_epoch),
                    .load_abort(c64_load_abort),.load_abort_epoch(c64_load_abort_epoch),
                    .ready(c64_ready),.load_error(c64_load_error),.rom_loaded(c64_rom_loaded),
                    .video_r(c64_video_r),.video_g(c64_video_g),.video_b(c64_video_b),
                    .video_x(native_x),.video_y(native_y),.video_valid(c64_video_valid),
                    .audio_l(c64_audio_l),.audio_r(c64_audio_r),.audio_valid(c64_audio_valid),
                    .sio_event_valid(sio_event_valid),.sio_event_data(sio_event_data),.sio_event_ready(sio_event_ready),
                    .sio_reply_valid(sio_reply_valid),.sio_reply_data(sio_reply_data),.sio_reply_ready(sio_reply_ready),
                    .sio_reset(sio_reset));
                multitini_atari_sio_transport sio_transport(
                    .control_clk(control_clk),.control_resetn(control_aresetn),
                    .reg_wr_en(reg_wr_en && atari_sio_wr_select),.reg_rd_en(reg_rd_en && atari_sio_rd_select),
                    .reg_wr_addr(reg_wr_addr[11:0]),.reg_rd_addr(reg_rd_addr[11:0]),
                    .reg_wr_strb(reg_wr_strb),.reg_wr_data(reg_wr_data),.reg_rd_data(atari_sio_rdata),
                    .core_clk(c64_clk),.core_resetn(c64_aresetn),.guest_reset(sio_reset),
                    .event_valid(sio_event_valid),.event_data(sio_event_data),.event_ready(sio_event_ready),
                    .reply_valid(sio_reply_valid),.reply_data(sio_reply_data),.reply_ready(sio_reply_ready));
            end

            multitini_fixed_raster_bridge #(.WIDTH(NATIVE_FRAME_WIDTH),.HEIGHT(NATIVE_FRAME_HEIGHT),
                .COORD_BITS(12)) video_bridge(
                .source_clk(c64_clk),.source_resetn(c64_aresetn),.source_ready(c64_ready),
                .source_ready_control(c64_ready_control),
                .source_r(c64_video_r),.source_g(c64_video_g),.source_b(c64_video_b),
                .source_x(native_x),.source_y(native_y),.source_valid(c64_video_valid),
                .control_clk(control_clk),.control_resetn(control_aresetn),
                .pixel_clk(video_clk),.pixel_resetn(video_aresetn),.shared_pixel_resetn(video_control_resetn),
                .shared_pixel_running(video_pixel_running),
                .diagnostic_request(video_enable),.scan_x(video_scan_x),.scan_y(video_scan_y),
                .vblank_start(video_vblank_start),
                .display_view_x(capture_display_view_x),.display_view_y(capture_display_view_y),
                .display_view_width(capture_display_view_width),.display_view_height(capture_display_view_height),
                .display_scale_num(capture_display_scale_num),.display_scale_den(capture_display_scale_den),
                .display_pause(display_pause),.display_quiescent(genesis_source_quiescent),
                .display_h_active(display_h_active),.display_v_active(display_v_active),
                .display_h_total(display_h_total),.display_v_total(display_v_total),
                .viewport_x(viewport_x),.viewport_y(viewport_y),
                .viewport_width(viewport_width),.viewport_height(viewport_height),
                .machine_active(machine_video_active),.machine_rgb565(machine_video_rgb565),
                .capture_drops(),.capture_errors(),.read_errors(),.underruns(),
                .araddr(hp2_araddr),.arlen(hp2_arlen),.arsize(hp2_arsize),.arburst(hp2_arburst),
                .arvalid(hp2_arvalid),.arready(hp2_arready),
                .rdata(hp2_rdata),.rresp(hp2_rresp),.rlast(hp2_rlast),.rvalid(hp2_rvalid),.rready(hp2_rready),
                .awaddr(hp2_awaddr),.awlen(hp2_awlen),.awsize(hp2_awsize),.awburst(hp2_awburst),
                .awvalid(hp2_awvalid),.awready(hp2_awready),
                .wdata(hp2_wdata),.wstrb(hp2_wstrb),.wlast(hp2_wlast),.wvalid(hp2_wvalid),.wready(hp2_wready),
                .bresp(hp2_bresp),.bvalid(hp2_bvalid),.bready(hp2_bready));

            assign c64_video_de=c64_video_valid,c64_video_hsync=0,c64_video_vsync=0;
            assign c64_media_request_valid=0,c64_media_request_write=0,c64_media_request_id=0;
            assign c64_media_request_lba=0,c64_media_request_block_count=0,c64_media_request_generation=0;
            assign c64_media_write_data=0,c64_media_write_data_valid=0,c64_media_write_data_last=0;
            assign c64_media_state_mounted=0,c64_media_state_dirty=0,c64_media_state_eject_pending=0;
            assign c64_prg_loaded=0,c64_cart_loaded=0,c64_cart_hardware_type=0,c64_prg_run_busy=0;
            assign c64_memory_addr=0,c64_memory_write=0,c64_memory_wdata=0,c64_memory_wstrb=0;
            assign c64_memory_valid=0,c64_memory_ready=0,c64_memory_rdata=0,c64_memory_rvalid=0,c64_memory_fault=0;
            assign gbc_cart_size=0,gbc_cart_loaded=0;
            assign gbc_memory_addr=0,gbc_memory_write=0,gbc_memory_wdata=0,gbc_memory_wstrb=0;
            assign gbc_memory_valid=0,gbc_memory_ready=0,gbc_memory_rdata=0,gbc_memory_rvalid=0,gbc_memory_fault=0;
            assign psram_a_io=4'hz,psram_b_io=4'hz,psram_ce_n=1'b1,psram_clk=1'b0;
        end else begin : g_supervisor_shell
            // The boot shell owns the shared control/UI/video plumbing but
            // deliberately contains no machine. Every core is loaded from an
            // SD package by the supervisor firmware.
            assign viewport_x=0, viewport_y=0, viewport_width=0, viewport_height=0;
            assign c64_core_id = 32'd0;
            assign c64_ready = 1'b0;
            assign c64_load_error = 1'b0;
            assign c64_rom_loaded = 3'd0;
            assign c64_load_ready = 1'b0;
            assign c64_input_ready = 1'b0;

            assign c64_media_request_valid = 1'b0;
            assign c64_media_request_write = 1'b0;
            assign c64_media_request_id = 32'd0;
            assign c64_media_request_lba = 32'd0;
            assign c64_media_request_block_count = 16'd0;
            assign c64_media_request_generation = 32'd0;
            assign c64_media_write_data = 8'd0;
            assign c64_media_write_data_valid = 1'b0;
            assign c64_media_write_data_last = 1'b0;
            assign c64_media_state_mounted = 1'b0;
            assign c64_media_state_dirty = 1'b0;
            assign c64_media_state_eject_pending = 1'b0;

            assign c64_prg_loaded = 1'b0;
            assign c64_cart_loaded = 1'b0;
            assign c64_cart_hardware_type = 8'd0;
            assign c64_prg_run_busy = 1'b0;
            assign c64_video_r = 8'd0;
            assign c64_video_g = 8'd0;
            assign c64_video_b = 8'd0;
            assign c64_video_de = 1'b0;
            assign c64_video_hsync = 1'b0;
            assign c64_video_vsync = 1'b0;
            assign c64_video_valid = 1'b0;
            assign c64_audio_l = 24'sd0;
            assign c64_audio_r = 24'sd0;
            assign c64_audio_valid = 1'b0;
            assign machine_video_active = 1'b0;
            assign machine_video_rgb565 = 16'd0;

            assign c64_memory_addr = 24'd0;
            assign c64_memory_write = 1'b0;
            assign c64_memory_wdata = 64'd0;
            assign c64_memory_wstrb = 8'd0;
            assign c64_memory_valid = 1'b0;
            assign c64_memory_ready = 1'b0;
            assign c64_memory_rdata = 64'd0;
            assign c64_memory_rvalid = 1'b0;
            assign c64_memory_fault = 1'b0;
            assign gbc_cart_size = 32'd0;
            assign gbc_cart_loaded = 1'b0;
            assign gbc_memory_addr = 24'd0;
            assign gbc_memory_write = 1'b0;
            assign gbc_memory_wdata = 64'd0;
            assign gbc_memory_wstrb = 8'd0;
            assign gbc_memory_valid = 1'b0;
            assign gbc_memory_ready = 1'b0;
            assign gbc_memory_rdata = 64'd0;
            assign gbc_memory_rvalid = 1'b0;
            assign gbc_memory_fault = 1'b0;

            assign psram_a_io = 4'hz;
            assign psram_b_io = 4'hz;
            assign psram_ce_n = 1'b1;
            assign psram_clk = 1'b0;
        end
    endgenerate

    generate if(ACTIVE_MACHINE!=9)begin : g_no_atari_sio
        assign atari_sio_rdata=32'd0;
    end endgenerate
    generate if (ACTIVE_MACHINE != 8) begin : g_no_spectrum_tape
        assign spectrum_tape_rdata = 32'd0;
    end endgenerate
    generate if(!NATIVE_SOURCE_DDR)begin : g_no_source_ddr
        assign genesis_source_quiescent=1'b1;
    end endgenerate
    // Send each complete physical profile as one coherent payload. Native
    // modes 0/1 share the base pool; 2 uses ALT and 3 opts into wide DDR slots.
    // The host keeps every DDR owner paused through both mailbox round trips
    // and the registered pixel geometry snapshots (DISPLAY_COMMIT).
    always @(posedge c64_clk)
        if(!c64_aresetn)amiga_profile_source<=0;
        else amiga_profile_source<=amiga_capture_mode==3 ? 2'd2:amiga_capture_mode==2 ? 2'd1:2'd0;
    multitini_async_mailbox #(.WIDTH(2),.DRAIN_ON_RESET(1'b1)) amiga_profile_to_control(
        .src_clk(c64_clk),.src_resetn(c64_aresetn),.src_data(amiga_profile_source),.src_valid(1'b1),.src_ready(),
        .dst_clk(control_clk),.dst_resetn(control_aresetn),.dst_data(amiga_profile_control_payload),
        .dst_valid(amiga_profile_control_valid),.dst_ready(1'b1));
    always @(posedge control_clk)
        if(!control_aresetn)amiga_profile_control<=0;
        else if(amiga_profile_control_valid)amiga_profile_control<=amiga_profile_control_payload;
    multitini_async_mailbox #(.WIDTH(2),.DRAIN_ON_RESET(1'b1)) amiga_profile_to_pixel(
        .src_clk(control_clk),.src_resetn(control_aresetn),.src_data(amiga_profile_control),.src_valid(1'b1),.src_ready(),
        .dst_clk(video_clk),.dst_resetn(video_control_resetn),.dst_data(amiga_profile_pixel_payload),
        .dst_valid(amiga_profile_pixel_valid),.dst_ready(1'b1));
    always @(posedge video_clk)
        if(!video_control_resetn)amiga_profile_pixel<=0;
        else if(amiga_profile_pixel_valid)amiga_profile_pixel<=amiga_profile_pixel_payload;
    cdc_bit_sync amiga_stop_to_control(.clk(control_clk),.resetn(control_aresetn),.din(amiga_switch_source),.dout(amiga_switch_control));
    cdc_bit_sync amiga_stop_to_pixel(.clk(video_clk),.resetn(video_control_resetn),.din(amiga_switch_control),.dout(amiga_switch_pixel));
    // Settle the control-domain owners' reconvergent status before crossing.
    // A combinational FIFO reset-busy path must not feed a synchronizer.
    reg amiga_quiet_control=0;
    always @(posedge control_clk)
        if(!control_aresetn)amiga_quiet_control<=0;
        else amiga_quiet_control<=genesis_source_quiescent && framebuffer_display_quiescent && amiga_switch_control;
    cdc_bit_sync amiga_quiet_to_source(.clk(c64_clk),.resetn(c64_aresetn),
        .din(amiga_quiet_control),.dout(amiga_quiet_source));
    generate if(ACTIVE_MACHINE!=7)begin:g_no_amiga_host
        assign amiga_host_status=0;
        assign amiga_block_rdata=0;
        assign amiga_capture_mode=0,amiga_switch_source=0;
    end endgenerate
    generate if(ACTIVE_MACHINE!=0)begin : g_no_c64_ddr
        assign c64_reu_memory_quiescent=1'b1;
        assign c64_cpu_status=0, c64_ua_status=0, c64_ua_fetches=0, c64_reu_misses=0;
        assign c64_ram_peek_status=0, c64_reu_host_status=0;
        assign c64_iec_status=0,c64_iec_rx=0;
        assign c64_ef_journal=0;
    end endgenerate
    generate if(ACTIVE_MACHINE!=0 && !NATIVE_SOURCE_DDR)begin : g_no_machine_ddr
        assign hp2_araddr=0,hp2_arlen=0,hp2_arsize=3'd3,hp2_arburst=2'd1,hp2_arvalid=0,hp2_rready=1;
        assign hp2_awaddr=0,hp2_awlen=0,hp2_awsize=3'd3,hp2_awburst=2'd1,hp2_awvalid=0;
        assign hp2_wdata=0,hp2_wstrb=0,hp2_wlast=0,hp2_wvalid=0,hp2_bready=1;
    end endgenerate

    generate if(ACTIVE_MACHINE!=5 && ACTIVE_MACHINE!=7)begin : g_no_apple_iigs_ddr
        assign gs_memory_quiescent=1'b1;
    end endgenerate
    generate if(ACTIVE_MACHINE!=5 && ACTIVE_MACHINE!=0 && ACTIVE_MACHINE!=7)begin : g_no_hp3_ddr
        assign hp3_araddr=0,hp3_arlen=0,hp3_arsize=3'd3,hp3_arburst=2'd1,hp3_arvalid=0,hp3_rready=1;
        assign hp3_awaddr=0,hp3_awlen=0,hp3_awsize=3'd3,hp3_awburst=2'd1,hp3_awvalid=0;
        assign hp3_wdata=0,hp3_wstrb=0,hp3_wlast=0,hp3_wvalid=0,hp3_bready=1;
    end endgenerate

    cdc_bit_sync video_enable_sync (
        .clk(video_clk), .resetn(video_aresetn),
        .din(|(shell_control &
               multitini_regs_pkg::MT_CONTROL_VIDEO_TEST_ENABLE)),
        .dout(video_enable)
    );

    multitini_text_overlay #(.DYNAMIC_DISPLAY(1'b1)) text_overlay (
        .display_h_active(display_h_active),.display_h_total(display_h_total),
        .display_v_active(display_v_active),.display_v_total(display_v_total),
        .control_clk(control_clk), .control_resetn(control_aresetn),
        .vram_wr_en(ui_vram_wr_en), .vram_wr_addr(reg_wr_addr),
        .vram_wr_data(reg_wr_data), .vram_wr_strb(reg_wr_strb),
        .commit_valid(ui_submit), .commit_visible(ui_commit_visible),
        .commit_bank(ui_commit_bank), .commit_ready(ui_submit_ready),
        .commit_dense(ui_commit_dense),
        .active_visible_control(ui_active_visible_control),
        .active_bank_control(ui_active_bank_control),
        .active_dense_control(ui_active_dense_control),
        .pixel_clk(video_clk), .pixel_resetn(video_aresetn),
        .scan_x(video_scan_x), .scan_y(video_scan_y),
        .vblank_start(video_vblank_start),
        .pixel_opaque(ui_pixel_opaque), .pixel_rgb565(ui_pixel_rgb565)
    );

    multitini_border_config border_settings (
        .control_clk(control_clk), .control_resetn(control_aresetn),
        .requested_config(border_config),
        .pixel_clk(video_clk), .pixel_resetn(video_aresetn),
        .vblank_start(video_vblank_start), .frame_config(frame_border_config),
        .control_pixel_running(video_running_control)
    );
    multitini_border_overlay #(.DYNAMIC_DISPLAY(1'b1),.SIGNED_VIEWPORT(1'b1)) border_overlay (
        .display_h_active(display_h_active),.display_h_total(display_h_total),
        .display_v_active(display_v_active),.display_v_total(display_v_total),
        .pixel_clk(video_clk), .resetn(video_aresetn),
        .scan_x(video_scan_x), .scan_y(video_scan_y),
        .frame_config(frame_border_config),
        .viewport_x(display_view_x), .viewport_y(display_view_y),
        .viewport_width(display_view_width), .viewport_height(display_view_height),
        .pixel_opaque(border_pixel_opaque), .pixel_rgb565(border_pixel_rgb565)
    );
    // One PS-reset crossing serves every native-video mailbox in this domain.
    // Independent reset synchronizers could release related protocols on
    // different pixel cycles and are rejected by the strict CDC fan-out gate.
    (* ASYNC_REG = "TRUE" *) reg [2:0] video_control_release;
    always @(posedge video_clk or negedge control_aresetn)
        if(!control_aresetn)video_control_release<=0;
        else video_control_release<={video_control_release[1:0],1'b1};
    assign video_control_resetn=video_control_release[2];
    multitini_video_framebuffer #(
        .DYNAMIC_DISPLAY(1'b1),
        .SHARED_PIXEL_RESET(1'b1),
        .ENABLE_FRAME_EFFECTS(!AMIGA_AP68040),.IIGS_FLOOD(ACTIVE_MACHINE==5),
        .ALT_WIDTH(ACTIVE_MACHINE==7 ? 724 : NATIVE_FRAME_WIDTH),.ALT_HEIGHT(ACTIVE_MACHINE==7 ? 566 : NATIVE_FRAME_HEIGHT),
        .WIDE_WIDTH(ACTIVE_MACHINE==7 ? 1280 : NATIVE_FRAME_WIDTH),.WIDE_HEIGHT(ACTIVE_MACHINE==7 ? 512 : NATIVE_FRAME_HEIGHT),
        .WIDE_SLOT_SHIFT(ACTIVE_MACHINE==7 ? 21 : 20),
        .WIDE_CAPTURE_BASE(32'h22000000),.WIDE_OUTPUT_BASE(ACTIVE_MACHINE==7 ? 32'h22800000:32'h22400000),
        .WIDE_HISTORY_BASE(ACTIVE_MACHINE==7 ? 32'h23000000:32'h22800000),.WIDE_HISTORY_BYTES(ACTIVE_MACHINE==7 ? 4194304:2097152),
        .WIDTH(NATIVE_FRAME_WIDTH),.HEIGHT(NATIVE_FRAME_HEIGHT),
        .VIEW_X(ACTIVE_MACHINE==1 ? 480 : ACTIVE_MACHINE==3 ? 555 : ACTIVE_MACHINE==4 ? 320 : ACTIVE_MACHINE==7 ? 320 : ACTIVE_MACHINE==5 ? 128 : ACTIVE_MACHINE==6 ? 448 : ACTIVE_MACHINE==9 ? 192 : C64_NTSC_MODE ? 152 : 196),
        .VIEW_Y(ACTIVE_MACHINE==1 ? 108 : ACTIVE_MACHINE==3 ? 0 : ACTIVE_MACHINE==4 ? 60 : ACTIVE_MACHINE==7 ? 28 : ACTIVE_MACHINE==5 ? 44 : (ACTIVE_MACHINE==6 || ACTIVE_MACHINE==9) ? 60 : C64_NTSC_MODE ? 40 : 0),
        .SCALE_NUM(ACTIVE_MACHINE==1 ? 6 : ACTIVE_MACHINE==3 ? 3 : ACTIVE_MACHINE==7 ? 2 : ACTIVE_MACHINE==5 ? 2 : 4),
        .SCALE_DEN(ACTIVE_MACHINE==3 ? 2 : 1)) video_framebuffer (
        .source_alt(amiga_profile_control==1),.pixel_source_alt(amiga_profile_pixel==1),
        .source_profile(amiga_profile_control),.pixel_source_profile(amiga_profile_pixel),
        .display_view_x(display_view_x),.display_view_y(display_view_y),
        .display_view_width(display_view_width),.display_view_height(display_view_height),
        .display_scale_num(display_scale_num),.display_scale_den(display_scale_den),
        .capture_display_view_x(capture_display_view_x),.capture_display_view_y(capture_display_view_y),
        .capture_display_view_width(capture_display_view_width),.capture_display_view_height(capture_display_view_height),
        .capture_display_scale_num(capture_display_scale_num),.capture_display_scale_den(capture_display_scale_den),
        .display_h_active(display_h_active),.display_v_active(display_v_active),
        .display_h_total(display_h_total),.display_v_total(display_v_total),
        .display_source_x0(display_source_x0),.display_source_y0(display_source_y0),
        .display_phase_x0(display_phase_x0),.display_phase_y0(display_phase_y0),
        .display_pause(effective_display_pause),.display_quiescent(framebuffer_display_quiescent),
        .display_filter_scale_num(display_filter_scale_num),.display_filter_scale_den(display_filter_scale_den),
        .clk(control_clk),.resetn(control_aresetn),
        .wr_en(reg_wr_en && framebuffer_wr_select),.wr_addr(reg_wr_addr[11:0]),
        .wr_data(reg_wr_data),.wr_strb(reg_wr_strb),.rd_addr(reg_rd_addr[11:0]),.rd_data(framebuffer_rd_data),
        .pixel_clk(video_clk),.pixel_resetn(amiga_video_resetn),.shared_pixel_resetn(video_control_resetn),.vblank_start(video_vblank_start),
        .machine_ready(machine_video_active),.scan_x(video_scan_x),.scan_y(video_scan_y),
        .machine_rgb565(machine_video_rgb565),.pixel_use(framebuffer_use),.pixel_rgb565(framebuffer_rgb565),
        .pixel_neighbor_rgb565(framebuffer_neighbor_rgb565),.pixel_opposite_rgb565(framebuffer_opposite_rgb565),.pixel_neighbor_weight(framebuffer_neighbor_weight),
        .pixel_running(video_pixel_running),
        .araddr(hp0_araddr),
        .arlen(hp0_arlen),
        .arsize(hp0_arsize),
        .arburst(hp0_arburst),
        .arvalid(hp0_arvalid),
        .arready(hp0_arready),
        .awaddr(hp0_awaddr),
        .awlen(hp0_awlen),
        .awsize(hp0_awsize),
        .awburst(hp0_awburst),
        .awvalid(hp0_awvalid),
        .awready(hp0_awready),
        .rdata(hp0_rdata),
        .rresp(hp0_rresp),
        .rlast(hp0_rlast),
        .rvalid(hp0_rvalid),
        .rready(hp0_rready),
        .wdata(hp0_wdata),
        .wstrb(hp0_wstrb),
        .wlast(hp0_wlast),
        .wvalid(hp0_wvalid),
        .wready(hp0_wready),
        .bresp(hp0_bresp),
        .bvalid(hp0_bvalid),
        .bready(hp0_bready),
        .fx_araddr(hp1_araddr),
        .fx_arlen(hp1_arlen),
        .fx_arsize(hp1_arsize),
        .fx_arburst(hp1_arburst),
        .fx_arvalid(hp1_arvalid),
        .fx_arready(hp1_arready),
        .fx_awaddr(hp1_awaddr),
        .fx_awlen(hp1_awlen),
        .fx_awsize(hp1_awsize),
        .fx_awburst(hp1_awburst),
        .fx_awvalid(hp1_awvalid),
        .fx_awready(hp1_awready),
        .fx_rdata(hp1_rdata),
        .fx_rresp(hp1_rresp),
        .fx_rlast(hp1_rlast),
        .fx_rvalid(hp1_rvalid),
        .fx_rready(hp1_rready),
        .fx_wdata(hp1_wdata),
        .fx_wstrb(hp1_wstrb),
        .fx_wlast(hp1_wlast),
        .fx_wvalid(hp1_wvalid),
        .fx_wready(hp1_wready),
        .fx_bresp(hp1_bresp),
        .fx_bvalid(hp1_bvalid),
        .fx_bready(hp1_bready)
    );

    multitini_video_test #(.DYNAMIC_DISPLAY(1'b1),.SIGNED_VIEWPORT(1'b1),.ENABLE_EFFECTS(1'b1),.SHARED_PIXEL_RESET(1'b1),.SHARED_PIXEL_LIVENESS(1'b1),
        .IIGS_FLOOD(ACTIVE_MACHINE==5),
        .SOURCE_SCALE_NUM(ACTIVE_MACHINE == 1 ? 6 : ACTIVE_MACHINE == 3 ? 3 : ACTIVE_MACHINE==7 ? 2 : ACTIVE_MACHINE==5 ? 2 : 4),
        .SOURCE_SCALE_DEN(ACTIVE_MACHINE == 3 ? 2 : 1),
        // Only the boot image carries the logo bitmap. Machine images are
        // short of block RAM and logic, and show the standby art only briefly.
        .STANDBY_LOGO(ACTIVE_MACHINE == 2)) video_test (
        .display_h_active(display_h_active),.display_h_front(display_h_front),.display_h_sync(display_h_sync),.display_h_total(display_h_total),
        .display_v_active(display_v_active),.display_v_front(display_v_front),.display_v_sync(display_v_sync),.display_v_total(display_v_total),
        .display_h_positive(display_h_positive),.display_v_positive(display_v_positive),
        .display_scale_num(display_scale_num),.display_scale_den(display_scale_den),
        .control_clk(control_clk),.control_resetn(control_aresetn),.shared_pixel_resetn(video_control_resetn),
        .shared_pixel_running(video_pixel_running),
        .effect_write(effect_write),.effect_address(effect_address),.effect_data(effect_data),
        .effect_commit(effect_commit),.effect_commit_sequence(effect_commit_sequence),
        .effect_busy(effect_busy),.effect_active_valid(effect_active_valid),
        .effect_rejected(effect_rejected),.effect_active_sequence(effect_active_sequence),
        .viewport_x(display_view_x),.viewport_y(display_view_y),
        .viewport_width(display_view_width),.viewport_height(display_view_height),
        .pixel_clk(video_clk), .resetn(video_aresetn), .enable(video_enable),
        .machine_enable(machine_video_active),
        // Virtual wide capture is uncropped. Wait for the processed reader
        // instead of briefly showing its left edge in a centered HDMI view.
        .machine_rgb565(framebuffer_use ? framebuffer_rgb565 : display_pixel_multiplier==0 &&
            !(ACTIVE_MACHINE==7 && amiga_profile_pixel==2 && display_h_active<1280) ? machine_video_rgb565 : 16'd0),
        .machine_neighbor_rgb565(framebuffer_neighbor_rgb565),
        .machine_opposite_rgb565(framebuffer_opposite_rgb565),.machine_dot_valid(framebuffer_use),
        .machine_neighbor_weight(framebuffer_use ? framebuffer_neighbor_weight : 8'd0),
        .border_opaque(border_pixel_opaque), .border_rgb565(border_pixel_rgb565),
        .ui_opaque(ui_pixel_opaque), .ui_rgb565(ui_pixel_rgb565),
        .scan_x(video_scan_x), .scan_y(video_scan_y),
        .vblank_start(video_vblank_start),
        .dvi_red(dvi_red), .dvi_grn(dvi_grn), .dvi_blu(dvi_blu),
        .dvi_clk(dvi_clk), .dvi_de(dvi_de),
        .dvi_hsync(dvi_hsync), .dvi_vsync(dvi_vsync)
    );

    multitini_audio_test audio_test (
        .machine_clk(c64_clk), .machine_resetn(c64_aresetn),
        .machine_ready(c64_ready),
        .machine_audio_l(c64_audio_l), .machine_audio_r(c64_audio_r),
        .machine_audio_valid(c64_audio_valid),
        .control_clk(control_clk), .control_resetn(control_aresetn),
        .audio_mclk(audio_i2s_mclk),
        .test_tone_async(|(shell_control &
                           multitini_regs_pkg::MT_CONTROL_AUDIO_TEST_ENABLE)),
        .mute_async(ui_audio_mute),
        .i2s_lrck(audio_i2s_lrck), .i2s_sdata(audio_i2s_sdata),
        .i2s_bclk(audio_i2s_bick), .spdif_out(audio_spdif_out),
        .capture_tick(capture_tick), .capture_l(capture_l), .capture_r(capture_r)
    );

    generate if (ACTIVE_MACHINE == 0) begin : g_audio_capture
        multitini_audio_capture audio_capture_i (
            .clk(control_clk), .resetn(control_aresetn),
            .debug_enable(debug_control[0]), .run(debug_control[1]), .clear(debug_control[2]),
            .sample_tick(capture_tick), .sample_l(capture_l), .sample_r(capture_r),
            .pop(audio_capture_pop), .data(audio_capture_data), .status(debug_status));
    end else begin : g_no_audio_capture
        assign audio_capture_data = 0;
        assign debug_status = {20'd0,debug_control[0],11'd0};
    end endgenerate

    // Stand-alone safety state. These constants must be inspected again after
    // synthesis and measured before an image is called hardware-safe.
    assign a2ctrl_irq_n   = 1'b1;
    assign a2ctrl_nmi_n   = 1'b1;
    assign a2ctrl_rdy_n   = 1'b1;
    assign a2ctrl_dma_n   = 1'b1;
    assign a2ctrl_inh_n   = 1'b1;
    assign a2ctrl_reset_n = 1'b1;
    // The resistor idle levels are opposite on ONE and ONE+. Input-only
    // buffers have no output-enable transition at startup or on a core load.
    (* DONT_TOUCH = "TRUE" *) IBUF slot_v18 (.I(a2fpga_oe_n), .O());
    (* DONT_TOUCH = "TRUE" *) IBUF slot_y20 (.I(a2fpga_oe_n_aux), .O());
    assign a2fpga_dir_a   = 1'b0;
    assign a2fpga_dir_d   = 1'b0;
    assign a2fpga_a       = 16'hzzzz;
    assign a2fpga_d       = 8'hzz;
    assign a2fpga_rdwr_n  = 1'bz;
    assign a2fpga_dma_n   = 1'bz;
    assign a2fpga_rdy_n   = 1'bz;
    assign a2fpga_inh_n   = 1'bz;
    assign a2fpga_nmi_n   = 1'bz;
    assign a2fpga_reset_n = 1'bz;
    assign a2fpga_irq_n   = 1'bz;

    assign dvi_scl = 1'bz;
    assign dvi_sda = 1'bz;

    generate if(ACTIVE_MACHINE==0 || ACTIVE_MACHINE==5)begin:g_w5100s
        wire [7:0] eth_d_o,eth_d_oe;
        for(genvar i=0;i<8;i=i+1)begin:g_data
            IOBUF data_i(.I(eth_d_o[i]),.O(eth_d_i[i]),.T(!eth_d_oe[i]),.IO(eth_d[i]));
        end
        wire [7:0] eth_d_i;
        wire [31:0] bridge_status,bridge_word;
        wire bridge_valid;
        if (ACTIVE_MACHINE==5) begin:g_slot1
            multitini_iigs_slot1 slot1_i(
                .clk(control_clk),.resetn(control_aresetn),.run(net_run),
                .host_valid(net_access_valid),.host_word(net_access_word),.host_status(net_status),
                .bridge_valid(bridge_valid),.bridge_word(bridge_word),.bridge_status(bridge_status),
                .native_clk(slot1_clk),.guest_reset(slot1_reset),
                .request(slot1_request),.valid(slot1_valid),.ready(slot1_ready),
                .reply(slot1_reply),.reply_valid(slot1_reply_valid),
                .printer_valid(printer_valid),.printer_byte(printer_byte));
        end else begin:g_host
            assign bridge_valid=net_access_valid;
            assign bridge_word=net_access_word;
            assign net_status=bridge_status;
        end
        multitini_w5100s_bridge w5100s_bridge_i(
            .clk(control_clk),.resetn(control_aresetn),.run(net_run),
            .access_valid(bridge_valid),.access_word(bridge_word),
            .status(bridge_status),.access_error(net_access_error),
            .eth_a(eth_a),.eth_rd_n(eth_rd_n),.eth_wr_n(eth_wr_n),
            .eth_cs_n(eth_cs_n),.eth_rst_n(eth_rst_n),
            .eth_d_o(eth_d_o),.eth_d_oe(eth_d_oe),.eth_d_i(eth_d_i),.eth_int_n(eth_int_n));
    end else begin:g_no_w5100s
        assign eth_d=8'hzz;assign eth_a=0;assign eth_rd_n=1;assign eth_wr_n=1;
        assign eth_cs_n=1;assign eth_rst_n=0;assign net_status=0;assign net_access_error=0;
    end
    if(ACTIVE_MACHINE!=0)begin:g_no_uci
        assign c64_uci_status=0;assign c64_uci_status2=0;assign c64_uci_op_ready=0;
        assign c64_palette_ready=0;assign c64_cart_erase_status=0;assign c64_drive_status=0;
        assign c64_sid_status=0;assign uci_buffer_data=0;
    end endgenerate

    wire unused_inputs = ^{idelay_ref_clk, idelay_aresetn,
                           a2fpga_clk, a2fpga_7m, a2fpga_q3,
                           a2fpga_m2b0, a2fpga_m2sel, a2fpga_devsel_n,
                           dvi_hpd, i2c0_rtc_int_n, i2c0_rtc_clkout,
                           i2c0_temp_alert_n, eth_int_n, usb_sys_fault_n,
                           gbc_cart_size, gbc_memory_fault};

endmodule
