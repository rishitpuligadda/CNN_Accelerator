// Formal properties of writeback.v (SymbiYosys: formal/writeback.sby).
// The environment starts a write-back of any shape when the unit is idle and holds its settings until done (the
// unit reads src, nwords, nblk and ext_stride during the transfer; layer_seq.v keeps them for the whole layer);
// the external memory accepts each write in any cycle; the buffer is a RAM with a one-cycle read.
//   W1  the k-th write goes to the k-th address of the transfer: block b at ext_base + b x stride, words in order
//   W2  ... and carries buffer word src + k
//   W3  a write request, once raised, keeps its address and data until the memory takes it
//   W4  exactly nblk x nwords writes, then done once; nothing outside a transfer
module fv_writeback;
	localparam EAW = 6, ADDR = 4;
	(* gclk *) reg gclk;
	reg clk = 1'b0;
	always @(posedge gclk) clk <= !clk;
	reg  [1:0] rcnt = 2'd0;
	always @(posedge clk) if (rcnt != 2'd2) rcnt <= rcnt + 2'd1;
	wire init = (rcnt != 2'd2);

	(* anyseq *) wire start_any, wr_req_ready;
	(* anyseq *) wire [ADDR-1:0] src_any;
	(* anyseq *) wire [ADDR:0]   nwords_any;
	(* anyseq *) wire [7:0]      nblk_any;
	(* anyseq *) wire [EAW-1:0]  ext_base, ext_stride_any;
	reg  [ADDR-1:0] t_src;
	reg  [ADDR:0]   t_words;
	reg  [7:0]      t_blk;
	reg  [EAW-1:0]  t_stride;

	function [31:0] g(input [ADDR-1:0] a); g = {4{a ^ 4'h9, a}}; endfunction
	wire done, busy, buf_en, wr_req_valid;
	wire [ADDR-1:0] buf_addr;
	wire [EAW-1:0]  wr_req_addr;
	wire [31:0]     wr_req_data;
	reg  [31:0]     buf_rdata;                       // registered RAM read
	always @(posedge clk) if (buf_en) buf_rdata <= g(buf_addr); else buf_rdata <= 32'hx;

	reg act;
	wire [ADDR-1:0] src        = act ? t_src    : src_any;      // held during the transfer
	wire [ADDR:0]   nwords     = act ? t_words  : nwords_any;
	wire [7:0]      nblk       = act ? t_blk    : nblk_any;
	wire [EAW-1:0]  ext_stride = act ? t_stride : ext_stride_any;
	wire go = start_any && !busy && !act && !init;
	always @* if (go) assume(nwords != 0 && nwords <= 4 && nblk != 0 && nblk <= 8'd3);
	writeback #(.EAW(EAW), .ADDR(ADDR)) dut (
		.clk(clk), .rst_n(!init), .start(go), .src(src), .nwords(nwords), .nblk(nblk), .ext_base(ext_base),
		.ext_stride(ext_stride), .done(done), .busy(busy), .buf_en(buf_en), .buf_addr(buf_addr), .buf_rdata(buf_rdata),
		.wr_req_valid(wr_req_valid), .wr_req_ready(wr_req_ready), .wr_req_addr(wr_req_addr), .wr_req_data(wr_req_data)
	);
	wire fire = wr_req_valid && wr_req_ready;
	reg  [ADDR:0]   ww;
	reg  [7:0]      wb;
	reg  [EAW-1:0]  wa, wblk;
	reg  [ADDR:0]   k;
	always @(posedge clk) begin
		if (init) begin act <= 1'b0; wb <= 0; ww <= 0; k <= 0; end
		else begin
			if (go) begin
				act <= 1'b1; t_src <= src; t_words <= nwords; t_blk <= nblk; t_stride <= ext_stride;
				wb <= 0; ww <= 0; wa <= ext_base; wblk <= ext_base; k <= 0;
			end
			if (done) act <= 1'b0;
			if (fire) begin
				k <= k + 1'b1;
				if (ww + 1'b1 != t_words) begin ww <= ww + 1'b1; wa <= wa + 1'b1; end
				else begin ww <= 0; wb <= wb + 8'd1; wblk <= wblk + t_stride; wa <= wblk + t_stride; end
			end
		end
	end
	reg p_v, p_r, p_init; reg [EAW-1:0] p_a; reg [31:0] p_d;
	always @(posedge clk) begin p_v <= wr_req_valid; p_r <= wr_req_ready; p_a <= wr_req_addr; p_d <= wr_req_data; p_init <= init; end
	reg done_seen;
	always @(posedge clk) if (init || go) done_seen <= 1'b0; else if (done) done_seen <= 1'b1;
	always @* if (!init) begin
		if (wr_req_valid) assert(act && wb != t_blk);                                       // W4
		if (fire)         assert(wr_req_addr == wa && wr_req_data == g(t_src + k[ADDR-1:0])); // W1, W2
		if (!p_init && p_v && !p_r && act) assert(wr_req_valid && wr_req_addr == p_a && wr_req_data == p_d); // W3
		if (done)         assert(act && wb == t_blk && !done_seen);                          // W4
		if (act)          assert(t_words <= 4 && t_words != 0 && t_blk <= 8'd3 && t_blk != 0 && wb <= t_blk);
	end
	always @* cover(!init && done && t_blk == 8'd3 && t_words >= 2);
endmodule
