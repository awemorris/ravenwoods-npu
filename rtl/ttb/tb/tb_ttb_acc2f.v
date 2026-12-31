/*
 * Lumiere GPU
 * Copyright (C) 2026 Awe Morris
 *
 * SPDX-License-Identifier: Zlib
 */

`timescale 1ns / 1ps
`default_nettype none

module tb_ttb_acc2f #(
	parameter SA_ACC_W = 61,
	parameter LAT_SHIFT = 0
);
	localparam MAX_N = 1100000;
	/* fields from MSB: s[W] e[18] f[32] */
	localparam REC_W = SA_ACC_W + 18 + 32;

	reg clk;
	reg adv;
	reg [SA_ACC_W-1:0] s;
	reg [17:0] e;
	wire [31:0] f;

	ttb_acc2f #(
		.SA_ACC_W(SA_ACC_W)
	) dut (
		.clk (clk),
		.adv (adv),
		.s   (s),
		.e   (e),
		.f   (f)
	);

	integer dut_lat;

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
	integer step;
	integer chk_idx;
	integer total_steps;
	integer rc;
	reg [31:0] rng;
	reg [95:0] r96;

	function [31:0] xorshift32;
		input [31:0] x_in;
		reg [31:0] x;
		begin
			x = x_in;
			x = x ^ (x << 13);
			x = x ^ (x >> 17);
			x = x ^ (x << 5);
			xorshift32 = x;
		end
	endfunction

	initial begin
		if (!$value$plusargs("vec=%s", vec_path)) begin
			$display("FAIL tb_ttb_acc2f: missing +vec=<path>");
			$fatal(1);
		end
		if (!$value$plusargs("bubble=%d", bubble_pct))
			bubble_pct = 0;
		if (!$value$plusargs("seed=%d", seed))
			seed = 1;

		fd = $fopen(vec_path, "r");
		if (fd == 0) begin
			$display("FAIL tb_ttb_acc2f: cannot open %0s", vec_path);
			$fatal(1);
		end
		rc = $fscanf(fd, "// %s %d", hdr_name, n_rec);
		$fclose(fd);
		if (rc != 2 || n_rec <= 0 || n_rec > MAX_N) begin
			$display("FAIL tb_ttb_acc2f: invalid header in %0s (rc=%0d n_rec=%0d)", vec_path, rc, n_rec);
			$fatal(1);
		end

		$readmemh(vec_path, mem, 0, n_rec - 1);

		rng = (seed == 0) ? 32'h12345678 : (32'h9E3779B9 ^ seed[31:0]);
		n_err = 0;
		n_chk = 0;
		adv = 1'b0;
		s = {SA_ACC_W{1'b0}};
		e = 18'd0;
		repeat (2) @(posedge clk);

		dut_lat = dut.LATENCY;
		total_steps = n_rec + dut_lat + (LAT_SHIFT > 0 ? LAT_SHIFT : 0);
		step = 0;
		while (step < total_steps) begin
			@(negedge clk);
			rng = xorshift32(rng);
			if (bubble_pct > 0 && ((rng[15:0] % 16'd100) < bubble_pct[15:0])) begin
				adv = 1'b0;
				r96[31:0]  = xorshift32(rng);
				r96[63:32] = xorshift32(r96[31:0]);
				r96[95:64] = xorshift32(r96[63:32]);
				rng = r96[95:64];
				s = r96[SA_ACC_W-1:0];
				e = r96[95:78];
				@(posedge clk);
			end else begin
				adv = 1'b1;
				if (step < n_rec) begin
					s = mem[step][REC_W-1 -: SA_ACC_W];
					e = mem[step][49:32];
				end else begin
					s = {SA_ACC_W{1'b0}};
					e = 18'd0;
				end

				/* Output visible in active cycle 'step' corresponds to input 'step - dut_lat' */
				chk_idx = step - dut_lat - LAT_SHIFT;
				if (chk_idx >= 0 && chk_idx < n_rec) begin
					if (f !== mem[chk_idx][31:0]) begin
						if (n_err < 10)
							$display("FAIL tb_ttb_acc2f(W=%0d,L=%0d,b=%0d) rec=%0d s=%0x e=%05x got=%08x exp=%08x",
								SA_ACC_W, dut_lat, bubble_pct, chk_idx,
								mem[chk_idx][REC_W-1 -: SA_ACC_W], mem[chk_idx][49:32],
								f, mem[chk_idx][31:0]);
						n_err = n_err + 1;
					end
					n_chk = n_chk + 1;
				end
				@(posedge clk);
				step = step + 1;
			end
		end

		if (n_chk != n_rec || n_err != 0) begin
			$display("FAIL tb_ttb_acc2f(W=%0d,L=%0d,b=%0d): %0d errors in %0d/%0d checked",
				SA_ACC_W, dut_lat, bubble_pct, n_err, n_chk, n_rec);
			$fatal(1);
		end
		$display("PASS tb_ttb_acc2f(W=%0d,L=%0d,b=%0d): %0d records",
			SA_ACC_W, dut_lat, bubble_pct, n_chk);
		$finish;
	end
endmodule

`default_nettype wire
