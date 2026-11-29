// Formal properties of wgt_feeder.v (SymbiYosys: formal/wgt_feeder.sby).
// The activation feeder may advance in any pattern; the weight RAM has a one-cycle read.
//   G1  after start(base), the k-th weight read is at base + k (so the in-place loading of the next weight group,
//       which writes word i only after the k-th read with k >= i - 3, never overwrites a word still to be read)
//   G2  each read comes out as valid lanes exactly three cycles later, with the word that was read
module fv_wgt_feeder;
	localparam ADDR = 5;
	(* gclk *) reg gclk;
	reg clk = 1'b0;
	always @(posedge gclk) clk <= !clk;
	reg  [1:0] rcnt = 2'd0;
	always @(posedge clk) if (rcnt != 2'd2) rcnt <= rcnt + 2'd1;
	wire init = (rcnt != 2'd2);

	(* anyseq *) wire start_any, adv_any;
	(* anyseq *) wire [ADDR-1:0] base;
	wire start = start_any && !init, adv = adv_any && !init && !start;
	function [31:0] h(input [ADDR-1:0] a); h = {a, ~a, a ^ 5'h15, a, 12'h5A5}; endfunction
	wire mem_en, valid;
	wire [ADDR-1:0] mem_addr;
	wire [31:0] lanes;
	reg  [31:0] mem_rdata;
	always @(posedge clk) mem_rdata <= mem_en ? h(mem_addr) : 32'hx;
	wgt_feeder #(.WIDTH(32), .ADDR(ADDR), .OUT_REG(1)) dut (
		.clk(clk), .rst_n(!init), .start(start), .base(base), .adv(adv), .mem_rdata(mem_rdata),
		.mem_en(mem_en), .mem_addr(mem_addr), .lanes(lanes), .valid(valid)
	);
	reg started; reg [ADDR-1:0] expect_a;
	reg [2:0] v_pipe; reg [ADDR-1:0] a1, a2, a3;
	always @(posedge clk) begin
		if (init) begin started <= 1'b0; v_pipe <= 3'b000; end
		else begin
			if (start) begin started <= 1'b1; expect_a <= base; end
			else if (adv) expect_a <= expect_a + 1'b1;
			v_pipe <= {v_pipe[1:0], adv};
			a1 <= mem_addr; a2 <= a1; a3 <= a2;
		end
	end
	reg [1:0] icnt = 0;
	always @(posedge clk) if (!init && icnt != 2'd3) icnt <= icnt + 1'b1;
	always @* if (!init) begin
		if (adv && started) assert(mem_en && mem_addr == expect_a);               // G1
		if (icnt == 2'd3)   assert(valid == v_pipe[2]);                            // G2
		if (icnt == 2'd3 && valid) assert(lanes == h(a3));                         // G2
	end
	always @* cover(!init && valid && started && expect_a == base + 5'd3);
endmodule
