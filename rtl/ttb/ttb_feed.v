/*
 * Lumiere GPU
 * Copyright (C) 2026 Awe Morris
 *
 * SPDX-License-Identifier: Zlib
 */

/*
 * ttb_feed: 3-stage feed pipeline from SRAM output register to PE row inputs.
 *
 * Advances only on clk_a edges where adv = 1:
 *   F1: capture feed read metadata (rd_v, rd_m, rd_s, rd_exp)
 *   F2: select slot word from q using F1 macro/slot
 *   F3: unpack FP16 rows via ttb_hsplit, compute x_sh = max(row_exp - e, 0),
 *       and update rowexp when F2 is valid
 *
 * When adv = 1 and kill = 1, clears F1/F2/F3 valid flags (including x_v) and
 * sets all rows of rowexp to 1. Reset clears only the valid registers.
 */

`timescale 1ns / 1ps
`default_nettype none

module ttb_feed #(
	parameter SA_C    = 4,
	parameter SA_NMEM = 2,
	parameter SA_MACC = 2,
	parameter SA_LF   = 3
) (
	input  wire                                  clk,
	input  wire                                  rst_n,
	input  wire                                  adv,
	input  wire                                  kill,
	input  wire                                  rd_v,
	input  wire [1:0]                            rd_m,
	input  wire [1:0]                            rd_s,
	input  wire [SA_C*5-1:0]                     rd_exp,
	input  wire [SA_NMEM*SA_MACC*SA_C*16-1:0]    q,
	output wire                                  x_v,
	output wire [SA_C-1:0]                       x_sign,
	output wire [SA_C*11-1:0]                    x_sig,
	output wire [SA_C*6-1:0]                     x_sh,
	output wire [SA_C*5-1:0]                     rowexp
);
	localparam WORD_W = SA_C * 16;
	localparam NSLOTS = SA_MACC * SA_NMEM;

	generate
		if ((SA_C != 4 && SA_C != 8 && SA_C != 16) ||
		    (SA_NMEM < 1 || SA_NMEM > 3) ||
		    (SA_MACC != 1 && SA_MACC != 2 && SA_MACC != 4) ||
		    (NSLOTS < 3) ||
		    (SA_LF != 3)) begin : g_bad_param
			ttb_invalid_feed_param u_invalid_feed_param();
		end
	endgenerate

	/* F1 registers */
	reg                  f1_v;
	reg [1:0]            f1_m;
	reg [1:0]            f1_s;
	reg [SA_C*5-1:0]     f1_exp;

	/* F2 registers */
	reg                  f2_v;
	reg [WORD_W-1:0]     f2_word;
	reg [SA_C*5-1:0]     f2_exp;

	/* F3 registers */
	reg                  f3_v;
	reg [SA_C-1:0]       f3_sign;
	reg [SA_C*11-1:0]    f3_sig;
	reg [SA_C*6-1:0]     f3_sh;
	reg [SA_C*5-1:0]     r_rowexp;

	/* Select q word for (f1_m, f1_s) */
	reg [WORD_W-1:0] q_sel;
	integer mi, si;
	always @(*) begin
		q_sel = {WORD_W{1'b0}};
		for (mi = 0; mi < SA_NMEM; mi = mi + 1) begin
			for (si = 0; si < SA_MACC; si = si + 1) begin
				if (f1_m == mi[1:0] && f1_s == si[1:0])
					q_sel = q[(mi * SA_MACC + si) * WORD_W +: WORD_W];
			end
		end
	end

	/* Unpack F2 word per row and compute row shift */
	wire [SA_C-1:0]    hs_sign;
	wire [SA_C*11-1:0] hs_sig;
	wire [SA_C*6-1:0]  hs_sh;

	genvar r;
	generate
		for (r = 0; r < SA_C; r = r + 1) begin : g_row
			wire [4:0] row_e;
			wire [4:0] sh_diff;
			wire       sh_bo;

			ttb_hsplit u_hsplit (
				.h    (f2_word[r*16 +: 16]),
				.sign (hs_sign[r]),
				.sig  (hs_sig[r*11 +: 11]),
				.exp  (row_e)
			);

			am_sub #(
				.W(5)
			) u_sub_sh (
				.a  (f2_exp[r*5 +: 5]),
				.b  (row_e),
				.bi (1'b0),
				.d  (sh_diff),
				.bo (sh_bo)
			);

			assign hs_sh[r*6 +: 6] = sh_bo ? 6'd0 : {1'b0, sh_diff};
		end
	endgenerate

	/* Valid pipeline (resettable) */
	always @(posedge clk or negedge rst_n) begin
		if (!rst_n) begin
			f1_v <= 1'b0;
			f2_v <= 1'b0;
			f3_v <= 1'b0;
		end else if (adv) begin
			if (kill) begin
				f1_v <= 1'b0;
				f2_v <= 1'b0;
				f3_v <= 1'b0;
			end else begin
				f1_v <= rd_v;
				f2_v <= f1_v;
				f3_v <= f2_v;
			end
		end
	end

	/* Data pipeline (no reset) */
	always @(posedge clk) begin
		if (adv) begin
			f1_m   <= rd_m;
			f1_s   <= rd_s;
			f1_exp <= rd_exp;

			if (f1_v) begin
				f2_word <= q_sel;
				f2_exp  <= f1_exp;
			end

			if (f2_v) begin
				f3_sign <= hs_sign;
				f3_sig  <= hs_sig;
				f3_sh   <= hs_sh;
			end

			if (kill)
				r_rowexp <= {SA_C{5'd1}};
			else if (f2_v)
				r_rowexp <= f2_exp;
		end
	end

	assign x_v    = f3_v;
	assign x_sign = f3_sign;
	assign x_sig  = f3_sig;
	assign x_sh   = f3_sh;
	assign rowexp = r_rowexp;
endmodule

`default_nettype wire
