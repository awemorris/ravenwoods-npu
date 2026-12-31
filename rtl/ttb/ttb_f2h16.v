/*
 * Lumiere GPU
 * Copyright (C) 2026 Awe Morris
 *
 * SPDX-License-Identifier: Zlib
 */

/*
 * ttb_f2h16: convert binary32 to FP16 with saturation, optional -Inf
 * pass-through, and NaN flagging. Rounding and subnormal handling use
 * am_fp_f2h.
 */

`timescale 1ns / 1ps
`default_nettype none

module ttb_f2h16 (
	input wire [31:0] f,
	input wire pass_neginf,
	output wire [15:0] h,
	output wire sat,
	output wire nan
);
	wire sign = f[31];
	wire [7:0] exp = f[30:23];
	wire [22:0] frac = f[22:0];

	wire is_nan = (exp == 8'hFF) && (frac != 23'd0);
	wire is_neginf = (f == 32'hFF800000);
	wire is_zero = (exp == 8'd0);
	wire is_gt_max = (f[30:0] > 31'h477FE000);

	wire [15:0] h_core;
	am_fp_f2h #(
		.LAT(0)
	) u_f2h (
		.f (f),
		.h (h_core)
	);

	assign nan = is_nan;
	assign sat = (!is_nan) && !(is_neginf && pass_neginf) && (!is_zero) && is_gt_max;
	assign h = is_nan ? 16'h0000 :
		(is_neginf && pass_neginf) ? 16'hFC00 :
		is_zero ? {sign, 15'd0} :
		is_gt_max ? {sign, 15'h7BFF} :
		h_core;
endmodule

`default_nettype wire
