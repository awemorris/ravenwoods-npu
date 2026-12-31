/*
 * Lumiere GPU
 * Copyright (C) 2026 Awe Morris
 *
 * SPDX-License-Identifier: Zlib
 */

`timescale 1ns / 1ps
`default_nettype none

module tb_am_bram_sdp_be_en #(
	parameter W    = 64,
	parameter AW   = 6,
	parameter PIPE = 1
);
	localparam integer WE_W  = W / 8;
	localparam integer REC_W = 1 + WE_W + AW + W + 1 + AW + 1 + W;
	localparam integer MAX_N = 131072;

	/* Field LSBs (MSB-first: ena, wstrb, waddr, wdata, re, raddr, cmp, rdata) */
	localparam integer RDATA_LSB = 0;
	localparam integer CMP_LSB   = RDATA_LSB + W;
	localparam integer RADDR_LSB = CMP_LSB + 1;
	localparam integer RE_LSB    = RADDR_LSB + AW;
	localparam integer WDATA_LSB = RE_LSB + 1;
	localparam integer WADDR_LSB = WDATA_LSB + W;
	localparam integer WSTRB_LSB = WADDR_LSB + AW;
	localparam integer ENA_LSB   = WSTRB_LSB + WE_W;

	reg             clk;
	reg             ena;
	reg [WE_W-1:0]  wstrb;
	reg [AW-1:0]    waddr;
	reg [W-1:0]     wdata;
	reg             re;
	reg [AW-1:0]    raddr;
	wire [W-1:0]    rdata;

	am_bram_sdp_be_en #(
		.W(W),
		.AW(AW),
		.DEPTH(1 << AW),
		.WE_W(WE_W),
		.PIPE(PIPE),
		.INIT_ZERO(0)
	) dut (
		.clk   (clk),
		.ena   (ena),
		.wstrb (wstrb),
		.waddr (waddr),
		.wdata (wdata),
		.re    (re),
		.raddr (raddr),
		.rdata (rdata)
	);

	reg [REC_W-1:0] mem [0:MAX_N-1];
	reg [1023:0] vec_path;
	reg [255:0] hdr_name;
	integer fd, rc, n_rec, i;
	reg [31:0] n_err;
	reg exp_cmp;
	reg [W-1:0] exp_rdata;

	initial begin
		if (!$value$plusargs("vec=%s", vec_path)) begin
			$display("FAIL tb_am_bram_sdp_be_en: missing +vec=<path>");
			$fatal(1);
		end
		fd = $fopen(vec_path, "r");
		if (fd == 0) begin
			$display("FAIL tb_am_bram_sdp_be_en: cannot open %0s", vec_path);
			$fatal(1);
		end
		rc = $fscanf(fd, "// %s %d", hdr_name, n_rec);
		$fclose(fd);
		if (rc != 2 || n_rec <= 0 || n_rec > MAX_N) begin
			$display("FAIL tb_am_bram_sdp_be_en: invalid header in %0s (rc=%0d n_rec=%0d)", vec_path, rc, n_rec);
			$fatal(1);
		end

		$readmemh(vec_path, mem, 0, n_rec - 1);

		clk = 1'b0;
		ena = 1'b0;
		wstrb = {WE_W{1'b0}};
		waddr = {AW{1'b0}};
		wdata = {W{1'b0}};
		re = 1'b0;
		raddr = {AW{1'b0}};

		n_err = 32'd0;
		for (i = 0; i < n_rec; i = i + 1) begin
			ena       = mem[i][ENA_LSB];
			wstrb     = mem[i][WSTRB_LSB +: WE_W];
			waddr     = mem[i][WADDR_LSB +: AW];
			wdata     = mem[i][WDATA_LSB +: W];
			re        = mem[i][RE_LSB];
			raddr     = mem[i][RADDR_LSB +: AW];
			exp_cmp   = mem[i][CMP_LSB];
			exp_rdata = mem[i][RDATA_LSB +: W];

			#1;
			if (exp_cmp && rdata !== exp_rdata) begin
				$display("FAIL tb_am_bram_sdp_be_en(W=%0d,AW=%0d,P=%0d) cyc=%0d got=%0x exp=%0x",
					W, AW, PIPE, i, rdata, exp_rdata);
				n_err = n_err + 32'd1;
				if (n_err >= 32'd10)
					$fatal(1);
			end

			#4;
			clk = 1'b1;
			#5;
			clk = 1'b0;
		end

		if (n_err != 32'd0) begin
			$display("FAIL tb_am_bram_sdp_be_en(W=%0d,AW=%0d,P=%0d): %0d errors in %0d records",
				W, AW, PIPE, n_err, n_rec);
			$fatal(1);
		end
		$display("PASS tb_am_bram_sdp_be_en(W=%0d,AW=%0d,P=%0d): %0d records",
			W, AW, PIPE, n_rec);
		$finish;
	end
endmodule

`default_nettype wire
