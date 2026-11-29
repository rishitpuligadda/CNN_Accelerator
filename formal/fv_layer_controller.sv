// Harness for the formal properties inside layer_controller.v (`ifdef FORMAL block; formal/layer_controller.sby).
// One layer configuration (any values, fixed for the run), every other input free each cycle; the controller's
// own properties state what the environment may do (assume) and what it guarantees (assert).
module fv_layer_controller;
	localparam EAW = 12, ADDR = 11;
	(* gclk *) reg gclk;
	reg clk = 1'b0;
	always @(posedge gclk) clk <= !clk;
	reg  [1:0] rcnt = 2'd0;
	always @(posedge clk) if (rcnt != 2'd2) rcnt <= rcnt + 2'd1;
	wire init = (rcnt != 2'd2);

	(* anyconst *) wire [10:0] m;
	(* anyconst *) wire [6:0]  n_groups;
	(* anyconst *) wire [3:0]  last_cols;
	(* anyconst *) wire [7:0]  out_h, out_w;
	(* anyconst *) wire [2:0]  pad, pad_t, stride;
	(* anyconst *) wire        load_img, ld_sram;
	(* anyconst *) wire [EAW-1:0] ld_base, ld_stride, wgt_ext_base;
	(* anyconst *) wire [ADDR:0]  ld_words;
	(* anyconst *) wire [7:0]     ld_nblk;
	(* anyconst *) wire signed [ADDR+2:0] tile_addr0;
	(* anyconst *) wire [ADDR+1:0] row_step;
	(* anyconst *) wire [ADDR-1:0] out_base, out_rp_w, out_ch_pitch;
	always @* assume(n_groups != 0 && n_groups <= 7'd3 && out_h != 0 && out_h <= 8'd3 && out_w != 0 && out_w <= 8'd8 &&
	                 m != 0 && m <= 11'd1020 && stride != 0);
	(* anyseq *) wire go_any, dma_done, act_busy, desc_full, pkt_pop, pkt_last, wgt_rd;
	(* anyseq *) wire [31:0] wgt_rdata;

	wire busy, done, img_phase, dma_start, feed_start, desc_push, bias_rd, dma_lim_on;
	wire [EAW-1:0] dma_ext_base, dma_ext_stride;
	wire [ADDR-1:0] dma_sram_base, desc_addr;
	wire [ADDR:0] dma_nwords, dma_limit;
	wire [7:0] dma_nblk, desc_row, desc_col, desc_chan;
	wire [9:0] wgt_base, bias_addr;
	wire signed [ADDR+2:0] tile_addr;
	wire signed [9:0] y0, x0;
	wire [3:0] lane_on, desc_cols;
	wire [127:0] bias;

	layer_controller #(.EAW(EAW), .ADDR(ADDR), .N(4), .CREDITS(8)) dut (
		.clk(clk), .rst_n(!init), .go(go_any && !init), .busy(busy), .done(done), .img_phase(img_phase), .load_img(load_img),
		.ld_base(ld_base), .ld_stride(ld_stride), .ld_words(ld_words), .ld_nblk(ld_nblk), .ld_sram(ld_sram),
		.wgt_ext_base(wgt_ext_base), .m(m), .n_groups(n_groups), .last_cols(last_cols),
		.out_h(out_h), .out_w(out_w), .pad(pad), .pad_t(pad_t), .stride(stride),
		.tile_addr0(tile_addr0), .row_step(row_step), .out_base(out_base), .out_rp_w(out_rp_w), .out_ch_pitch(out_ch_pitch),
		.dma_start(dma_start), .dma_ext_base(dma_ext_base), .dma_ext_stride(dma_ext_stride), .dma_sram_base(dma_sram_base),
		.dma_nwords(dma_nwords), .dma_nblk(dma_nblk), .dma_lim_on(dma_lim_on), .dma_limit(dma_limit), .dma_done(dma_done && !init),
		.feed_start(feed_start), .wgt_base(wgt_base), .tile_addr(tile_addr), .y0(y0), .x0(x0), .lane_on(lane_on),
		.act_busy(act_busy), .wgt_rd(wgt_rd),
		.desc_push(desc_push), .desc_addr(desc_addr), .desc_cols(desc_cols), .desc_row(desc_row), .desc_col(desc_col),
		.desc_chan(desc_chan), .desc_full(desc_full), .pkt_pop(pkt_pop && !init), .pkt_last(pkt_last),
		.bias_rd(bias_rd), .bias_addr(bias_addr), .wgt_rdata(wgt_rdata), .bias(bias)
	);
	// a large-filter layer where the next group is loaded in place, and the layer finishes
	reg seen_lp;
	always @(posedge clk) if (init) seen_lp <= 1'b0; else if (dma_lim_on) seen_lp <= 1'b1;
	always @* cover(!init && done && seen_lp && n_groups == 7'd2);
endmodule
