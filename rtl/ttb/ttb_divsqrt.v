/*
 * Lumiere GPU
 * Copyright (C) 2026 Awe Morris
 *
 * SPDX-License-Identifier: Zlib
 */

/*
 * ttb_divsqrt: sequential binary32 divide/sqrt engine for NSTAT (mode 0)
 * and final-chunk CHK (mode 1), sharing one am_fp_div, one am_fp_sqrt,
 * one am_fp_add (LAT=0), and one am_fp_mul (LAT=0).
 *
 * Advances every clk cycle independent of bubbles. Outputs r0, r1, z are
 * held from done until the cycle before the next done.
 */

`timescale 1ns / 1ps
`default_nettype none

module ttb_divsqrt (
	input  wire        clk,
	input  wire        rst_n,
	input  wire        start,
	input  wire        mode,
	input  wire        f1,
	input  wire [31:0] a,
	input  wire [31:0] b,
	input  wire [31:0] c,
	input  wire [31:0] d,
	input  wire [31:0] e,
	output wire        busy,
	output wire        done,
	output wire [31:0] r0,
	output wire [31:0] r1,
	output wire        z
);
	/* verilator lint_off UNUSEDPARAM */
	localparam integer LATENCY_MAX = 132;
	/* verilator lint_on UNUSEDPARAM */

	localparam [3:0] ST_IDLE        = 4'd0;
	localparam [3:0] ST_M0_DIV1     = 4'd1;
	localparam [3:0] ST_M0_DIV2_ST  = 4'd2;
	localparam [3:0] ST_M0_DIV2     = 4'd3;
	localparam [3:0] ST_M0_VAR      = 4'd4;
	localparam [3:0] ST_M0_ADD_EPS  = 4'd5;
	localparam [3:0] ST_M0_SQRT     = 4'd6;
	localparam [3:0] ST_M0_DIV3_ST  = 4'd7;
	localparam [3:0] ST_M0_DIV3     = 4'd8;
	localparam [3:0] ST_M1_DIV      = 4'd9;
	localparam [3:0] ST_M1_MUL0     = 4'd10;
	localparam [3:0] ST_M1_MUL1     = 4'd11;

	localparam [31:0] FP_ONE  = 32'h3F800000;
	localparam [31:0] FP_ZERO = 32'h00000000;

	reg [3:0]  state;
	reg        r_f1;
	reg [31:0] r_b;
	reg [31:0] r_c;
	reg [31:0] r_d;
	reg [31:0] r_e;
	reg [31:0] r_dm;
	reg [31:0] r_dm2;
	reg [31:0] r_mu_new;
	reg [31:0] r_var;
	reg [31:0] r_tmp;

	reg        r_done;
	reg [31:0] r_r0;
	reg [31:0] r_r1;
	reg        r_z;

	/* Shared am_fp_div */
	wire        div_start_idle = (state == ST_IDLE) && start &&
	                             (!mode || (a[30:23] != 8'd0));
	wire        div_start = div_start_idle ||
	                        (state == ST_M0_DIV2_ST) ||
	                        (state == ST_M0_DIV3_ST);
	wire [31:0] div_a = (state == ST_IDLE)       ? (mode ? FP_ONE : a) :
	                    (state == ST_M0_DIV2_ST) ? r_b : FP_ONE;
	wire [31:0] div_b = (state == ST_IDLE)       ? (mode ? a : c) :
	                    (state == ST_M0_DIV2_ST) ? r_c : r_tmp;
	/* verilator lint_off UNUSEDSIGNAL */
	wire        div_busy;
	/* verilator lint_on UNUSEDSIGNAL */
	wire        div_done;
	wire [31:0] div_r;

	am_fp_div u_div (
		.clk     (clk),
		.rst_n   (rst_n),
		.i_start (div_start),
		.i_a     (div_a),
		.i_b     (div_b),
		.busy    (div_busy),
		.o_done  (div_done),
		.o_r     (div_r)
	);

	/* Shared am_fp_add (LAT = 0) */
	wire [31:0] add_a   = (state == ST_M0_DIV2_ST) ? r_e : r_var;
	wire [31:0] add_b   = (state == ST_M0_DIV2_ST) ? r_dm :
	                      (state == ST_M0_VAR)     ? r_dm2 : r_d;
	wire        add_sub = (state == ST_M0_VAR);
	/* verilator lint_off UNUSEDSIGNAL */
	wire        add_ov;
	/* verilator lint_on UNUSEDSIGNAL */
	wire [31:0] add_r;

	am_fp_add #(
		.LAT(0)
	) u_add (
		.clk     (clk),
		.rst_n   (rst_n),
		.i_valid (1'b1),
		.i_a     (add_a),
		.i_b     (add_b),
		.i_sub   (add_sub),
		.o_valid (add_ov),
		.o_r     (add_r)
	);

	/* Shared am_fp_mul (LAT = 0) */
	wire [31:0] mul_a = (state == ST_M0_DIV2_ST) ? r_dm :
	                    (state == ST_M1_MUL0)    ? r_b : r_c;
	wire [31:0] mul_b = (state == ST_M0_DIV2_ST) ? r_dm : r_tmp;
	/* verilator lint_off UNUSEDSIGNAL */
	wire        mul_ov;
	/* verilator lint_on UNUSEDSIGNAL */
	wire [31:0] mul_r;

	am_fp_mul #(
		.LAT(0)
	) u_mul (
		.clk     (clk),
		.rst_n   (rst_n),
		.i_valid (1'b1),
		.i_a     (mul_a),
		.i_b     (mul_b),
		.o_valid (mul_ov),
		.o_r     (mul_r)
	);

	/* Shared am_fp_sqrt */
	wire        sqrt_start = (state == ST_M0_ADD_EPS);
	/* verilator lint_off UNUSEDSIGNAL */
	wire        sqrt_busy;
	/* verilator lint_on UNUSEDSIGNAL */
	wire        sqrt_done;
	wire [31:0] sqrt_r;

	am_fp_sqrt u_sqrt (
		.clk     (clk),
		.rst_n   (rst_n),
		.i_start (sqrt_start),
		.i_a     (add_r),
		.busy    (sqrt_busy),
		.o_done  (sqrt_done),
		.o_r     (sqrt_r)
	);

	/* Negative-variance clamp (non-NaN negative including -0 -> +0) */
	wire [31:0] var_raw    = r_f1 ? add_r : r_var;
	wire        var_is_nan = (var_raw[30:23] == 8'hFF) && (var_raw[22:0] != 23'd0);
	wire [31:0] var_clamp  = (!var_is_nan && var_raw[31]) ? FP_ZERO : var_raw;

	/* Control FSM (resettable) */
	always @(posedge clk or negedge rst_n) begin
		if (!rst_n) begin
			state  <= ST_IDLE;
			r_done <= 1'b0;
		end else begin
			r_done <= 1'b0;
			case (state)
				ST_IDLE: begin
					if (start) begin
						if (mode) begin
							if (a[30:23] == 8'd0) begin
								r_done <= 1'b1;
								state  <= ST_IDLE;
							end else begin
								state  <= ST_M1_DIV;
							end
						end else begin
							state <= ST_M0_DIV1;
						end
					end
				end
				ST_M0_DIV1: begin
					if (div_done)
						state <= ST_M0_DIV2_ST;
				end
				ST_M0_DIV2_ST: begin
					state <= ST_M0_DIV2;
				end
				ST_M0_DIV2: begin
					if (div_done)
						state <= ST_M0_VAR;
				end
				ST_M0_VAR: begin
					state <= ST_M0_ADD_EPS;
				end
				ST_M0_ADD_EPS: begin
					state <= ST_M0_SQRT;
				end
				ST_M0_SQRT: begin
					if (sqrt_done)
						state <= ST_M0_DIV3_ST;
				end
				ST_M0_DIV3_ST: begin
					state <= ST_M0_DIV3;
				end
				ST_M0_DIV3: begin
					if (div_done) begin
						r_done <= 1'b1;
						state  <= ST_IDLE;
					end
				end
				ST_M1_DIV: begin
					if (div_done)
						state <= ST_M1_MUL0;
				end
				ST_M1_MUL0: begin
					state <= ST_M1_MUL1;
				end
				ST_M1_MUL1: begin
					r_done <= 1'b1;
					state  <= ST_IDLE;
				end
				default: begin
					state <= ST_IDLE;
				end
			endcase
		end
	end

	/* Data registers (no reset) */
	always @(posedge clk) begin
		case (state)
			ST_IDLE: begin
				if (start) begin
					r_f1 <= f1;
					r_b  <= b;
					r_c  <= c;
					r_d  <= d;
					r_e  <= e;
					if (mode && (a[30:23] == 8'd0)) begin
						r_r0 <= FP_ZERO;
						r_r1 <= FP_ZERO;
						r_z  <= 1'b1;
					end
				end
			end
			ST_M0_DIV1: begin
				if (div_done)
					r_dm <= div_r;
			end
			ST_M0_DIV2_ST: begin
				r_dm2    <= mul_r;
				r_mu_new <= r_f1 ? add_r : FP_ZERO;
			end
			ST_M0_DIV2: begin
				if (div_done)
					r_var <= div_r;
			end
			ST_M0_VAR: begin
				r_var <= var_clamp;
			end
			ST_M0_SQRT: begin
				if (sqrt_done)
					r_tmp <= sqrt_r;
			end
			ST_M0_DIV3: begin
				if (div_done) begin
					r_r0 <= r_mu_new;
					r_r1 <= div_r;
					r_z  <= 1'b0;
				end
			end
			ST_M1_DIV: begin
				if (div_done)
					r_tmp <= div_r;
			end
			ST_M1_MUL0: begin
				r_mu_new <= mul_r;
			end
			ST_M1_MUL1: begin
				r_r0 <= r_mu_new;
				r_r1 <= mul_r;
				r_z  <= 1'b0;
			end
			default: begin
			end
		endcase
	end

	assign busy = (state != ST_IDLE);
	assign done = r_done;
	assign r0   = r_r0;
	assign r1   = r_r1;
	assign z    = r_z;
endmodule

`default_nettype wire
