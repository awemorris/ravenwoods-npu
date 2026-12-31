/*
 * Amaterrace GPU
 * Copyright (C) 2026 Awe Morris
 *
 * SPDX-License-Identifier: Zlib
 */

/*
 * am_fp_sqrt: fixed-latency binary32 square root, 1 root bit per cycle.
 * RNE, subnormals flushed to signed zero, canonical NaN 0x7FC00000.
 * Constant latency LATENCY = 26 cycles for all inputs (including specials).
 */

`timescale 1ns / 1ps
`default_nettype none

module am_fp_sqrt (
	input wire        clk,
	input wire        rst_n,
	input wire        i_start,
	input wire [31:0] i_a,
	output wire       busy,
	output reg        o_done,
	output reg [31:0] o_r
);
	localparam LATENCY = 26;
	localparam [4:0] CNT_INIT = LATENCY - 3;

	localparam [1:0] ST_IDLE  = 2'd0;
	localparam [1:0] ST_RUN   = 2'd1;
	localparam [1:0] ST_ROUND = 2'd2;

	wire rst_sync = !rst_n;

	/* Input unpack and special-value classification */
	wire        in_s     = i_a[31];
	wire [7:0]  in_e     = i_a[30:23];
	wire [22:0] in_f     = i_a[22:0];
	wire        e_zero   = (in_e == 8'h00);
	wire        e_ff     = (in_e == 8'hFF);
	wire        f_nz     = (in_f != 23'd0);
	wire        sp_any_w = e_zero || e_ff || in_s;
	wire [31:0] sp_val_w = e_zero         ? {in_s, 31'd0} :
	                       (e_ff && f_nz) ? 32'h7FC00000  :
	                       in_s           ? 32'h7FC00000  :
	                                        32'h7F800000;

	/* Result exponent: floor((e - 127) / 2) + 127 = e[7:1] + 63 + e[0] */
	wire [7:0] exp_init;
	wire       exp_co_unused;
	am_add #(.W(8)) u_exp_init (
		.a  ({1'b0, in_e[7:1]}),
		.b  (8'd63),
		.ci (in_e[0]),
		.s  (exp_init),
		.co (exp_co_unused)
	);

	/*
	 * Initial step (MSB pair of normalized radicand M in [1, 4)):
	 *   e[0] == 1 (even unbiased exp): M = 1.f, top pair = 01 -> rem = 00
	 *   e[0] == 0 (odd unbiased exp):  M = 2*(1.f), top pair = {1, f[22]}
	 *     top pair - 1 = 01 (if f[22]==0) or 10 (if f[22]==1)
	 * First root bit is always 1, so q starts at 1.
	 */
	wire [24:0] rem_init = {23'd0, !in_e[0] && in_f[22], !in_e[0] && !in_f[22]};
	wire [23:0] rad_init = in_e[0] ? {in_f, 1'b0} : {in_f[21:0], 2'b00};

	reg [1:0]  state;
	reg [4:0]  cnt;
	reg [7:0]  exp_r;
	reg        sp_any;
	reg [31:0] sp_val;
	reg [24:0] rem;
	reg [23:0] rad;
	reg [24:0] q;

	assign busy = (state != ST_IDLE);
	wire start_ok = i_start && (state == ST_IDLE);

	/* Restoring digit-recurrence step: 1 root bit per cycle */
	wire [26:0] rem_cand = {rem, rad[23:22]};
	wire [26:0] trial    = {1'b0, q[23:0], 2'b01};
	wire [26:0] sub_diff;
	wire        sub_bo;
	am_sub #(.W(27)) u_sqrt_sub (
		.a  (rem_cand),
		.b  (trial),
		.bi (1'b0),
		.d  (sub_diff),
		.bo (sub_bo)
	);

	wire [26:0] rem_next = sub_bo ? rem_cand : sub_diff;
	wire [24:0] q_next   = {q[23:0], !sub_bo};

	/* Iteration counter decrement */
	wire [4:0] cnt_m1;
	wire       cnt_bo_unused;
	am_sub #(.W(5)) u_cnt_dec (
		.a  (cnt),
		.b  (5'd0),
		.bi (1'b1),
		.d  (cnt_m1),
		.bo (cnt_bo_unused)
	);

	/*
	 * RNE rounding: exact sqrt of a binary32 normal is never a midpoint,
	 * so q[0] == 1 strictly implies above midpoint (round up), and
	 * q[23:1] + q[0] never overflows 23 bits.
	 */
	wire [22:0] f_rounded;
	wire        rnd_co_unused;
	am_add #(.W(23)) u_rnd_add (
		.a  (q[23:1]),
		.b  (23'd0),
		.ci (q[0]),
		.s  (f_rounded),
		.co (rnd_co_unused)
	);

	wire unused_ok = &{1'b0, exp_co_unused, cnt_bo_unused, rnd_co_unused,
		rem_next[26:25], q[24]};

	always @(posedge clk or posedge rst_sync) begin
		if (rst_sync) begin
			state  <= ST_IDLE;
			o_done <= 1'b0;
		end else begin
			o_done <= (state == ST_ROUND);
			case (state)
				ST_IDLE: begin
					if (i_start)
						state <= ST_RUN;
				end
				ST_RUN: begin
					if (cnt == 5'd0)
						state <= ST_ROUND;
				end
				ST_ROUND: begin
					state <= ST_IDLE;
				end
				default: begin
					state <= ST_IDLE;
				end
			endcase
		end
	end

	always @(posedge clk) begin
		if (start_ok) begin
			cnt    <= CNT_INIT;
			exp_r  <= exp_init;
			sp_any <= sp_any_w;
			sp_val <= sp_val_w;
			rem    <= rem_init;
			rad    <= rad_init;
			q      <= 25'd1;
		end else if (state == ST_RUN) begin
			cnt <= cnt_m1;
			rem <= rem_next[24:0];
			rad <= {rad[21:0], 2'b00};
			q   <= q_next;
		end

		if (state == ST_ROUND)
			o_r <= sp_any ? sp_val : {1'b0, exp_r, f_rounded};
	end
endmodule

`default_nettype wire
