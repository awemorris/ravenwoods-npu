/*
 * Lumiere GPU
 * Copyright (C) 2026 Awe Morris
 *
 * SPDX-License-Identifier: Zlib
 */

/*
 * ttb_xpose: double-buffered SA_C x SA_C FP16 transpose unit.
 */

`timescale 1ns / 1ps
`default_nettype none

module ttb_xpose #(
	parameter SA_C = 4
) (
	input wire clk,
	input wire rst_n,
	input wire clr,
	input wire v,
	input wire ld,
	input wire [SA_C*16-1:0] d,
	input wire first,
	input wire [$clog2(SA_C)-1:0] sel,
	output wire [SA_C*16-1:0] q,
	output wire full,
	output wire tv
);
	localparam integer RW = $clog2(SA_C);
	localparam integer DATA_W = SA_C * 16;
	localparam integer CNT_W = RW + 1;
	localparam [CNT_W-1:0] C_VAL = SA_C[CNT_W-1:0];

	generate
		if (SA_C != 4 && SA_C != 8 && SA_C != 16) begin : g_bad_param
			ttb_invalid_xpose_param u_invalid_xpose_param();
		end
	endgenerate

	reg [CNT_W-1:0] r_n;
	reg r_full;
	reg r_tv;
	reg [DATA_W-1:0] r_load [0:SA_C-1];
	reg [DATA_W-1:0] r_read [0:SA_C-1];
	reg [DATA_W-1:0] r_q;

	wire do_swap = first && r_full;
	wire [CNT_W-1:0] n_s1 = first ? {CNT_W{1'b0}} : r_n;
	wire tv_s1 = first ? r_full : r_tv;
	wire can_ld = ld && (n_s1 < C_VAL);

	wire [CNT_W-1:0] n_inc;
	wire n_inc_co;
	am_add #(
		.W(CNT_W)
	) u_n_inc (
		.a  (n_s1),
		.b  ({CNT_W{1'b0}}),
		.ci (1'b1),
		.s  (n_inc),
		.co (n_inc_co)
	);

	wire [CNT_W-1:0] n_next = can_ld ? n_inc : n_s1;
	wire full_next = (n_next == C_VAL);

	always @(posedge clk or negedge rst_n) begin
		if (!rst_n) begin
			r_n    <= {CNT_W{1'b0}};
			r_full <= 1'b0;
			r_tv   <= 1'b0;
		end else if (clr) begin
			r_n    <= {CNT_W{1'b0}};
			r_full <= 1'b0;
			r_tv   <= 1'b0;
		end else if (v) begin
			r_n    <= n_next;
			r_full <= full_next;
			r_tv   <= tv_s1;
		end
	end

	wire [DATA_W-1:0] q_next;
	genvar gj;
	generate
		for (gj = 0; gj < SA_C; gj = gj + 1) begin : g_col
			localparam [CNT_W-1:0] J_IDX = gj[CNT_W-1:0];
			wire ld_this = (!clr) && v && can_ld && (n_s1 == J_IDX);

			always @(posedge clk) begin
				if (ld_this)
					r_load[gj] <= d;
			end

			always @(posedge clk) begin
				if (!clr && v && do_swap)
					r_read[gj] <= r_load[gj];
			end

			wire [DATA_W-1:0] read_s1 = do_swap ? r_load[gj] : r_read[gj];
			assign q_next[16*gj +: 16] = tv_s1 ? read_s1[{sel, 4'd0} +: 16] : 16'd0;
		end
	endgenerate

	always @(posedge clk) begin
		if (!clr && v)
			r_q <= q_next;
	end

	assign q    = r_q;
	assign full = r_full;
	assign tv   = r_tv;

	wire unused_ok = &{1'b0, n_inc_co};
endmodule

`default_nettype wire
