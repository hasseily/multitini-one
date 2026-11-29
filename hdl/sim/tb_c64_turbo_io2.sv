// SPDX-License-Identifier: GPL-3.0-only
`timescale 1ns/1ps
// Two complete production machines receive identical synthetic memories and
// external signals. Lane zero retains its native CPU. Lane one uses the real
// external island, proxy, split memory and fast ports, at every speed policy.
module tb_c64_turbo_io2;
    reg clk=0,fastclk=0,reset_n=0,pause=1,memory_wait=0,ntsc=0,irq_n=1,nmi_n=1;
    // Four CPU-island cycles per native fabric cycle, with aligned rising edges.
    initial forever begin
        for (int phase=0; phase<4; phase++) begin
            #1.25; fastclk=1; clk=(phase<2);
            #1.25; fastclk=0;
        end
    end
    reg [1:0]bios=0;
    reg rom_we=0,loader_we=0;
    reg[13:0]rom_addr=0;
    reg[7:0]rom_data=0,loader_data=0;
    reg[15:0]loader_addr=0;
    reg dma_req=0,dma_we=0;
    reg[15:0]dma_addr=16'h4000;
    reg[7:0]dma_data=8'h76;
    wire[7:0]dma_result[2],ram_data[2],ram_q[2];
    wire dma_cycle[2],ram_ce[2],ram_we[2],paused[2];
    wire[15:0]ram_addr[2],dbg_cpu_addr[2];
    wire[4:0]dbg_phase[2],dbg_io_cs[2];
    wire[7:0]dbg_cpu_di[2],dbg_cpu_do[2],dbg_cpu_port[2],dbg_vic_bus[2];
    wire dbg_cpu_we[2],dbg_request[2],dbg_retire[2],dbg_reset[2],dbg_hold[2];
    wire dbg_rdy[2],dbg_cpu_owned[2],dbg_dma[2],dbg_io_write[2];
    wire[5:0]dbg_native_ce[2];
    wire hsync[2],vsync[2],iec_data[2],iec_clk[2],iec_atn[2];
    wire[7:0]red[2],green[2],blue[2],pb_o[2],pb_oe[2];
    wire[17:0]audio_l[2],audio_r[2];
    reg[7:0]initial_ram[0:65535];
    integer checks=0,retired=0,io_checks=0,mem_checks=0,ticks=0,ba_ticks=0,dma_checks=0,interrupt_checks=0;
    integer trace_file,failures=0,first_bad=-1;
    reg comparing=0,started=0,finished=0,setup_ready=0;
    reg [3:0] rate=0;reg badline=1; reg ua_enabled=0;
    for(genvar g=0;g<2;g=g+1)begin: lane
        c64_turbo_exact_lane #(.EXTERNAL(g)) dut(
            .test_ua_enable(ua_enabled), .test_config(g ? (32'h410 | {28'd0,rate} | (badline?32'h40:0)) : 32'd0),
            .clk(clk),.fastclk(fastclk),.reset_n(reset_n),.pause(pause),.memory_wait(memory_wait),
            .ntsc(ntsc),.irq_n(irq_n),.nmi_n(nmi_n),.bios(bios),.rom_we(rom_we),.loader_we(loader_we),
            .rom_addr(rom_addr),.rom_data(rom_data),.loader_data(loader_data),.loader_addr(loader_addr),
            .dma_req(dma_req),.dma_we(dma_we),.dma_addr(dma_addr),.dma_data(dma_data),
            .dma_result(dma_result[g]),.dma_cycle(dma_cycle[g]),.ram_addr(ram_addr[g]),
            .ram_data(ram_data[g]),.ram_q(ram_q[g]),.ram_ce(ram_ce[g]),.ram_we(ram_we[g]),.paused(paused[g]),
            .dbg_phase(dbg_phase[g]),.dbg_cpu_addr(dbg_cpu_addr[g]),.dbg_cpu_di(dbg_cpu_di[g]),
            .dbg_cpu_do(dbg_cpu_do[g]),.dbg_cpu_port(dbg_cpu_port[g]),.dbg_vic_bus(dbg_vic_bus[g]),
            .dbg_cpu_we(dbg_cpu_we[g]),.dbg_request(dbg_request[g]),.dbg_retire(dbg_retire[g]),
            .dbg_reset(dbg_reset[g]),.dbg_hold(dbg_hold[g]),.dbg_rdy(dbg_rdy[g]),
            .dbg_cpu_owned(dbg_cpu_owned[g]),.dbg_dma(dbg_dma[g]),.dbg_native_ce(dbg_native_ce[g]),
            .dbg_io_cs(dbg_io_cs[g]),.dbg_io_write(dbg_io_write[g]),.hsync(hsync[g]),.vsync(vsync[g]),
            .red(red[g]),.green(green[g]),.blue(blue[g]),.audio_l(audio_l[g]),.audio_r(audio_r[g]),
            .iec_data(iec_data[g]),.iec_clk(iec_clk[g]),.iec_atn(iec_atn[g]),.pb_o(pb_o[g]),.pb_oe(pb_oe[g]));
    end

    reg [24:0] bus_trace[2][8192];
    integer trace_length[2];reg[1:0]trace_started=0,trace_finished=0;
    integer cases=0,total_cycles=0,fio_entries_seen=0;
    integer native_ticks=0,io2_native_count=0,io2_fast_count=0,io2_only_count=0,last_io2_tick=-1;
    integer total_ioonly=0;
    reg [255:0] io2_reads=0,io2_writes=0;
    always @(posedge clk)begin
        native_ticks++;
        if(comparing&&trace_started[1]&&!trace_finished[1]&&lane[1].dut.ext_cpu_bus_valid&&lane[1].dut.ext_cpu_addr[15:8]==8'hdf)begin
            if(last_io2_tick>=0&&native_ticks-last_io2_tick<32)$fatal(1,"IO2 must consume a native frame");
            if(dbg_phase[1]!=31)$fatal(1,"IO2 acceptance outside native retire");
            last_io2_tick=native_ticks;io2_native_count++;
            if(lane[1].dut.ext_cpu_ioown)io2_only_count++;
        end
    end

    task automatic record(input integer g,input reg enabled,input reg[15:0]address,input reg wr,input reg[7:0]d);
        reg[7:0]sample;
        if(comparing&&enabled&&!trace_finished[g])begin
            if(!wr&&address==16'h0800)trace_started[g]=1;
            if(trace_started[g])begin
                sample=d;
                if(g==1&&address[15:8]==8'hdf)begin
                    io2_fast_count++;
                    if(wr)io2_writes[address[7:0]]=1;else io2_reads[address[7:0]]=1;
                    if(lane[1].dut.accelerated.cpu_island_i.fio_ok||lane[1].dut.accelerated.cpu_island_i.local_ok)
                        $fatal(1,"IO2 retired through a local/FIO path");
                end
                if(!wr&&address==16'hd800)sample=d&8'h0f;
                if(trace_length[g]>=8192)$fatal(1,"bounded ordering trace");
                bus_trace[g][trace_length[g]]={address,wr,sample};trace_length[g]++;
                if(wr&&address==16'h2105&&d==8'ha5)trace_finished[g]=1;
            end
        end
    endtask
    always @(posedge clk)begin
        record(0,dbg_retire[0]&&(dbg_rdy[0]||dbg_cpu_we[0]),dbg_cpu_addr[0],dbg_cpu_we[0],dbg_cpu_we[0]?dbg_cpu_do[0]:dbg_cpu_di[0]);
        if(comparing&&!dbg_reset[1])begin
            if(lane[1].dut.cpu_status[20]!==paused[1])$fatal(1,"CPU status must report actual pause acknowledgement");
            if(lane[1].dut.fio_u64_wr)fio_entries_seen++;
        end
    end
    always @(posedge fastclk)begin
        if(comparing&&!lane[1].dut.accelerated.cpu_island_i.reset_q&&$isunknown(lane[1].dut.accelerated.cpu_island_i.wp_next))
            $fatal(1,"Unknown FIO push addr=%h wr=%b turbo=%b state=%0d base=%b fio=%b push=%b busy=%b wp=%b q=%h",lane[1].dut.accelerated.cpu_island_i.cpu_address,lane[1].dut.accelerated.cpu_island_i.cpu_write,lane[1].dut.island_turbo,lane[1].dut.accelerated.cpu_island_i.state,lane[1].dut.accelerated.cpu_island_i.base,lane[1].dut.accelerated.cpu_island_i.fio_ok,lane[1].dut.accelerated.cpu_island_i.push,lane[1].dut.accelerated.cpu_island_i.busy_q,lane[1].dut.fio_wp,lane[1].dut.accelerated.cpu_island_i.io2_q);
        record(1,lane[1].dut.accelerated.cpu_island_i.cpu_enable &&
            (lane[1].dut.island_turbo||lane[1].dut.b0_rdy||lane[1].dut.accelerated.cpu_island_i.cpu_write),
            lane[1].dut.accelerated.cpu_island_i.cpu_address,
            lane[1].dut.accelerated.cpu_island_i.cpu_write,
            lane[1].dut.accelerated.cpu_island_i.cpu_write ? lane[1].dut.accelerated.cpu_island_i.cpu_wdata :
            lane[1].dut.accelerated.cpu_island_i.observe_cpu_di);
    end
    task automatic load_all;
        @(negedge clk);loader_we=1;
        for(integer a=0;a<65536;a++)begin loader_addr=a;loader_data=initial_ram[a];@(negedge clk);end
        loader_we=0;bios=0;rom_we=1;
        for(integer a=0;a<16384;a++)begin
            rom_addr=a;rom_data=a==0 ? 8'h42 : a==14'h3ffc ? 8'h00 : a==14'h3ffd ? 8'h07 : 8'hea;
            @(negedge clk);
        end
        bios=1;
        for(integer a=0;a<4096;a++)begin rom_addr=a;rom_data=8'hc7;@(negedge clk);end
        rom_we=0;bios=0;
    endtask
    initial begin
        $readmemh("machine_memory.hex",initial_ram);
        trace_file=$fopen("ordering_trace.csv","w");if(!trace_file)$fatal(1,"trace open failed");
        $fdisplay(trace_file,"ntsc,badline,index,ua,sequence,native,accelerated");
        for(integer standard=0;standard<2;standard++)begin
            ntsc=standard;reset_n=0;pause=1;load_all();
            for(integer ua_case=0;ua_case<2;ua_case++)for(integer bad=0;bad<2;bad++)for(integer index=0;index<16;index++)begin
                integer timeout_ticks;
                comparing=0;reset_n=0;pause=1;badline=bad;rate=index;ua_enabled=ua_case; io2_native_count=0;io2_fast_count=0;io2_only_count=0;last_io2_tick=-1;io2_reads=0;io2_writes=0;
                repeat(160)@(negedge clk);
                trace_length[0]=0;trace_length[1]=0;trace_started=0;trace_finished=0;
                comparing=1;reset_n=1;pause=0;timeout_ticks=0;
                while(trace_finished!=3&&timeout_ticks<400000)begin @(negedge clk);timeout_ticks++;end
                if(trace_finished!=3)begin
                    for(integer row=0;row<trace_length[0];row++)
                        $fdisplay(trace_file,"%0d,%0d,%0d,%0d,%0d,%07h,%07h",ntsc,badline,index,ua_enabled,row,bus_trace[0][row],bus_trace[1][row]);
                    $display("ISLAND state=%0d address=%h wr=%b wp=%0d done=%0d pend=%b/%b/%b/%b ack=%b all=%b grant=%b",lane[1].dut.accelerated.cpu_island_i.state,lane[1].dut.accelerated.cpu_island_i.cpu_address,lane[1].dut.accelerated.cpu_island_i.cpu_write,lane[1].dut.fio_wp,lane[1].dut.fio_done,lane[1].dut.accelerated.cpu_island_i.wr_pend_q,lane[1].dut.accelerated.cpu_island_i.clr_m2m_pend_q,lane[1].dut.accelerated.cpu_island_i.clr_m2d_pend_q,lane[1].dut.accelerated.cpu_island_i.latch_pend_q,lane[1].dut.accelerated.cpu_island_i.ack_wait_q,lane[1].dut.accelerated.cpu_island_i.all_done_q,lane[1].dut.accelerated.cpu_island_i.grant_q);
                    $fatal(1,"ordering timeout ntsc=%0d badline=%0d index=%0d finished=%b lengths=%0d/%0d",ntsc,badline,index,trace_finished,trace_length[0],trace_length[1]);
                end
                if(trace_length[0]!=trace_length[1])$fatal(1,"ordering lengths %0d/%0d",trace_length[0],trace_length[1]);
                for(integer row=0;row<trace_length[0];row++)begin
                    $fdisplay(trace_file,"%0d,%0d,%0d,%0d,%0d,%07h,%07h",ntsc,badline,index,ua_enabled,row,bus_trace[0][row],bus_trace[1][row]);
                    if(bus_trace[0][row]!==bus_trace[1][row])$fatal(1,"ordering ntsc=%0d badline=%0d index=%0d row=%0d native=%07h turbo=%07h",ntsc,badline,index,row,bus_trace[0][row],bus_trace[1][row]);
                end
                // Directly verify the status acknowledgement while entries
                // drain and the unchanged native pause mechanism stops time.
                pause=1;timeout_ticks=0;
                while(!paused[1]&&timeout_ticks<256)begin @(negedge clk);timeout_ticks++;end
                if(!paused[1])$fatal(1,"ordering pause deadline");
                repeat(5)@(negedge clk);
                if(io2_native_count!=512||io2_fast_count!=512)$fatal(1,"IO2 count native=%0d cpu=%0d",io2_native_count,io2_fast_count);
                if(!(&io2_reads)||!(&io2_writes))$fatal(1,"IO2 address coverage incomplete");
                if(badline&&io2_only_count!=0)$fatal(1,"badline-enabled CPU used IO-only ownership");
                total_ioonly+=io2_only_count;
                total_cycles+=trace_length[0];cases++;
                $display("ORDERING_SUMMARY ntsc=%0d badline=%0d index=%0d ua=%0d cycles=%0d io2=%0d io_only=%0d",ntsc,badline,index,ua_enabled,trace_length[0],io2_native_count,io2_only_count);
            end
        end
        $fclose(trace_file);
        if(cases!=128||total_ioonly<100)$fatal(1,"accelerated IO2 coverage");
        $display("PASS: accelerated machine ordering cases=%0d cycles=%0d fio_writes=%0d",cases,total_cycles,fio_entries_seen);$finish;
    end
    initial begin #800000000;$fatal(1,"ordering global timeout");end
endmodule
