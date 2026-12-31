/*
 * Lumiere GPU
 * Copyright (C) 2026 Awe Morris
 *
 * SPDX-License-Identifier: Zlib
 */

/*
 * ttb_acc2f: convert signed drained sum s (SA_ACC_W bits, two's complement)
 * scaled by 2^e (signed 18-bit) to binary32, round to nearest even, flushing
 * underflow to signed zero and overflow to signed infinity.
 *
 * Pipelined with fixed latency LATENCY = 3 cycles when adv = 1.
 * When adv = 0, all pipeline registers hold their values.
 */

`timescale 1ns / 1ps
`default_nettype none

module ttb_acc2f #(
	parameter SA_ACC_W = 61
) (
	input wire clk,
	input wire adv,
	input wire [SA_ACC_W-1:0] s,
	input wire [17:0] e,
	output wire [31:0] f
);
	localparam LATENCY = 3;

	generate
		if (SA_ACC_W < 48 || SA_ACC_W > 80) begin : g_bad_acc_w
			ttb_invalid_sa_acc_w u_invalid_sa_acc_w();
		end
	endgenerate

	/* Stage 1: sign, zero detect, and two's-complement magnitude */
	wire s_sign = s[SA_ACC_W-1];
	wire s_zero = (s == {SA_ACC_W{1'b0}});
	wire [SA_ACC_W-1:0] s_neg;
	wire s_neg_bo;
	am_sub #(
		.W(SA_ACC_W)
	) u_s_neg (
		.a  ({SA_ACC_W{1'b0}}),
		.b  (s),
		.bi (1'b0),
		.d  (s_neg),
		.bo (s_neg_bo)
	);
	wire [SA_ACC_W-1:0] s_abs = s_sign ? s_neg : s;

	reg r1_sign;
	reg r1_zero;
	reg [SA_ACC_W-1:0] r1_abs;
	reg [17:0] r1_e;

	always @(posedge clk) begin
		if (adv) begin
			r1_sign <= s_sign;
			r1_zero <= s_zero;
			r1_abs  <= s_abs;
			r1_e    <= e;
		end
	end

	/* Stage 2: leading-one detect, normalize left, extract guard/sticky and exponent */
	localparam integer TOP_IDX_INT = SA_ACC_W - 1;
	localparam [6:0] TOP_IDX = TOP_IDX_INT[6:0];

	wire [6:0] msb_pos;
	wire msb_nz;
	am_msb #(
		.W(SA_ACC_W),
		.SW(7)
	) u_msb (
		.a  (r1_abs),
		.n  (msb_pos),
		.nz (msb_nz)
	);

	wire [6:0] lz;
	wire lz_bo;
	am_sub #(
		.W(7)
	) u_lz (
		.a  (TOP_IDX),
		.b  (msb_pos),
		.bi (1'b0),
		.d  (lz),
		.bo (lz_bo)
	);

	wire [SA_ACC_W-1:0] norm;
	am_shift #(
		.W(SA_ACC_W),
		.SW(7),
		.DIR(2)
	) u_norm (
		.a     (r1_abs),
		.amt   (lz),
		.left  (1'b1),
		.arith (1'b0),
		.y     (norm)
	);

	wire [23:0] mant24 = norm[SA_ACC_W-1 -: 24];
	wire g_bit = norm[SA_ACC_W-25];
	wire st_bit = (norm[SA_ACC_W-26:0] != {(SA_ACC_W-25){1'b0}});

	wire [18:0] exp_sum1;
	wire exp_sum1_co;
	am_add #(
		.W(19)
	) u_exp_add1 (
		.a  ({r1_e[17], r1_e}),
		.b  ({12'd0, msb_pos}),
		.ci (1'b0),
		.s  (exp_sum1),
		.co (exp_sum1_co)
	);

	wire [18:0] exp_pre;
	wire exp_pre_co;
	am_add #(
		.W(19)
	) u_exp_add2 (
		.a  (exp_sum1),
		.b  (19'd127),
		.ci (1'b0),
		.s  (exp_pre),
		.co (exp_pre_co)
	);

	reg r2_sign;
	reg r2_zero;
	reg [23:0] r2_mant;
	reg r2_g;
	reg r2_st;
	reg [18:0] r2_exp;

	always @(posedge clk) begin
		if (adv) begin
			r2_sign <= r1_sign;
			r2_zero <= r1_zero;
			r2_mant <= mant24;
			r2_g    <= g_bit;
			r2_st   <= st_bit;
			r2_exp  <= exp_pre;
		end
	end

	/* Stage 3: round to nearest even, exponent adjust, and pack */
	wire round_up = r2_g && (r2_st || r2_mant[0]);
	wire [23:0] mant_rnd;
	wire carry;
	am_add #(
		.W(24)
	) u_mant_rnd (
		.a  (r2_mant),
		.b  (24'd0),
		.ci (round_up),
		.s  (mant_rnd),
		.co (carry)
	);

	wire [18:0] exp_fin;
	wire exp_fin_co;
	am_add #(
		.W(19)
	) u_exp_fin (
		.a  (r2_exp),
		.b  (19'd0),
		.ci (carry),
		.s  (exp_fin),
		.co (exp_fin_co)
	);

	wire [22:0] frac_fin = carry ? mant_rnd[23:1] : mant_rnd[22:0];

	wire exp_le0 = exp_fin[18] || (exp_fin == 19'd0);
	wire exp_ge255 = (!exp_fin[18]) && (exp_fin[17:0] >= 18'd255);

	wire [31:0] f_w = r2_zero ? 32'h00000000 :
		exp_le0 ? {r2_sign, 31'd0} :
		exp_ge255 ? {r2_sign, 8'hFF, 23'd0} :
		{r2_sign, exp_fin[7:0], frac_fin};

	reg [31:0] r3_f;

	always @(posedge clk) begin
		if (adv)
			r3_f <= f_w;
	end

	assign f = r3_f;

	wire unused_ok = &{1'b0, mant_rnd[23], LATENCY[0],
		s_neg_bo, msb_nz, lz_bo, exp_sum1_co, exp_pre_co, exp_fin_co};
endmodule

`default_nettype wire
