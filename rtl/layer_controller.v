module layer_controller #(
    parameter EAW  = 24,
    parameter ADDR = 11,
    parameter N       = 4,
    parameter CREDITS = 8
) (
    input                          clk,
    input                          rst_n,
    input                          go,
    output reg                     busy,
    output reg                     done,
    output reg                     img_phase,
    input                          load_img,

    input      [EAW-1:0]           ld_base,       // input load (S_IMG): ld_nblk blocks of ld_words, ld_stride apart
    input      [EAW-1:0]           ld_stride,
    input      [ADDR:0]            ld_words,
    input      [7:0]               ld_nblk,
    input                          ld_sram,       // first buffer word: 0 (with the guard word) or 1
    input      [EAW-1:0]           wgt_ext_base,
    input      [10:0]              m,
    input      [6:0]               n_groups,
    input      [3:0]               last_cols,
    input      [7:0]               out_h,
    input      [7:0]               out_w,
    input      [2:0]               pad,
    input      [2:0]               pad_t,
    input      [2:0]               stride,
    input  signed [ADDR+2:0]       tile_addr0,
    input      [ADDR+1:0]          row_step,
    input      [ADDR-1:0]          out_base,
    input      [ADDR-1:0]          out_rp_w,
    input      [ADDR-1:0]          out_ch_pitch,

    output                         dma_start,
    output     [EAW-1:0]           dma_ext_base,
    output     [EAW-1:0]           dma_ext_stride,
    output     [ADDR-1:0]          dma_sram_base,
    output     [ADDR:0]            dma_nwords,
    output     [7:0]               dma_nblk,
    output                         dma_lim_on,
    output     [ADDR:0]            dma_limit,
    input                          dma_done,

    output                         feed_start,
    output     [9:0]               wgt_base,
    output signed [ADDR+2:0]       tile_addr,
    output signed [9:0]            y0,
    output signed [9:0]            x0,
    output     [3:0]               lane_on,
    input                          act_busy,
    input                          wgt_rd,        // the weight feeder reads a word this cycle

    output                         desc_push,
    output     [ADDR-1:0]          desc_addr,
    output     [3:0]               desc_cols,
    output     [7:0]               desc_row,
    output     [7:0]               desc_col,
    output     [7:0]               desc_chan,
    input                          desc_full,
    input                          pkt_pop,
    input                          pkt_last,

    output                         bias_rd,
    output     [9:0]               bias_addr,
    input      [31:0]              wgt_rdata,
    output reg [N*32-1:0]          bias
);
	localparam S_IDLE   = 4'd0;
	localparam S_IMG    = 4'd1;
	localparam S_IMG_W  = 4'd2;
	localparam S_WLOAD  = 4'd3;
	localparam S_WLOADW = 4'd4;
	localparam S_PREF   = 4'd5;
	localparam S_ISSUE  = 4'd6;
	localparam S_WAIT   = 4'd7;
	localparam S_GEND   = 4'd8;
	localparam S_DRAIN  = 4'd9;
	localparam S_BWAIT  = 4'd10;
	localparam S_BIAS   = 4'd11;

	localparam integer FLIGHT = 2 * N + 8;
	integer            bk;


	reg  [3:0]             state;
	reg  [6:0]             g;
	reg                    half, dbuf, wpend;
	reg  [2:0]             since_end;
	reg  [EAW-1:0]         wptr;
	reg  [7:0]             oh, ow;
	reg  [ADDR+1:0]        tx;
	reg  signed [ADDR+2:0] row_addr;
	reg  signed [9:0]      y0_r;
	reg  [ADDR-1:0]        o_grp_base, o_row_base;
	reg  [15:0]            tiles_issued, tiles_done;
	reg  [4:0]             fl_cnt;
	reg  [5:0]             credits;
	reg  [2:0]             bcnt;
	// Weight groups too large for two to fit the buffer (M + 4 > 512) are not double-buffered; instead the next
	// group is loaded in place during the current group's last pass: the DMA may only request word i once the
	// feeder has read word i of that pass (words 0-3, the biases, were read before the pass began).
	reg                    lp;            // that load is running
	reg  [10:0]            rd_n;          // weight words the feeder has read in this last pass

	localparam integer     NM1        = N - 1;
	wire        [2:0]      need       = ({21'd0, m} >= NM1) ? 3'd0 : NM1[2:0] - m[2:0];
	wire        [2:0]      ncols      = {2'b00, desc_cols[0]} + {2'b00, desc_cols[1]} +
	                                    {2'b00, desc_cols[2]} + {2'b00, desc_cols[3]};
	wire                   issue      = (state == S_ISSUE) && !act_busy && !desc_full && (since_end >= need) &&
	                                    (credits >= {3'b000, ncols});
	wire                   last_ow    = ({1'b0, ow} + 9'd4) >= {1'b0, out_w};
	wire                   last_oh    = (oh == out_h - 1'b1);
	wire                   last_group = (g == n_groups - 1'b1);
	wire                   pref_go    = dbuf && ({1'b0, g} + 8'd1 < {1'b0, n_groups});
	wire signed [9:0]      pad_s      = $signed({7'd0, pad});
	wire signed [9:0]      pad_t_s    = $signed({7'd0, pad_t});
	wire        [10:0]     gw         = m + 11'd4;
	wire        [1:0]      bidx       = bcnt[1:0] - 2'd1;
	wire        [ADDR+1:0] x_step     = {{(ADDR-3){1'b0}}, stride, 2'b00};
	wire                   stream_go  = issue && last_ow && last_oh && !dbuf && !last_group;

	assign dma_start     = (state == S_IMG) || (state == S_WLOAD) || (state == S_PREF && pref_go) || stream_go;
	assign dma_lim_on    = lp;
	assign dma_limit     = {{(ADDR-10){1'b0}}, rd_n} + 12'd4;
	assign dma_ext_base  = (state == S_IMG) ? ld_base : wptr;
	assign dma_ext_stride = (state == S_IMG) ? ld_stride : {EAW{1'b0}};
	assign dma_nblk      = (state == S_IMG) ? ld_nblk : 8'd1;
	assign dma_sram_base = (state == S_IMG)   ? {{(ADDR-1){1'b0}}, ld_sram} :
	                       (state == S_WLOAD || !dbuf) ? {{(ADDR-10){1'b0}}, half, 9'd0} :
	                                            {{(ADDR-10){1'b0}}, ~half, 9'd0};
	assign dma_nwords    = (state == S_IMG) ? ld_words : {{(ADDR-10){1'b0}}, gw};

	assign feed_start = issue;
	assign wgt_base   = {half, 9'd4};
	assign bias_rd    = (state == S_BIAS) && (bcnt < 3'd4);
	assign bias_addr  = {half, 7'd0, bcnt[1:0]};
	assign tile_addr  = row_addr + $signed({1'b0, tx});
	assign y0         = y0_r;
	assign x0         = $signed({1'b0, tx[8:0]}) - pad_s;

	genvar i;
	generate
		for (i = 0; i < 4; i = i + 1) begin : LN
			localparam [8:0] OFS = i;
			assign lane_on[i] = ({1'b0, ow} + OFS) < {1'b0, out_w};
		end
	endgenerate

	assign desc_push = issue;
	assign desc_addr = o_row_base + {{(ADDR-6){1'b0}}, ow[7:2]};
	assign desc_cols = last_group ? last_cols : 4'hF;
	assign desc_row  = oh;
	assign desc_col  = ow;
	assign desc_chan = {g[5:0], 2'b00};          // at most 255 filters, so g <= 63

	always @(posedge clk or negedge rst_n) begin
		if (!rst_n) begin
			state        <= S_IDLE;
			busy         <= 1'b0;
			done         <= 1'b0;
			img_phase    <= 1'b0;
			g            <= 7'd0;
			half         <= 1'b0;
			dbuf         <= 1'b0;
			wpend        <= 1'b0;
			since_end    <= 3'd7;
			wptr         <= {EAW{1'b0}};
			oh           <= 8'd0;
			ow           <= 8'd0;
			tx           <= {(ADDR+2){1'b0}};
			row_addr     <= {(ADDR+3){1'b0}};
			y0_r         <= 10'd0;
			o_grp_base   <= {ADDR{1'b0}};
			o_row_base   <= {ADDR{1'b0}};
			tiles_issued <= 16'd0;
			tiles_done   <= 16'd0;
			fl_cnt       <= 5'd0;
			credits      <= CREDITS[5:0];
			bcnt         <= 3'd0;
			bias         <= {(N*32){1'b0}};
			lp           <= 1'b0;
			rd_n         <= 11'd0;
		end
		else begin
			done <= 1'b0;
			if (pkt_last) tiles_done <= tiles_done + 1'b1;
			if (dma_done) wpend <= 1'b0;
			if (act_busy)               since_end <= 3'd0;
			else if (since_end != 3'd7) since_end <= since_end + 1'b1;
			credits <= credits - (issue ? {3'b000, ncols} : 6'd0) + {5'd0, pkt_pop};
			if (issue)                  fl_cnt <= FLIGHT[4:0];
			else if (fl_cnt != 5'd0)    fl_cnt <= fl_cnt - 1'b1;
			if (stream_go) begin                                    // next group, in place, behind the feeder
				lp    <= 1'b1;
				rd_n  <= 11'd0;
				wpend <= 1'b1;
				wptr  <= wptr + {{(EAW-11){1'b0}}, gw};
			end
			else if (lp && wgt_rd)
				rd_n <= rd_n + 1'b1;

			case (state)
				S_IDLE: begin
					if (go) begin
						busy         <= 1'b1;
						img_phase    <= load_img;
						g            <= 7'd0;
						half         <= 1'b0;
						dbuf         <= (m + 11'd4 <= 11'd512);
						wpend        <= 1'b0;
						wptr         <= wgt_ext_base;
						o_grp_base   <= out_base;
						tiles_issued <= 16'd0;
						tiles_done   <= 16'd0;
						state        <= load_img ? S_IMG : S_WLOAD;   // later layers find their input in the buffer
					end
				end

				S_IMG: state <= S_IMG_W;

				S_IMG_W: begin
					if (dma_done) begin
						img_phase <= 1'b0;
						state     <= S_WLOAD;
					end
				end

				S_WLOAD: begin
					wptr  <= wptr + {{(EAW-11){1'b0}}, gw};
					state <= S_WLOADW;
				end

				S_WLOADW: if (dma_done) state <= S_PREF;

				S_PREF: begin
					oh         <= 8'd0;
					ow         <= 8'd0;
					tx         <= {(ADDR+2){1'b0}};
					row_addr   <= tile_addr0;
					y0_r       <= -pad_t_s;
					o_row_base <= o_grp_base;
					if (pref_go) begin
						wptr  <= wptr + {{(EAW-11){1'b0}}, gw};
						wpend <= 1'b1;
					end
					state <= S_BWAIT;
				end

				S_BWAIT: begin
					if (fl_cnt == 5'd0) begin
						bcnt  <= 3'd0;
						state <= S_BIAS;
					end
				end

				S_BIAS: begin
					for (bk = 0; bk < N; bk = bk + 1)
						if (bcnt != 3'd0 && bidx == bk[1:0])
							bias[bk*32 +: 32] <= wgt_rdata;
					if (bcnt == 3'd4)
						state <= S_ISSUE;
					else
						bcnt <= bcnt + 1'b1;
				end

				S_ISSUE: begin
					if (issue) begin
						tiles_issued <= tiles_issued + 1'b1;
						if (!last_ow) begin
							ow    <= ow + 8'd4;
							tx    <= tx + x_step;
							state <= S_WAIT;
						end
						else begin
							ow         <= 8'd0;
							tx         <= {(ADDR+2){1'b0}};
							oh         <= oh + 1'b1;
							y0_r       <= y0_r + $signed({7'd0, stride});
							row_addr   <= row_addr + $signed({1'b0, row_step});
							o_row_base <= o_row_base + out_rp_w;
							state      <= last_oh ? S_GEND : S_WAIT;
						end
					end
				end

				S_WAIT: if (!act_busy) state <= S_ISSUE;

				S_GEND: begin
					if (!act_busy) begin
						if (last_group)
							state <= S_DRAIN;
						else if (!dbuf) begin
							if (!wpend) begin                           // the next group has arrived
								g          <= g + 1'b1;
								o_grp_base <= o_grp_base + (out_ch_pitch << 2);
								lp         <= 1'b0;
								state      <= S_PREF;
							end
						end
						else if (!wpend) begin
							g          <= g + 1'b1;
							half       <= ~half;
							o_grp_base <= o_grp_base + (out_ch_pitch << 2);
							state      <= S_PREF;
						end
					end
				end

				S_DRAIN: begin
					if (tiles_done == tiles_issued) begin
						busy  <= 1'b0;
						done  <= 1'b1;
						state <= S_IDLE;
					end
				end

				default: state <= S_IDLE;
			endcase
		end
	end

`ifdef FORMAL
	// ---------------------------------------------------------------- formal properties (formal/layer_controller.sby)
	// Environment (assumptions): the DMA reports done only for a transfer it was given; a packet is only taken
	// from the FIFO after its tile was issued; the weight feeder reads only while the activation feeder is busy.
	// Proven for every input sequence:
	//   K1  credits = CREDITS - (packets issued but not yet taken): the array never has more packets in flight
	//       than the packet FIFO holds, so a packet can never be pushed into a full FIFO (and none is ever lost)
	//   K2  no DMA transfer is ever started while one is still running
	//   K3  in-place weight loading (filters too large for two groups in the buffer): it starts only between two
	//       tiles of the group's last pass, into the half the feeder reads; while it runs no other DMA starts and
	//       the feeder starts no further pass; its request limit is 4 + the weight words the feeder has read
	//       since it started; the next group's biases are read only after it has finished
	reg              f_init = 1'b1;
	reg  [5:0]       f_out;               // packets issued, not yet taken by the vector unit
	reg              f_dma;               // a DMA transfer is running
	reg  [10:0]      f_rd;                // weight words read since the in-place load started
	always @(posedge clk) f_init <= 1'b0;
	always @* if (!f_init) begin
		if (dma_done) assume(f_dma && !dma_start);
		if (pkt_pop)  assume(f_out != 6'd0);
		if (wgt_rd)   assume(act_busy);
	end
	always @(posedge clk) begin
		if (!rst_n) begin
			f_out <= 6'd0; f_dma <= 1'b0; f_rd <= 11'd0;
		end
		else begin
			f_out <= f_out + (issue ? {3'b000, ncols} : 6'd0) - {5'd0, pkt_pop};
			if (dma_start) f_dma <= 1'b1;
			else if (dma_done) f_dma <= 1'b0;
			if (stream_go)       f_rd <= 11'd0;
			else if (lp && wgt_rd) f_rd <= f_rd + 11'd1;
		end
	end
	always @* if (!f_init && rst_n) begin
		assert(credits == CREDITS[5:0] - f_out && f_out <= CREDITS[5:0]);                   // K1
		if (dma_start) assert(!f_dma);                                                       // K2
		if (stream_go) assert(!act_busy && !lp && !wpend && !dbuf && !f_dma &&               // K3
		                      dma_sram_base == {{(ADDR-10){1'b0}}, half, 9'd0} && wgt_base == {half, 9'd4});
		if (lp) assert(wpend || state == S_GEND);                                            // K3
		if (lp && dma_start) assert(1'b0);                                                   // K3
		if (lp) assert(!(feed_start));                                                       // K3: no new pass
		if (lp) assert(dma_lim_on && dma_limit == {1'b0, f_rd} + 12'd4 && rd_n == f_rd);     // K3
		if (!lp) assert(!dma_lim_on);
		if (bias_rd && !dbuf) assert(!wpend && !lp);                                         // K3
	end
`endif
endmodule
