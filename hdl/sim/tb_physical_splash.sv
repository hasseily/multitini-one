// SPDX-License-Identifier: GPL-3.0-only
// Physical output coordinates come only from DE pulse counts. Every pixel is
// compared with the frame that scripts/standby_art.py computes independently
// of the RTL pipeline (standby_mode<N>.txt, written by the test script).
`timescale 1ns/1ps
module tb_physical_splash #(parameter bit LOGO=1,parameter integer FRAME=45);
 import multitini_display_pkg::*;
 reg clk=0,control_clk=0,resetn=0,ps_resetn=0;
 realtime half=7.692;
 always #(half) clk=~clk;
 always #3.75 control_clk=~control_clk;
 reg [2:0] shared_release=0;
 always @(posedge clk or negedge ps_resetn)
  if(!ps_resetn)shared_release<=0;else shared_release<={shared_release[1:0],1'b1};
 reg [3:0] mode=1;
 video_mode_t timing;
 always_comb timing=video_mode(mode);
 wire [15:0] rgb;wire de,hs,vs;
 multitini_video_test #(.DYNAMIC_DISPLAY(1),.SIGNED_VIEWPORT(1),.ENABLE_EFFECTS(1),
  .SHARED_PIXEL_RESET(1),.SHARED_PIXEL_LIVENESS(1),.STANDBY_LOGO(LOGO),
  .STANDBY_FIRST_FRAME(9'(FRAME-1))) dut(
  .display_h_active(timing.width),.display_h_front(timing.h_front),.display_h_sync(timing.h_sync),.display_h_total(timing.h_total),
  .display_v_active(timing.height),.display_v_front(timing.v_front),.display_v_sync(timing.v_sync),.display_v_total(timing.v_total),
  .display_h_positive(timing.h_positive),.display_v_positive(timing.v_positive),
  .display_scale_num(4'd4),.display_scale_den(4'd1),.pixel_clk(clk),.resetn(resetn),
  .enable(1'b1),.machine_enable(1'b0),.control_clk(control_clk),.control_resetn(ps_resetn),
  .shared_pixel_resetn(shared_release[2]),.shared_pixel_running(ps_resetn),
  .effect_write(1'b0),.effect_address(10'd0),.effect_data(32'd0),.effect_commit(1'b0),.effect_commit_sequence(32'd0),
  .viewport_x(12'd0),.viewport_y(12'd0),.viewport_width(12'd0),.viewport_height(12'd0),
  .machine_rgb565(16'd0),.machine_neighbor_rgb565(16'd0),.machine_opposite_rgb565(16'd0),
  .machine_dot_valid(1'b0),.machine_neighbor_weight(8'd0),.border_opaque(1'b0),.border_rgb565(16'd0),
  .ui_opaque(1'b0),.ui_rgb565(16'd0),.dvi_red(rgb[15:11]),.dvi_grn(rgb[10:5]),.dvi_blu(rgb[4:0]),
  .dvi_de(de),.dvi_hsync(hs),.dvi_vsync(vs));
 // The checked frame is the second after reset, animation frame FRAME. The
 // default puts the highlight band across MULTI.
 localparam [15:0] HINT=16'hCE7A, GOLD=16'hFD01, SHADOW=16'h0020;
 reg [15:0] expected[0:1920*1080-1];
 reg armed=0,done=0,previous_de=0;
 integer px=-1,py=-1,pixels=0,blanks=0,hint=0,gold=0,shadow=0,white=0,lit=0;
 integer hl,hr,ht,hb;
 reg [15:0] expected_rgb;
 always @(negedge clk)begin
  #0.001;
  if(armed)begin
   if(de)begin
    if(!previous_de)begin px=0;py=py+1;end else px=px+1;
    if(px>=timing.width || py>=timing.height)$fatal(1,"DE-derived raster dimensions");
    expected_rgb=expected[py*timing.width+px];
    if(rgb!==expected_rgb)$fatal(1,"physical raster oracle mode=%0d xy=%0d,%0d expected=%h got=%h",mode,px,py,expected_rgb,rgb);
    pixels=pixels+1;
    if(rgb!=0)lit=lit+1;
    if(rgb==GOLD)gold=gold+1;
    if(rgb==SHADOW)shadow=shadow+1;
    if(rgb==16'hffff)white=white+1;
    if(rgb==HINT)begin
     hint=hint+1;if(px<hl)hl=px;if(px>hr)hr=px;if(py<ht)ht=py;if(py>hb)hb=py;
    end
    if(py==timing.height-1 && px==timing.width-1)begin done=1;armed=0;end
   end else begin
    if(rgb!=0)$fatal(1,"RGB outside DE");blanks=blanks+1;
    if(previous_de && px!=timing.width-1)$fatal(1,"partial DE line");
   end
   previous_de=de;
  end
 end
 task run_mode(input integer m);
  integer u;
  begin
   @(posedge clk);#0.001;resetn=0;armed=0;mode=4'(m);
   $readmemh($sformatf("standby_mode%0d.txt",m),expected);
   case(m)1:half=7.692;2:half=7.407;3:half=4.630;4:half=5.848;5:half=4.202;default:half=3.367;endcase
   repeat(32)@(negedge clk);resetn=1;
   repeat(32)@(negedge clk);
   wait(vs===timing.v_positive);wait(vs!==timing.v_positive);
   @(posedge clk);#0.001;
   px=-1;py=-1;previous_de=0;done=0;pixels=0;blanks=0;hint=0;gold=0;shadow=0;white=0;lit=0;
   hl=4096;hr=-1;ht=4096;hb=-1;
   armed=1;wait(done);
   if(pixels!=timing.width*timing.height)$fatal(1,"physical raster coverage");
   // Guards against an empty oracle: the hint line must be present, centred
   // on the screen, and the logo and its highlight must be lit.
   u=m==0 ? 2:1;
   if(hint==0 || hl+hr!=timing.width-1 || hb-ht!=14*u-1 ||
      2*ht!=timing.height+308*u)$fatal(1,"hint line placement mode=%0d x=%0d..%0d y=%0d..%0d",m,hl,hr,ht,hb);
   if(LOGO ? (gold<10000*u*u || white<100*u*u) : (gold!=0 || white!=0))$fatal(1,"logo coverage mode=%0d gold=%0d white=%0d",m,gold,white);
   if(shadow==0 || lit<pixels/20)$fatal(1,"board and shadow coverage mode=%0d",m);
   $display("PHYSICAL mode=%0d W=%0d H=%0d LOGO=%0d HINT=%0d,%0d,%0d,%0d hint=%0d gold=%0d white=%0d shadow=%0d lit=%0d pixels=%0d blanks=%0d",m,timing.width,timing.height,LOGO,hl,hr,ht,hb,hint,gold,white,shadow,lit,pixels,blanks);
  end
 endtask
 initial begin
  repeat(8)@(negedge control_clk);ps_resetn=1;
  run_mode(0);run_mode(1);run_mode(2);run_mode(3);run_mode(4);run_mode(5);
  $display("PASS physical splash: six full DE-derived rasters, ENABLE_EFFECTS=1, every pixel equal to the independent reference frame, blanking checked");$finish;
 end
 initial begin #250000000;$fatal(1,"physical splash timeout");end
endmodule
