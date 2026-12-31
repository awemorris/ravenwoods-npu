/*
 * Lumiere GPU
 * Copyright (C) 2026 Awe Morris
 *
 * SPDX-License-Identifier: Zlib
 */

`timescale 1ns / 1ps
`default_nettype none

module tb_ttb_pe #(
	parameter SA_ACC_W = 61,
	parameter LAT_SHIFT = 0
);
	localparam MAX_N = 1100000;
	/* fields from MSB: op[2] xs[1] xm[11] xsh[6] ws[1] wm[12] wsh[6] tsh[4] g[6] chk[1] acc[W] xo[18] */
	localparam REC_W = 2 + 1 + 11 + 6 + 1 + 12 + 6 + 4 + 6 + 1 + SA_ACC_W + 18;

	reg clk;
	reg rst_n;
	reg adv;
	reg [1:0] op;
	reg x_sign;
	reg [10:0] x_sig;
	reg [5:0] x_sh;
	reg w_sign;
	reg [11:0] w_sig;
	reg [5:0] w_sh;
	reg [3:0] tok_sh;
	reg [5:0] g;
	wire [SA_ACC_W-1:0] acc;
	wire xo_sign;
	wire [10:0] xo_sig;
	wire [5:0] xo_sh;

	ttb_pe #(
		.SA_ACC_W(SA_ACC_W)
	) dut (
		.clk     (clk),
		.rst_n   (rst_n),
		.adv     (adv),
		.op      (op),
		.x_sign  (x_sign),
		.x_sig   (x_sig),
		.x_sh    (x_sh),
		.w_sign  (w_sign),
		.w_sig   (w_sig),
		.w_sh    (w_sh),
		.tok_sh  (tok_sh),
		.g       (g),
		.acc     (acc),
		.xo_sign (xo_sign),
		.xo_sig  (xo_sig),
		.xo_sh   (xo_sh)
	);

	initial clk = 1'b0;
	always #5 clk = ~clk;

	reg [REC_W-1:0] mem [0:MAX_N-1];
	reg [1023:0] vec_path;
	reg [255:0] hdr_name;
	integer fd;
	integer n_rec;
	integer n_err;
	integer n_chk;
	integer bubble_pct;
	integer seed;
	integer idx;
	integer chk_idx;
	integer rc;
	integer rst_cyc;
	reg [31:0] rng;
	reg [SA_ACC_W-1:0] saved_acc;

	function [31:0] xorshift32;
		input [31:0] s;
		reg [31:0] x;
		begin
			x = s;
			x = x ^ (x << 13);
			x = x ^ (x >> 17);
			x = x ^ (x << 5);
			xorshift32 = x;
		end
	endfunction

	task drive_record;
		input [REC_W-1:0] r;
		begin
			op     = r[REC_W-1 -: 2];
			x_sign = r[REC_W-3];
			x_sig  = r[REC_W-4 -: 11];
			x_sh   = r[REC_W-15 -: 6];
			w_sign = r[REC_W-21];
			w_sig  = r[REC_W-22 -: 12];
			w_sh   = r[REC_W-34 -: 6];
			tok_sh = r[REC_W-40 -: 4];
			g      = r[REC_W-44 -: 6];
		end
	endtask

	task drive_random;
		begin
			rng = xorshift32(rng);
			op     = rng[1:0];
			x_sign = rng[2];
			x_sig  = rng[13:3];
			x_sh   = rng[19:14];
			w_sign = rng[20];
			w_sig  = {rng[31:21], rng[0]};
			rng = xorshift32(rng);
			w_sh   = rng[5:0];
			tok_sh = rng[9:6];
			g      = rng[15:10];
		end
	endtask

	initial begin
		if (!$value$plusargs("vec=%s", vec_path)) begin
			$display("FAIL tb_ttb_pe: missing +vec=<path>");
			$fatal(1);
		end
		if (!$value$plusargs("bubble=%d", bubble_pct))
			bubble_pct = 0;
		if (!$value$plusargs("seed=%d", seed))
			seed = 1;

		fd = $fopen(vec_path, "r");
		if (fd == 0) begin
			$display("FAIL tb_ttb_pe: cannot open %0s", vec_path);
			$fatal(1);
		end
		rc = $fscanf(fd, "// %s %d", hdr_name, n_rec);
		$fclose(fd);
		if (rc != 2 || n_rec <= 0 || n_rec > MAX_N) begin
			$display("FAIL tb_ttb_pe: invalid header in %0s (rc=%0d n_rec=%0d)", vec_path, rc, n_rec);
			$fatal(1);
		end

		$readmemh(vec_path, mem, 0, n_rec - 1);

		rng = (seed == 0) ? 32'h12345678 : (32'h9E3779B9 ^ seed[31:0]);
		n_err = 0;
		n_chk = 0;

		/* Reset sequence: async assert, sync deassert */
		rst_n = 1'b0;
		adv = 1'b0;
		op = 2'd0;
		x_sign = 1'b0;
		x_sig = 11'd0;
		x_sh = 6'd0;
		w_sign = 1'b0;
		w_sig = 12'd0;
		w_sh = 6'd0;
		tok_sh = 4'd0;
		g = 6'd0;
		repeat (2) @(posedge clk);
		#1;
		rst_n = 1'b1;

		idx = 0;
		while (idx < n_rec) begin
			@(negedge clk);
			rng = xorshift32(rng);
			if (bubble_pct > 0 && ((rng[15:0] % 16'd100) < bubble_pct[15:0])) begin
				adv = 1'b0;
				drive_random();
				@(posedge clk);
			end else begin
				adv = 1'b1;
				drive_record(mem[idx]);
				/* Check acc and xo visible in this active cycle (shifted by LAT_SHIFT if testing negative check) */
				chk_idx = idx + LAT_SHIFT;
				if (chk_idx >= 0 && chk_idx < n_rec) begin
					if (mem[chk_idx][18 + SA_ACC_W]) begin
						if (acc !== mem[chk_idx][18 +: SA_ACC_W]) begin
							if (n_err < 10)
								$display("FAIL tb_ttb_pe(W=%0d,b=%0d) rec=%0d acc got=%0x exp=%0x",
									SA_ACC_W, bubble_pct, idx, acc, mem[chk_idx][18 +: SA_ACC_W]);
							n_err = n_err + 1;
						end
						n_chk = n_chk + 1;
					end
					if (chk_idx > 0) begin
						if ({xo_sign, xo_sig, xo_sh} !== mem[chk_idx][17:0]) begin
							if (n_err < 10)
								$display("FAIL tb_ttb_pe(W=%0d,b=%0d) rec=%0d xo got=%0x exp=%0x",
									SA_ACC_W, bubble_pct, idx, {xo_sign, xo_sig, xo_sh}, mem[chk_idx][17:0]);
							n_err = n_err + 1;
						end
						n_chk = n_chk + 1;
					end
				end
				@(posedge clk);
				idx = idx + 1;
			end
		end

		/* Mid-run reset -> NOP check:
		 * Load known non-zero acc via CLR + MAC, arm in-flight CLR (P2) and MAC (P1),
		 * assert async reset, then clock NOPs and verify acc is preserved.
		 */
		saved_acc = {{(SA_ACC_W-23){1'b0}}, 23'd0} + (11'h5AA * 12'hA55);
		@(negedge clk);
		adv    = 1'b1;
		op     = 2'd3; /* CLR */
		@(posedge clk);
		@(negedge clk);
		op     = 2'd1; /* MAC */
		x_sign = 1'b0;
		x_sig  = 11'h5AA;
		x_sh   = 6'd0;
		w_sign = 1'b0;
		w_sig  = 12'hA55;
		w_sh   = 6'd0;
		tok_sh = 4'd0;
		g      = 6'd0;
		@(posedge clk);
		@(negedge clk);
		op     = 2'd0; /* NOP */
		@(posedge clk);
		@(negedge clk);
		op     = 2'd0; /* NOP; MAC commits at this posedge */
		@(posedge clk);
		@(negedge clk);
		if (acc !== saved_acc) begin
			if (n_err < 10)
				$display("FAIL tb_ttb_pe(W=%0d,b=%0d) mid-run reset setup got=%0x exp=%0x",
					SA_ACC_W, bubble_pct, acc, saved_acc);
			n_err = n_err + 1;
		end
		n_chk = n_chk + 1;

		/* Arm in-flight CLR (will reach P2) and MAC (will reach P1) */
		op     = 2'd3; /* CLR */
		@(posedge clk);
		@(negedge clk);
		op     = 2'd1; /* MAC */
		x_sign = 1'b0;
		x_sig  = 11'h7FF;
		x_sh   = 6'd0;
		w_sign = 1'b0;
		w_sig  = 12'hFFF;
		w_sh   = 6'd0;
		tok_sh = 4'd0;
		g      = 6'd0;
		@(posedge clk);
		#1;
		rst_n  = 1'b0; /* mid-run async reset clears p1_op/p2_op to NOP */
		@(negedge clk);
		op     = 2'd0; /* NOP */
		@(posedge clk);
		#1;
		rst_n  = 1'b1;

		for (rst_cyc = 0; rst_cyc < 4; rst_cyc = rst_cyc + 1) begin
			@(negedge clk);
			adv = 1'b1;
			op  = 2'd0; /* NOP */
			if (acc !== saved_acc) begin
				if (n_err < 10)
					$display("FAIL tb_ttb_pe(W=%0d,b=%0d) mid-run reset->NOP cyc=%0d got=%0x exp=%0x",
						SA_ACC_W, bubble_pct, rst_cyc, acc, saved_acc);
				n_err = n_err + 1;
			end
			n_chk = n_chk + 1;
			@(posedge clk);
		end

		if (n_chk == 0 || n_err != 0) begin
			$display("FAIL tb_ttb_pe(W=%0d,b=%0d): %0d errors in %0d checked (%0d records)",
				SA_ACC_W, bubble_pct, n_err, n_chk, n_rec);
			$fatal(1);
		end
		$display("PASS tb_ttb_pe(W=%0d,b=%0d): %0d checked / %0d records",
			SA_ACC_W, bubble_pct, n_chk, n_rec);
		$finish;
	end
endmodule

`default_nettype wire
