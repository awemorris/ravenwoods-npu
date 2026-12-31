/*
 * Lumiere GPU
 * Copyright (C) 2026 Awe Morris
 *
 * SPDX-License-Identifier: Zlib
 */

/*
 * ttb_pe: 3-stage pipelined processing element (multiply, shift, accumulate).
 *
 * op:
 *   0: NOP (hold acc)
 *   1: MAC (acc <= acc +/- shifted(x_sig * w_sig))
 *   2: DRN (acc <= 0)
 *   3: CLR (acc <= 0)
 *
 * Latency is fixed at 3 cycles when adv = 1. Row inputs are registered and
 * forwarded to xo_* with 1 cycle latency on adv = 1 regardless of op. When
 * adv = 0, all pipeline registers hold their values. Reset clears only the
 * op pipeline registers.
 */

`timescale 1ns / 1ps
`default_nettype none

module ttb_pe #(
	parameter SA_ACC_W = 61,
	parameter HAS_XO   = 1
) (
	input wire clk,
	input wire rst_n,
	input wire adv,
	input wire [1:0] op,
	input wire x_sign,
	input wire [10:0] x_sig,
	input wire [5:0] x_sh,
	input wire w_sign,
	input wire [11:0] w_sig,
	input wire [5:0] w_sh,
	input wire [3:0] tok_sh,
	input wire [5:0] g,
	output wire [SA_ACC_W-1:0] acc,
	output wire xo_sign,
	output wire [10:0] xo_sig,
	output wire [5:0] xo_sh
);
	localparam [1:0] OP_NOP = 2'd0;
	localparam [1:0] OP_MAC = 2'd1;
	localparam [1:0] OP_DRN = 2'd2;
	localparam [1:0] OP_CLR = 2'd3;

	generate
		if (SA_ACC_W < 48 || SA_ACC_W > 80) begin : g_bad_acc_w
			ttb_invalid_sa_acc_w u_invalid_sa_acc_w();
		end
	endgenerate

	/* Stage P1: 11x12 unsigned multiply and shift-sum */
	wire [22:0] p1_prod;
	am_mul #(
		.AW(11),
		.BW(12),
		.SIGNED(0),
		.LAT(1)
	) u_mul (
		.clk (clk),
		.en  (adv),
		.a   (x_sig),
		.b   (w_sig),
		.p   (p1_prod)
	);

	wire [7:0] t_xw;
	wire t_xw_co;
	am_add #(
		.W(8)
	) u_add_xw (
		.a  ({2'b00, x_sh}),
		.b  ({2'b00, w_sh}),
		.ci (1'b0),
		.s  (t_xw),
		.co (t_xw_co)
	);

	wire [7:0] t_w;
	wire t_w_co;
	am_add #(
		.W(8)
	) u_add_t (
		.a  (t_xw),
		.b  ({4'b0000, tok_sh}),
		.ci (1'b0),
		.s  (t_w),
		.co (t_w_co)
	);

	reg [1:0] p1_op;
	reg p1_sign;
	reg [7:0] p1_t;
	reg [5:0] p1_g;

	always @(posedge clk or negedge rst_n) begin
		if (!rst_n)
			p1_op <= OP_NOP;
		else if (adv)
			p1_op <= op;
	end

	always @(posedge clk) begin
		if (adv) begin
			p1_sign <= x_sign ^ w_sign;
			p1_t    <= t_w;
			p1_g    <= g;
		end
	end

	generate
		if (HAS_XO != 0) begin : g_xo
			reg        r_xo_sign;
			reg [10:0] r_xo_sig;
			reg [5:0]  r_xo_sh;

			always @(posedge clk) begin
				if (adv) begin
					r_xo_sign <= x_sign;
					r_xo_sig  <= x_sig;
					r_xo_sh   <= x_sh;
				end
			end

			assign xo_sign = r_xo_sign;
			assign xo_sig  = r_xo_sig;
			assign xo_sh   = r_xo_sh;
		end else begin : g_no_xo
			assign xo_sign = 1'b0;
			assign xo_sig  = 11'd0;
			assign xo_sh   = 6'd0;
		end
	endgenerate

	/* Stage P2: shift product relative to g via 64-bit left-rotate */
	wire [8:0] p2_d;
	wire p2_d_bo;
	am_sub #(
		.W(9)
	) u_sub_d (
		.a  ({3'b000, p1_g}),
		.b  ({1'b0, p1_t}),
		.bi (1'b0),
		.d  (p2_d),
		.bo (p2_d_bo)
	);

	wire [25:0] p2_r1 = p2_d[1] ?
		(p2_d[0] ? {p1_prod, 3'b0} : {1'b0, p1_prod, 2'b0}) :
		(p2_d[0] ? {2'b0, p1_prod, 1'b0} : {3'b0, p1_prod});
	wire [37:0] p2_r2 = p2_d[3] ?
		(p2_d[2] ? {p2_r1, 12'b0} : {4'b0, p2_r1, 8'b0}) :
		(p2_d[2] ? {8'b0, p2_r1, 4'b0} : {12'b0, p2_r1});

	wire p2_neg  = p2_d[8];
	wire p2_kill = p2_neg && (p2_d[7:0] < 8'd234);
	wire p2_big  = !p2_neg && (p2_d[5:0] >= 6'd42);
	wire p2_m_lo  = !(p2_kill || p2_big);
	wire p2_m_mid = !p2_kill;
	wire p2_m_hi  = !p2_neg;

	wire [63:0] p2_w = {26'b0, p2_r2};
	wire [SA_ACC_W-1:0] p2_val_w;
	genvar gi;
	generate
		for (gi = 0; gi < SA_ACC_W; gi = gi + 1) begin : g_rot
			if (gi < 64) begin : g_lo64
				localparam integer I1 = (gi + 48) % 64;
				localparam integer I2 = (gi + 32) % 64;
				localparam integer I3 = (gi + 16) % 64;
				wire s0 = (gi < 38) ? p2_w[gi] : 1'b0;
				wire s1 = (I1 < 38) ? p2_w[I1] : 1'b0;
				wire s2 = (I2 < 38) ? p2_w[I2] : 1'b0;
				wire s3 = (I3 < 38) ? p2_w[I3] : 1'b0;
				wire m  = (gi < 22) ? p2_m_lo : (gi < 42) ? p2_m_mid : p2_m_hi;
				assign p2_val_w[gi] = (p2_d[5] ? (p2_d[4] ? s3 : s2) : (p2_d[4] ? s1 : s0)) & m;
			end else begin : g_hi64
				localparam integer J2 = gi - 32;
				localparam integer J3 = gi - 48;
				wire s2 = (J2 < 38) ? p2_w[J2] : 1'b0;
				wire s3 = (J3 < 38) ? p2_w[J3] : 1'b0;
				assign p2_val_w[gi] = (p2_d[5] ? (p2_d[4] ? s3 : s2) : 1'b0) & p2_m_hi;
			end
		end
	endgenerate

	reg [1:0] p2_op;
	reg p2_sign;
	reg [SA_ACC_W-1:0] p2_val;

	always @(posedge clk or negedge rst_n) begin
		if (!rst_n)
			p2_op <= OP_NOP;
		else if (adv)
			p2_op <= p1_op;
	end

	always @(posedge clk) begin
		if (adv) begin
			p2_sign <= p1_sign;
			p2_val  <= p2_val_w;
		end
	end

	/* Stage P3: accumulate / drain / clear */
	reg [SA_ACC_W-1:0] r_acc;
	wire [SA_ACC_W-1:0] p3_mac_acc;
	wire p3_mac_co;

	am_addsub #(
		.W(SA_ACC_W)
	) u_acc_addsub (
		.a   (r_acc),
		.b   (p2_val),
		.sub (p2_sign),
		.s   (p3_mac_acc),
		.co  (p3_mac_co)
	);

	always @(posedge clk) begin
		if (adv) begin
			case (p2_op)
				OP_MAC: r_acc <= p3_mac_acc;
				OP_DRN: r_acc <= {SA_ACC_W{1'b0}};
				OP_CLR: r_acc <= {SA_ACC_W{1'b0}};
				default: r_acc <= r_acc;
			endcase
		end
	end

	assign acc = r_acc;

	wire unused_ok = &{1'b0, t_xw_co, t_w_co, p2_d_bo, p3_mac_co};
endmodule

`default_nettype wire
