// SPDX-License-Identifier: GPL-3.0-only
// Bench040 brackets each loop with uncached Gayle word writes. PCLK counts
// accepted CPU edges. The ungated service clock also sees timeline holds.
module multitini_amiga_wait_profile(
    input wire service_clk, native_clk, cpu_clk, reset,
    input wire [5:0] pipeline_events, input wire [3:0] bus_wait,
    input wire chip_tick, input wire [2:0] memory_events,
    input wire [23:1] address, input wire as_n,rw,uds_n,lds_n,dtack_n,
    input wire [15:0] write_data, output wire read_selected, output wire [15:0] read_data,
    input wire [7:0] host_index, output wire [15:0] host_data
);
    wire command = address == (24'hde0f40 >> 1);
    wire counts = address[23:6] == (24'hde0f80 >> 6);
    wire [3:0] valid;
    reg running=0;
    reg [1:0] phase=0;
    always @(posedge native_clk) begin
        if (reset) begin running<=0; phase<=0; end
        else if (command && !as_n && !rw && !uds_n && !lds_n && !dtack_n) begin
            if (write_data[15:2] == (16'ha400 >> 2)) begin
                phase<=write_data[1:0]; running<=1;
            end else if (write_data==16'ha4ff) running<=0;
        end
    end

    // Sample the event enables locally before the carry chains. The first
    // accepted edge of each interval initializes its counter to 0 or 1.
    reg [6:0] cpu_q;
    reg cpu_run=0,cpu_prev=0;
    reg [31:0] value[0:15];
    always @(posedge cpu_clk) begin
        cpu_q<={pipeline_events,1'b1};
        cpu_run<=running && !reset;
        cpu_prev<=cpu_run;
        for (int i=0;i<7;i=i+1)
            if(cpu_run && !cpu_prev) value[i]<=cpu_q[i];
            else if(cpu_run && cpu_q[i]) value[i]<=value[i]+1'b1;
    end
    reg [8:0] service_q;
    reg service_run=0,service_prev=0;
    always @(posedge service_clk) begin
        service_q<={memory_events, bus_wait & {4{chip_tick}}, !chip_tick, 1'b1};
        service_run<=running && !reset;
        service_prev<=service_run;
        for (int i=0;i<9;i=i+1)
            if(service_run && !service_prev) value[i+7]<=service_q[i];
            else if(service_run && service_q[i]) value[i+7]<=value[i+7]+1'b1;
    end

    // All three clocks derive from the same MMCM. After STOP allow both
    // registered event streams to drain before publishing the frozen bank.
    // Put CPU samples last in the copy to allow for native clock gating.
    reg copying=0,freeze_pending=0;
    reg [3:0] slot=0,ready=0;
    reg [15:0] generation=0;
    (* ram_style="distributed" *) reg [31:0] samples[0:63];
    wire [3:0] index=slot ^ 4'd8;
    always @(posedge service_clk) begin
        if(reset) begin copying<=0;freeze_pending<=0;ready<=0;generation<=0;end
        else if(running) begin
            copying<=0;freeze_pending<=0;ready[phase]<=0;
            if(!service_run) generation<=generation+1'b1;
        end else if(service_prev && !service_run) freeze_pending<=1;
        else if(freeze_pending && !cpu_prev && !cpu_run) begin
            copying<=1;slot<=0;freeze_pending<=0;
        end
        else if(copying) begin
            samples[{phase,index}]<=value[index];
            slot<=slot+1'b1;
            if(&slot) begin copying<=0;ready[phase]<=1;end
        end
    end
    assign valid=ready;
    wire status_addr=address==(24'hde0f42 >> 1);
    wire [31:0] guest_value=samples[{phase,address[5:2]}];
    assign read_selected=!as_n && rw && (!uds_n || !lds_n) && (counts || command || status_addr);
    assign read_data=command ? 16'h5741 : status_addr ? {12'd0,valid} :
                     address[1] ? guest_value[15:0] : guest_value[31:16];
    wire [31:0] host_value=samples[host_index[6:1]];
    assign host_data=host_index==8'h80 ? {12'd0,valid} : host_index==8'h81 ? generation :
                     host_index[0] ? host_value[15:0] : host_value[31:16];
endmodule
