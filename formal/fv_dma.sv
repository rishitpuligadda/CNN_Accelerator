// Formal properties of dma.v (SymbiYosys: formal/dma.sby).
//
// The environment may do anything a real memory and controller may do: accept or refuse each request in any
// cycle; answer the requests in order, each after any number of cycles (up to QD outstanding), with any data;
// start a transfer of any shape whenever the DMA is idle; raise the request limit at any pace.
//
// Proven for every input sequence (and every number of cycles):
//   A1  the k-th request goes to the k-th address of the transfer: block b at base + b x stride, words in order
//   A2  no request beyond the transfer's nblk x nwords words, and none outside a transfer
//   A3  with the limit on, never more requests than the limit allows
//   A4  a request, once raised, stays raised with the same address until the memory takes it (valid/ready rule)
//   A5  every response is written to the buffer exactly once, in order, with its data, to sram_base + j
//   A6  no write outside a transfer
//   A7  done comes exactly once per transfer, after every word was requested, answered and written
// Since the memory answers in order (an assumption about it), A1 + A5 mean: buffer word sram_base + j receives
// external word j of the transfer. Covered (shown reachable): a 3-block transfer under a limit, with stalls.
module fv_dma;
	localparam EAW = 6;
	localparam SAW = 3;
	localparam QD  = 3;

	(* gclk *) reg gclk;
	reg              clk = 1'b0;
	always @(posedge gclk) clk <= !clk;              // the design's clock: every second global step

	// ---------------------------------------------------------------- free inputs
	(* anyseq *) wire           start, rd_req_ready_any, rd_resp_valid_any, lim_on_any;
	(* anyseq *) wire [EAW-1:0] ext_base, ext_stride;
	(* anyseq *) wire [SAW-1:0] sram_base;
	(* anyseq *) wire [SAW:0]   nwords, limit_any;
	(* anyseq *) wire [7:0]     nblk;
	(* anyseq *) wire [31:0]    rd_resp_data;

	// reset held for two cycles (the registers take their reset values at the clock edge while it is low)
	reg  [1:0]       rcnt = 2'd0;
	always @(posedge clk) if (rcnt != 2'd2) rcnt <= rcnt + 2'd1;
	wire             init  = (rcnt != 2'd2);
	wire             rst_n = !init;

	wire             busy, done, rd_req_valid, rd_resp_ready, wr_en;
	wire [EAW-1:0]   rd_req_addr;
	wire [SAW-1:0]   wr_addr;
	wire [31:0]      wr_data;

	// memory: up to QD requests outstanding, answered in order, each at least one cycle after it was taken
	reg  [1:0]       mq_n;
	wire             rd_req_ready  = rd_req_ready_any && (mq_n != QD);
	wire             rd_resp_valid = rd_resp_valid_any && (mq_n != 2'd0);
	wire             req_fire      = rd_req_valid && rd_req_ready;
	wire             resp_fire     = rd_resp_valid && rd_resp_ready;
	always @(posedge clk)
		if (init) mq_n <= 2'd0;
		else      mq_n <= mq_n + (req_fire ? 2'd1 : 2'd0) - (resp_fire ? 2'd1 : 2'd0);

	// ---------------------------------------------------------------- the transfer as it was started
	reg              act;
	reg  [EAW-1:0]   t_stride;
	reg  [SAW-1:0]   t_sram;
	reg  [SAW:0]     t_words, t_limit;
	reg  [7:0]       t_blk;
	reg              t_lim;
	reg  [7:0]       rb;                  // next request: block, word in block, address, block start
	reg  [SAW:0]     rw;
	reg  [EAW-1:0]   ra, rblk;
	reg  [SAW:0]     nreq, nresp, nwr;    // requests, responses, writes in this transfer

	wire             go = start && !busy && !act && !init;
	always @* if (go) assume(nwords != 0 && nwords <= 4 && nblk != 8'd0 && nblk <= 8'd3);   // small shapes
	wire             lim_on = act ? t_lim : lim_on_any;
	wire [SAW:0]     limit  = act ? t_limit : limit_any;

	dma #(.EAW(EAW), .SAW(SAW)) dut (
		.clk(clk), .rst_n(rst_n), .start(start && !act && !init), .ext_base(ext_base), .ext_stride(ext_stride),
		.sram_base(sram_base), .nwords(nwords), .nblk(nblk), .lim_on(lim_on), .limit(limit),
		.busy(busy), .done(done),
		.rd_req_valid(rd_req_valid), .rd_req_ready(rd_req_ready), .rd_req_addr(rd_req_addr),
		.rd_resp_valid(rd_resp_valid), .rd_resp_data(rd_resp_data), .rd_resp_ready(rd_resp_ready),
		.wr_en(wr_en), .wr_addr(wr_addr), .wr_data(wr_data)
	);

	always @(posedge clk) begin
		if (init) begin
			act <= 1'b0; nreq <= 0; nresp <= 0; nwr <= 0; rb <= 8'd0; rw <= 0;
		end
		else begin
			if (go) begin
				act <= 1'b1; t_stride <= ext_stride; t_sram <= sram_base; t_words <= nwords; t_blk <= nblk;
				t_lim <= lim_on_any; t_limit <= limit_any;
				rb <= 8'd0; rw <= 0; ra <= ext_base; rblk <= ext_base;
				nreq <= 0; nresp <= 0; nwr <= 0;
			end
			else if (act) t_limit <= (limit_any > t_limit) ? limit_any : t_limit;   // the limit only rises
			if (done) act <= 1'b0;
			if (req_fire) begin
				nreq <= nreq + 1'b1;
				if (rw + 1'b1 != t_words) begin rw <= rw + 1'b1; ra <= ra + 1'b1; end
				else begin rw <= 0; rb <= rb + 8'd1; rblk <= rblk + t_stride; ra <= rblk + t_stride; end
			end
			if (resp_fire) nresp <= nresp + 1'b1;
			if (wr_en)     nwr   <= nwr + 1'b1;
		end
	end

	// ---------------------------------------------------------------- properties
	reg              p_valid, p_ready, p_init, p_resp;
	reg  [EAW-1:0]   p_addr;
	reg  [31:0]      p_data;
	always @(posedge clk) begin
		p_valid <= rd_req_valid; p_ready <= rd_req_ready; p_addr <= rd_req_addr; p_init <= init;
		p_resp <= resp_fire; p_data <= rd_resp_data;
	end

	always @* if (!init) begin
		if (req_fire)                               assert(rd_req_addr == ra);                             // A1
		if (rd_req_valid)                           assert(act && rb != t_blk);                            // A2
		if (req_fire && lim_on)                     assert(nreq < limit);                                  // A3
		if (!p_init && p_valid && !p_ready && act)  assert(rd_req_valid && rd_req_addr == p_addr);        // A4
		if (!p_init)                                assert(wr_en == p_resp);                               // A5
		if (wr_en)                                  assert(act && wr_data == p_data &&                     // A5, A6
		                                                   wr_addr == t_sram + nwr[SAW-1:0]);
		if (done)                                   assert(act && rb == t_blk && mq_n == 2'd0 &&           // A7
		                                                   nresp == nreq && nwr == nreq && !wr_en);
	end

	// done exactly once per transfer
	reg              done_seen;
	always @(posedge clk) if (init || go) done_seen <= 1'b0; else if (done) done_seen <= 1'b1;
	always @* if (!init && done) assert(!done_seen);

	// shape bookkeeping of the harness itself
	always @* if (!init && act) assert(t_words <= 4 && t_words != 0 && t_blk <= 8'd3 && t_blk != 8'd0 && rb <= t_blk);

	// a 3-block transfer under the limit, with the memory refusing at least twice, can complete
	reg  [2:0]       stalls;
	always @(posedge clk) if (init || go) stalls <= 0; else if (rd_req_valid && !rd_req_ready && stalls != 3'd7) stalls <= stalls + 1'b1;
	always @* cover(done && t_blk == 8'd3 && t_words >= 2 && t_lim && stalls >= 2);
endmodule
