/*
 * Lumiere GPU
 * Copyright (C) 2026 Awe Morris
 *
 * SPDX-License-Identifier: Zlib
 */

/*
 * ttb_hsplit: unpack an FP16 word into sign, 11-bit significand, and
 * 5-bit exponent (field value, or 1 when the field is 0).
 */

`timescale 1ns / 1ps
`default_nettype none

module ttb_hsplit (
	input wire [15:0] h,
	output wire sign,
	output wire [10:0] sig,
	output wire [4:0] exp
);
	wire exp_nz = (h[14:10] != 5'd0);

	assign sign = h[15];
	assign sig  = {exp_nz, h[9:0]};
	assign exp  = exp_nz ? h[14:10] : 5'd1;
endmodule

`default_nettype wire
