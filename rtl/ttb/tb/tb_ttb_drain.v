/*
 * Lumiere GPU
 * Copyright (C) 2026 Awe Morris
 *
 * SPDX-License-Identifier: Zlib
 */

`timescale 1ns / 1ps
`default_nettype none

module tb_ttb_drain;
	localparam SA_C     = 4;
	localparam SA_ACC_W = 61;
	localparam CW       = $clog2(SA_C);
	localparam IW       = 2 * CW;

	reg clk;
	reg rst_n;
	reg adv;
	reg kill;
	reg drn;
	reg first;
	reg [5:0] g;
	reg [SA_C*19-1:0] colv;
	reg [SA_C*5-1:0] rowexp;
	reg [SA_C*SA_C*SA_ACC_W-1:0] acc;
	reg u_v;
	reg u_ud;
	reg [IW-1:0] u_idx;
	wire ux_v;
	wire [SA_ACC_W-1:0] ux_s;
	wire [17:0] ux_e;

	ttb_drain #(
		.SA_C(SA_C),
		.SA_ACC_W(SA_ACC_W)
	) dut (
		.clk    (clk),
		.rst_n  (rst_n),
		.adv    (adv),
		.kill   (kill),
		.drn    (drn),
		.first  (first),
		.g      (g),
		.colv   (colv),
		.rowexp (rowexp),
		.acc    (acc),
		.u_v    (u_v),
		.u_ud   (u_ud),
		.u_idx  (u_idx),
		.ux_v   (ux_v),
		.ux_s   (ux_s),
		.ux_e   (ux_e)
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
		adv = 1'b0; kill = 1'b0;
		drn = 1'b0; first = 1'b0; g = 6'd0;
		colv = {(SA_C*19){1'b0}};
		rowexp = {SA_C{5'd1}};
		acc = {(SA_C*SA_C*SA_ACC_W){1'b0}};
		u_v = 1'b0; u_ud = 1'b0; u_idx = {IW{1'b0}};
		repeat (2) step();
		rst_n = 1'b1;

		/* Cycle 0: issue first DRN with g=10, colv[0]=30, colv[1]=40, rowexp[2]=20, AND same-cycle frame for col 0 row 2 */
		@(negedge clk);
		adv = 1'b1; drn = 1'b1; first = 1'b1; g = 6'd10;
		colv[0*19 +: 19] = 19'd30;
		colv[1*19 +: 19] = 19'd40;
		rowexp = {5'd1, 5'd20, 5'd1, 5'd1};
		u_v = 1'b1; u_ud = 1'b1; u_idx = {2'd0, 2'd2};
		step(); /* D1, U1 */

		/* Cycle 1: issue next-cycle frame for col 0 row 2 */
		@(negedge clk);
		drn = 1'b0; first = 1'b0;
		u_v = 1'b1; u_ud = 1'b1; u_idx = {2'd0, 2'd2};
		step(); /* D2, U2(same-cycle frame) */

		/* Cycle 2: acc col 0 arrives while D2 writes col 0; same-cycle frame reads BEFORE write -> 0; issue frame for col 1 row 2 */
		@(negedge clk);
		u_v = 1'b1; u_ud = 1'b1; u_idx = {2'd1, 2'd2};
		acc[(0*SA_C + 2)*SA_ACC_W +: SA_ACC_W] = 61'h12345;
		step(); /* col_buf[0] written; ux reflects same-cycle frame (col 0 was invalid) */
		if (ux_v !== 1'b1 || ux_s !== 61'd0 || ux_e !== 18'd0) begin
			$display("FAIL tb_ttb_drain: same-cycle frame got v=%0b s=%x e=%x", ux_v, ux_s, ux_e);
			n_err = n_err + 1;
		end

		/* Cycle 3: acc col 1 arrives; next-cycle frame reads col 0 row 2 -> s=0x12345, e=20+30-10-25=15 */
		@(negedge clk);
		u_v = 1'b0;
		acc[(1*SA_C + 2)*SA_ACC_W +: SA_ACC_W] = 61'h6789A;
		step();
		if (ux_v !== 1'b1 || ux_s !== 61'h12345 || ux_e !== 18'd15) begin
			$display("FAIL tb_ttb_drain: next-cycle frame got v=%0b s=%x e=%0d (exp 15)", ux_v, ux_s, ux_e);
			n_err = n_err + 1;
		end

		/* Cycle 4: frame from cycle 2 reads col 1 row 2 -> s=0x6789A, e=20+40-10-25=25 */
		@(negedge clk);
		step();
		if (ux_v !== 1'b1 || ux_s !== 61'h6789A || ux_e !== 18'd25) begin
			$display("FAIL tb_ttb_drain: col 1 frame got v=%0b s=%x e=%0d (exp 25)", ux_v, ux_s, ux_e);
			n_err = n_err + 1;
		end

		/* Cycle 5: kill clears everything; then non-first DRN writes col 0 with meta_v=0 -> ux_e=0 */
		@(negedge clk);
		kill = 1'b1;
		step();
		if (ux_v !== 1'b0) begin
			$display("FAIL tb_ttb_drain: kill did not clear ux_v");
			n_err = n_err + 1;
		end

		@(negedge clk);
		kill = 1'b0; drn = 1'b1; first = 1'b0;
		step();
		@(negedge clk);
		drn = 1'b0; u_v = 1'b1; u_ud = 1'b1; u_idx = {2'd0, 2'd0};
		step();
		@(negedge clk);
		u_v = 1'b0;
		acc[(0*SA_C + 0)*SA_ACC_W +: SA_ACC_W] = 61'h55AA;
		step();
		@(negedge clk);
		step();
		if (ux_v !== 1'b1 || ux_s !== 61'h55AA || ux_e !== 18'd0) begin
			$display("FAIL tb_ttb_drain: non-first DRN after kill got v=%0b s=%x e=%x", ux_v, ux_s, ux_e);
			n_err = n_err + 1;
		end

		if (n_err != 0) begin
			$display("FAIL tb_ttb_drain: %0d errors", n_err);
			$fatal(1);
		end
		$display("PASS tb_ttb_drain");
		$finish;
	end
endmodule

`default_nettype wire
