/*
 * Lumiere GPU
 * Copyright (C) 2026 Awe Morris
 *
 * SPDX-License-Identifier: Zlib
 */

`timescale 1ns / 1ps
`default_nettype none

module tb_ttb_feed;
	localparam SA_C    = 4;
	localparam SA_NMEM = 2;
	localparam SA_MACC = 2;
	localparam WORD_W  = SA_C * 16;

	reg clk;
	reg rst_n;
	reg adv;
	reg kill;
	reg rd_v;
	reg [1:0] rd_m;
	reg [1:0] rd_s;
	reg [SA_C*5-1:0] rd_exp;
	reg [SA_NMEM*SA_MACC*WORD_W-1:0] q;

	wire x_v;
	wire [SA_C-1:0] x_sign;
	wire [SA_C*11-1:0] x_sig;
	wire [SA_C*6-1:0] x_sh;
	wire [SA_C*5-1:0] rowexp;

	ttb_feed #(
		.SA_C(SA_C),
		.SA_NMEM(SA_NMEM),
		.SA_MACC(SA_MACC)
	) dut (
		.clk    (clk),
		.rst_n  (rst_n),
		.adv    (adv),
		.kill   (kill),
		.rd_v   (rd_v),
		.rd_m   (rd_m),
		.rd_s   (rd_s),
		.rd_exp (rd_exp),
		.q      (q),
		.x_v    (x_v),
		.x_sign (x_sign),
		.x_sig  (x_sig),
		.x_sh   (x_sh),
		.rowexp (rowexp)
	);

	initial clk = 1'b0;
	always #5 clk = ~clk;

	integer n_err;

	task step;
		begin
			@(posedge clk);
			#1;
		end
	endtask

	initial begin
		n_err = 0;
		rst_n = 1'b0;
		adv = 1'b0;
		kill = 1'b0;
		rd_v = 1'b0;
		rd_m = 2'd0;
		rd_s = 2'd0;
		rd_exp = {SA_C{5'd1}};
		q = {(SA_NMEM*SA_MACC*WORD_W){1'b0}};
		repeat (2) step();
		rst_n = 1'b1;
		#1;
		if (x_v !== 1'b0) begin
			$display("FAIL tb_ttb_feed: x_v not 0 after reset");
			n_err = n_err + 1;
		end

		/* Cycle 0: kill sets rowexp = all 1s */
		@(negedge clk);
		adv = 1'b1; kill = 1'b1; rd_v = 1'b1; rd_m = 2'd1; rd_s = 2'd1;
		rd_exp = {5'd20, 5'd15, 5'd10, 5'd5};
		step();
		if (x_v !== 1'b0 || rowexp !== {SA_C{5'd1}}) begin
			$display("FAIL tb_ttb_feed: kill did not set rowexp=1");
			n_err = n_err + 1;
		end

		/* Cycle 1 (token A): issue feed read at (m=1, s=1) -> index 3 */
		@(negedge clk);
		adv = 1'b1; kill = 1'b0; rd_v = 1'b1; rd_m = 2'd1; rd_s = 2'd1;
		rd_exp = {5'd20, 5'd10, 5'd18, 5'd15};
		step(); /* F1 holds token A */

		/* Bubble: adv=0 must hold pipeline */
		@(negedge clk);
		adv = 1'b0; rd_v = 1'b0;
		step();
		if (x_v !== 1'b0) begin
			$display("FAIL tb_ttb_feed: unexpected x_v during bubble");
			n_err = n_err + 1;
		end

		/* Cycle 2 (token A+1): q word for (1,1) is ready at slot 3:
		 * row0: 0x3C00 (+1.0, e=15, sig=1024, sh=15-15=0)
		 * row1: 0xC000 (-2.0, e=16, sig=1024, sh=18-16=2)
		 * row2: 0x4800 (+8.0, e=18, sig=1024, exp=10<18 -> sh=0)
		 * row3: 0x0001 (subnorm, e=1, sig=1, sh=20-1=19) */
		@(negedge clk);
		adv = 1'b1; rd_v = 1'b0;
		q[3*WORD_W +: WORD_W] = {16'h0001, 16'h4800, 16'hC000, 16'h3C00};
		step(); /* F2 holds word */

		/* Cycle 3 (token A+2): F3 captures unpacked output */
		@(negedge clk);
		adv = 1'b1; rd_v = 1'b0;
		step();
		if (x_v !== 1'b1 ||
		    x_sign !== 4'b0010 ||
		    x_sig[0*11 +: 11] !== 11'd1024 ||
		    x_sig[1*11 +: 11] !== 11'd1024 ||
		    x_sig[2*11 +: 11] !== 11'd1024 ||
		    x_sig[3*11 +: 11] !== 11'd1 ||
		    x_sh[0*6 +: 6] !== 6'd0 ||
		    x_sh[1*6 +: 6] !== 6'd2 ||
		    x_sh[2*6 +: 6] !== 6'd0 ||
		    x_sh[3*6 +: 6] !== 6'd19 ||
		    rowexp !== {5'd20, 5'd10, 5'd18, 5'd15}) begin
			$display("FAIL tb_ttb_feed: mismatch x_v=%0b sign=%b sh=%0d,%0d,%0d,%0d rowexp=%x",
				x_v, x_sign, x_sh[5:0], x_sh[11:6], x_sh[17:12], x_sh[23:18], rowexp);
			n_err = n_err + 1;
		end

		/* Cycle 4: kill clears x_v and resets rowexp to 1 */
		@(negedge clk);
		adv = 1'b1; kill = 1'b1;
		step();
		if (x_v !== 1'b0 || rowexp !== {SA_C{5'd1}}) begin
			$display("FAIL tb_ttb_feed: second kill failed");
			n_err = n_err + 1;
		end

		if (n_err != 0) begin
			$display("FAIL tb_ttb_feed: %0d errors", n_err);
			$fatal(1);
		end
		$display("PASS tb_ttb_feed");
		$finish;
	end
endmodule

`default_nettype wire
