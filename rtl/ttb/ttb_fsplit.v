/*
 * Lumiere GPU
 * Copyright (C) 2026 Awe Morris
 *
 * SPDX-License-Identifier: Zlib
 */

/*
 * ttb_fsplit: split a non-negative binary32 value (0 <= x <= 2^IW, 4 <= IW <= 9)
 * into its integer part i and exact fractional part g.
 * A zero exponent means 0; x = 2^IW saturates to i = 2^IW - 1 and g = 1.0.
 */

`timescale 1ns / 1ps
`default_nettype none

module ttb_fsplit #(
	parameter integer IW = 9
) (
	input  wire [31:0]   x,
	output wire [IW-1:0] i,
	output wire [31:0]   g
);
	localparam integer SW = 4;
	localparam integer BIG_EXP_I = 127 + IW;
	localparam [7:0]   BIG_EXP = BIG_EXP_I[7:0];

	generate
		if (IW < 4 || IW > 9) begin : g_bad_iw
			ttb_invalid_fsplit_iw u_invalid_fsplit_iw();
		end
	endgenerate

	wire ge1 = x[30];
	wire is1 = (x[30:23] == 8'd127);
	wire big = (x[30:23] >= BIG_EXP);

	/* Shift = exponent - 127 in 0 .. IW-1 (low bits of exponent + 1) */
	wire [SW-1:0] sh;
	wire co;
	am_add #(.W(SW)) u_sh (
		.a  (x[23 +: SW]),
		.b  ({{(SW-1){1'b0}}, 1'b1}),
		.ci (1'b0),
		.s  (sh),
		.co (co)
	);

	wire [IW+22:0] m  = {{(IW-1){1'b0}}, 1'b1, x[22:0]};
	wire [IW+22:0] s0 = sh[0] ? {m[IW+21:0],  1'b0} : m;
	wire [IW+22:0] s1 = sh[1] ? {s0[IW+20:0], 2'b0} : s0;
	wire [IW+22:0] s2 = sh[2] ? {s1[IW+18:0], 4'b0} : s1;
	wire [IW+22:0] s3 = sh[3] ? {s2[IW+14:0], 8'b0} : s2;

	wire hi = ge1 || is1;
	assign i = big ? {IW{1'b1}} : hi ? s3[IW+22:23] : {IW{1'b0}};

	/* Normalize the 23 fraction bits */
	wire [22:0] f = s3[22:0];
	wire z4 = ~|f[22:7];   wire [22:0] n4 = z4 ? {f[6:0],  16'b0} : f;
	wire z3 = ~|n4[22:15]; wire [22:0] n3 = z3 ? {n4[14:0], 8'b0} : n4;
	wire z2 = ~|n3[22:19]; wire [22:0] n2 = z2 ? {n3[18:0], 4'b0} : n3;
	wire z1 = ~|n2[22:21]; wire [22:0] n1 = z1 ? {n2[20:0], 2'b0} : n2;
	wire z0 = ~n1[22];     wire [22:0] n0 = z0 ? {n1[21:0], 1'b0} : n1;
	wire [4:0] lz = {z4, z3, z2, z1, z0};

	/* Exponent = 126 - lz = 8'b011_11110 - lz (lz <= 22, no borrow above bit 4) */
	wire [4:0] ne;
	wire bo;
	am_sub #(.W(5)) u_e (
		.a  (5'd30),
		.b  (lz),
		.bi (1'b0),
		.d  (ne),
		.bo (bo)
	);

	assign g = big ? 32'h3F800000 :
		!hi ? ((x[30:23] == 8'd0) ? 32'd0 : {1'b0, x[30:0]}) :
		!n0[22] ? 32'd0 : {1'b0, 3'b011, ne, n0[21:0], 1'b0};

	/* verilator lint_off UNUSEDSIGNAL */
	wire unused_ok = &{1'b0, x[31], co, bo};
	/* verilator lint_on UNUSEDSIGNAL */
endmodule

`default_nettype wire
