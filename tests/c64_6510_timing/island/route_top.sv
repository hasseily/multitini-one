// SPDX-License-Identifier: GPL-3.0-only
// Registered native-device pins surround the synthesized CPU, governor, mapper and RAM.
module integrated_top #(parameter NTSC = 0) (
    input wire clk150,
    input wire pin_c64_aresetn,
    input wire pin_ext_reset,
    input wire [4:0] pin_ext_phase,
    input wire pin_ext_frame_run,
    input wire pin_ext_irq_n,
    input wire pin_ext_nmi_n,
    input wire pin_ext_rdy,
    input wire pin_ext_dma_hold,
    input wire pin_pause_request,
    input wire pin_diag_armed,
    input wire [7:0] pin_ext_last_vic_di,
    input wire [7:0] pin_external_port_input,
    input wire [7:0] pin_b0_data,
    input wire pin_b0_irq_n,
    input wire pin_b0_nmi_n,
    input wire pin_b0_rdy,
    input wire pin_b0_toggle,
    input wire pin_b0_exact,
    input wire pin_b0_seq,
    input wire pin_b1_toggle,
    input wire pin_b1_dma_hold,
    input wire pin_b1_turbo,
    input wire pin_b1_badline,
    input wire pin_b1_pause,
    input wire pin_b1_c64u_top,
    input wire [3:0] pin_b1_index,
    input wire pin_port_tick_toggle,
    input wire pin_irq_safe_toggle,
    output reg [15:0] pin_isl_x_req_addr,
    output reg [7:0] pin_isl_x_req_wdata,
    output reg [7:0] pin_isl_x_req_port,
    output reg pin_isl_x_req_we,
    output reg pin_isl_x_req_exact,
    output reg pin_isl_x_req_ioonly,
    output reg pin_isl_x_req_seq,
    output reg pin_isl_x_req_valid,
    input wire pin_allow_high,
    output reg [9:0] pin_fio_rd_addr,
    output reg pin_fio_rd_sid,
    input wire [7:0] pin_fio_rd_data,
    input wire pin_fio_vic_busy,
    input wire [3-1:0] pin_fio_done,
    output reg [4*22-1:0] pin_fio_entries,
    output reg [3-1:0] pin_fio_wp,
    output reg pin_nmi_ack,
    output reg pin_turbo_active,
    output reg [3:0] pin_active_index,
    output reg pin_active_badline,
    output reg pin_active_c64u_top,
    input wire pin_loader_we,
    input wire [15:0] pin_loader_addr,
    input wire [7:0] pin_loader_data,
    input wire pin_machine_ce,
    input wire pin_machine_we,
    input wire pin_machine_store,
    input wire [15:0] pin_machine_addr,
    input wire [7:0] pin_machine_data,
    output reg [7:0] pin_machine_q,
    input wire pin_peek_request,
    input wire pin_machine_paused,
    input wire [15:0] pin_peek_addr,
    input wire [9:0] pin_native_colour_addr,
    input wire pin_native_colour_we,
    input wire [3:0] pin_native_colour_data,
    output reg [3:0] pin_native_colour_q,
    input wire [13:0] pin_rom_load_addr,
    input wire [7:0] pin_rom_load_data,
    input wire pin_rom_load_basic_kernal,
    input wire pin_rom_load_char
);

    wire fast, native, fast_raw, native_raw, fb, feedback;
    MMCME2_BASE #(.CLKIN1_PERIOD(6.666667), .DIVCLK_DIVIDE(NTSC ? 5 : 7), .CLKFBOUT_MULT_F(NTSC ? 24.0 : 38.25),
        .CLKOUT0_DIVIDE_F(NTSC ? 5.5 : 6.5), .CLKOUT1_DIVIDE(NTSC ? 22 : 26)) c64_clocks
        (.CLKIN1(clk150), .RST(1'b0), .PWRDWN(1'b0), .CLKFBIN(feedback), .CLKFBOUT(fb),
        .CLKOUT0(fast_raw), .CLKOUT1(native_raw)
    );
    BUFG fbbuf(.I(fb), .O(feedback));
    BUFG fastbuf(.I(fast_raw), .O(fast));
    BUFG nativebuf(.I(native_raw), .O(native));
    reg c64_aresetn;
    always @(posedge native) c64_aresetn <= pin_c64_aresetn;
    reg ext_reset;
    always @(posedge native) ext_reset <= pin_ext_reset;
    reg [4:0] ext_phase;
    always @(posedge native) ext_phase <= pin_ext_phase;
    reg ext_frame_run;
    always @(posedge native) ext_frame_run <= pin_ext_frame_run;
    reg ext_irq_n;
    always @(posedge native) ext_irq_n <= pin_ext_irq_n;
    reg ext_nmi_n;
    always @(posedge native) ext_nmi_n <= pin_ext_nmi_n;
    reg ext_rdy;
    always @(posedge native) ext_rdy <= pin_ext_rdy;
    reg ext_dma_hold;
    always @(posedge native) ext_dma_hold <= pin_ext_dma_hold;
    reg pause_request;
    always @(posedge native) pause_request <= pin_pause_request;
    reg diag_armed;
    always @(posedge native) diag_armed <= pin_diag_armed;
    reg [7:0] ext_last_vic_di;
    always @(posedge native) ext_last_vic_di <= pin_ext_last_vic_di;
    reg [7:0] external_port_input;
    always @(posedge native) external_port_input <= pin_external_port_input;
    reg [7:0] b0_data;
    always @(posedge native) b0_data <= pin_b0_data;
    reg b0_irq_n;
    always @(posedge native) b0_irq_n <= pin_b0_irq_n;
    reg b0_nmi_n;
    always @(posedge native) b0_nmi_n <= pin_b0_nmi_n;
    reg b0_rdy;
    always @(posedge native) b0_rdy <= pin_b0_rdy;
    reg b0_toggle;
    always @(posedge native) b0_toggle <= pin_b0_toggle;
    reg b0_exact;
    always @(posedge native) b0_exact <= pin_b0_exact;
    reg b0_seq;
    always @(posedge native) b0_seq <= pin_b0_seq;
    reg b1_toggle;
    always @(posedge native) b1_toggle <= pin_b1_toggle;
    reg b1_dma_hold;
    always @(posedge native) b1_dma_hold <= pin_b1_dma_hold;
    reg b1_turbo;
    always @(posedge native) b1_turbo <= pin_b1_turbo;
    reg b1_badline;
    always @(posedge native) b1_badline <= pin_b1_badline;
    reg b1_pause;
    always @(posedge native) b1_pause <= pin_b1_pause;
    reg b1_c64u_top;
    always @(posedge native) b1_c64u_top <= pin_b1_c64u_top;
    reg [3:0] b1_index;
    always @(posedge native) b1_index <= pin_b1_index;
    reg port_tick_toggle;
    always @(posedge native) port_tick_toggle <= pin_port_tick_toggle;
    reg irq_safe_toggle;
    always @(posedge native) irq_safe_toggle <= pin_irq_safe_toggle;
    wire [15:0] isl_x_req_addr;
    wire [7:0] isl_x_req_wdata;
    wire [7:0] isl_x_req_port;
    wire isl_x_req_we;
    wire isl_x_req_exact;
    wire isl_x_req_ioonly;
    wire isl_x_req_seq;
    wire isl_x_req_valid;
    wire cpu_mem_ce;
    wire cpu_mem_ram_we;
    wire cpu_mem_colour_we;
    wire [15:0] cpu_mem_addr;
    wire [7:0] cpu_mem_wdata;
    wire [7:0] ram_low_q;
    wire [7:0] ram_high_q;
    wire [7:0] rom_q;
    wire [7:0] char_q;
    wire [3:0] colour_q;
    wire mem_hit;
    wire mem_available;
    wire mem_opportunity;
    wire high_mode;
    reg allow_high;
    always @(posedge native) allow_high <= pin_allow_high;
    wire raw_cpu_write;
    wire main_read_accepted;
    wire [9:0] fio_rd_addr;
    wire fio_rd_sid;
    reg [7:0] fio_rd_data;
    always @(posedge native) fio_rd_data <= pin_fio_rd_data;
    reg fio_vic_busy;
    always @(posedge native) fio_vic_busy <= pin_fio_vic_busy;
    reg [3-1:0] fio_done;
    always @(posedge native) fio_done <= pin_fio_done;
    wire [4*22-1:0] fio_entries;
    wire [3-1:0] fio_wp;
    wire nmi_ack;
    wire diag_nmi_used;
    wire [15:0] cpu_address;
    wire [7:0] cpu_wdata;
    wire [7:0] cpu_port;
    wire cpu_write;
    wire cpu_enable;
    wire turbo_active;
    wire [3:0] active_index;
    wire active_badline;
    wire active_c64u_top;
    wire [5:0] fast_slot;
    reg loader_we;
    always @(posedge native) loader_we <= pin_loader_we;
    reg [15:0] loader_addr;
    always @(posedge native) loader_addr <= pin_loader_addr;
    reg [7:0] loader_data;
    always @(posedge native) loader_data <= pin_loader_data;
    reg machine_ce;
    always @(posedge native) machine_ce <= pin_machine_ce;
    reg machine_we;
    always @(posedge native) machine_we <= pin_machine_we;
    reg machine_store;
    always @(posedge native) machine_store <= pin_machine_store;
    reg [15:0] machine_addr;
    always @(posedge native) machine_addr <= pin_machine_addr;
    reg [7:0] machine_data;
    always @(posedge native) machine_data <= pin_machine_data;
    wire [7:0] machine_q;
    reg peek_request;
    always @(posedge native) peek_request <= pin_peek_request;
    reg machine_paused;
    always @(posedge native) machine_paused <= pin_machine_paused;
    reg [15:0] peek_addr;
    always @(posedge native) peek_addr <= pin_peek_addr;
    wire peek_valid;
    wire [7:0] peek_data;
    reg [9:0] native_colour_addr;
    always @(posedge native) native_colour_addr <= pin_native_colour_addr;
    reg native_colour_we;
    always @(posedge native) native_colour_we <= pin_native_colour_we;
    reg [3:0] native_colour_data;
    always @(posedge native) native_colour_data <= pin_native_colour_data;
    wire [3:0] native_colour_q;
    reg [13:0] rom_load_addr;
    always @(posedge native) rom_load_addr <= pin_rom_load_addr;
    reg [7:0] rom_load_data;
    always @(posedge native) rom_load_data <= pin_rom_load_data;
    reg rom_load_basic_kernal;
    always @(posedge native) rom_load_basic_kernal <= pin_rom_load_basic_kernal;
    reg rom_load_char;
    always @(posedge native) rom_load_char <= pin_rom_load_char;
    always @(posedge native) pin_isl_x_req_addr <= isl_x_req_addr;
    always @(posedge native) pin_isl_x_req_wdata <= isl_x_req_wdata;
    always @(posedge native) pin_isl_x_req_port <= isl_x_req_port;
    always @(posedge native) pin_isl_x_req_we <= isl_x_req_we;
    always @(posedge native) pin_isl_x_req_exact <= isl_x_req_exact;
    always @(posedge native) pin_isl_x_req_ioonly <= isl_x_req_ioonly;
    always @(posedge native) pin_isl_x_req_seq <= isl_x_req_seq;
    always @(posedge native) pin_isl_x_req_valid <= isl_x_req_valid;
    always @(posedge native) pin_fio_rd_addr <= fio_rd_addr;
    always @(posedge native) pin_fio_rd_sid <= fio_rd_sid;
    always @(posedge native) pin_fio_entries <= fio_entries;
    always @(posedge native) pin_fio_wp <= fio_wp;
    always @(posedge native) pin_nmi_ack <= nmi_ack;
    always @(posedge native) pin_turbo_active <= turbo_active;
    always @(posedge native) pin_active_index <= active_index;
    always @(posedge native) pin_active_badline <= active_badline;
    always @(posedge native) pin_active_c64u_top <= active_c64u_top;
    always @(posedge native) pin_machine_q <= machine_q;
    always @(posedge native) pin_native_colour_q <= native_colour_q;

    multitini_c64_cpu_island cpu (
        .clk_cpu(fast),
        .c64_aresetn(c64_aresetn),
        .ext_reset(ext_reset),
        .ext_phase(ext_phase),
        .ext_frame_run(ext_frame_run),
        .ext_irq_n(ext_irq_n),
        .ext_nmi_n(ext_nmi_n),
        .ext_rdy(ext_rdy),
        .ext_dma_hold(ext_dma_hold),
        .pause_request(pause_request),
        .diag_armed(diag_armed),
        .ext_last_vic_di(ext_last_vic_di),
        .external_port_input(external_port_input),
        .b0_data(b0_data),
        .b0_irq_n(b0_irq_n),
        .b0_nmi_n(b0_nmi_n),
        .b0_rdy(b0_rdy),
        .b0_toggle(b0_toggle),
        .b0_exact(b0_exact),
        .b0_seq(b0_seq),
        .b1_toggle(b1_toggle),
        .b1_dma_hold(b1_dma_hold),
        .b1_turbo(b1_turbo),
        .b1_badline(b1_badline),
        .b1_pause(b1_pause),
        .b1_c64u_top(b1_c64u_top),
        .b1_index(b1_index),
        .port_tick_toggle(port_tick_toggle),
        .irq_safe_toggle(irq_safe_toggle),
        .isl_x_req_addr(isl_x_req_addr),
        .isl_x_req_wdata(isl_x_req_wdata),
        .isl_x_req_port(isl_x_req_port),
        .isl_x_req_we(isl_x_req_we),
        .isl_x_req_exact(isl_x_req_exact),
        .isl_x_req_ioonly(isl_x_req_ioonly),
        .isl_x_req_seq(isl_x_req_seq),
        .isl_x_req_valid(isl_x_req_valid),
        .cpu_mem_ce(cpu_mem_ce),
        .cpu_mem_ram_we(cpu_mem_ram_we),
        .cpu_mem_colour_we(cpu_mem_colour_we),
        .cpu_mem_addr(cpu_mem_addr),
        .cpu_mem_wdata(cpu_mem_wdata),
        .ram_low_q(ram_low_q),
        .ram_high_q(ram_high_q),
        .rom_q(rom_q),
        .char_q(char_q),
        .colour_q(colour_q),
        .mem_hit(mem_hit),
        .mem_available(mem_available),
        .mem_opportunity(mem_opportunity),
        .high_mode(high_mode),
        .allow_high(allow_high),
        .raw_cpu_write(raw_cpu_write),
        .main_read_accepted(main_read_accepted),
        .fio_rd_addr(fio_rd_addr),
        .fio_rd_sid(fio_rd_sid),
        .fio_rd_data(fio_rd_data),
        .fio_vic_busy(fio_vic_busy),
        .fio_done(fio_done),
        .fio_entries(fio_entries),
        .fio_wp(fio_wp),
        .nmi_ack(nmi_ack),
        .diag_nmi_used(diag_nmi_used),
        .cpu_address(cpu_address),
        .cpu_wdata(cpu_wdata),
        .cpu_port(cpu_port),
        .cpu_write(cpu_write),
        .cpu_enable(cpu_enable),
        .turbo_active(turbo_active),
        .active_index(active_index),
        .active_badline(active_badline),
        .active_c64u_top(active_c64u_top),
        .fast_slot(fast_slot)
    );

    multitini_c64_island_memory ram (
        .clk_cpu(fast),
        .clk_native(native),
        .cpu_ce(cpu_mem_ce),
        .cpu_ram_we(cpu_mem_ram_we),
        .cpu_colour_we(cpu_mem_colour_we),
        .mem_opportunity(mem_opportunity),
        .high_mode(high_mode),
        .raw_cpu_write(raw_cpu_write),
        .main_read_accepted(main_read_accepted),
        .mem_hit(mem_hit),
        .mem_available(mem_available),
        .cache_reset(ext_reset),
        .cpu_addr(cpu_mem_addr),
        .cpu_wdata(cpu_mem_wdata),
        .ram_low_q(ram_low_q),
        .ram_high_q(ram_high_q),
        .rom_q(rom_q),
        .char_q(char_q),
        .colour_q(colour_q),
        .loader_we(loader_we),
        .loader_addr(loader_addr),
        .loader_data(loader_data),
        .machine_ce(machine_ce),
        .machine_we(machine_we),
        .machine_store(machine_store),
        .machine_addr(machine_addr),
        .machine_data(machine_data),
        .machine_q(machine_q),
        .peek_request(peek_request),
        .machine_paused(machine_paused),
        .peek_addr(peek_addr),
        .peek_valid(peek_valid),
        .peek_data(peek_data),
        .native_colour_addr(native_colour_addr),
        .native_colour_we(native_colour_we),
        .native_colour_data(native_colour_data),
        .native_colour_q(native_colour_q),
        .rom_load_addr(rom_load_addr),
        .rom_load_data(rom_load_data),
        .rom_load_basic_kernal(rom_load_basic_kernal),
        .rom_load_char(rom_load_char)
    );
endmodule
