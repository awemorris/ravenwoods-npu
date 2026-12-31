/*
 * Lumiere GPU
 * Copyright (C) 2026 Awe Morris
 *
 * SPDX-License-Identifier: Zlib
 */

/*
 * ttb_drain: drain buffer and element extraction pipeline.
 *
 * Advances on clk_a edges where adv = 1:
 *   - D1 -> D2 delays DRN control/metadata by 2 tokens to align with PE col 0
 *     output arriving 2 cycles after the DRN token.
 *   - When D2 has DRN, column capture starts at column 0 (restarting any
 *     in-progress capture) and latches metadata copy if first = 1. Each active
 *     edge captures column t of acc into col_buf[t], sets col_v[t], and
 *     advances t until SA_C - 1.
 *   - U1 -> U2 delays extraction frame (u_v & u_ud, u_idx) by 2 tokens, then
 *     reads col_buf and metadata from before the edge to produce ux_v/ux_s/ux_e.
 *
 * Reset and kill (when adv = 1) clear all valid bits and stop any in-progress
 * column capture. Data registers and buffer storage have no reset.
 */

`timescale 1ns / 1ps
`default_nettype none

module ttb_drain #(
	parameter SA_C     = 4,
	parameter SA_ACC_W = 61
) (
	input  wire                        clk,
	input  wire                        rst_n,
	input  wire                        adv,
	input  wire                        kill,
	input  wire                        drn,
	input  wire                        first,
	input  wire [5:0]                  g,
	input  wire [SA_C*19-1:0]          colv,
	input  wire [SA_C*5-1:0]           rowexp,
	input  wire [SA_C*SA_C*SA_ACC_W-1:0] acc,
	input  wire                        u_v,
	input  wire                        u_ud,
	input  wire [2*$clog2(SA_C)-1:0]   u_idx,
	output wire                        ux_v,
	output wire [SA_ACC_W-1:0]         ux_s,
	output wire [17:0]                 ux_e
);
	localparam integer CW     = $clog2(SA_C);
	localparam integer IW     = 2 * CW;
	localparam integer COL_W  = SA_C * SA_ACC_W;
	localparam integer COLV_W = SA_C * 19;
	localparam integer EXP_W  = SA_C * 5;
	localparam integer LAST_COL_I = SA_C - 1;
	localparam [CW-1:0] LAST_COL  = LAST_COL_I[CW-1:0];

	generate
		if ((SA_C != 4 && SA_C != 8 && SA_C != 16) ||
		    (SA_ACC_W < 48 || SA_ACC_W > 80)) begin : g_bad_param
			ttb_invalid_drain_param u_invalid_drain_param();
		end
	endgenerate

	/* D1 / D2 pipeline */
	reg              d1_drn;
	reg              d1_first;
	reg [5:0]        d1_g;
	reg [COLV_W-1:0] d1_colv;
	reg [EXP_W-1:0]  d1_rowexp;

	reg              d2_drn;
	reg              d2_first;
	reg [5:0]        d2_g;
	reg [COLV_W-1:0] d2_colv;
	reg [EXP_W-1:0]  d2_rowexp;

	/* U1 / U2 pipeline */
	reg          u1_v;
	reg [IW-1:0] u1_idx;
	reg          u2_v;
	reg [IW-1:0] u2_idx;

	/* Drain buffer, validity, column capture state, and metadata copy */
	reg [COL_W-1:0]  col_buf [0:SA_C-1];
	reg [SA_C-1:0]   col_v;
	reg              taking;
	reg [CW-1:0]     take_col;

	reg              meta_v;
	reg [5:0]        meta_g;
	reg [COLV_W-1:0] meta_colv;
	reg [EXP_W-1:0]  meta_rowexp;

	/* Output registers */
	reg                r_ux_v;
	reg [SA_ACC_W-1:0] r_ux_s;
	reg [17:0]         r_ux_e;

	/* Active column index and increment */
	wire          do_take = d2_drn || taking;
	wire [CW-1:0] cur_col = d2_drn ? {CW{1'b0}} : take_col;
	wire [CW-1:0] cur_col_next;
	/* verilator lint_off UNUSEDSIGNAL */
	wire          cur_col_co;
	/* verilator lint_on UNUSEDSIGNAL */

	am_add #(
		.W(CW)
	) u_col_inc (
		.a  (cur_col),
		.b  ({{(CW-1){1'b0}}, 1'b1}),
		.ci (1'b0),
		.s  (cur_col_next),
		.co (cur_col_co)
	);

	reg [COL_W-1:0] acc_col_sel;
	integer c;
	always @(*) begin
		acc_col_sel = {COL_W{1'b0}};
		for (c = 0; c < SA_C; c = c + 1) begin
			if (cur_col == c[CW-1:0])
				acc_col_sel = acc[c*COL_W +: COL_W];
		end
	end

	/* Extraction decode from U2 */
	wire [CW-1:0] ext_j = u2_idx[IW-1:CW];
	wire [CW-1:0] ext_r = u2_idx[CW-1:0];

	wire [COL_W-1:0] ext_col_word = col_buf[ext_j];

	reg [SA_ACC_W-1:0] ext_acc;
	reg [4:0]          ext_rowexp;
	reg [17:0]         ext_colv_lo;
	integer k;
	always @(*) begin
		ext_acc     = {SA_ACC_W{1'b0}};
		ext_rowexp  = 5'd0;
		ext_colv_lo = 18'd0;
		for (k = 0; k < SA_C; k = k + 1) begin
			if (ext_r == k[CW-1:0]) begin
				ext_acc    = ext_col_word[k*SA_ACC_W +: SA_ACC_W];
				ext_rowexp = meta_rowexp[k*5 +: 5];
			end
			if (ext_j == k[CW-1:0]) begin
				ext_colv_lo = meta_colv[k*19 +: 18];
			end
		end
	end

	/* E = rowexp[r] + colv[j] - g - 25 (lower 18 bits) */
	wire [17:0] e_s1;
	wire [17:0] e_s2;
	wire [17:0] e_val;
	/* verilator lint_off UNUSEDSIGNAL */
	wire        e_co1;
	wire        e_bo2;
	wire        e_bo3;
	/* verilator lint_on UNUSEDSIGNAL */

	am_add #(
		.W(18)
	) u_e_add (
		.a  ({13'd0, ext_rowexp}),
		.b  (ext_colv_lo),
		.ci (1'b0),
		.s  (e_s1),
		.co (e_co1)
	);

	am_sub #(
		.W(18)
	) u_e_sub_g (
		.a  (e_s1),
		.b  ({12'd0, meta_g}),
		.bi (1'b0),
		.d  (e_s2),
		.bo (e_bo2)
	);

	am_sub #(
		.W(18)
	) u_e_sub_25 (
		.a  (e_s2),
		.b  (18'd25),
		.bi (1'b0),
		.d  (e_val),
		.bo (e_bo3)
	);

	wire ext_col_valid = col_v[ext_j];

	/* Control / valid registers (resettable) */
	always @(posedge clk or negedge rst_n) begin
		if (!rst_n) begin
			d1_drn   <= 1'b0;
			d2_drn   <= 1'b0;
			u1_v     <= 1'b0;
			u2_v     <= 1'b0;
			col_v    <= {SA_C{1'b0}};
			taking   <= 1'b0;
			take_col <= {CW{1'b0}};
			meta_v   <= 1'b0;
			r_ux_v   <= 1'b0;
		end else if (adv) begin
			if (kill) begin
				d1_drn   <= 1'b0;
				d2_drn   <= 1'b0;
				u1_v     <= 1'b0;
				u2_v     <= 1'b0;
				col_v    <= {SA_C{1'b0}};
				taking   <= 1'b0;
				take_col <= {CW{1'b0}};
				meta_v   <= 1'b0;
				r_ux_v   <= 1'b0;
			end else begin
				d1_drn <= drn;
				d2_drn <= d1_drn;
				u1_v   <= u_v && u_ud;
				u2_v   <= u1_v;

				if (do_take) begin
					col_v[cur_col] <= 1'b1;
					if (cur_col == LAST_COL) begin
						taking   <= 1'b0;
						take_col <= {CW{1'b0}};
					end else begin
						taking   <= 1'b1;
						take_col <= cur_col_next;
					end
				end

				if (d2_drn && d2_first)
					meta_v <= 1'b1;

				r_ux_v <= u2_v;
			end
		end
	end

	/* Data registers (no reset) */
	always @(posedge clk) begin
		if (adv) begin
			d1_first  <= first;
			d1_g      <= g;
			d1_colv   <= colv;
			d1_rowexp <= rowexp;

			d2_first  <= d1_first;
			d2_g      <= d1_g;
			d2_colv   <= d1_colv;
			d2_rowexp <= d1_rowexp;

			u1_idx <= u_idx;
			u2_idx <= u1_idx;

			if (!kill) begin
				if (do_take)
					col_buf[cur_col] <= acc_col_sel;
				if (d2_drn && d2_first) begin
					meta_g      <= d2_g;
					meta_colv   <= d2_colv;
					meta_rowexp <= d2_rowexp;
				end
			end

			if (u2_v) begin
				r_ux_s <= ext_col_valid ? ext_acc : {SA_ACC_W{1'b0}};
				r_ux_e <= (ext_col_valid && meta_v) ? e_val : 18'd0;
			end
		end
	end

	assign ux_v = r_ux_v;
	assign ux_s = r_ux_s;
	assign ux_e = r_ux_e;
endmodule

`default_nettype wire
