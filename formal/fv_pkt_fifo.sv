// Formal properties of pkt_fifo.v (SymbiYosys: formal/pkt_fifo.sby).
// The environment pushes and pops in any pattern, except pushing into a full FIFO (the credit counter in
// layer_controller.v guarantees that; fv_layer_controller.sv proves it). Each pushed word is numbered, so
// "the k-th word out is the k-th word in" can be checked; the FIFO never looks at its data, so this covers all data.
//   F1  the k-th word popped is the k-th word pushed (nothing lost, duplicated or reordered)
//   F2  out_valid exactly when it holds a word; full exactly when it holds DEPTH words
//   F3  it never holds more than DEPTH words
module fv_pkt_fifo;
	localparam W = 6, DEPTH = 4;
	(* gclk *) reg gclk;
	reg clk = 1'b0;
	always @(posedge gclk) clk <= !clk;
	reg  [1:0] rcnt = 2'd0;
	always @(posedge clk) if (rcnt != 2'd2) rcnt <= rcnt + 2'd1;
	wire init = (rcnt != 2'd2);

	(* anyseq *) wire push_any, out_ready;
	wire out_valid, full;
	wire [W-1:0] dout;
	reg  [W-1:0] npush, npop;
	wire push = push_any && !init;
	always @* if (!init && full) assume(!push);

	pkt_fifo #(.W(W), .DEPTH(DEPTH)) dut (
		.clk(clk), .rst_n(!init), .push(push), .din(npush), .out_valid(out_valid), .out_ready(out_ready),
		.dout(dout), .full(full)
	);
	wire pop = out_valid && out_ready && !init;
	always @(posedge clk) begin
		if (init) begin npush <= 0; npop <= 0; end
		else begin
			if (push) npush <= npush + 1'b1;
			if (pop)  npop  <= npop + 1'b1;
		end
	end
	wire [W-1:0] held = npush - npop;
	always @* if (!init) begin
		if (pop) assert(dout == npop);                               // F1
		assert(out_valid == (held != 0));                            // F2
		assert(full == (held == DEPTH));                             // F2
		assert(held <= DEPTH);                                       // F3
	end
	reg was_full;
	always @(posedge clk) if (init) was_full <= 1'b0; else if (full) was_full <= 1'b1;
	always @* cover(!init && was_full && pop && push && held == 2);           // filled up, then drains and refills
endmodule
