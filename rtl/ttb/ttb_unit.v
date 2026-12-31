/*
 * Lumiere GPU
 * Copyright (C) 2026 Awe Morris
 *
 * SPDX-License-Identifier: Zlib
 */

/*
 * ttb_unit: TTB edge processing unit.
 * Executes all 14 frame operations, maintains per-row registers, value and
 * function tables via am_ram_dist, and sequences divide/sqrt operations via
 * ttb_divsqrt.
 */

`timescale 1ns / 1ps
`default_nettype none

module ttb_unit #(
	parameter SA_C = 4,
	parameter SA_NT = 3,
	parameter SA_NGRP = 4,
	parameter SA_NCONST = 32,
	parameter SA_MEM_AW = 15,
	parameter SA_NEXP = 512,
	parameter SA_ACC_W = 61,
	parameter SA_MACC = 2,
	parameter SA_NMEM = 2,
	parameter SA_LD = 16,
	parameter SA_LDIV = 192,
	localparam GW = 6,
	localparam RW = (SA_C == 16) ? 4 : (SA_C == 8) ? 3 : 2,
	localparam IW = 2 * RW,
	localparam EW = (SA_NEXP <= 2) ? 1 : $clog2(SA_NEXP)
) (
	input wire clk_a,
	input wire rst_n,
	input wire [7:0] tile_id,
	input wire [31:0] ntok,
	input wire adv,
	input wire kill,
	input wire clr_all,
	input wire f_o,
	input wire f_v,
	input wire ud,
	input wire [IW-1:0] idx,
	input wire [3:0] op,
	input wire [3:0] fl,
	input wire [GW-1:0] grp,
	input wire ra_v,
	input wire [1:0] ra_m,
	input wire [1:0] ra_s,
	input wire [SA_MEM_AW-1:0] ra_a,
	input wire rb_v,
	input wire [1:0] rb_m,
	input wire [1:0] rb_s,
	input wire w_v,
	input wire [1:0] w_m,
	input wire [1:0] w_s,
	input wire [SA_MEM_AW-1:0] w_a,
	input wire ev,
	input wire [EW-1:0] en,
	input wire eclr,
	input wire [7:0] c0,
	input wire [7:0] c1,
	input wire [7:0] c2,
	input wire [7:0] c3,
	input wire [15:0] key,
	input wire [SA_C*16-1:0] word,
	input wire [SA_ACC_W-1:0] ux_s,
	input wire [17:0] ux_e,
	input wire [SA_NMEM*SA_MACC*SA_C*16-1:0] q,
	input wire cw_v,
	input wire cw_tab,
	input wire [9:0] cw_a,
	input wire [31:0] cw_d,
	output wire bad,
	output reg r2_v,
	output reg [1:0] r2_m,
	output reg [1:0] r2_s,
	output reg [SA_MEM_AW-1:0] r2_a,
	output reg w1_v,
	output reg [1:0] w1_m,
	output reg [1:0] w1_s,
	output reg [SA_MEM_AW-1:0] w1_a,
	output reg [RW-1:0] w1_row,
	output reg [15:0] w1_d,
	output reg w2_v,
	output reg [1:0] w2_m,
	output reg [1:0] w2_s,
	output reg [SA_MEM_AW-1:0] w2_a,
	output reg [RW-1:0] w2_row,
	output reg [15:0] w2_d,
	output reg e1_v,
	output reg [EW-1:0] e1_n,
	output reg [RW-1:0] e1_row,
	output reg e1_clr,
	output reg e1_max,
	output reg [4:0] e1_e,
	output reg e2_v,
	output reg [EW-1:0] e2_n,
	output reg [RW-1:0] e2_row,
	output reg e2_clr,
	output reg e2_max,
	output reg [4:0] e2_e,
	output reg [2:0] st
);
	localparam integer MIN_LD = 15;
	localparam integer DIV_LAT_MAX = 132;
	localparam integer MIN_LDIV = 9 + DIV_LAT_MAX + 2;
	localparam integer PAD_LD = (SA_LD > MIN_LD) ? (SA_LD - MIN_LD) : 0;
	localparam integer CLR_N0 = (SA_NGRP > SA_NCONST) ? SA_NGRP : SA_NCONST;
	localparam integer CLR_N = (CLR_N0 > 513) ? CLR_N0 : 513;
	localparam integer CLR_N_M1_INT = CLR_N - 1;
	localparam [9:0] CLR_N_M1 = CLR_N_M1_INT[9:0];
	localparam integer LDIV_M1_INT = SA_LDIV - 1;
	localparam [7:0] LDIV_M1 = LDIV_M1_INT[7:0];
	localparam integer LSTAT_REM_INT = SA_C - 1;
	localparam [RW-1:0] LSTAT_INIT_REM = LSTAT_REM_INT[RW-1:0];
	localparam integer TOK_PAD = 32 - 15 - RW;
	localparam integer VAL_AW = (SA_NCONST <= 2) ? 1 : $clog2(SA_NCONST);
	localparam integer GRP_AW = (SA_NGRP <= 2) ? 1 : $clog2(SA_NGRP);

	/* Op encodings */
	localparam [3:0] OP_LIN    = 4'd1;
	localparam [3:0] OP_GLU    = 4'd2;
	localparam [3:0] OP_YAC    = 4'd3;
	localparam [3:0] OP_RES    = 4'd4;
	localparam [3:0] OP_RES2   = 4'd5;
	localparam [3:0] OP_NSTAT  = 4'd6;
	localparam [3:0] OP_NORMAP = 4'd7;
	localparam [3:0] OP_SCORE  = 4'd8;
	localparam [3:0] OP_EXP    = 4'd9;
	localparam [3:0] OP_CHK    = 4'd10;
	localparam [3:0] OP_PV     = 4'd11;
	localparam [3:0] OP_ROT    = 4'd12;
	localparam [3:0] OP_ROUND  = 4'd13;
	localparam [3:0] OP_LSTAT  = 4'd14;

	/* Parameter checks */
	generate
		if ((SA_C != 4 && SA_C != 8 && SA_C != 16) ||
		    SA_NT < 1 || SA_NT > 255 ||
		    SA_NGRP < 1 || SA_NGRP > 64 ||
		    SA_NCONST < 1 || SA_NCONST > 256 ||
		    SA_MEM_AW < 1 || SA_MEM_AW > 20 ||
		    SA_NEXP < 1 || SA_NEXP > 1024 ||
		    SA_ACC_W < 48 || SA_ACC_W > 80 ||
		    (SA_MACC != 1 && SA_MACC != 2 && SA_MACC != 4) ||
		    SA_NMEM < 1 || SA_NMEM > 4 ||
		    SA_LD < MIN_LD || SA_LD > 255 ||
		    SA_LDIV < MIN_LDIV || SA_LDIV > 255) begin : g_bad_param
			ttb_invalid_unit_param u_invalid_unit_param();
		end
	endgenerate

	/* verilator lint_off UNUSEDSIGNAL */
	wire [12:0] fp_ov_unused;
	/* verilator lint_on UNUSEDSIGNAL */

	/* Helper functions: IEEE binary32 and FP16 strict greater-than */
	function fp32_gt;
		input [31:0] a;
		input [31:0] b;
		reg a_nan, b_nan, a_z, b_z;
		begin
			a_nan = (a[30:23] == 8'hFF) && (a[22:0] != 23'd0);
			b_nan = (b[30:23] == 8'hFF) && (b[22:0] != 23'd0);
			a_z = (a[30:23] == 8'd0);
			b_z = (b[30:23] == 8'd0);
			if (a_nan || b_nan)
				fp32_gt = 1'b0;
			else if (a_z && b_z)
				fp32_gt = 1'b0;
			else if (a_z)
				fp32_gt = b[31];
			else if (b_z)
				fp32_gt = !a[31];
			else if (a[31] != b[31])
				fp32_gt = !a[31];
			else if (!a[31])
				fp32_gt = (a[30:0] > b[30:0]);
			else
				fp32_gt = (a[30:0] < b[30:0]);
		end
	endfunction

	function fp16_gt;
		input [15:0] a;
		input [15:0] b;
		reg a_nan, b_nan, a_z, b_z;
		begin
			a_nan = (a[14:10] == 5'h1F) && (a[9:0] != 10'd0);
			b_nan = (b[14:10] == 5'h1F) && (b[9:0] != 10'd0);
			a_z = (a[14:0] == 15'd0);
			b_z = (b[14:0] == 15'd0);
			if (a_nan || b_nan)
				fp16_gt = 1'b0;
			else if (a_z && b_z)
				fp16_gt = 1'b0;
			else if (a_z)
				fp16_gt = b[15];
			else if (b_z)
				fp16_gt = !a[15];
			else if (a[15] != b[15])
				fp16_gt = !a[15];
			else if (!a[15])
				fp16_gt = (a[14:0] > b[14:0]);
			else
				fp16_gt = (a[14:0] < b[14:0]);
		end
	endfunction

	/* Exact flush-denorm multiply by +0.0 (2'd0), +1.0 (2'd1), or qNaN (2'd2) */
	function [31:0] fp32_mul_triv;
		input [31:0] a;
		input [1:0] code;
		reg a_nan, a_inf, a_zero;
		begin
			a_nan  = (a[30:23] == 8'hFF) && (a[22:0] != 23'd0);
			a_inf  = (a[30:23] == 8'hFF) && (a[22:0] == 23'd0);
			a_zero = (a[30:23] == 8'd0);
			if (code == 2'd2 || a_nan || (code == 2'd0 && a_inf))
				fp32_mul_triv = 32'h7FC00000;
			else if (code == 2'd0 || a_zero)
				fp32_mul_triv = {a[31], 31'd0};
			else if (a_inf)
				fp32_mul_triv = {a[31], 8'hFF, 23'd0};
			else
				fp32_mul_triv = a;
		end
	endfunction

	function [63:0] exp2_lut;
		input [4:0] idx_i;
		reg [31:0] exp_e;
		reg [31:0] exp_de;
		begin
			case (idx_i)
			5'd0:  begin exp_e = 32'h3F800000; exp_de = 32'hBCAF8000; end
			5'd1:  begin exp_e = 32'h3F7A8400; exp_de = 32'hBCABE000; end
			5'd2:  begin exp_e = 32'h3F752500; exp_de = 32'hBCA80000; end
			5'd3:  begin exp_e = 32'h3F6FE500; exp_de = 32'hBCA48000; end
			5'd4:  begin exp_e = 32'h3F6AC100; exp_de = 32'hBCA10000; end
			5'd5:  begin exp_e = 32'h3F65B900; exp_de = 32'hBC9D8000; end
			5'd6:  begin exp_e = 32'h3F60CD00; exp_de = 32'hBC9A2000; end
			5'd7:  begin exp_e = 32'h3F5BFC00; exp_de = 32'hBC96E000; end
			5'd8:  begin exp_e = 32'h3F574500; exp_de = 32'hBC93A000; end
			5'd9:  begin exp_e = 32'h3F52A800; exp_de = 32'hBC906000; end
			5'd10: begin exp_e = 32'h3F4E2500; exp_de = 32'hBC8D6000; end
			5'd11: begin exp_e = 32'h3F49BA00; exp_de = 32'hBC8A6000; end
			5'd12: begin exp_e = 32'h3F456700; exp_de = 32'hBC876000; end
			5'd13: begin exp_e = 32'h3F412C00; exp_de = 32'hBC846000; end
			5'd14: begin exp_e = 32'h3F3D0900; exp_de = 32'hBC81A000; end
			5'd15: begin exp_e = 32'h3F38FC00; exp_de = 32'hBC7DC000; end
			5'd16: begin exp_e = 32'h3F350500; exp_de = 32'hBC784000; end
			5'd17: begin exp_e = 32'h3F312400; exp_de = 32'hBC730000; end
			5'd18: begin exp_e = 32'h3F2D5800; exp_de = 32'hBC6DC000; end
			5'd19: begin exp_e = 32'h3F29A100; exp_de = 32'hBC688000; end
			5'd20: begin exp_e = 32'h3F25FF00; exp_de = 32'hBC63C000; end
			5'd21: begin exp_e = 32'h3F227000; exp_de = 32'hBC5EC000; end
			5'd22: begin exp_e = 32'h3F1EF500; exp_de = 32'hBC5A0000; end
			5'd23: begin exp_e = 32'h3F1B8D00; exp_de = 32'hBC554000; end
			5'd24: begin exp_e = 32'h3F183800; exp_de = 32'hBC50C000; end
			5'd25: begin exp_e = 32'h3F14F500; exp_de = 32'hBC4C4000; end
			5'd26: begin exp_e = 32'h3F11C400; exp_de = 32'hBC480000; end
			5'd27: begin exp_e = 32'h3F0EA400; exp_de = 32'hBC438000; end
			5'd28: begin exp_e = 32'h3F0B9600; exp_de = 32'hBC3F8000; end
			5'd29: begin exp_e = 32'h3F089800; exp_de = 32'hBC3B4000; end
			5'd30: begin exp_e = 32'h3F05AB00; exp_de = 32'hBC374000; end
			5'd31: begin exp_e = 32'h3F02CE00; exp_de = 32'hBC338000; end
			endcase
			exp2_lut = {exp_e, exp_de};
		end
	endfunction

	/* =====================================================================
	 * Control states (reset on !rst_n)
	 * ===================================================================== */
	reg clr_active;
	reg [9:0] clr_idx;
	wire [9:0] clr_idx_next;
	/* verilator lint_off UNUSEDSIGNAL */
	wire clr_idx_co;
	/* verilator lint_on UNUSEDSIGNAL */
	am_add #(.W(10)) u_clr_inc (
		.a  (clr_idx),
		.b  (10'd1),
		.ci (1'b0),
		.s  (clr_idx_next),
		.co (clr_idx_co)
	);

	reg rot_wait;
	reg [IW-1:0] rot_idx;
	reg [GW-1:0] rot_grp;

	reg [RW-1:0] lstat_rem;
	reg [RW-1:0] lstat_row;
	reg [GW-1:0] lstat_grp;
	reg [3:0] lstat_fl;
	reg [SA_C*16-1:0] lstat_word;

	wire [RW-1:0] lstat_rem_dec;
	wire [RW-1:0] lstat_row_inc;
	/* verilator lint_off UNUSEDSIGNAL */
	wire lstat_rem_bo;
	wire lstat_row_co;
	/* verilator lint_on UNUSEDSIGNAL */
	am_sub #(.W(RW)) u_lstat_dec (
		.a  (lstat_rem),
		.b  ({{(RW-1){1'b0}}, 1'b1}),
		.bi (1'b0),
		.d  (lstat_rem_dec),
		.bo (lstat_rem_bo)
	);
	am_add #(.W(RW)) u_lstat_inc (
		.a  (lstat_row),
		.b  ({{(RW-1){1'b0}}, 1'b1}),
		.ci (1'b0),
		.s  (lstat_row_inc),
		.co (lstat_row_co)
	);

	reg [7:0] div_cnt;
	wire [7:0] div_cnt_dec;
	/* verilator lint_off UNUSEDSIGNAL */
	wire div_cnt_bo;
	/* verilator lint_on UNUSEDSIGNAL */
	am_sub #(.W(8)) u_div_dec (
		.a  (div_cnt),
		.b  (8'd1),
		.bi (1'b0),
		.d  (div_cnt_dec),
		.bo (div_cnt_bo)
	);

	/* Combinational bad output */
	wire rot_pair_match = f_o && (op == OP_ROT) && fl[3] &&
		(idx == rot_idx) && (grp == rot_grp);
	wire bad_rot_miss = rot_wait && !rot_pair_match;
	wire bad_rot_unexp = !rot_wait && f_o && (op == OP_ROT) && fl[3];
	wire bad_lstat_busy = f_o && (lstat_rem != {RW{1'b0}});
	wire bad_div_busy = f_o && ((op == OP_NSTAT) || (op == OP_CHK)) && (div_cnt != 8'd0);
	assign bad = bad_rot_miss || bad_rot_unexp || bad_lstat_busy || bad_div_busy;

	/* =====================================================================
	 * Stage 0: Frame injection (external frame or LSTAT virtual frame)
	 * ===================================================================== */
	wire lstat_v_inj = (lstat_rem != {RW{1'b0}}) && !kill;
	wire f_lstat_start = f_v && (op == OP_LSTAT);
	wire s0_v = f_v || lstat_v_inj;
	wire [3:0] s0_op = lstat_v_inj ? OP_LSTAT : op;
	wire [3:0] s0_fl = lstat_v_inj ? lstat_fl : fl;
	wire [GW-1:0] s0_grp = lstat_v_inj ? lstat_grp : grp;
	wire [RW-1:0] s0_row = lstat_v_inj ? lstat_row :
		(f_lstat_start ? {RW{1'b0}} : idx[RW-1:0]);

	/* Extract LSTAT 16-bit word for s0_row */
	wire [SA_C*16-1:0] lstat_src_word = lstat_v_inj ? lstat_word : word;
	reg [15:0] s0_lstat_h16;
	integer li;
	always @(*) begin
		s0_lstat_h16 = 16'd0;
		for (li = 0; li < SA_C; li = li + 1) begin
			if (s0_row == li[RW-1:0])
				s0_lstat_h16 = lstat_src_word[li*16 +: 16];
		end
	end

	/* Token number = grp * SA_NT * SA_C + tile_id * SA_C + row */
	localparam [7:0] SA_NT_8 = SA_NT[7:0];
	wire [13:0] grp_x_nt;
	am_mul #(.AW(6), .BW(8), .SIGNED(0), .LAT(0)) u_grp_nt (
		.clk (1'b0),
		.en  (1'b1),
		.a   (s0_grp),
		.b   (SA_NT_8),
		.p   (grp_x_nt)
	);
	wire [14:0] tok_hi;
	/* verilator lint_off UNUSEDSIGNAL */
	wire tok_hi_co;
	/* verilator lint_on UNUSEDSIGNAL */
	am_add #(.W(15)) u_tok_hi (
		.a  ({1'b0, grp_x_nt}),
		.b  ({7'd0, tile_id}),
		.ci (1'b0),
		.s  (tok_hi),
		.co (tok_hi_co)
	);
	wire [31:0] tok_num = {{TOK_PAD{1'b0}}, tok_hi, s0_row};
	wire s0_no_tok = (tok_num >= ntok);
	wire s0_score_mask_key = ({16'd0, key} >= ntok) ||
		(s0_fl[1] && ({16'd0, key} > tok_num));

	/* =====================================================================
	 * Value table (SA_NCONST x 32) and Function table (513 x 17) via am_ram_dist
	 * ===================================================================== */
	localparam [9:0] NCONST_10 = SA_NCONST[9:0];
	wire val_we = adv && ((clr_active && (clr_idx < NCONST_10)) ||
		(!clr_active && cw_v && !cw_tab && (cw_a < NCONST_10)));
	wire [7:0] val_waddr = clr_active ? clr_idx[7:0] : cw_a[7:0];
	wire [31:0] val_wdata = clr_active ? 32'd0 : cw_d;

	wire [31:0] s0_c0_val, s0_c1_val, s0_c2_val, s0_c3_val;
	am_ram_dist #(.W(32), .ADDR_W(VAL_AW), .DEPTH(SA_NCONST), .PIPE(0), .FWD_WRITE(0), .INIT_ZERO(0)) u_val_c0 (
		.clk(clk_a), .rst_n(rst_n), .we(val_we), .waddr(val_waddr[VAL_AW-1:0]), .wdata(val_wdata),
		.re(1'b1), .raddr(c0[VAL_AW-1:0]), .rdata(s0_c0_val)
	);
	am_ram_dist #(.W(32), .ADDR_W(VAL_AW), .DEPTH(SA_NCONST), .PIPE(0), .FWD_WRITE(0), .INIT_ZERO(0)) u_val_c1 (
		.clk(clk_a), .rst_n(rst_n), .we(val_we), .waddr(val_waddr[VAL_AW-1:0]), .wdata(val_wdata),
		.re(1'b1), .raddr(c1[VAL_AW-1:0]), .rdata(s0_c1_val)
	);
	am_ram_dist #(.W(32), .ADDR_W(VAL_AW), .DEPTH(SA_NCONST), .PIPE(0), .FWD_WRITE(0), .INIT_ZERO(0)) u_val_c2 (
		.clk(clk_a), .rst_n(rst_n), .we(val_we), .waddr(val_waddr[VAL_AW-1:0]), .wdata(val_wdata),
		.re(1'b1), .raddr(c2[VAL_AW-1:0]), .rdata(s0_c2_val)
	);
	am_ram_dist #(.W(32), .ADDR_W(VAL_AW), .DEPTH(SA_NCONST), .PIPE(0), .FWD_WRITE(0), .INIT_ZERO(0)) u_val_c3 (
		.clk(clk_a), .rst_n(rst_n), .we(val_we), .waddr(val_waddr[VAL_AW-1:0]), .wdata(val_wdata),
		.re(1'b1), .raddr(c3[VAL_AW-1:0]), .rdata(s0_c3_val)
	);

	wire fn_we = adv && ((clr_active && (clr_idx < 10'd513)) ||
		(!clr_active && cw_v && cw_tab && (cw_a < 10'd513)));
	wire [9:0] fn_waddr = clr_active ? clr_idx : cw_a;
	wire [16:0] fn_wdata = clr_active ? 17'd0 : cw_d[16:0];

	wire [9:0] s9_ft_i0;
	wire [9:0] s9_ft_i1;
	wire [16:0] s9_ft_t0, s9_ft_t1;
	am_ram_dist #(.W(17), .ADDR_W(10), .DEPTH(513), .PIPE(0), .FWD_WRITE(0), .INIT_ZERO(0)) u_fn_t0 (
		.clk(clk_a), .rst_n(rst_n), .we(fn_we), .waddr(fn_waddr), .wdata(fn_wdata),
		.re(1'b1), .raddr(s9_ft_i0), .rdata(s9_ft_t0)
	);
	am_ram_dist #(.W(17), .ADDR_W(10), .DEPTH(513), .PIPE(0), .FWD_WRITE(0), .INIT_ZERO(0)) u_fn_t1 (
		.clk(clk_a), .rst_n(rst_n), .we(fn_we), .waddr(fn_waddr), .wdata(fn_wdata),
		.re(1'b1), .raddr(s9_ft_i1), .rdata(s9_ft_t1)
	);

	/* =====================================================================
	 * Per-row register memories via am_ram_dist (SA_C rows x SA_NGRP groups)
	 * ===================================================================== */
	localparam [9:0] NGRP_10 = SA_NGRP[9:0];
	wire clr_grp_en = adv && clr_active && (clr_idx < NGRP_10);

	/* Write-back control signals (driven from wb stage & divsqrt completion) */
	wire wb_sa_we, wb_sb_we, wb_smax_we, wb_sump_we;
	wire wb_chk_we, wb_nstat_we;
	wire [GW-1:0] wb_grp;
	wire [RW-1:0] wb_row;
	wire [31:0] wb_sa_d, wb_sb_d, wb_sump_d;
	wire [15:0] wb_smax_d;

	wire [GW-1:0] wb_chk_grp;
	wire [RW-1:0] wb_chk_row;
	wire [31:0] wb_M_d, wb_Sigma_d, wb_a_d, wb_b_d;

	wire [GW-1:0] wb_nstat_grp;
	wire [RW-1:0] wb_nstat_row;
	wire [31:0] wb_mu_d, wb_coef_d;

	/* Read outputs at stage 0 (cycle u) and wb stage (cycle u + SA_LD) */
	wire [SA_C*32-1:0] r0_sa_all, r0_sb_all, r0_mu_all, r0_coef_all;
	wire [SA_C*16-1:0] r0_smax_all;
	wire [SA_C*32-1:0] r0_sump_all, r0_M_all, r0_Sigma_all, r0_a_all, r0_b_all;

	wire [SA_C*32-1:0] rwb_sa_all, rwb_sb_all, rwb_sump_all;
	wire [SA_C*16-1:0] rwb_smax_all;

	genvar gr;
	generate
		for (gr = 0; gr < SA_C; gr = gr + 1) begin : g_row_mem
			wire row_wb_hit = (wb_row == gr[RW-1:0]);
			wire row_chk_hit = (wb_chk_row == gr[RW-1:0]);
			wire row_nstat_hit = (wb_nstat_row == gr[RW-1:0]);

			wire sa_we_r = clr_grp_en || (wb_sa_we && row_wb_hit);
			wire [GRP_AW-1:0] sa_wa_r = clr_grp_en ? clr_idx[GRP_AW-1:0] : wb_grp[GRP_AW-1:0];
			wire [31:0] sa_wd_r = clr_grp_en ? 32'd0 : wb_sa_d;

			wire sb_we_r = clr_grp_en || (wb_sb_we && row_wb_hit);
			wire [GRP_AW-1:0] sb_wa_r = clr_grp_en ? clr_idx[GRP_AW-1:0] : wb_grp[GRP_AW-1:0];
			wire [31:0] sb_wd_r = clr_grp_en ? 32'd0 : wb_sb_d;

			wire smax_we_r = clr_grp_en || (wb_smax_we && row_wb_hit);
			wire [GRP_AW-1:0] smax_wa_r = clr_grp_en ? clr_idx[GRP_AW-1:0] : wb_grp[GRP_AW-1:0];
			wire [15:0] smax_wd_r = clr_grp_en ? 16'd0 : wb_smax_d;

			wire sump_we_r = clr_grp_en || (wb_sump_we && row_wb_hit);
			wire [GRP_AW-1:0] sump_wa_r = clr_grp_en ? clr_idx[GRP_AW-1:0] : wb_grp[GRP_AW-1:0];
			wire [31:0] sump_wd_r = clr_grp_en ? 32'd0 : wb_sump_d;

			wire chk_we_r = clr_grp_en || (wb_chk_we && row_chk_hit);
			wire [GRP_AW-1:0] chk_wa_r = clr_grp_en ? clr_idx[GRP_AW-1:0] : wb_chk_grp[GRP_AW-1:0];
			wire [31:0] M_wd_r = clr_grp_en ? 32'd0 : wb_M_d;
			wire [31:0] Sigma_wd_r = clr_grp_en ? 32'd0 : wb_Sigma_d;
			wire [31:0] a_wd_r = clr_grp_en ? 32'd0 : wb_a_d;
			wire [31:0] b_wd_r = clr_grp_en ? 32'd0 : wb_b_d;

			wire nstat_we_r = clr_grp_en || (wb_nstat_we && row_nstat_hit);
			wire [GRP_AW-1:0] nstat_wa_r = clr_grp_en ? clr_idx[GRP_AW-1:0] : wb_nstat_grp[GRP_AW-1:0];
			wire [31:0] mu_wd_r = clr_grp_en ? 32'd0 : wb_mu_d;
			wire [31:0] coef_wd_r = clr_grp_en ? 32'd0 : wb_coef_d;

			/* SA (2 read ports: stage 0 + wb) */
			am_ram_dist #(.W(32), .ADDR_W(GRP_AW), .DEPTH(SA_NGRP), .PIPE(0), .FWD_WRITE(0), .INIT_ZERO(0)) u_sa_r0 (
				.clk(clk_a), .rst_n(rst_n), .we(sa_we_r), .waddr(sa_wa_r[GRP_AW-1:0]), .wdata(sa_wd_r),
				.re(1'b1), .raddr(s0_grp[GRP_AW-1:0]), .rdata(r0_sa_all[gr*32 +: 32])
			);
			am_ram_dist #(.W(32), .ADDR_W(GRP_AW), .DEPTH(SA_NGRP), .PIPE(0), .FWD_WRITE(0), .INIT_ZERO(0)) u_sa_rwb (
				.clk(clk_a), .rst_n(rst_n), .we(sa_we_r), .waddr(sa_wa_r[GRP_AW-1:0]), .wdata(sa_wd_r),
				.re(1'b1), .raddr(wb_grp[GRP_AW-1:0]), .rdata(rwb_sa_all[gr*32 +: 32])
			);

			/* SB (2 read ports: stage 0 + wb) */
			am_ram_dist #(.W(32), .ADDR_W(GRP_AW), .DEPTH(SA_NGRP), .PIPE(0), .FWD_WRITE(0), .INIT_ZERO(0)) u_sb_r0 (
				.clk(clk_a), .rst_n(rst_n), .we(sb_we_r), .waddr(sb_wa_r[GRP_AW-1:0]), .wdata(sb_wd_r),
				.re(1'b1), .raddr(s0_grp[GRP_AW-1:0]), .rdata(r0_sb_all[gr*32 +: 32])
			);
			am_ram_dist #(.W(32), .ADDR_W(GRP_AW), .DEPTH(SA_NGRP), .PIPE(0), .FWD_WRITE(0), .INIT_ZERO(0)) u_sb_rwb (
				.clk(clk_a), .rst_n(rst_n), .we(sb_we_r), .waddr(sb_wa_r[GRP_AW-1:0]), .wdata(sb_wd_r),
				.re(1'b1), .raddr(wb_grp[GRP_AW-1:0]), .rdata(rwb_sb_all[gr*32 +: 32])
			);

			/* smax (FP16, 2 read ports: stage 0 + wb) */
			am_ram_dist #(.W(16), .ADDR_W(GRP_AW), .DEPTH(SA_NGRP), .PIPE(0), .FWD_WRITE(0), .INIT_ZERO(0)) u_smax_r0 (
				.clk(clk_a), .rst_n(rst_n), .we(smax_we_r), .waddr(smax_wa_r[GRP_AW-1:0]), .wdata(smax_wd_r),
				.re(1'b1), .raddr(s0_grp[GRP_AW-1:0]), .rdata(r0_smax_all[gr*16 +: 16])
			);
			am_ram_dist #(.W(16), .ADDR_W(GRP_AW), .DEPTH(SA_NGRP), .PIPE(0), .FWD_WRITE(0), .INIT_ZERO(0)) u_smax_rwb (
				.clk(clk_a), .rst_n(rst_n), .we(smax_we_r), .waddr(smax_wa_r[GRP_AW-1:0]), .wdata(smax_wd_r),
				.re(1'b1), .raddr(wb_grp[GRP_AW-1:0]), .rdata(rwb_smax_all[gr*16 +: 16])
			);

			/* sump (2 read ports: stage 0 + wb) */
			am_ram_dist #(.W(32), .ADDR_W(GRP_AW), .DEPTH(SA_NGRP), .PIPE(0), .FWD_WRITE(0), .INIT_ZERO(0)) u_sump_r0 (
				.clk(clk_a), .rst_n(rst_n), .we(sump_we_r), .waddr(sump_wa_r[GRP_AW-1:0]), .wdata(sump_wd_r),
				.re(1'b1), .raddr(s0_grp[GRP_AW-1:0]), .rdata(r0_sump_all[gr*32 +: 32])
			);
			am_ram_dist #(.W(32), .ADDR_W(GRP_AW), .DEPTH(SA_NGRP), .PIPE(0), .FWD_WRITE(0), .INIT_ZERO(0)) u_sump_rwb (
				.clk(clk_a), .rst_n(rst_n), .we(sump_we_r), .waddr(sump_wa_r[GRP_AW-1:0]), .wdata(sump_wd_r),
				.re(1'b1), .raddr(wb_grp[GRP_AW-1:0]), .rdata(rwb_sump_all[gr*32 +: 32])
			);

			/* mu, coef, M, Sigma, a, b (1 read port: stage 0) */
			am_ram_dist #(.W(32), .ADDR_W(GRP_AW), .DEPTH(SA_NGRP), .PIPE(0), .FWD_WRITE(0), .INIT_ZERO(0)) u_mu (
				.clk(clk_a), .rst_n(rst_n), .we(nstat_we_r), .waddr(nstat_wa_r[GRP_AW-1:0]), .wdata(mu_wd_r),
				.re(1'b1), .raddr(s0_grp[GRP_AW-1:0]), .rdata(r0_mu_all[gr*32 +: 32])
			);
			am_ram_dist #(.W(32), .ADDR_W(GRP_AW), .DEPTH(SA_NGRP), .PIPE(0), .FWD_WRITE(0), .INIT_ZERO(0)) u_coef (
				.clk(clk_a), .rst_n(rst_n), .we(nstat_we_r), .waddr(nstat_wa_r[GRP_AW-1:0]), .wdata(coef_wd_r),
				.re(1'b1), .raddr(s0_grp[GRP_AW-1:0]), .rdata(r0_coef_all[gr*32 +: 32])
			);
			am_ram_dist #(.W(32), .ADDR_W(GRP_AW), .DEPTH(SA_NGRP), .PIPE(0), .FWD_WRITE(0), .INIT_ZERO(0)) u_M (
				.clk(clk_a), .rst_n(rst_n), .we(chk_we_r), .waddr(chk_wa_r[GRP_AW-1:0]), .wdata(M_wd_r),
				.re(1'b1), .raddr(s0_grp[GRP_AW-1:0]), .rdata(r0_M_all[gr*32 +: 32])
			);
			am_ram_dist #(.W(32), .ADDR_W(GRP_AW), .DEPTH(SA_NGRP), .PIPE(0), .FWD_WRITE(0), .INIT_ZERO(0)) u_Sigma (
				.clk(clk_a), .rst_n(rst_n), .we(chk_we_r), .waddr(chk_wa_r[GRP_AW-1:0]), .wdata(Sigma_wd_r),
				.re(1'b1), .raddr(s0_grp[GRP_AW-1:0]), .rdata(r0_Sigma_all[gr*32 +: 32])
			);
			am_ram_dist #(.W(32), .ADDR_W(GRP_AW), .DEPTH(SA_NGRP), .PIPE(0), .FWD_WRITE(0), .INIT_ZERO(0)) u_a (
				.clk(clk_a), .rst_n(rst_n), .we(chk_we_r), .waddr(chk_wa_r[GRP_AW-1:0]), .wdata(a_wd_r),
				.re(1'b1), .raddr(s0_grp[GRP_AW-1:0]), .rdata(r0_a_all[gr*32 +: 32])
			);
			am_ram_dist #(.W(32), .ADDR_W(GRP_AW), .DEPTH(SA_NGRP), .PIPE(0), .FWD_WRITE(0), .INIT_ZERO(0)) u_b (
				.clk(clk_a), .rst_n(rst_n), .we(chk_we_r), .waddr(chk_wa_r[GRP_AW-1:0]), .wdata(b_wd_r),
				.re(1'b1), .raddr(s0_grp[GRP_AW-1:0]), .rdata(r0_b_all[gr*32 +: 32])
			);
		end
	endgenerate

	reg [31:0] s0_sa, s0_sb, s0_mu, s0_coef, s0_sump, s0_M, s0_Sigma, s0_a, s0_b;
	reg [15:0] s0_smax;
	reg [31:0] rwb_sa, rwb_sb, rwb_sump;
	reg [15:0] rwb_smax;
	integer ri;
	always @(*) begin
		s0_sa = 32'd0; s0_sb = 32'd0; s0_mu = 32'd0; s0_coef = 32'd0;
		s0_smax = 16'd0; s0_sump = 32'd0; s0_M = 32'd0; s0_Sigma = 32'd0;
		s0_a = 32'd0; s0_b = 32'd0;
		rwb_sa = 32'd0; rwb_sb = 32'd0; rwb_sump = 32'd0; rwb_smax = 16'd0;
		for (ri = 0; ri < SA_C; ri = ri + 1) begin
			if (s0_row == ri[RW-1:0]) begin
				s0_sa    = r0_sa_all[ri*32 +: 32];
				s0_sb    = r0_sb_all[ri*32 +: 32];
				s0_mu    = r0_mu_all[ri*32 +: 32];
				s0_coef  = r0_coef_all[ri*32 +: 32];
				s0_smax  = r0_smax_all[ri*16 +: 16];
				s0_sump  = r0_sump_all[ri*32 +: 32];
				s0_M     = r0_M_all[ri*32 +: 32];
				s0_Sigma = r0_Sigma_all[ri*32 +: 32];
				s0_a     = r0_a_all[ri*32 +: 32];
				s0_b     = r0_b_all[ri*32 +: 32];
			end
			if (wb_row == ri[RW-1:0]) begin
				rwb_sa   = rwb_sa_all[ri*32 +: 32];
				rwb_sb   = rwb_sb_all[ri*32 +: 32];
				rwb_sump = rwb_sump_all[ri*32 +: 32];
				rwb_smax = rwb_smax_all[ri*16 +: 16];
			end
		end
	end

	/* =====================================================================
	 * Pipeline Metadata (S1 .. S14)
	 * ===================================================================== */
	reg        p_v      [1:14];
	reg [3:0]  p_op     [1:14];
	reg [3:0]  p_fl     [1:14];
	reg [GW-1:0] p_grp  [1:14];
	reg [RW-1:0] p_row  [1:14];
	reg        p_no_tok [1:14];
	reg        p_w_v    [1:14];
	reg [1:0]  p_w_m    [1:14];
	reg [1:0]  p_w_s    [1:14];
	reg [SA_MEM_AW-1:0] p_w_a [1:14];
	reg        p_ev     [1:14];
	reg [EW-1:0] p_en   [1:14];
	reg        p_eclr   [1:14];

	/* Read A/B control needed through S2 */
	reg [1:0]  s1_ra_m, s1_ra_s, s1_rb_m, s1_rb_s;
	reg [1:0]  s2_ra_m, s2_ra_s;

	/* Constants & per-row reg snapshots needed along the pipeline */
	reg [31:0] s1_c0, s1_c1, s1_c2, s1_c3;
	reg [31:0] s2_c0, s2_c1, s2_c2, s2_c3;
	reg [31:0] s3_c0, s3_c1, s3_c2, s3_c3;
	reg [31:0] s4_c0, s4_c1, s4_c2, s4_c3;
	reg [31:0] s5_c0, s5_c1, s5_c2, s5_c3;
	reg [31:0] s6_c0, s6_c1, s6_c2, s6_c3;
	reg [31:0] s7_c1, s7_c2, s7_c3;
	reg [31:0] s8_c1, s8_c2, s8_c3;
	reg [7:0]  s9_c3;

	reg [31:0] p_mu   [1:13];
	reg [31:0] s1_coef, s2_coef, s3_coef, s4_coef, s5_coef, s6_coef;
	reg [31:0] s1_sa, s2_sa, s3_sa, s4_sa, s5_sa, s6_sa, s7_sa, s8_sa, s9_sa;
	reg [31:0] s1_sb, s2_sb, s3_sb, s4_sb, s5_sb, s6_sb, s7_sb, s8_sb, s9_sb;
	reg [31:0] s1_d, s2_d, s3_d, s4_d, s5_d, s6_d, s7_d, s8_d, s9_d;
	reg [31:0] s1_eps, s2_eps, s3_eps, s4_eps, s5_eps, s6_eps, s7_eps, s8_eps, s9_eps;
	reg [15:0] s1_smax, s2_smax, s3_smax, s4_smax, s5_smax;
	reg [31:0] s1_sump, s2_sump, s3_sump, s4_sump, s5_sump, s6_sump, s7_sump, s8_sump;
	reg [31:0] s9_sump, s10_sump, s11_sump, s12_sump, s13_sump;
	reg [31:0] s1_M, s2_M, s3_M, s4_M, s5_M;
	reg [31:0] s1_Sigma, s2_Sigma, s3_Sigma, s4_Sigma, s5_Sigma, s6_Sigma, s7_Sigma;
	reg [31:0] s8_Sigma, s9_Sigma, s10_Sigma, s11_Sigma, s12_chk_triv_x;
	reg [31:0] s6_M2, s7_M2, s8_M2, s9_M2, s10_M2, s11_M2, s12_M2, s13_M2;
	reg        s6_chk_a_is_exp, s7_chk_a_is_exp, s8_chk_a_is_exp, s9_chk_a_is_exp, s10_chk_a_is_exp, s11_chk_a_is_exp, s12_chk_a_is_exp;
	reg [1:0]  s6_chk_triv, s7_chk_triv, s8_chk_triv, s9_chk_triv, s10_chk_triv, s11_chk_triv, s12_chk_triv;
	reg [31:0] s6_h2f0, s6_h2f1, s6_rot_q1_f, s6_rot_s_f;
	reg [31:0] s6_a0_a, s6_a0_b;
	reg        s6_exp_ni;
	reg [31:0] s13_chk_a, s13_chk_b, s13_sig_a, s13_sump_b;
	reg [31:0] s14_chk_M, s14_chk_S, s14_chk_a, s14_chk_b;
	reg [31:0] s1_a, s2_a, s3_a, s4_a, s5_a, s6_a;
	reg [31:0] s1_b, s2_b, s3_b, s4_b, s5_b, s6_b;
	reg        s1_smask, s2_smask, s3_smask, s4_smask, s5_smask, s6_smask, s7_smask, s8_smask;
	reg        s9_smask, s10_smask, s11_smask, s12_smask;
	reg [15:0] s1_lstat_h, s2_lstat_h, s3_lstat_h, s4_lstat_h, s5_lstat_h;

	/* =====================================================================
	 * Read A/B capture from q (at S1 for word 1, at S2 for word 2)
	 * ===================================================================== */
	reg [15:0] q_ra1, q_rb1, q_ra2;
	integer qm, qs, qr;
	always @(*) begin
		q_ra1 = 16'd0;
		q_rb1 = 16'd0;
		q_ra2 = 16'd0;
		for (qm = 0; qm < SA_NMEM; qm = qm + 1) begin
			for (qs = 0; qs < SA_MACC; qs = qs + 1) begin
				for (qr = 0; qr < SA_C; qr = qr + 1) begin
					if (s1_ra_m == qm[1:0] && s1_ra_s == qs[1:0] && p_row[1] == qr[RW-1:0])
						q_ra1 = q[((qm*SA_MACC + qs)*SA_C + qr)*16 +: 16];
					if (s1_rb_m == qm[1:0] && s1_rb_s == qs[1:0] && p_row[1] == qr[RW-1:0])
						q_rb1 = q[((qm*SA_MACC + qs)*SA_C + qr)*16 +: 16];
					if (s2_ra_m == qm[1:0] && s2_ra_s == qs[1:0] && p_row[2] == qr[RW-1:0])
						q_ra2 = q[((qm*SA_MACC + qs)*SA_C + qr)*16 +: 16];
				end
			end
		end
	end

	reg [15:0] s2_qa_lo, s2_qb;
	reg [15:0] s3_qa_lo, s3_qa_hi, s3_qb;
	reg [15:0] s4_qa_lo, s4_qa_hi, s4_qb;
	reg [15:0] s5_qa_lo, s5_qa_hi, s5_qb;
	reg [15:0] s6_qa_lo, s6_qa_hi;
	reg [31:0] s7_q_f;

	/* ROT pairing registers (paired at S3/S2 boundary -> converted at S5) */
	reg [15:0] s4_rot_q0, s4_rot_c, s4_rot_q1, s4_rot_s;
	reg [15:0] s5_rot_q0, s5_rot_c, s5_rot_q1, s5_rot_s;

	/* =====================================================================
	 * ttb_acc2f: ux_s/ux_e at cycle u+3 -> v at cycle u+6
	 * ===================================================================== */
	wire [31:0] s6_v;
	ttb_acc2f #(.SA_ACC_W(SA_ACC_W)) u_acc2f (
		.clk (clk_a),
		.adv (adv),
		.s   (ux_s),
		.e   (ux_e),
		.f   (s6_v)
	);

	/* =====================================================================
	 * r2_a = ra_a + 1 (output at cycle u+1)
	 * ===================================================================== */
	wire [SA_MEM_AW-1:0] s0_ra_a_p1;
	/* verilator lint_off UNUSEDSIGNAL */
	wire s0_ra_a_co;
	/* verilator lint_on UNUSEDSIGNAL */
	am_add #(.W(SA_MEM_AW)) u_ra_p1 (
		.a  (ra_a),
		.b  ({{(SA_MEM_AW-1){1'b0}}, 1'b1}),
		.ci (1'b0),
		.s  (s0_ra_a_p1),
		.co (s0_ra_a_co)
	);
	wire s0_r2_req = f_v && ra_v &&
		((op == OP_YAC) || (op == OP_RES2) || (op == OP_PV));

	/* =====================================================================
	 * ttb_divsqrt instance and holding state (runs every clk_a cycle!)
	 * ===================================================================== */
	wire s9_is_nstat = p_v[9] && (p_op[9] == OP_NSTAT);
	wire s14_is_chk_div = p_v[14] && (p_op[14] == OP_CHK) && p_fl[14][1];
	wire div_start = adv && !kill && (s9_is_nstat || s14_is_chk_div);
	wire div_mode = s14_is_chk_div;
	wire div_f1 = s14_is_chk_div ? p_fl[14][1] : p_fl[9][1];
	wire [31:0] div_in_a = div_mode ? s14_chk_S : s9_sa;
	wire [31:0] div_in_b = div_mode ? s14_chk_a : s9_sb;
	wire [31:0] div_in_c = div_mode ? s14_chk_b : s9_d;
	wire [31:0] div_in_d = s9_eps;
	wire [31:0] div_in_e = p_mu[9];

	/* verilator lint_off UNUSEDSIGNAL */
	wire div_busy;
	/* verilator lint_on UNUSEDSIGNAL */
	wire div_done;
	wire [31:0] div_r0, div_r1;
	wire div_z;

	ttb_divsqrt u_divsqrt (
		.clk   (clk_a),
		.rst_n (rst_n),
		.start (div_start),
		.mode  (div_mode),
		.f1    (div_f1),
		.a     (div_in_a),
		.b     (div_in_b),
		.c     (div_in_c),
		.d     (div_in_d),
		.e     (div_in_e),
		.busy  (div_busy),
		.done  (div_done),
		.r0    (div_r0),
		.r1    (div_r1),
		.z     (div_z)
	);

	/* Div pending job metadata (latched on frame acceptance at S0 or S9) */
	reg        div_pend;
	reg        div_pend_mode;
	reg        div_pend_no_tok;
	reg [GW-1:0] div_pend_grp;
	reg [RW-1:0] div_pend_row;
	reg [31:0] div_pend_M;
	reg [31:0] div_pend_Sigma;
	reg [31:0] div_hold_r0;
	reg [31:0] div_hold_r1;
	reg        div_hold_z;

	/* Div write-back registers (active during cycle u + SA_LDIV) */
	reg        div_wb_v;
	reg        div_wb_mode;
	reg [GW-1:0] div_wb_grp;
	reg [RW-1:0] div_wb_row;
	reg [31:0] div_wb_r0, div_wb_r1, div_wb_M, div_wb_Sigma;

	/* =====================================================================
	 * Main Datapath: S5 (FP16->FP32 & CHK pre-select) -> S14
	 * ===================================================================== */
	/* S5 conversions from FP16 to binary32 (4 shared converters) */
	wire [15:0] s5_h2f0_in = (p_op[5] == OP_ROT) ? s5_rot_q0 :
		(p_op[5] == OP_LSTAT) ? s5_lstat_h : s5_qa_lo;
	wire [15:0] s5_h2f1_in = (p_op[5] == OP_ROT) ? s5_rot_c :
		(p_op[5] == OP_EXP || p_op[5] == OP_CHK) ? s5_smax : s5_qb;
	wire [31:0] s5_h2f0, s5_h2f1, s5_rot_q1_f, s5_rot_s_f;
	am_fp_h2f #(.DENORM(1), .LAT(0)) u_s5_h2f0 (.h(s5_h2f0_in), .f(s5_h2f0));
	am_fp_h2f #(.DENORM(1), .LAT(0)) u_s5_h2f1 (.h(s5_h2f1_in), .f(s5_h2f1));
	am_fp_h2f #(.DENORM(1), .LAT(0)) u_s5_rq1f (.h(s5_rot_q1),  .f(s5_rot_q1_f));
	am_fp_h2f #(.DENORM(1), .LAT(0)) u_s5_rsf  (.h(s5_rot_s),   .f(s5_rot_s_f));

	/* CHK single-lane reduction and u_s6_a0 operand pre-mux at S5 */
	wire s5_chk_sel_mc = !p_fl[5][0] && fp32_gt(s5_h2f1, s5_M);
	wire [31:0] s5_chk_M2 = (p_fl[5][0] || s5_chk_sel_mc) ? s5_h2f1 : s5_M;
	wire s5_chk_M_ni = (s5_M == 32'hFF800000);
	wire s5_chk_mc_ni = (s5_smax == 16'hFC00);
	wire s5_chk_a_is_exp = p_fl[5][0] || s5_chk_sel_mc;
	wire [1:0] s5_chk_triv = p_fl[5][0] ? (s5_chk_mc_ni ? 2'd0 : 2'd1) :
		s5_chk_sel_mc ? ((s5_smax == 16'h7C00) ? 2'd2 : 2'd1) :
		(s5_chk_M_ni ? 2'd0 : (s5_M[30:23] == 8'hFF) ? 2'd2 : 2'd1);

	wire [31:0] s5_a0_a = (p_op[5] == OP_CHK) ? s5_chk_M2 :
		(p_op[5] == OP_EXP) ? s5_h2f1 : s5_h2f0;
	wire [31:0] s5_a0_b_raw = (p_op[5] == OP_CHK) ? (s5_chk_sel_mc ? s5_M : s5_h2f1) :
		(p_op[5] == OP_EXP) ? s5_h2f0 :
		((p_op[5] == OP_LSTAT) && !p_fl[5][1]) ? 32'd0 : p_mu[5];
	wire s5_score_mask = s5_smask || (p_fl[5][0] && (s5_qb == 16'hFC00));
	wire s5_exp_neginf = (p_op[5] == OP_CHK) ?
		(p_fl[5][0] ? 1'b1 : (s5_chk_sel_mc ? s5_chk_M_ni : s5_chk_mc_ni)) :
		(s5_qa_lo == 16'hFC00);

	wire [31:0] s6_rot_q0_f = s6_h2f0;
	wire [31:0] s6_rot_c_f  = s6_h2f1;
	wire [31:0] s6_acc32    = {s6_qa_hi, s6_qa_lo};

	/* S6 FP ops:
	 * mul0: v*c0 (LIN/GLU/YAC/RES/RES2/SCORE/ROUND), v*b (PV), q0*c or q0*s (ROT)
	 * mul1: acc32*a (PV, or 0 if F0), coef*c0 (NORMAP), q1*s or q1*c (ROT)
	 * add0: x - mu (NORMAP), smax - s (EXP), lstat_f - (F1?mu:0) (LSTAT), M2 - other (CHK)
	 */
	wire [31:0] s6_m0_a = (p_op[6] == OP_ROT) ? s6_rot_q0_f : s6_v;
	wire [31:0] s6_m0_b = (p_op[6] == OP_PV)  ? s6_b :
		(p_op[6] == OP_ROT) ? (p_fl[6][3] ? s6_rot_s_f : s6_rot_c_f) :
		s6_c0;
	wire [31:0] s6_m0_r;
	am_fp_mul #(.LAT(0)) u_s6_m0 (.clk(1'b0), .rst_n(1'b1), .i_valid(1'b1), .i_a(s6_m0_a), .i_b(s6_m0_b), .o_valid(fp_ov_unused[0]), .o_r(s6_m0_r));

	wire [31:0] s6_m1_a = (p_op[6] == OP_NORMAP) ? s6_coef :
		(p_op[6] == OP_ROT) ? s6_rot_q1_f :
		(p_fl[6][0] ? 32'd0 : s6_acc32);
	wire [31:0] s6_m1_b = (p_op[6] == OP_NORMAP) ? s6_c0 :
		(p_op[6] == OP_ROT) ? (p_fl[6][3] ? s6_rot_c_f : s6_rot_s_f) :
		s6_a;
	wire [31:0] s6_m1_r;
	am_fp_mul #(.LAT(0)) u_s6_m1 (.clk(1'b0), .rst_n(1'b1), .i_valid(1'b1), .i_a(s6_m1_a), .i_b(s6_m1_b), .o_valid(fp_ov_unused[1]), .o_r(s6_m1_r));

	wire [31:0] s6_a0_r;
	am_fp_add #(.LAT(0)) u_s6_a0 (.clk(1'b0), .rst_n(1'b1), .i_valid(1'b1), .i_a(s6_a0_a), .i_b(s6_a0_b), .i_sub(1'b0), .o_valid(fp_ov_unused[2]), .o_r(s6_a0_r));

	reg [31:0] s7_m0, s7_m1, s7_a0, s7_acc32;
	reg        s7_exp_ni;

	/* S7 EXP/CHK 2^-t step 1 */
	wire s7_et_nan = (s7_a0[30:23] == 8'hFF) && (s7_a0[22:0] != 23'd0);
	wire s7_et_ge40 = !s7_et_nan && !s7_a0[31] && (s7_a0[30:0] >= 31'h42200000);
	wire [31:0] s7_et_c = (s7_et_nan || s7_et_ge40 || s7_a0[31] || (s7_a0[30:23] == 8'd0)) ? 32'd0 : s7_a0;
	wire [5:0] s7_ek;
	wire [31:0] s7_etk;
	ttb_fsplit #(.IW(6)) u_s7_exp_split (
		.x (s7_et_c),
		.i (s7_ek),
		.g (s7_etk)
	);

	/* S7 add0: m0 + c1 (LIN/YAC/RES/ROUND), m0 + acc32 (RES2), m0 + m (SCORE F0), m0 + m1 (PV/ROT F3=1), m0 - m1 (ROT F3=0) */
	wire [31:0] s7_add0_b = (p_op[7] == OP_RES2) ? s7_acc32 :
		(p_op[7] == OP_SCORE) ? s7_q_f :
		(p_op[7] == OP_PV) ? s7_m1 :
		(p_op[7] == OP_ROT) ? (p_fl[7][3] ? s7_m1 : {!s7_m1[31], s7_m1[30:0]}) :
		s7_c1;
	wire [31:0] s7_add0_r;
	am_fp_add #(.LAT(0)) u_s7_add0 (.clk(1'b0), .rst_n(1'b1), .i_valid(1'b1), .i_a(s7_m0), .i_b(s7_add0_b), .i_sub(1'b0), .o_valid(fp_ov_unused[3]), .o_r(s7_add0_r));

	/* S7 mul0: m0 * A (GLU), a0 * m1 (NORMAP), a0 * a0 (LSTAT u^2) */
	wire [31:0] s7_mul0_a = (p_op[7] == OP_GLU) ? s7_m0 : s7_a0;
	wire [31:0] s7_mul0_b = (p_op[7] == OP_GLU) ? s7_q_f :
		(p_op[7] == OP_LSTAT) ? s7_a0 : s7_m1;
	wire [31:0] s7_mul0_r;
	am_fp_mul #(.LAT(0)) u_s7_mul0 (.clk(1'b0), .rst_n(1'b1), .i_valid(1'b1), .i_a(s7_mul0_a), .i_b(s7_mul0_b), .o_valid(fp_ov_unused[4]), .o_r(s7_mul0_r));

	wire [31:0] s7_val =
		(p_op[7] == OP_GLU || p_op[7] == OP_NORMAP) ? s7_mul0_r :
		(p_op[7] == OP_SCORE && !p_fl[7][0]) ? s7_m0 :
		(p_op[7] == OP_LSTAT) ? s7_a0 :
		s7_add0_r;

	reg [31:0] s8_val, s8_acc32, s8_x_f, s8_lstat_sq, s8_etk;
	reg [5:0]  s8_ek;
	reg        s8_exp_ni, s8_et_nan, s8_et_ge40;

	/* S8 FP ops:
	 * add0: val - c2 (LIN F0=1), val + (F0?0:acc32) (YAC), val + x_f (RES/RES2), val + c1 (NORMAP)
	 * EXP step 2: f = etk * 32
	 * ROUND: rint + clamp
	 */
	wire [31:0] s8_add0_b = (p_op[8] == OP_LIN) ? {!s8_c2[31], s8_c2[30:0]} :
		(p_op[8] == OP_YAC) ? (p_fl[8][0] ? 32'd0 : s8_acc32) :
		(p_op[8] == OP_NORMAP) ? s8_c1 :
		s8_x_f;
	wire [31:0] s8_add0_r;
	am_fp_add #(.LAT(0)) u_s8_add0 (.clk(1'b0), .rst_n(1'b1), .i_valid(1'b1), .i_a(s8_val), .i_b(s8_add0_b), .i_sub(1'b0), .o_valid(fp_ov_unused[5]), .o_r(s8_add0_r));

	/* Exact multiply by 32.0 (s8_etk is in [0, 1)) */
	wire [7:0] s8_ef_exp;
	/* verilator lint_off UNUSEDSIGNAL */
	wire s8_ef_co;
	/* verilator lint_on UNUSEDSIGNAL */
	am_add #(.W(8)) u_s8_ef_exp (.a(s8_etk[30:23]), .b(8'd5), .ci(1'b0), .s(s8_ef_exp), .co(s8_ef_co));
	wire [31:0] s8_ef = (s8_etk[30:23] == 8'd0) ? {s8_etk[31], 31'd0} : {s8_etk[31], s8_ef_exp, s8_etk[22:0]};

	/* ROUND computation */
	wire s8_rnd_nan = (s8_val[30:23] == 8'hFF) && (s8_val[22:0] != 23'd0);
	wire s8_rnd_big = (s8_val[30:23] >= 8'd150);
	wire [24:0] s8_rnd_n;
	am_fp_rint #(.LAT(0)) u_s8_rint (
		.x  (s8_val),
		.rm (p_fl[8][0] ? 3'd4 : 3'd0),
		.n  (s8_rnd_n)
	);
	wire [31:0] s8_rnd_f_raw;
	am_fp_i2f #(.LAT(0)) u_s8_rint_f (
		.s  (s8_val[31]),
		.n  ({7'd0, s8_rnd_n}),
		.rm (3'd0),
		.r  (s8_rnd_f_raw)
	);
	wire [31:0] s8_rnd_f = s8_rnd_big ? s8_val :
		((s8_rnd_n == 25'd0) ? 32'd0 : s8_rnd_f_raw);
	wire [31:0] s8_rnd_hi_cl = fp32_gt(s8_rnd_f, s8_c3) ? s8_c3 : s8_rnd_f;
	wire [31:0] s8_rnd_lo_cl = fp32_gt(s8_c2, s8_rnd_hi_cl) ? s8_c2 : s8_rnd_hi_cl;
	wire [31:0] s8_rnd_sel = s8_rnd_nan ? 32'h7FC00000 : s8_rnd_lo_cl;
	wire [31:0] s8_rnd_res = (!s8_rnd_nan && (s8_rnd_sel[30:23] == 8'd0)) ? 32'd0 : s8_rnd_sel;

	wire [31:0] s8_next_val =
		(p_op[8] == OP_YAC || p_op[8] == OP_RES || p_op[8] == OP_RES2 || p_op[8] == OP_NORMAP) ? s8_add0_r :
		(p_op[8] == OP_ROUND) ? s8_rnd_res :
		s8_val;

	reg [31:0] s9_val, s9_u_ft, s9_lstat_sq, s9_ef;
	reg [5:0]  s9_ek;
	reg        s9_exp_ni, s9_et_nan, s9_et_ge40;

	/* S9: Function table lookup (LIN F0=1) & EXP 2^-t step 3 */
	wire s9_y_nan = (s9_val[30:23] == 8'hFF) && (s9_val[22:0] != 23'd0);
	wire s9_u_nan = s9_y_nan || ((s9_u_ft[30:23] == 8'hFF) && (s9_u_ft[22:0] != 23'd0));
	wire s9_u_zero = (s9_u_ft[30:23] == 8'd0);
	wire s9_u_inf = (s9_u_ft[30:23] == 8'hFF) && (s9_u_ft[22:0] == 23'd0);
	wire [9:0] s9_ft_exp_sum;
	/* verilator lint_off UNUSEDSIGNAL */
	wire s9_ft_exp_co;
	/* verilator lint_on UNUSEDSIGNAL */
	am_add #(.W(10)) u_s9_ft_exp (
		.a  ({2'd0, s9_u_ft[30:23]}),
		.b  ({{2{s9_c3[7]}}, s9_c3[7:0]}),
		.ci (1'b0),
		.s  (s9_ft_exp_sum),
		.co (s9_ft_exp_co)
	);
	wire [31:0] s9_t_ft_raw = (s9_u_zero || s9_u_inf || s9_u_nan) ? s9_u_ft :
		(s9_ft_exp_sum[9] || (s9_ft_exp_sum == 10'd0)) ? {s9_u_ft[31], 31'd0} :
		(s9_ft_exp_sum >= 10'd255) ? {s9_u_ft[31], 8'hFF, 23'd0} :
		{s9_u_ft[31], s9_ft_exp_sum[7:0], s9_u_ft[22:0]};
	wire [31:0] s9_t_ft = s9_u_nan ? 32'd0 :
		(s9_t_ft_raw[31] || (s9_t_ft_raw[30:23] == 8'd0)) ? 32'd0 :
		(s9_t_ft_raw[30:0] >= 31'h44000000) ? 32'h44000000 :
		s9_t_ft_raw;

	wire s9_is_exp = (p_op[9] == OP_EXP || p_op[9] == OP_CHK);
	wire [8:0] s9_ft_i9;
	wire [31:0] s9_ft_g;
	ttb_fsplit #(.IW(9)) u_s9_ft_split (
		.x (s9_t_ft),
		.i (s9_ft_i9),
		.g (s9_ft_g)
	);
	assign s9_ft_i0 = {1'b0, s9_ft_i9};
	/* verilator lint_off UNUSEDSIGNAL */
	wire s9_ft_i1_co;
	/* verilator lint_on UNUSEDSIGNAL */
	am_add #(.W(10)) u_s9_ft_i1 (.a(s9_ft_i0), .b(10'd1), .ci(1'b0), .s(s9_ft_i1), .co(s9_ft_i1_co));

	/* Convert T[i] (17-bit unsigned) and D[i] = T[i+1] - T[i] (18-bit signed) to binary32 * 2^-16 */
	wire [17:0] s9_ft_d_signed;
	/* verilator lint_off UNUSEDSIGNAL */
	wire s9_ft_d_bo;
	/* verilator lint_on UNUSEDSIGNAL */
	am_sub #(.W(18)) u_s9_ft_d (.a({1'b0, s9_ft_t1}), .b({1'b0, s9_ft_t0}), .bi(1'b0), .d(s9_ft_d_signed), .bo(s9_ft_d_bo));
	wire s9_ft_d_sign = s9_ft_d_signed[17];
	wire [17:0] s9_ft_d_neg;
	/* verilator lint_off UNUSEDSIGNAL */
	wire s9_ft_dn_bo;
	/* verilator lint_on UNUSEDSIGNAL */
	am_sub #(.W(18)) u_s9_ft_dn (.a(18'd0), .b(s9_ft_d_signed), .bi(1'b0), .d(s9_ft_d_neg), .bo(s9_ft_dn_bo));
	wire [16:0] s9_ft_d_mag = s9_ft_d_sign ? s9_ft_d_neg[16:0] : s9_ft_d_signed[16:0];

	wire [31:0] s9_ft_tf_raw, s9_ft_df_raw;
	am_fp_i2f #(.LAT(0)) u_s9_ft_tf (.s(1'b0), .n({15'd0, s9_ft_t0}), .rm(3'd0), .r(s9_ft_tf_raw));
	am_fp_i2f #(.LAT(0)) u_s9_ft_df (.s(s9_ft_d_sign), .n({15'd0, s9_ft_d_mag}), .rm(3'd0), .r(s9_ft_df_raw));

	wire [7:0] s9_ft_tf_e, s9_ft_df_e;
	/* verilator lint_off UNUSEDSIGNAL */
	wire s9_ft_tfe_bo, s9_ft_dfe_bo;
	/* verilator lint_on UNUSEDSIGNAL */
	am_sub #(.W(8)) u_s9_tfe (.a(s9_ft_tf_raw[30:23]), .b(8'd16), .bi(1'b0), .d(s9_ft_tf_e), .bo(s9_ft_tfe_bo));
	am_sub #(.W(8)) u_s9_dfe (.a(s9_ft_df_raw[30:23]), .b(8'd16), .bi(1'b0), .d(s9_ft_df_e), .bo(s9_ft_dfe_bo));

	wire [31:0] s9_ft_tf = (s9_ft_t0 == 17'd0) ? 32'd0 : {1'b0, s9_ft_tf_e, s9_ft_tf_raw[22:0]};
	wire [31:0] s9_ft_df = (s9_ft_d_mag == 17'd0) ? 32'd0 : {s9_ft_d_sign, s9_ft_df_e, s9_ft_df_raw[22:0]};

	/* EXP/CHK 2^-t step 3 */
	wire [4:0] s9_ei;
	wire [31:0] s9_eg;
	ttb_fsplit #(.IW(5)) u_s9_exp_split (
		.x (s9_ef),
		.i (s9_ei),
		.g (s9_eg)
	);
	wire [63:0] s9_elut = exp2_lut(s9_ei);

	reg [31:0] s10_val, s10_lstat_sq;
	reg [31:0] s10_t_base, s10_d_slope, s10_g_frac;
	reg        s10_u_nan;
	reg [5:0]  s10_ek;
	reg        s10_exp_ni, s10_et_nan, s10_et_ge40;

	/* S10: D * g (shared between LIN F0=1, EXP, and CHK) */
	wire [31:0] s10_dg;
	am_fp_mul #(.LAT(0)) u_s10_dg (.clk(1'b0), .rst_n(1'b1), .i_valid(1'b1), .i_a(s10_d_slope), .i_b(s10_g_frac), .o_valid(fp_ov_unused[6]), .o_r(s10_dg));

	reg [31:0] s11_val, s11_lstat_sq, s11_t_base, s11_dg;
	reg        s11_u_nan;
	reg [5:0]  s11_ek;
	reg        s11_exp_ni, s11_et_nan, s11_et_ge40;

	/* S11: T + D*g (shared between LIN F0=1, EXP, and CHK) */
	wire [31:0] s11_tab_sum;
	am_fp_add #(.LAT(0)) u_s11_tab (.clk(1'b0), .rst_n(1'b1), .i_valid(1'b1), .i_a(s11_t_base), .i_b(s11_dg), .i_sub(1'b0), .o_valid(fp_ov_unused[7]), .o_r(s11_tab_sum));
	wire [7:0] s11_exp_e;
	/* verilator lint_off UNUSEDSIGNAL */
	wire s11_exp_bo;
	/* verilator lint_on UNUSEDSIGNAL */
	am_sub #(.W(8)) u_s11_exp_e (.a(s11_tab_sum[30:23]), .b({2'd0, s11_ek}), .bi(1'b0), .d(s11_exp_e), .bo(s11_exp_bo));
	wire [31:0] s11_exp_val = s11_exp_ni ? 32'd0 :
		s11_et_nan ? 32'h7FC00000 :
		s11_et_ge40 ? 32'd0 :
		{s11_tab_sum[31], s11_exp_e, s11_tab_sum[22:0]};
	wire [31:0] s11_lin_tab = s11_u_nan ? 32'h7FC00000 : s11_tab_sum;

	reg [31:0] s12_val, s12_lstat_sq, s12_lin_tab;

	/* S12: LIN y * tab(y) or CHK exp * (Sigma or sump), then ttb_f2h16 for FP16 ops */
	wire [31:0] s12_chk_triv_val = (s12_chk_triv == 2'd0) ? 32'd0 :
		(s12_chk_triv == 2'd1) ? 32'h3F800000 : 32'h7FC00000;
	wire [31:0] s12_chk_a = s12_chk_a_is_exp ? s12_val : s12_chk_triv_val;
	wire [31:0] s12_chk_b = s12_chk_a_is_exp ? s12_chk_triv_val : s12_val;
	wire [31:0] s12_lin_prod;
	am_fp_mul #(.LAT(0)) u_s12_lin (.clk(1'b0), .rst_n(1'b1), .i_valid(1'b1), .i_a(s12_val), .i_b(s12_lin_tab), .o_valid(fp_ov_unused[8]), .o_r(s12_lin_prod));
	wire [31:0] s12_triv_prod = fp32_mul_triv(s12_chk_triv_x, s12_chk_triv);
	wire [31:0] s12_sig_a = s12_chk_a_is_exp ? s12_lin_prod : s12_triv_prod;
	wire [31:0] s12_sump_b = s12_chk_a_is_exp ? s12_triv_prod : s12_lin_prod;
	wire [31:0] s12_f32_final = (p_op[12] == OP_LIN && p_fl[12][0]) ? s12_lin_prod : s12_val;

	wire [15:0] s12_h16_core;
	wire s12_sat_core, s12_nan_core;
	ttb_f2h16 u_s12_f2h (
		.f           (s12_f32_final),
		.pass_neginf (1'b0),
		.h           (s12_h16_core),
		.sat         (s12_sat_core),
		.nan         (s12_nan_core)
	);
	wire s12_is_score_masked = (p_op[12] == OP_SCORE) && s12_smask;
	wire [15:0] s12_h16 = s12_is_score_masked ? 16'hFC00 : s12_h16_core;
	wire s12_sat = s12_is_score_masked ? 1'b0 : s12_sat_core;
	wire s12_nan = s12_is_score_masked ? 1'b0 : s12_nan_core;

	reg [31:0] s13_f32, s13_lstat_sq;
	reg [15:0] s13_h16;
	reg        s13_sat, s13_nan;

	/* S13: RES/RES2 (F0=1) stat u = h2f(h16) - (F1?mu:0); EXP p_f32 = h2f(h16); CHK Sigma*a + sump*b */
	wire [31:0] s13_h2f;
	am_fp_h2f #(.DENORM(1), .LAT(0)) u_s13_h2f (.h(s13_h16), .f(s13_h2f));
	wire [31:0] s13_mu_sub = p_fl[13][1] ? p_mu[13] : 32'd0;
	wire [31:0] s13_add_a = (p_op[13] == OP_CHK) ? s13_sig_a : s13_h2f;
	wire [31:0] s13_add_b = (p_op[13] == OP_CHK) ? s13_sump_b : {!s13_mu_sub[31], s13_mu_sub[30:0]};
	wire [31:0] s13_stat_u;
	am_fp_add #(.LAT(0)) u_s13_stat_u (.clk(1'b0), .rst_n(1'b1), .i_valid(1'b1), .i_a(s13_add_a), .i_b(s13_add_b), .i_sub(1'b0), .o_valid(fp_ov_unused[9]), .o_r(s13_stat_u));
	wire [31:0] s13_chk_Sigma_new = p_fl[13][0] ? s13_sump : s13_stat_u;

	reg [31:0] s14_f32, s14_stat_u, s14_lstat_sq, s14_exp_p;
	reg [15:0] s14_h16;
	reg        s14_sat, s14_nan;

	/* S14: RES/RES2 (F0=1) u^2 */
	wire [31:0] s14_stat_sq_calc;
	am_fp_mul #(.LAT(0)) u_s14_sq (.clk(1'b0), .rst_n(1'b1), .i_valid(1'b1), .i_a(s14_stat_u), .i_b(s14_stat_u), .o_valid(fp_ov_unused[10]), .o_r(s14_stat_sq_calc));
	wire [31:0] s14_final_u = (p_op[14] == OP_LSTAT) ? s14_f32 : s14_stat_u;
	wire [31:0] s14_final_sq = (p_op[14] == OP_LSTAT) ? s14_lstat_sq : s14_stat_sq_calc;

	/* =====================================================================
	 * Variable padding stages (PAD_LD = SA_LD - MIN_LD = SA_LD - 15)
	 * Stage D_OUT is at cycle u + SA_LD - 1 (latches w1/e1/st -> cycle u + SA_LD)
	 * ===================================================================== */
	wire        d_v;
	wire [3:0]  d_op, d_fl;
	wire [GW-1:0] d_grp;
	wire [RW-1:0] d_row;
	wire        d_no_tok, d_w_v;
	wire [1:0]  d_w_m, d_w_s;
	wire [SA_MEM_AW-1:0] d_w_a;
	wire        d_ev, d_eclr;
	wire [EW-1:0] d_en;
	wire [31:0] d_f32, d_stat_u, d_stat_sq, d_exp_p;
	wire [15:0] d_h16;
	wire        d_sat, d_nan;
	wire [31:0] d_chk_M, d_chk_S, d_chk_a, d_chk_b;

	generate
		if (PAD_LD == 0) begin : g_pad0
			assign d_v       = p_v[14];
			assign d_op      = p_op[14];
			assign d_fl      = p_fl[14];
			assign d_grp     = p_grp[14];
			assign d_row     = p_row[14];
			assign d_no_tok  = p_no_tok[14];
			assign d_w_v     = p_w_v[14];
			assign d_w_m     = p_w_m[14];
			assign d_w_s     = p_w_s[14];
			assign d_w_a     = p_w_a[14];
			assign d_ev      = p_ev[14];
			assign d_en      = p_en[14];
			assign d_eclr    = p_eclr[14];
			assign d_f32     = s14_f32;
			assign d_stat_u  = s14_final_u;
			assign d_stat_sq = s14_final_sq;
			assign d_exp_p   = s14_exp_p;
			assign d_h16     = s14_h16;
			assign d_sat     = s14_sat;
			assign d_nan     = s14_nan;
			assign d_chk_M   = s14_chk_M;
			assign d_chk_S   = s14_chk_S;
			assign d_chk_a   = s14_chk_a;
			assign d_chk_b   = s14_chk_b;
		end else begin : g_padn
			reg        pd_v       [0:PAD_LD-1];
			reg [3:0]  pd_op      [0:PAD_LD-1];
			reg [3:0]  pd_fl      [0:PAD_LD-1];
			reg [GW-1:0] pd_grp   [0:PAD_LD-1];
			reg [RW-1:0] pd_row   [0:PAD_LD-1];
			reg        pd_no_tok  [0:PAD_LD-1];
			reg        pd_w_v     [0:PAD_LD-1];
			reg [1:0]  pd_w_m     [0:PAD_LD-1];
			reg [1:0]  pd_w_s     [0:PAD_LD-1];
			reg [SA_MEM_AW-1:0] pd_w_a [0:PAD_LD-1];
			reg        pd_ev      [0:PAD_LD-1];
			reg [EW-1:0] pd_en    [0:PAD_LD-1];
			reg        pd_eclr    [0:PAD_LD-1];
			reg [31:0] pd_f32     [0:PAD_LD-1];
			reg [31:0] pd_stat_u  [0:PAD_LD-1];
			reg [31:0] pd_stat_sq [0:PAD_LD-1];
			reg [31:0] pd_exp_p   [0:PAD_LD-1];
			reg [15:0] pd_h16     [0:PAD_LD-1];
			reg        pd_sat     [0:PAD_LD-1];
			reg        pd_nan     [0:PAD_LD-1];
			reg [31:0] pd_chk_M   [0:PAD_LD-1];
			reg [31:0] pd_chk_S   [0:PAD_LD-1];
			reg [31:0] pd_chk_a   [0:PAD_LD-1];
			reg [31:0] pd_chk_b   [0:PAD_LD-1];

			integer pi;
			always @(posedge clk_a or negedge rst_n) begin
				if (!rst_n) begin
					for (pi = 0; pi < PAD_LD; pi = pi + 1)
						pd_v[pi] <= 1'b0;
				end else if (adv) begin
					if (kill) begin
						for (pi = 0; pi < PAD_LD; pi = pi + 1)
							pd_v[pi] <= 1'b0;
					end else begin
						pd_v[0] <= p_v[14];
						for (pi = 1; pi < PAD_LD; pi = pi + 1)
							pd_v[pi] <= pd_v[pi-1];
					end
				end
			end

			always @(posedge clk_a) begin
				if (adv) begin
					pd_op[0]      <= p_op[14];
					pd_fl[0]      <= p_fl[14];
					pd_grp[0]     <= p_grp[14];
					pd_row[0]     <= p_row[14];
					pd_no_tok[0]  <= p_no_tok[14];
					pd_w_v[0]     <= p_w_v[14];
					pd_w_m[0]     <= p_w_m[14];
					pd_w_s[0]     <= p_w_s[14];
					pd_w_a[0]     <= p_w_a[14];
					pd_ev[0]      <= p_ev[14];
					pd_en[0]      <= p_en[14];
					pd_eclr[0]    <= p_eclr[14];
					pd_f32[0]     <= s14_f32;
					pd_stat_u[0]  <= s14_final_u;
					pd_stat_sq[0] <= s14_final_sq;
					pd_exp_p[0]   <= s14_exp_p;
					pd_h16[0]     <= s14_h16;
					pd_sat[0]     <= s14_sat;
					pd_nan[0]     <= s14_nan;
					pd_chk_M[0]   <= s14_chk_M;
					pd_chk_S[0]   <= s14_chk_S;
					pd_chk_a[0]   <= s14_chk_a;
					pd_chk_b[0]   <= s14_chk_b;
					for (pi = 1; pi < PAD_LD; pi = pi + 1) begin
						pd_op[pi]      <= pd_op[pi-1];
						pd_fl[pi]      <= pd_fl[pi-1];
						pd_grp[pi]     <= pd_grp[pi-1];
						pd_row[pi]     <= pd_row[pi-1];
						pd_no_tok[pi]  <= pd_no_tok[pi-1];
						pd_w_v[pi]     <= pd_w_v[pi-1];
						pd_w_m[pi]     <= pd_w_m[pi-1];
						pd_w_s[pi]     <= pd_w_s[pi-1];
						pd_w_a[pi]     <= pd_w_a[pi-1];
						pd_ev[pi]      <= pd_ev[pi-1];
						pd_en[pi]      <= pd_en[pi-1];
						pd_eclr[pi]    <= pd_eclr[pi-1];
						pd_f32[pi]     <= pd_f32[pi-1];
						pd_stat_u[pi]  <= pd_stat_u[pi-1];
						pd_stat_sq[pi] <= pd_stat_sq[pi-1];
						pd_exp_p[pi]   <= pd_exp_p[pi-1];
						pd_h16[pi]     <= pd_h16[pi-1];
						pd_sat[pi]     <= pd_sat[pi-1];
						pd_nan[pi]     <= pd_nan[pi-1];
						pd_chk_M[pi]   <= pd_chk_M[pi-1];
						pd_chk_S[pi]   <= pd_chk_S[pi-1];
						pd_chk_a[pi]   <= pd_chk_a[pi-1];
						pd_chk_b[pi]   <= pd_chk_b[pi-1];
					end
				end
			end

			assign d_v       = pd_v[PAD_LD-1];
			assign d_op      = pd_op[PAD_LD-1];
			assign d_fl      = pd_fl[PAD_LD-1];
			assign d_grp     = pd_grp[PAD_LD-1];
			assign d_row     = pd_row[PAD_LD-1];
			assign d_no_tok  = pd_no_tok[PAD_LD-1];
			assign d_w_v     = pd_w_v[PAD_LD-1];
			assign d_w_m     = pd_w_m[PAD_LD-1];
			assign d_w_s     = pd_w_s[PAD_LD-1];
			assign d_w_a     = pd_w_a[PAD_LD-1];
			assign d_ev      = pd_ev[PAD_LD-1];
			assign d_en      = pd_en[PAD_LD-1];
			assign d_eclr    = pd_eclr[PAD_LD-1];
			assign d_f32     = pd_f32[PAD_LD-1];
			assign d_stat_u  = pd_stat_u[PAD_LD-1];
			assign d_stat_sq = pd_stat_sq[PAD_LD-1];
			assign d_exp_p   = pd_exp_p[PAD_LD-1];
			assign d_h16     = pd_h16[PAD_LD-1];
			assign d_sat     = pd_sat[PAD_LD-1];
			assign d_nan     = pd_nan[PAD_LD-1];
			assign d_chk_M   = pd_chk_M[PAD_LD-1];
			assign d_chk_S   = pd_chk_S[PAD_LD-1];
			assign d_chk_a   = pd_chk_a[PAD_LD-1];
			assign d_chk_b   = pd_chk_b[PAD_LD-1];
		end
	endgenerate

	/* =====================================================================
	 * WB stage (at cycle u + SA_LD): holds frame for register writeback & w2/e2
	 * ===================================================================== */
	reg        wb_v;
	reg [3:0]  wb_op;
	reg [2:0]  wb_fl;
	reg [GW-1:0] wb_grp_r;
	reg [RW-1:0] wb_row_r;
	reg        wb_no_tok, wb_w_v;
	reg [1:0]  wb_w_m, wb_w_s;
	reg [SA_MEM_AW-1:0] wb_w_a;
	reg        wb_ev, wb_eclr;
	reg [EW-1:0] wb_en;
	reg [15:0] wb_f32_hi;
	reg [31:0] wb_stat_u, wb_stat_sq, wb_exp_p;
	reg [15:0] wb_h16;
	reg        wb_sat, wb_nan;
	reg [31:0] wb_chk_M_r, wb_chk_S_r, wb_chk_a_r, wb_chk_b_r;

	assign wb_grp = wb_grp_r;
	assign wb_row = wb_row_r;

	/* Accumulators for SA, SB, smax, sump (evaluated at cycle u + SA_LD) */
	wire [31:0] sa_base = wb_fl[2] ? 32'd0 : rwb_sa;
	wire [31:0] sb_base = wb_fl[2] ? 32'd0 : rwb_sb;
	wire [31:0] sump_base = wb_fl[2] ? 32'd0 : rwb_sump;
	wire [15:0] smax_base = wb_fl[2] ? 16'hFC00 : rwb_smax;

	wire [31:0] wb_sa_a = (wb_op == OP_EXP) ? sump_base : sa_base;
	wire [31:0] wb_sa_b = (wb_op == OP_EXP) ? wb_exp_p : wb_stat_u;
	am_fp_add #(.LAT(0)) u_wb_sa (.clk(1'b0), .rst_n(1'b1), .i_valid(1'b1), .i_a(wb_sa_a), .i_b(wb_sa_b), .i_sub(1'b0), .o_valid(fp_ov_unused[11]), .o_r(wb_sa_d));
	am_fp_add #(.LAT(0)) u_wb_sb (.clk(1'b0), .rst_n(1'b1), .i_valid(1'b1), .i_a(sb_base), .i_b(wb_stat_sq), .i_sub(1'b0), .o_valid(fp_ov_unused[12]), .o_r(wb_sb_d));
	assign wb_sump_d = wb_sa_d;
	assign wb_smax_d = fp16_gt(wb_h16, smax_base) ? wb_h16 : smax_base;

	wire wb_en_tok = adv && !kill && wb_v && !wb_no_tok;
	wire wb_is_stat = ((wb_op == OP_RES || wb_op == OP_RES2) && wb_fl[0]) || (wb_op == OP_LSTAT);
	assign wb_sa_we   = wb_en_tok && wb_is_stat;
	assign wb_sb_we   = wb_en_tok && wb_is_stat;
	assign wb_smax_we = wb_en_tok && (wb_op == OP_SCORE);
	assign wb_sump_we = wb_en_tok && (wb_op == OP_EXP);

	wire wb_chk_nl = wb_en_tok && (wb_op == OP_CHK) && !wb_fl[1];
	wire wb_div_chk = adv && !kill && div_wb_v && div_wb_mode;
	wire wb_div_nstat = adv && !kill && div_wb_v && !div_wb_mode;

	assign wb_chk_we    = wb_chk_nl || wb_div_chk;
	assign wb_chk_grp   = wb_div_chk ? div_wb_grp : wb_grp_r;
	assign wb_chk_row   = wb_div_chk ? div_wb_row : wb_row_r;
	assign wb_M_d       = wb_div_chk ? div_wb_M : wb_chk_M_r;
	assign wb_Sigma_d   = wb_div_chk ? div_wb_Sigma : wb_chk_S_r;
	assign wb_a_d       = wb_div_chk ? div_wb_r0 : wb_chk_a_r;
	assign wb_b_d       = wb_div_chk ? div_wb_r1 : wb_chk_b_r;

	assign wb_nstat_we  = wb_div_nstat;
	assign wb_nstat_grp = div_wb_grp;
	assign wb_nstat_row = div_wb_row;
	assign wb_mu_d      = div_wb_r0;
	assign wb_coef_d    = div_wb_r1;

	/* Next-cycle output combinational logic (for w1/e1 from d_* and w2/e2 from wb_*) */
	wire d_is_fp16_w1 = (d_op == OP_LIN) || (d_op == OP_GLU) || (d_op == OP_RES) ||
		(d_op == OP_RES2) || (d_op == OP_NORMAP) || (d_op == OP_SCORE) ||
		(d_op == OP_EXP) || ((d_op == OP_PV) && d_fl[1]) || (d_op == OP_ROUND);
	wire d_is_fp32_w1 = (d_op == OP_YAC) || ((d_op == OP_PV) && !d_fl[1]);

	wire w1_v_nxt = d_v && (d_is_fp16_w1 || d_is_fp32_w1) && d_w_v && !d_no_tok;
	wire [15:0] w1_d_nxt = d_is_fp32_w1 ? d_f32[15:0] : d_h16;
	wire e1_v_nxt = d_v && d_is_fp16_w1 && d_ev && (!d_no_tok || d_eclr);
	wire e1_max_nxt = !d_no_tok;
	wire st_sat_w1 = d_v && d_is_fp16_w1 && !d_no_tok && d_sat;
	wire st_nan_w1 = d_v && d_is_fp16_w1 && !d_no_tok && d_nan;

	wire wb_is_fp32 = (wb_op == OP_YAC) || ((wb_op == OP_PV) && !wb_fl[1]);
	wire wb_is_rot = (wb_op == OP_ROT);
	wire [SA_MEM_AW-1:0] wb_w_a_p1;
	/* verilator lint_off UNUSEDSIGNAL */
	wire wb_w_a_co;
	/* verilator lint_on UNUSEDSIGNAL */
	am_add #(.W(SA_MEM_AW)) u_wb_wa_p1 (
		.a  (wb_w_a),
		.b  ({{(SA_MEM_AW-1){1'b0}}, 1'b1}),
		.ci (1'b0),
		.s  (wb_w_a_p1),
		.co (wb_w_a_co)
	);
	wire w2_v_nxt = wb_v && (wb_is_fp32 || wb_is_rot) && wb_w_v && !wb_no_tok;
	wire [SA_MEM_AW-1:0] w2_a_nxt = wb_is_fp32 ? wb_w_a_p1 : wb_w_a;
	wire [15:0] w2_d_nxt = wb_is_fp32 ? wb_f32_hi : wb_h16;
	wire e2_v_nxt = wb_v && wb_is_rot && wb_ev && (!wb_no_tok || wb_eclr);
	wire e2_max_nxt = !wb_no_tok;
	wire st_sat_w2 = wb_v && wb_is_rot && !wb_no_tok && wb_sat;
	wire st_nan_w2 = wb_v && wb_is_rot && !wb_no_tok && wb_nan;

	wire div_finish_now = div_pend && (div_cnt == 8'd1);
	wire div_z_eff = div_done ? div_z : div_hold_z;
	wire [31:0] div_r0_eff = div_done ? div_r0 : div_hold_r0;
	wire [31:0] div_r1_eff = div_done ? div_r1 : div_hold_r1;
	wire st_z_nxt = div_finish_now && div_pend_mode && !div_pend_no_tok && div_z_eff;

	/* =====================================================================
	 * Sequential updates: Control (with async rst_n)
	 * ===================================================================== */
	integer si;
	always @(posedge clk_a or negedge rst_n) begin
		if (!rst_n) begin
			clr_active <= 1'b0;
			clr_idx    <= 10'd0;
			rot_wait   <= 1'b0;
			lstat_rem  <= {RW{1'b0}};
			div_cnt    <= 8'd0;
			div_pend   <= 1'b0;
			div_wb_v   <= 1'b0;
			for (si = 1; si <= 14; si = si + 1)
				p_v[si] <= 1'b0;
			wb_v  <= 1'b0;
			r2_v  <= 1'b0;
			w1_v  <= 1'b0;
			w2_v  <= 1'b0;
			e1_v  <= 1'b0;
			e2_v  <= 1'b0;
			st    <= 3'd0;
		end else if (adv) begin
			/* clr_all sweep */
			if (clr_all) begin
				clr_active <= 1'b1;
				clr_idx    <= 10'd0;
			end else if (clr_active) begin
				if (clr_idx == CLR_N_M1)
					clr_active <= 1'b0;
				else
					clr_idx <= clr_idx_next;
			end

			/* div_cnt: NOT cleared by kill! */
			if (!kill && f_v && ((op == OP_NSTAT) || ((op == OP_CHK) && fl[1])))
				div_cnt <= LDIV_M1;
			else if (div_cnt != 8'd0)
				div_cnt <= div_cnt_dec;

			if (kill) begin
				rot_wait  <= 1'b0;
				lstat_rem <= {RW{1'b0}};
				div_pend  <= 1'b0;
				div_wb_v  <= 1'b0;
				for (si = 1; si <= 14; si = si + 1)
					p_v[si] <= 1'b0;
				wb_v  <= 1'b0;
				r2_v  <= 1'b0;
				w1_v  <= 1'b0;
				w2_v  <= 1'b0;
				e1_v  <= 1'b0;
				e2_v  <= 1'b0;
				st    <= 3'd0;
			end else begin
				/* ROT 1st frame wait */
				rot_wait <= f_v && (op == OP_ROT) && !fl[3];

				/* LSTAT virtual frame counter */
				if (f_lstat_start)
					lstat_rem <= LSTAT_INIT_REM;
				else if (lstat_rem != {RW{1'b0}})
					lstat_rem <= lstat_rem_dec;

				/* Div pending & wb valid */
				if (f_v && ((op == OP_NSTAT) || ((op == OP_CHK) && fl[1])))
					div_pend <= 1'b1;
				else if (div_finish_now)
					div_pend <= 1'b0;

				div_wb_v <= div_finish_now && !div_pend_no_tok;

				/* Pipeline valids */
				p_v[1] <= s0_v;
				/* S1 -> S2: discard unpaired ROT 1st frame */
				if (p_v[1] && (p_op[1] == OP_ROT) && !p_fl[1][3] &&
				    !(f_v && (op == OP_ROT) && fl[3]))
					p_v[2] <= 1'b0;
				else
					p_v[2] <= p_v[1];

				for (si = 3; si <= 14; si = si + 1)
					p_v[si] <= p_v[si-1];

				wb_v <= d_v;

				/* Output valids & status */
				r2_v <= s0_r2_req;
				w1_v <= w1_v_nxt;
				w2_v <= w2_v_nxt;
				e1_v <= e1_v_nxt;
				e2_v <= e2_v_nxt;
				st   <= {st_z_nxt, st_nan_w1 || st_nan_w2, st_sat_w1 || st_sat_w2};
			end
		end
	end

	/* Capture ttb_divsqrt result on clk_a regardless of adv! */
	always @(posedge clk_a) begin
		if (div_done) begin
			div_hold_r0 <= div_r0;
			div_hold_r1 <= div_r1;
			div_hold_z  <= div_z;
		end
	end

	/* =====================================================================
	 * Sequential updates: Datapath (no reset, adv-gated)
	 * ===================================================================== */
	always @(posedge clk_a) begin
		if (adv) begin
			/* ROT & LSTAT latched metadata */
			if (f_v && (op == OP_ROT) && !fl[3]) begin
				rot_idx <= idx;
				rot_grp <= grp;
			end
			if (f_lstat_start) begin
				lstat_row  <= {{(RW-1){1'b0}}, 1'b1};
				lstat_grp  <= grp;
				lstat_fl   <= fl;
				lstat_word <= word;
			end else if (lstat_rem != {RW{1'b0}}) begin
				lstat_row  <= lstat_row_inc;
			end

			/* Div pending metadata */
			if (f_v && ((op == OP_NSTAT) || ((op == OP_CHK) && fl[1]))) begin
				div_pend_mode   <= (op == OP_CHK);
				div_pend_no_tok <= s0_no_tok;
				div_pend_grp    <= s0_grp;
				div_pend_row    <= s0_row;
			end
			if (s14_is_chk_div) begin
				div_pend_M     <= s14_chk_M;
				div_pend_Sigma <= s14_chk_S;
			end
			if (div_finish_now) begin
				div_wb_mode  <= div_pend_mode;
				div_wb_grp   <= div_pend_grp;
				div_wb_row   <= div_pend_row;
				div_wb_r0    <= div_r0_eff;
				div_wb_r1    <= div_r1_eff;
				div_wb_M     <= div_pend_M;
				div_wb_Sigma <= div_pend_Sigma;
			end

			/* S0 -> S1 */
			p_op[1]     <= s0_op;
			p_fl[1]     <= s0_fl;
			p_grp[1]    <= s0_grp;
			p_row[1]    <= s0_row;
			p_no_tok[1] <= s0_no_tok;
			p_w_v[1]    <= w_v;
			p_w_m[1]    <= w_m;
			p_w_s[1]    <= w_s;
			p_w_a[1]    <= w_a;
			p_ev[1]     <= ev;
			p_en[1]     <= en;
			p_eclr[1]   <= eclr;
			s1_ra_m     <= ra_m;
			s1_ra_s     <= ra_s;
			s1_rb_m     <= rb_m;
			s1_rb_s     <= rb_s;
			s1_c0       <= s0_c0_val;
			s1_c1       <= s0_c1_val;
			s1_c2       <= s0_c2_val;
			s1_c3       <= s0_c3_val;
			p_mu[1]     <= s0_mu;
			s1_coef     <= s0_coef;
			s1_sa       <= s0_sa;
			s1_sb       <= s0_sb;
			s1_d        <= s0_c0_val;
			s1_eps      <= s0_c1_val;
			s1_smax     <= s0_smax;
			s1_sump     <= s0_sump;
			s1_M        <= s0_M;
			s1_Sigma    <= s0_Sigma;
			s1_a        <= s0_a;
			s1_b        <= s0_b;
			s1_smask    <= s0_score_mask_key;
			s1_lstat_h  <= s0_lstat_h16;

			/* S1 -> S2 (ROT 1st frame adopts 2nd frame's no_tok!) */
			p_op[2]     <= p_op[1];
			p_fl[2]     <= p_fl[1];
			p_grp[2]    <= p_grp[1];
			p_row[2]    <= p_row[1];
			p_no_tok[2] <= (p_op[1] == OP_ROT && !p_fl[1][3]) ? s0_no_tok : p_no_tok[1];
			p_w_v[2]    <= p_w_v[1];
			p_w_m[2]    <= p_w_m[1];
			p_w_s[2]    <= p_w_s[1];
			p_w_a[2]    <= p_w_a[1];
			p_ev[2]     <= p_ev[1];
			p_en[2]     <= p_en[1];
			p_eclr[2]   <= p_eclr[1];
			s2_ra_m     <= s1_ra_m;
			s2_ra_s     <= s1_ra_s;
			s2_qa_lo    <= q_ra1;
			s2_qb       <= q_rb1;
			s2_c0 <= s1_c0; s2_c1 <= s1_c1; s2_c2 <= s1_c2; s2_c3 <= s1_c3;
			p_mu[2] <= p_mu[1]; s2_coef <= s1_coef;
			s2_sa <= s1_sa; s2_sb <= s1_sb; s2_d <= s1_d; s2_eps <= s1_eps;
			s2_smax <= s1_smax; s2_sump <= s1_sump; s2_M <= s1_M; s2_Sigma <= s1_Sigma;
			s2_a <= s1_a; s2_b <= s1_b; s2_smask <= s1_smask; s2_lstat_h <= s1_lstat_h;

			/* S2 -> S3 */
			p_op[3] <= p_op[2]; p_fl[3] <= p_fl[2]; p_grp[3] <= p_grp[2];
			p_row[3] <= p_row[2]; p_no_tok[3] <= p_no_tok[2];
			p_w_v[3] <= p_w_v[2]; p_w_m[3] <= p_w_m[2]; p_w_s[3] <= p_w_s[2]; p_w_a[3] <= p_w_a[2];
			p_ev[3] <= p_ev[2]; p_en[3] <= p_en[2]; p_eclr[3] <= p_eclr[2];
			s3_qa_lo <= s2_qa_lo; s3_qa_hi <= q_ra2; s3_qb <= s2_qb;
			s3_c0 <= s2_c0; s3_c1 <= s2_c1; s3_c2 <= s2_c2; s3_c3 <= s2_c3;
			p_mu[3] <= p_mu[2]; s3_coef <= s2_coef;
			s3_sa <= s2_sa; s3_sb <= s2_sb; s3_d <= s2_d; s3_eps <= s2_eps;
			s3_smax <= s2_smax; s3_sump <= s2_sump; s3_M <= s2_M; s3_Sigma <= s2_Sigma;
			s3_a <= s2_a; s3_b <= s2_b; s3_smask <= s2_smask; s3_lstat_h <= s2_lstat_h;

			/* S3 -> S4 (ROT pairing happens here: S3 has 1st frame, S2 has 2nd frame!) */
			p_op[4] <= p_op[3]; p_fl[4] <= p_fl[3]; p_grp[4] <= p_grp[3];
			p_row[4] <= p_row[3]; p_no_tok[4] <= p_no_tok[3];
			p_w_v[4] <= p_w_v[3]; p_w_m[4] <= p_w_m[3]; p_w_s[4] <= p_w_s[3]; p_w_a[4] <= p_w_a[3];
			p_ev[4] <= p_ev[3]; p_en[4] <= p_en[3]; p_eclr[4] <= p_eclr[3];
			s4_qa_lo <= s3_qa_lo; s4_qa_hi <= s3_qa_hi; s4_qb <= s3_qb;
			if (p_op[3] == OP_ROT && !p_fl[3][3]) begin
				s4_rot_q0 <= s3_qa_lo;
				s4_rot_c  <= s3_qb;
				s4_rot_q1 <= s2_qa_lo;
				s4_rot_s  <= s2_qb;
			end
			/* Note: when 2nd ROT frame moves S3->S4, s4_rot_* ALREADY holds (q0,c,q1,s) from 1 cycle ago! */
			s4_c0 <= s3_c0; s4_c1 <= s3_c1; s4_c2 <= s3_c2; s4_c3 <= s3_c3;
			p_mu[4] <= p_mu[3]; s4_coef <= s3_coef;
			s4_sa <= s3_sa; s4_sb <= s3_sb; s4_d <= s3_d; s4_eps <= s3_eps;
			s4_smax <= s3_smax; s4_sump <= s3_sump; s4_M <= s3_M; s4_Sigma <= s3_Sigma;
			s4_a <= s3_a; s4_b <= s3_b; s4_smask <= s3_smask; s4_lstat_h <= s3_lstat_h;

			/* S4 -> S5 */
			p_op[5] <= p_op[4]; p_fl[5] <= p_fl[4]; p_grp[5] <= p_grp[4];
			p_row[5] <= p_row[4]; p_no_tok[5] <= p_no_tok[4];
			p_w_v[5] <= p_w_v[4]; p_w_m[5] <= p_w_m[4]; p_w_s[5] <= p_w_s[4]; p_w_a[5] <= p_w_a[4];
			p_ev[5] <= p_ev[4]; p_en[5] <= p_en[4]; p_eclr[5] <= p_eclr[4];
			s5_qa_lo <= s4_qa_lo; s5_qa_hi <= s4_qa_hi; s5_qb <= s4_qb;
			s5_rot_q0 <= s4_rot_q0; s5_rot_c <= s4_rot_c; s5_rot_q1 <= s4_rot_q1; s5_rot_s <= s4_rot_s;
			s5_c0 <= s4_c0; s5_c1 <= s4_c1; s5_c2 <= s4_c2; s5_c3 <= s4_c3;
			p_mu[5] <= p_mu[4]; s5_coef <= s4_coef;
			s5_sa <= s4_sa; s5_sb <= s4_sb; s5_d <= s4_d; s5_eps <= s4_eps;
			s5_smax <= s4_smax; s5_sump <= s4_sump; s5_M <= s4_M; s5_Sigma <= s4_Sigma;
			s5_a <= s4_a; s5_b <= s4_b; s5_smask <= s4_smask; s5_lstat_h <= s4_lstat_h;

			/* S5 -> S6 */
			p_op[6] <= p_op[5]; p_fl[6] <= p_fl[5]; p_grp[6] <= p_grp[5];
			p_row[6] <= p_row[5]; p_no_tok[6] <= p_no_tok[5];
			p_w_v[6] <= p_w_v[5]; p_w_m[6] <= p_w_m[5]; p_w_s[6] <= p_w_s[5]; p_w_a[6] <= p_w_a[5];
			p_ev[6] <= p_ev[5]; p_en[6] <= p_en[5]; p_eclr[6] <= p_eclr[5];
			s6_qa_lo <= s5_qa_lo; s6_qa_hi <= s5_qa_hi;
			s6_h2f0 <= s5_h2f0; s6_h2f1 <= s5_h2f1;
			s6_rot_q1_f <= s5_rot_q1_f; s6_rot_s_f <= s5_rot_s_f;
			s6_a0_a <= s5_a0_a;
			s6_a0_b <= {!s5_a0_b_raw[31], s5_a0_b_raw[30:0]};
			s6_exp_ni <= s5_exp_neginf;
			s6_M2 <= s5_chk_M2; s6_chk_a_is_exp <= s5_chk_a_is_exp; s6_chk_triv <= s5_chk_triv;
			s6_c0 <= s5_c0; s6_c1 <= s5_c1; s6_c2 <= s5_c2; s6_c3 <= s5_c3;
			p_mu[6] <= p_mu[5]; s6_coef <= s5_coef;
			s6_sa <= s5_sa; s6_sb <= s5_sb; s6_d <= s5_d; s6_eps <= s5_eps;
			s6_sump <= s5_sump; s6_Sigma <= s5_Sigma;
			s6_a <= s5_a; s6_b <= s5_b; s6_smask <= s5_score_mask;

			/* S6 -> S7 */
			p_op[7] <= p_op[6]; p_fl[7] <= p_fl[6]; p_grp[7] <= p_grp[6];
			p_row[7] <= p_row[6]; p_no_tok[7] <= p_no_tok[6];
			p_w_v[7] <= p_w_v[6]; p_w_m[7] <= p_w_m[6]; p_w_s[7] <= p_w_s[6]; p_w_a[7] <= p_w_a[6];
			p_ev[7] <= p_ev[6]; p_en[7] <= p_en[6]; p_eclr[7] <= p_eclr[6];
			s7_q_f <= (p_op[6] == OP_SCORE || p_op[6] == OP_RES2) ? s6_h2f1 : s6_h2f0;
			s7_c1 <= s6_c1; s7_c2 <= s6_c2; s7_c3 <= s6_c3;
			p_mu[7] <= p_mu[6];
			s7_sa <= s6_sa; s7_sb <= s6_sb; s7_d <= s6_d; s7_eps <= s6_eps;
			s7_sump <= s6_sump; s7_Sigma <= s6_Sigma;
			s7_smask <= s6_smask;
			s7_m0 <= s6_m0_r; s7_m1 <= s6_m1_r; s7_a0 <= s6_a0_r; s7_acc32 <= s6_acc32;
			s7_exp_ni <= s6_exp_ni;
			s7_M2 <= s6_M2; s7_chk_a_is_exp <= s6_chk_a_is_exp; s7_chk_triv <= s6_chk_triv;

			/* S7 -> S8 */
			p_op[8] <= p_op[7]; p_fl[8] <= p_fl[7]; p_grp[8] <= p_grp[7];
			p_row[8] <= p_row[7]; p_no_tok[8] <= p_no_tok[7];
			p_w_v[8] <= p_w_v[7]; p_w_m[8] <= p_w_m[7]; p_w_s[8] <= p_w_s[7]; p_w_a[8] <= p_w_a[7];
			p_ev[8] <= p_ev[7]; p_en[8] <= p_en[7]; p_eclr[8] <= p_eclr[7];
			s8_c1 <= s7_c1; s8_c2 <= s7_c2; s8_c3 <= s7_c3;
			p_mu[8] <= p_mu[7];
			s8_sa <= s7_sa; s8_sb <= s7_sb; s8_d <= s7_d; s8_eps <= s7_eps;
			s8_sump <= s7_sump; s8_Sigma <= s7_Sigma; s8_smask <= s7_smask;
			s8_val <= s7_val; s8_acc32 <= s7_acc32;
			s8_x_f <= s7_q_f;
			s8_lstat_sq <= s7_mul0_r;
			s8_etk <= s7_etk; s8_ek <= s7_ek;
			s8_exp_ni <= s7_exp_ni; s8_et_nan <= s7_et_nan; s8_et_ge40 <= s7_et_ge40;
			s8_M2 <= s7_M2; s8_chk_a_is_exp <= s7_chk_a_is_exp; s8_chk_triv <= s7_chk_triv;

			/* S8 -> S9 */
			p_op[9] <= p_op[8]; p_fl[9] <= p_fl[8]; p_grp[9] <= p_grp[8];
			p_row[9] <= p_row[8]; p_no_tok[9] <= p_no_tok[8];
			p_w_v[9] <= p_w_v[8]; p_w_m[9] <= p_w_m[8]; p_w_s[9] <= p_w_s[8]; p_w_a[9] <= p_w_a[8];
			p_ev[9] <= p_ev[8]; p_en[9] <= p_en[8]; p_eclr[9] <= p_eclr[8];
			s9_c3 <= s8_c3[7:0];
			p_mu[9] <= p_mu[8];
			s9_sa <= s8_sa; s9_sb <= s8_sb; s9_d <= s8_d; s9_eps <= s8_eps;
			s9_sump <= s8_sump; s9_Sigma <= s8_Sigma;
			s9_smask <= s8_smask;
			s9_val <= s8_next_val; s9_u_ft <= s8_add0_r;
			s9_lstat_sq <= s8_lstat_sq;
			s9_ef <= s8_ef; s9_ek <= s8_ek;
			s9_exp_ni <= s8_exp_ni; s9_et_nan <= s8_et_nan; s9_et_ge40 <= s8_et_ge40;
			s9_M2 <= s8_M2; s9_chk_a_is_exp <= s8_chk_a_is_exp; s9_chk_triv <= s8_chk_triv;

			/* S9 -> S10 */
			p_op[10] <= p_op[9]; p_fl[10] <= p_fl[9]; p_grp[10] <= p_grp[9];
			p_row[10] <= p_row[9]; p_no_tok[10] <= p_no_tok[9];
			p_w_v[10] <= p_w_v[9]; p_w_m[10] <= p_w_m[9]; p_w_s[10] <= p_w_s[9]; p_w_a[10] <= p_w_a[9];
			p_ev[10] <= p_ev[9]; p_en[10] <= p_en[9]; p_eclr[10] <= p_eclr[9];
			p_mu[10] <= p_mu[9]; s10_smask <= s9_smask;
			s10_sump <= s9_sump; s10_Sigma <= s9_Sigma;
			s10_val <= s9_val; s10_lstat_sq <= s9_lstat_sq;
			s10_t_base  <= s9_is_exp ? s9_elut[63:32] : s9_ft_tf;
			s10_d_slope <= s9_is_exp ? s9_elut[31:0]  : s9_ft_df;
			s10_g_frac  <= s9_is_exp ? s9_eg          : s9_ft_g;
			s10_u_nan   <= s9_u_nan;
			s10_ek <= s9_ek; s10_exp_ni <= s9_exp_ni; s10_et_nan <= s9_et_nan; s10_et_ge40 <= s9_et_ge40;
			s10_M2 <= s9_M2; s10_chk_a_is_exp <= s9_chk_a_is_exp; s10_chk_triv <= s9_chk_triv;

			/* S10 -> S11 */
			p_op[11] <= p_op[10]; p_fl[11] <= p_fl[10]; p_grp[11] <= p_grp[10];
			p_row[11] <= p_row[10]; p_no_tok[11] <= p_no_tok[10];
			p_w_v[11] <= p_w_v[10]; p_w_m[11] <= p_w_m[10]; p_w_s[11] <= p_w_s[10]; p_w_a[11] <= p_w_a[10];
			p_ev[11] <= p_ev[10]; p_en[11] <= p_en[10]; p_eclr[11] <= p_eclr[10];
			p_mu[11] <= p_mu[10]; s11_smask <= s10_smask;
			s11_sump <= s10_sump; s11_Sigma <= s10_Sigma;
			s11_val <= s10_val; s11_lstat_sq <= s10_lstat_sq;
			s11_t_base <= s10_t_base; s11_dg <= s10_dg; s11_u_nan <= s10_u_nan;
			s11_ek <= s10_ek; s11_exp_ni <= s10_exp_ni; s11_et_nan <= s10_et_nan; s11_et_ge40 <= s10_et_ge40;
			s11_M2 <= s10_M2; s11_chk_a_is_exp <= s10_chk_a_is_exp; s11_chk_triv <= s10_chk_triv;

			/* S11 -> S12 */
			p_op[12] <= p_op[11]; p_fl[12] <= p_fl[11]; p_grp[12] <= p_grp[11];
			p_row[12] <= p_row[11]; p_no_tok[12] <= p_no_tok[11];
			p_w_v[12] <= p_w_v[11]; p_w_m[12] <= p_w_m[11]; p_w_s[12] <= p_w_s[11]; p_w_a[12] <= p_w_a[11];
			p_ev[12] <= p_ev[11]; p_en[12] <= p_en[11]; p_eclr[12] <= p_eclr[11];
			p_mu[12] <= p_mu[11]; s12_smask <= s11_smask;
			s12_sump <= s11_sump;
			s12_chk_triv_x <= s11_chk_a_is_exp ? s11_sump : s11_Sigma;
			s12_val <= (p_op[11] == OP_EXP || p_op[11] == OP_CHK) ? s11_exp_val : s11_val;
			s12_lstat_sq <= s11_lstat_sq;
			s12_lin_tab <= (p_op[11] == OP_CHK) ? (s11_chk_a_is_exp ? s11_Sigma : s11_sump) : s11_lin_tab;
			s12_M2 <= s11_M2; s12_chk_a_is_exp <= s11_chk_a_is_exp; s12_chk_triv <= s11_chk_triv;

			/* S12 -> S13 */
			p_op[13] <= p_op[12]; p_fl[13] <= p_fl[12]; p_grp[13] <= p_grp[12];
			p_row[13] <= p_row[12]; p_no_tok[13] <= p_no_tok[12];
			p_w_v[13] <= p_w_v[12]; p_w_m[13] <= p_w_m[12]; p_w_s[13] <= p_w_s[12]; p_w_a[13] <= p_w_a[12];
			p_ev[13] <= p_ev[12]; p_en[13] <= p_en[12]; p_eclr[13] <= p_eclr[12];
			p_mu[13] <= p_mu[12];
			s13_sump <= s12_sump;
			s13_f32 <= s12_f32_final;
			s13_lstat_sq <= s12_lstat_sq;
			s13_h16 <= s12_h16;
			s13_sat <= s12_sat;
			s13_nan <= s12_nan;
			s13_M2 <= s12_M2;
			s13_chk_a <= s12_chk_a; s13_chk_b <= s12_chk_b;
			s13_sig_a <= s12_sig_a; s13_sump_b <= s12_sump_b;

			/* S13 -> S14 */
			p_op[14] <= p_op[13]; p_fl[14] <= p_fl[13]; p_grp[14] <= p_grp[13];
			p_row[14] <= p_row[13]; p_no_tok[14] <= p_no_tok[13];
			p_w_v[14] <= p_w_v[13]; p_w_m[14] <= p_w_m[13]; p_w_s[14] <= p_w_s[13]; p_w_a[14] <= p_w_a[13];
			p_ev[14] <= p_ev[13]; p_en[14] <= p_en[13]; p_eclr[14] <= p_eclr[13];
			s14_f32 <= s13_f32;
			s14_stat_u <= s13_stat_u;
			s14_lstat_sq <= s13_lstat_sq;
			s14_exp_p <= s13_h2f;
			s14_h16 <= s13_h16;
			s14_sat <= s13_sat;
			s14_nan <= s13_nan;
			s14_chk_M <= s13_M2; s14_chk_S <= s13_chk_Sigma_new;
			s14_chk_a <= s13_chk_a; s14_chk_b <= s13_chk_b;

			/* D_OUT -> WB */
			wb_op      <= d_op;
			wb_fl      <= d_fl[2:0];
			wb_grp_r   <= d_grp;
			wb_row_r   <= d_row;
			wb_no_tok  <= d_no_tok;
			wb_w_v     <= d_w_v;
			wb_w_m     <= d_w_m;
			wb_w_s     <= d_w_s;
			wb_w_a     <= d_w_a;
			wb_ev      <= d_ev;
			wb_en      <= d_en;
			wb_eclr    <= d_eclr;
			wb_f32_hi  <= d_f32[31:16];
			wb_stat_u  <= d_stat_u;
			wb_stat_sq <= d_stat_sq;
			wb_exp_p   <= d_exp_p;
			wb_h16     <= d_h16;
			wb_sat     <= d_sat;
			wb_nan     <= d_nan;
			wb_chk_M_r <= d_chk_M;
			wb_chk_S_r <= d_chk_S;
			wb_chk_a_r <= d_chk_a;
			wb_chk_b_r <= d_chk_b;

			/* Output data registers */
			r2_m   <= ra_m;
			r2_s   <= ra_s;
			r2_a   <= s0_ra_a_p1;

			w1_m   <= d_w_m;
			w1_s   <= d_w_s;
			w1_a   <= d_w_a;
			w1_row <= d_row;
			w1_d   <= w1_d_nxt;

			e1_n   <= d_en;
			e1_row <= d_row;
			e1_clr <= d_eclr;
			e1_max <= e1_max_nxt;
			e1_e   <= (d_h16[14:10] == 5'd0) ? 5'd1 : d_h16[14:10];

			w2_m   <= wb_w_m;
			w2_s   <= wb_w_s;
			w2_a   <= w2_a_nxt;
			w2_row <= wb_row_r;
			w2_d   <= w2_d_nxt;

			e2_n   <= wb_en;
			e2_row <= wb_row_r;
			e2_clr <= wb_eclr;
			e2_max <= e2_max_nxt;
			e2_e   <= (wb_h16[14:10] == 5'd0) ? 5'd1 : wb_h16[14:10];
		end
	end

	/* verilator lint_off UNUSEDSIGNAL */
	wire unused_ok = &{1'b0, ud, rb_v, val_waddr, c0, c1, c2, c3,
		s0_grp, wb_grp, wb_chk_grp, wb_nstat_grp, d_fl[3],
		s9_ft_d_neg[17], s9_ft_tf_raw[31], s9_ft_df_raw[31]};
	/* verilator lint_on UNUSEDSIGNAL */
endmodule

`default_nettype wire
