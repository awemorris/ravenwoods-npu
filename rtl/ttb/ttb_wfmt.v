/*
 * Lumiere GPU
 * Copyright (C) 2026 Awe Morris
 *
 * SPDX-License-Identifier: Zlib
 */

/*
 * ttb_wfmt: decode one weight into column input {sign, sig[11:0], sh[5:0]}
 * and NaN/Inf flag.
 *
 * fmt:
 *   0: INT8 signed
 *   1: INT8 unsigned
 *   2: FP16
 *   3: BF16
 *   4: FP32 first pass (upper 12 bits of 24-bit significand)
 *   5: FP32 second pass (lower 12 bits of 24-bit significand)
 */

`timescale 1ns / 1ps
`default_nettype none

module ttb_wfmt (
	input wire [2:0] fmt,
	input wire [31:0] raw,
	input wire [15:0] cmax,
	input wire [7:0] z,
	output wire sign,
	output wire [11:0] sig,
	output wire [5:0] sh,
	output wire flag
);
	localparam [2:0] FMT_I8S  = 3'd0;
	localparam [2:0] FMT_I8U  = 3'd1;
	localparam [2:0] FMT_F16  = 3'd2;
	localparam [2:0] FMT_BF16 = 3'd3;
	localparam [2:0] FMT_F32A = 3'd4;
	localparam [2:0] FMT_F32B = 3'd5;

	/* INT8 signed / unsigned */
	wire is_i8 = (fmt == FMT_I8S) || (fmt == FMT_I8U);
	wire [9:0] i8_q = (fmt == FMT_I8S) ? {raw[7], raw[7], raw[7:0]} : {2'b00, raw[7:0]};
	wire [9:0] i8_z = (fmt == FMT_I8S) ? {z[7], z[7], z[7:0]} : {2'b00, z[7:0]};
	wire [9:0] i8_diff;
	wire i8_diff_bo;
	am_sub #(
		.W(10)
	) u_i8_diff (
		.a  (i8_q),
		.b  (i8_z),
		.bi (1'b0),
		.d  (i8_diff),
		.bo (i8_diff_bo)
	);
	wire i8_sign = i8_diff[9];
	wire [9:0] i8_neg;
	wire i8_neg_bo;
	am_sub #(
		.W(10)
	) u_i8_neg (
		.a  (10'd0),
		.b  (i8_diff),
		.bi (1'b0),
		.d  (i8_neg),
		.bo (i8_neg_bo)
	);
	wire [9:0] i8_abs = i8_sign ? i8_neg : i8_diff;
	wire [11:0] i8_sig = {4'd0, i8_abs[7:0]};

	/* FP16 */
	wire f16_s = raw[15];
	wire [4:0] f16_e = raw[14:10];
	wire f16_e_nz = (f16_e != 5'd0);
	wire f16_sp = (f16_e == 5'd31);
	wire [11:0] f16_sig = {1'b0, f16_e_nz, raw[9:0]};

	/* BF16 */
	wire bf16_s = raw[15];
	wire [7:0] bf16_e = raw[14:7];
	wire bf16_e_nz = (bf16_e != 8'd0);
	wire bf16_sp = (bf16_e == 8'd255);
	wire [11:0] bf16_sig = {4'd0, bf16_e_nz, raw[6:0]};

	/* FP32 (first and second pass) */
	wire f32_s = raw[31];
	wire [7:0] f32_e = raw[30:23];
	wire f32_e_nz = (f32_e != 8'd0);
	wire f32_sp = (f32_e == 8'd255);
	wire [23:0] f32_m24 = {f32_e_nz, raw[22:0]};
	wire [11:0] f32_sig = (fmt == FMT_F32A) ? f32_m24[23:12] : f32_m24[11:0];

	/* Select floating-point fields and share exponent subtractor */
	wire fp_s = (fmt == FMT_F16) ? f16_s :
		(fmt == FMT_BF16) ? bf16_s : f32_s;
	wire fp_sp = (fmt == FMT_F16) ? f16_sp :
		(fmt == FMT_BF16) ? bf16_sp : f32_sp;
	wire [11:0] fp_sig = (fmt == FMT_F16) ? f16_sig :
		(fmt == FMT_BF16) ? bf16_sig : f32_sig;
	wire fp_e_nz = (fmt == FMT_F16) ? f16_e_nz :
		(fmt == FMT_BF16) ? bf16_e_nz : f32_e_nz;
	wire [16:0] fp_e_raw = (fmt == FMT_F16) ? {12'd0, f16_e} :
		(fmt == FMT_BF16) ? {9'd0, bf16_e} : {9'd0, f32_e};
	wire [16:0] fp_e_adj = fp_e_nz ? fp_e_raw : 17'd1;
	wire [16:0] fp_bias = (fmt == FMT_F16) ? 17'd15 : 17'd127;

	wire [16:0] fp_ex;
	wire fp_ex_bo;
	am_sub #(
		.W(17)
	) u_fp_ex (
		.a  (fp_e_adj),
		.b  (fp_bias),
		.bi (1'b0),
		.d  (fp_ex),
		.bo (fp_ex_bo)
	);

	wire [16:0] cmax_ext = {cmax[15], cmax};
	wire [16:0] d;
	wire d_bo;
	am_sub #(
		.W(17)
	) u_sh_diff (
		.a  (cmax_ext),
		.b  (fp_ex),
		.bi (1'b0),
		.d  (d),
		.bo (d_bo)
	);
	wire sh_clamp = (!d[16]) && (d[15:0] >= 16'd63);

	assign sign = is_i8 ? i8_sign : fp_s;
	assign sig  = is_i8 ? i8_sig : ((fp_sp || sh_clamp) ? 12'd0 : fp_sig);
	assign sh   = is_i8 ? 6'd0 : ((fp_sp || sh_clamp) ? 6'd63 : d[5:0]);
	assign flag = (!is_i8) && fp_sp && (fmt != FMT_F32B);

	wire unused_ok = &{1'b0, i8_abs[9:8], i8_diff_bo, i8_neg_bo, fp_ex_bo, d_bo};
endmodule

`default_nettype wire
