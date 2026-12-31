/*
 * Amaterrace GPU / Sukuna MPU
 * Copyright (C) 2026 Awe Morris
 *
 * SPDX-License-Identifier: Zlib
 */

/*
 * am_bram_sdp_be_en: Simple Dual-Port synchronous Block RAM with explicit
 * write port enable (ena), byte-wide write strobes (wstrb), and read port
 * enable (re).
 *
 * Port A (Write): when ena = 1 on posedge clk, bytes with wstrb[i] = 1 are
 *                 written at waddr. When ena = 0, no write occurs.
 * Port B (Read):  when re = 1 on posedge clk, rdata_s1 captures mem[raddr].
 *                 When re = 0, rdata_s1 holds its value. For PIPE = 2,
 *                 rdata_s2 captures rdata_s1 unconditionally every cycle.
 */

`timescale 1ns / 1ps
`default_nettype none

module am_bram_sdp_be_en #(
	parameter W         = 128,
	parameter AW        = 9,
	parameter DEPTH     = (1 << AW),
	parameter WE_W      = (W / 8),
	parameter PIPE      = 1,
	parameter INIT_ZERO = 0
) (
	input  wire            clk,
	/* Port A (Write) */
	input  wire            ena,
	input  wire [WE_W-1:0] wstrb,
	input  wire [AW-1:0]   waddr,
	input  wire [W-1:0]    wdata,
	/* Port B (Read) */
	input  wire            re,
	input  wire [AW-1:0]   raddr,
	output wire [W-1:0]    rdata
);
	localparam integer W_MOD8   = W % 8;
	localparam integer EXP_WE_W = W / 8;

	generate
		if ((W < 8) || (W_MOD8 != 0) || (AW < 1) || (DEPTH < 1) ||
		    (WE_W != EXP_WE_W) || (PIPE != 1 && PIPE != 2)) begin : g_bad_param
			am_invalid_bram_sdp_be_en_param u_invalid_param();
		end
	endgenerate

	(* ram_style = "block" *) reg [W-1:0] mem [0:DEPTH-1];
	reg [W-1:0] rdata_s1;

	generate
	if (INIT_ZERO != 0) begin : g_init
		integer init_i;
		initial begin
			for (init_i = 0; init_i < DEPTH; init_i = init_i + 1)
				mem[init_i] = {W{1'b0}};
			rdata_s1 = {W{1'b0}};
		end
	end
	endgenerate

	integer bi;
	always @(posedge clk) begin
		if (ena) begin
			for (bi = 0; bi < WE_W; bi = bi + 1) begin
				if (wstrb[bi])
					mem[waddr][bi*8 +: 8] <= wdata[bi*8 +: 8];
			end
		end
	end

	always @(posedge clk) begin
		if (re)
			rdata_s1 <= mem[raddr];
	end

	generate
	if (PIPE == 2) begin : g_pipe2
		reg [W-1:0] rdata_s2;
		if (INIT_ZERO != 0) begin : g_init_s2
			initial rdata_s2 = {W{1'b0}};
		end
		always @(posedge clk) begin
			rdata_s2 <= rdata_s1;
		end
		assign rdata = rdata_s2;
	end else begin : g_pipe1
		assign rdata = rdata_s1;
	end
	endgenerate
endmodule

`default_nettype wire
