/*
 * Lumiere GPU
 * Copyright (C) 2026 Awe Morris
 *
 * SPDX-License-Identifier: Zlib
 */

/*
 * ttb_tile: single TTB systolic tile combining token register R, SA_C x SA_C
 * ttb_pe array, ttb_feed, ttb_tile_mem, ttb_drain, ttb_unit, and ttb_lane.
 *
 * Clock domains:
 *   - clk_a: token register R, PEs, ttb_feed, ttb_drain, ttb_unit, exponent
 *     table, CLR(all) sweep counter, return-read stage, and upward error/status
 *     regs.
 *   - clk_f: SRAM macros, multi-slot scheduling/output regs, ttb_lane, and
 *     fast-clock lane-error capture / return-read bridge.
 */

`timescale 1ns / 1ps
`default_nettype none

module ttb_tile #(
	parameter SA_C      = 4,
	parameter SA_NT     = 3,
	parameter SA_ACC_W  = 61,
	parameter TTB_FR    = 4,
	parameter SA_MACC   = 2,
	parameter SA_NMEM   = 2,
	parameter SA_MEM_AW = 15,
	parameter SA_NGRP   = 64,
	parameter SA_NEXP   = 512,
	parameter SA_NCONST = 64,
	parameter SA_LF     = 3,
	parameter SA_LD     = 16,
	parameter SA_LDIV   = 192
) (
	input  wire                                                        clk_a,
	input  wire                                                        clk_f,
	input  wire                                                        rst_n,
	input  wire [1:0]                                                  beat,
	input  wire [7:0]                                                  tile_id,
	input  wire [31:0]                                                 ntok,

	/* Token bus in */
	input  wire                                                        i_v,
	input  wire [2:0]                                                  i_op,
	input  wire [5:0]                                                  i_g,
	input  wire [3:0]                                                  i_sh,
	input  wire                                                        i_cexp,
	input  wire [7:0]                                                  i_tile,
	input  wire [1:0]                                                  i_x,
	input  wire [1:0]                                                  i_m,
	input  wire [1:0]                                                  i_s,
	input  wire [SA_MEM_AW-1:0]                                        i_a,
	input  wire                                                        i_ev,
	input  wire [((SA_NEXP <= 1) ? 1 : $clog2(SA_NEXP))-1:0]           i_en,
	input  wire                                                        i_eclr,
	input  wire [SA_C*19-1:0]                                          i_col,
	input  wire                                                        i_fd_v,
	input  wire [1:0]                                                  i_fd_m,
	input  wire [1:0]                                                  i_fd_s,
	input  wire [SA_MEM_AW-1:0]                                        i_fd_a,
	input  wire [((SA_NEXP <= 1) ? 1 : $clog2(SA_NEXP))-1:0]           i_fd_n,
	input  wire [2+2*$clog2(SA_C)-1:0]                                 i_u,
	input  wire [((TTB_FR == 1) ? 1 : 2)-1:0]                          i_rt_v,
	input  wire [((TTB_FR == 1) ? 1 : 2)*8-1:0]                        i_rt_tile,
	input  wire [((TTB_FR == 1) ? 1 : 2)*2-1:0]                        i_rt_kind,
	input  wire [((TTB_FR == 1) ? 1 : 2)-1:0]                          i_rt_exp,
	input  wire [((TTB_FR == 1) ? 1 : 2)*2-1:0]                        i_rt_m,
	input  wire [((TTB_FR == 1) ? 1 : 2)*2-1:0]                        i_rt_s,
	input  wire [((TTB_FR == 1) ? 1 : 2)*SA_MEM_AW-1:0]                i_rt_a,
	input  wire [3:0]                                                  i_u_op,
	input  wire [3:0]                                                  i_u_fl,
	input  wire [5:0]                                                  i_u_grp,
	input  wire                                                        i_ra_v,
	input  wire [1:0]                                                  i_ra_m,
	input  wire [1:0]                                                  i_ra_s,
	input  wire [SA_MEM_AW-1:0]                                        i_ra_a,
	input  wire                                                        i_rb_v,
	input  wire [1:0]                                                  i_rb_m,
	input  wire [1:0]                                                  i_rb_s,
	input  wire [SA_MEM_AW-1:0]                                        i_rb_a,
	input  wire                                                        i_w_v,
	input  wire [1:0]                                                  i_w_m,
	input  wire [1:0]                                                  i_w_s,
	input  wire [SA_MEM_AW-1:0]                                        i_w_a,
	input  wire                                                        i_u_ev,
	input  wire [((SA_NEXP <= 1) ? 1 : $clog2(SA_NEXP))-1:0]           i_u_en,
	input  wire                                                        i_u_eclr,
	input  wire [7:0]                                                  i_c0,
	input  wire [7:0]                                                  i_c1,
	input  wire [7:0]                                                  i_c2,
	input  wire [7:0]                                                  i_c3,
	input  wire [15:0]                                                 i_key,

	/* Token bus out (token register R) */
	output wire                                                        o_v,
	output wire [2:0]                                                  o_op,
	output wire [5:0]                                                  o_g,
	output wire [3:0]                                                  o_sh,
	output wire                                                        o_cexp,
	output wire [7:0]                                                  o_tile,
	output wire [1:0]                                                  o_x,
	output wire [1:0]                                                  o_m,
	output wire [1:0]                                                  o_s,
	output wire [SA_MEM_AW-1:0]                                        o_a,
	output wire                                                        o_ev,
	output wire [((SA_NEXP <= 1) ? 1 : $clog2(SA_NEXP))-1:0]           o_en,
	output wire                                                        o_eclr,
	output wire [SA_C*19-1:0]                                          o_col,
	output wire                                                        o_fd_v,
	output wire [1:0]                                                  o_fd_m,
	output wire [1:0]                                                  o_fd_s,
	output wire [SA_MEM_AW-1:0]                                        o_fd_a,
	output wire [((SA_NEXP <= 1) ? 1 : $clog2(SA_NEXP))-1:0]           o_fd_n,
	output wire [2+2*$clog2(SA_C)-1:0]                                 o_u,
	output wire [((TTB_FR == 1) ? 1 : 2)-1:0]                          o_rt_v,
	output wire [((TTB_FR == 1) ? 1 : 2)*8-1:0]                        o_rt_tile,
	output wire [((TTB_FR == 1) ? 1 : 2)*2-1:0]                        o_rt_kind,
	output wire [((TTB_FR == 1) ? 1 : 2)-1:0]                          o_rt_exp,
	output wire [((TTB_FR == 1) ? 1 : 2)*2-1:0]                        o_rt_m,
	output wire [((TTB_FR == 1) ? 1 : 2)*2-1:0]                        o_rt_s,
	output wire [((TTB_FR == 1) ? 1 : 2)*SA_MEM_AW-1:0]                o_rt_a,
	output wire [3:0]                                                  o_u_op,
	output wire [3:0]                                                  o_u_fl,
	output wire [5:0]                                                  o_u_grp,
	output wire                                                        o_ra_v,
	output wire [1:0]                                                  o_ra_m,
	output wire [1:0]                                                  o_ra_s,
	output wire [SA_MEM_AW-1:0]                                        o_ra_a,
	output wire                                                        o_rb_v,
	output wire [1:0]                                                  o_rb_m,
	output wire [1:0]                                                  o_rb_s,
	output wire [SA_MEM_AW-1:0]                                        o_rb_a,
	output wire                                                        o_w_v,
	output wire [1:0]                                                  o_w_m,
	output wire [1:0]                                                  o_w_s,
	output wire [SA_MEM_AW-1:0]                                        o_w_a,
	output wire                                                        o_u_ev,
	output wire [((SA_NEXP <= 1) ? 1 : $clog2(SA_NEXP))-1:0]           o_u_en,
	output wire                                                        o_u_eclr,
	output wire [7:0]                                                  o_c0,
	output wire [7:0]                                                  o_c1,
	output wire [7:0]                                                  o_c2,
	output wire [7:0]                                                  o_c3,
	output wire [15:0]                                                 o_key,

	/* Read-return lane */
	input  wire                                                        dn_i_v,
	input  wire [1:0]                                                  dn_i_kind,
	input  wire [SA_C*16-1:0]                                          dn_i_data,
	output wire                                                        dn_o_v,
	output wire [1:0]                                                  dn_o_kind,
	output wire [SA_C*16-1:0]                                          dn_o_data,
	input  wire                                                        up_i_v,
	input  wire [1:0]                                                  up_i_kind,
	input  wire [SA_C*16-1:0]                                          up_i_data,
	output wire                                                        up_o_v,
	output wire [1:0]                                                  up_o_kind,
	output wire [SA_C*16-1:0]                                          up_o_data,

	/* Upward marks */
	input  wire                                                        t_err_i,
	input  wire [3:0]                                                  t_stat_i,
	output wire                                                        t_err_o,
	output wire [3:0]                                                  t_stat_o,

	/* Drain unit-box taps */
	output wire                                                        ux_v,
	output wire [SA_ACC_W-1:0]                                         ux_s,
	output wire [17:0]                                                 ux_e
);
	localparam integer SA_NLANE    = (TTB_FR == 1) ? 1 : 2;
	localparam integer CW          = $clog2(SA_C);
	localparam integer IW          = 2 * CW;
	localparam integer UW          = 2 + IW;
	localparam integer EW          = (SA_NEXP <= 1) ? 1 : $clog2(SA_NEXP);
	localparam integer WORD_W      = SA_C * 16;
	localparam integer EXP_W       = SA_C * 5;
	localparam integer BASE_NRQ    = 2 + SA_NLANE;
	localparam integer NRQ         = BASE_NRQ + 5;
	localparam integer NER         = 1 + SA_NLANE;
	localparam integer NSLOTS      = SA_MACC * SA_NMEM;
	localparam integer FR_MOD_MACC = TTB_FR % SA_MACC;
	localparam integer LAST_BEAT_I = TTB_FR - 1;
	localparam [1:0]   LAST_BEAT   = LAST_BEAT_I[1:0];

	localparam [2:0] TOP_MAC   = 3'd1;
	localparam [2:0] TOP_DRN   = 3'd2;
	localparam [2:0] TOP_CLR   = 3'd3;
	localparam [2:0] TOP_LOAD  = 3'd4;
	localparam [2:0] TOP_CONST = 3'd5;

	localparam [1:0] PE_NOP    = 2'd0;
	localparam [1:0] PE_MAC    = 2'd1;
	localparam [1:0] PE_DRN    = 2'd2;
	localparam [1:0] PE_CLR    = 2'd3;

	localparam [3:0] UOP_LSTAT = 4'd14;

	generate
		if ((SA_C != 4 && SA_C != 8 && SA_C != 16) ||
		    (SA_NT < 1 || SA_NT > 255) ||
		    (SA_ACC_W < 48 || SA_ACC_W > 80) ||
		    (TTB_FR != 1 && TTB_FR != 2 && TTB_FR != 4) ||
		    (SA_MACC != 1 && SA_MACC != 2 && SA_MACC != 4) ||
		    (FR_MOD_MACC != 0) ||
		    (SA_NMEM < 1 || SA_NMEM > 3) ||
		    (NSLOTS < 3) ||
		    (SA_MEM_AW < 1 || SA_MEM_AW > 20) ||
		    (SA_NGRP < 1 || SA_NGRP > 64) ||
		    (SA_NEXP < 1 || SA_NEXP > 1024) ||
		    (SA_NCONST < 1 || SA_NCONST > 256) ||
		    (EW > SA_MEM_AW) ||
		    (SA_LF != 3) ||
		    (SA_LD > 255) ||
		    (SA_LDIV > 255)) begin : g_bad_param
			ttb_invalid_tile_param u_invalid_tile_param();
		end
	endgenerate

	/* --------------------------------------------------------------------
	 * Token register R (clk_a, always updates even on bubbles)
	 * -------------------------------------------------------------------- */
	reg                            r_v;
	reg [2:0]                      r_op;
	reg [5:0]                      r_g;
	reg [3:0]                      r_sh;
	reg                            r_cexp;
	reg [7:0]                      r_tile;
	reg [1:0]                      r_x;
	reg [1:0]                      r_m;
	reg [1:0]                      r_s;
	reg [SA_MEM_AW-1:0]            r_a;
	reg                            r_ev;
	reg [EW-1:0]                   r_en;
	reg                            r_eclr;
	reg [SA_C*19-1:0]              r_col;
	reg                            r_fd_v;
	reg [1:0]                      r_fd_m;
	reg [1:0]                      r_fd_s;
	reg [SA_MEM_AW-1:0]            r_fd_a;
	reg [EW-1:0]                   r_fd_n;
	reg [UW-1:0]                   r_u;
	reg [SA_NLANE-1:0]             r_rt_v;
	reg [SA_NLANE*8-1:0]           r_rt_tile;
	reg [SA_NLANE*2-1:0]           r_rt_kind;
	reg [SA_NLANE-1:0]             r_rt_exp;
	reg [SA_NLANE*2-1:0]           r_rt_m;
	reg [SA_NLANE*2-1:0]           r_rt_s;
	reg [SA_NLANE*SA_MEM_AW-1:0]   r_rt_a;
	reg [3:0]                      r_u_op;
	reg [3:0]                      r_u_fl;
	reg [5:0]                      r_u_grp;
	reg                            r_ra_v;
	reg [1:0]                      r_ra_m;
	reg [1:0]                      r_ra_s;
	reg [SA_MEM_AW-1:0]            r_ra_a;
	reg                            r_rb_v;
	reg [1:0]                      r_rb_m;
	reg [1:0]                      r_rb_s;
	reg [SA_MEM_AW-1:0]            r_rb_a;
	reg                            r_w_v;
	reg [1:0]                      r_w_m;
	reg [1:0]                      r_w_s;
	reg [SA_MEM_AW-1:0]            r_w_a;
	reg                            r_u_ev;
	reg [EW-1:0]                   r_u_en;
	reg                            r_u_eclr;
	reg [7:0]                      r_c0;
	reg [7:0]                      r_c1;
	reg [7:0]                      r_c2;
	reg [7:0]                      r_c3;
	reg [15:0]                     r_key;

	always @(posedge clk_a or negedge rst_n) begin
		if (!rst_n)
			r_v <= 1'b0;
		else
			r_v <= i_v;
	end

	always @(posedge clk_a) begin
		r_op      <= i_op;
		r_g       <= i_g;
		r_sh      <= i_sh;
		r_cexp    <= i_cexp;
		r_tile    <= i_tile;
		r_x       <= i_x;
		r_m       <= i_m;
		r_s       <= i_s;
		r_a       <= i_a;
		r_ev      <= i_ev;
		r_en      <= i_en;
		r_eclr    <= i_eclr;
		r_col     <= i_col;
		r_fd_v    <= i_fd_v;
		r_fd_m    <= i_fd_m;
		r_fd_s    <= i_fd_s;
		r_fd_a    <= i_fd_a;
		r_fd_n    <= i_fd_n;
		r_u       <= i_u;
		r_rt_v    <= i_rt_v;
		r_rt_tile <= i_rt_tile;
		r_rt_kind <= i_rt_kind;
		r_rt_exp  <= i_rt_exp;
		r_rt_m    <= i_rt_m;
		r_rt_s    <= i_rt_s;
		r_rt_a    <= i_rt_a;
		r_u_op    <= i_u_op;
		r_u_fl    <= i_u_fl;
		r_u_grp   <= i_u_grp;
		r_ra_v    <= i_ra_v;
		r_ra_m    <= i_ra_m;
		r_ra_s    <= i_ra_s;
		r_ra_a    <= i_ra_a;
		r_rb_v    <= i_rb_v;
		r_rb_m    <= i_rb_m;
		r_rb_s    <= i_rb_s;
		r_rb_a    <= i_rb_a;
		r_w_v     <= i_w_v;
		r_w_m     <= i_w_m;
		r_w_s     <= i_w_s;
		r_w_a     <= i_w_a;
		r_u_ev    <= i_u_ev;
		r_u_en    <= i_u_en;
		r_u_eclr  <= i_u_eclr;
		r_c0      <= i_c0;
		r_c1      <= i_c1;
		r_c2      <= i_c2;
		r_c3      <= i_c3;
		r_key     <= i_key;
	end

	assign o_v       = r_v;
	assign o_op      = r_op;
	assign o_g       = r_g;
	assign o_sh      = r_sh;
	assign o_cexp    = r_cexp;
	assign o_tile    = r_tile;
	assign o_x       = r_x;
	assign o_m       = r_m;
	assign o_s       = r_s;
	assign o_a       = r_a;
	assign o_ev      = r_ev;
	assign o_en      = r_en;
	assign o_eclr    = r_eclr;
	assign o_col     = r_col;
	assign o_fd_v    = r_fd_v;
	assign o_fd_m    = r_fd_m;
	assign o_fd_s    = r_fd_s;
	assign o_fd_a    = r_fd_a;
	assign o_fd_n    = r_fd_n;
	assign o_u       = r_u;
	assign o_rt_v    = r_rt_v;
	assign o_rt_tile = r_rt_tile;
	assign o_rt_kind = r_rt_kind;
	assign o_rt_exp  = r_rt_exp;
	assign o_rt_m    = r_rt_m;
	assign o_rt_s    = r_rt_s;
	assign o_rt_a    = r_rt_a;
	assign o_u_op    = r_u_op;
	assign o_u_fl    = r_u_fl;
	assign o_u_grp   = r_u_grp;
	assign o_ra_v    = r_ra_v;
	assign o_ra_m    = r_ra_m;
	assign o_ra_s    = r_ra_s;
	assign o_ra_a    = r_ra_a;
	assign o_rb_v    = r_rb_v;
	assign o_rb_m    = r_rb_m;
	assign o_rb_s    = r_rb_s;
	assign o_rb_a    = r_rb_a;
	assign o_w_v     = r_w_v;
	assign o_w_m     = r_w_m;
	assign o_w_s     = r_w_s;
	assign o_w_a     = r_w_a;
	assign o_u_ev    = r_u_ev;
	assign o_u_en    = r_u_en;
	assign o_u_eclr  = r_u_eclr;
	assign o_c0      = r_c0;
	assign o_c1      = r_c1;
	assign o_c2      = r_c2;
	assign o_c3      = r_c3;
	assign o_key     = r_key;

	/* --------------------------------------------------------------------
	 * Edge unit output wires (declared early for error & arbitration checks)
	 * -------------------------------------------------------------------- */
	wire                 u_bad;
	wire                 u_r2_v;
	wire [1:0]           u_r2_m, u_r2_s;
	wire [SA_MEM_AW-1:0] u_r2_a;
	wire                 u_w1_v, u_w2_v;
	wire [1:0]           u_w1_m, u_w1_s, u_w2_m, u_w2_s;
	wire [SA_MEM_AW-1:0] u_w1_a, u_w2_a;
	wire [CW-1:0]        u_w1_row, u_w2_row;
	wire [15:0]          u_w1_d, u_w2_d;
	wire                 u_e1_v, u_e2_v;
	wire [EW-1:0]        u_e1_n, u_e2_n;
	wire [CW-1:0]        u_e1_row, u_e2_row;
	wire                 u_e1_clr, u_e1_max, u_e2_clr, u_e2_max;
	wire [4:0]           u_e1_e, u_e2_e;
	wire [2:0]           u_st;

	/* --------------------------------------------------------------------
	 * Token validation (base checks first to identify valid kill CLR)
	 * -------------------------------------------------------------------- */
	wire load_match = (r_op == TOP_LOAD) && (r_tile == tile_id);

	wire [SA_NLANE-1:0] rt_match;
	wire [SA_NLANE-1:0] rt_sram_req;
	wire [SA_NLANE-1:0] rt_exp_bad;

	genvar gl;
	generate
		for (gl = 0; gl < SA_NLANE; gl = gl + 1) begin : g_rt_chk
			assign rt_match[gl]    = r_rt_v[gl] && (r_rt_tile[gl*8 +: 8] == tile_id);
			assign rt_sram_req[gl] = rt_match[gl] && !r_rt_exp[gl];
			assign rt_exp_bad[gl]  = rt_match[gl] && r_rt_exp[gl] &&
				({1'b0, r_rt_a[gl*SA_MEM_AW +: SA_MEM_AW]} >= SA_NEXP[SA_MEM_AW:0]);
		end
	endgenerate

	wire u_v_raw   = r_u[UW-1];
	wire u_ud_raw  = r_u[UW-2];
	wire [IW-1:0] u_idx_raw = r_u[IW-1:0];
	wire u_is_lstat = (r_u_op == UOP_LSTAT);
	wire u_f_o      = u_v_raw && (!u_is_lstat || load_match);
	wire u_ra_req   = u_f_o && !u_is_lstat && r_ra_v;
	wire u_rb_req   = u_f_o && !u_is_lstat && r_rb_v;

	/* Collect base and full SRAM request candidates */
	wire [NRQ-1:0]   cand_v;
	wire [NRQ*2-1:0] cand_m;
	wire [NRQ*2-1:0] cand_s;

	assign cand_v[0]       = r_fd_v;
	assign cand_m[0 +: 2]  = r_fd_m;
	assign cand_s[0 +: 2]  = r_fd_s;

	assign cand_v[1]       = load_match;
	assign cand_m[2 +: 2]  = r_m;
	assign cand_s[2 +: 2]  = r_s;

	generate
		for (gl = 0; gl < SA_NLANE; gl = gl + 1) begin : g_cand_rt
			assign cand_v[2 + gl]          = rt_sram_req[gl];
			assign cand_m[(2 + gl)*2 +: 2] = r_rt_m[gl*2 +: 2];
			assign cand_s[(2 + gl)*2 +: 2] = r_rt_s[gl*2 +: 2];
		end
	endgenerate

	assign cand_v[BASE_NRQ + 0]            = u_ra_req;
	assign cand_m[(BASE_NRQ + 0)*2 +: 2]   = r_ra_m;
	assign cand_s[(BASE_NRQ + 0)*2 +: 2]   = r_ra_s;

	assign cand_v[BASE_NRQ + 1]            = u_rb_req;
	assign cand_m[(BASE_NRQ + 1)*2 +: 2]   = r_rb_m;
	assign cand_s[(BASE_NRQ + 1)*2 +: 2]   = r_rb_s;

	assign cand_v[BASE_NRQ + 2]            = u_r2_v;
	assign cand_m[(BASE_NRQ + 2)*2 +: 2]   = u_r2_m;
	assign cand_s[(BASE_NRQ + 2)*2 +: 2]   = u_r2_s;

	assign cand_v[BASE_NRQ + 3]            = u_w1_v;
	assign cand_m[(BASE_NRQ + 3)*2 +: 2]   = u_w1_m;
	assign cand_s[(BASE_NRQ + 3)*2 +: 2]   = u_w1_s;

	assign cand_v[BASE_NRQ + 4]            = u_w2_v;
	assign cand_m[(BASE_NRQ + 4)*2 +: 2]   = u_w2_m;
	assign cand_s[(BASE_NRQ + 4)*2 +: 2]   = u_w2_s;

	reg err_base_range;
	reg err_base_coll;
	reg err_all_coll;
	integer qi, qj;
	always @(*) begin
		err_base_range = 1'b0;
		err_base_coll  = 1'b0;
		err_all_coll   = 1'b0;
		for (qi = 0; qi < BASE_NRQ; qi = qi + 1) begin
			if (cand_v[qi]) begin
				if ({1'b0, cand_m[qi*2 +: 2]} >= SA_NMEM[2:0] ||
				    {1'b0, cand_s[qi*2 +: 2]} >= SA_MACC[2:0])
					err_base_range = 1'b1;
			end
		end
		for (qi = 0; qi < BASE_NRQ; qi = qi + 1) begin
			for (qj = qi + 1; qj < BASE_NRQ; qj = qj + 1) begin
				if (cand_v[qi] && cand_v[qj] &&
				    cand_m[qi*2 +: 2] == cand_m[qj*2 +: 2] &&
				    cand_s[qi*2 +: 2] == cand_s[qj*2 +: 2])
					err_base_coll = 1'b1;
			end
		end
		for (qi = 0; qi < NRQ; qi = qi + 1) begin
			for (qj = qi + 1; qj < NRQ; qj = qj + 1) begin
				if (cand_v[qi] && cand_v[qj] &&
				    cand_m[qi*2 +: 2] == cand_m[qj*2 +: 2] &&
				    cand_s[qi*2 +: 2] == cand_s[qj*2 +: 2])
					err_all_coll = 1'b1;
			end
		end
	end

	wire err_op      = (r_op == 3'd6) || (r_op == 3'd7) ||
	                   (r_op == TOP_CLR && r_x == 2'd3);
	wire err_fd_exp  = r_fd_v && ({1'b0, r_fd_n} >= SA_NEXP[EW:0]);
	wire err_ld_exp  = load_match && r_ev && ({1'b0, r_en} >= SA_NEXP[EW:0]);
	wire err_rt_exp  = |rt_exp_bad;

	wire base_err    = err_op || err_base_range || err_base_coll ||
	                   err_fd_exp || err_ld_exp || err_rt_exp;

	/* Valid CLR(all) / CLR(sums) bypasses unit error checks */
	wire is_kill     = r_v && !base_err && (r_op == TOP_CLR) && (r_x == 2'd0 || r_x == 2'd1);

	/* Unit error checks (skipped on kill) */
	wire err_u_ra_rng = u_f_o && r_ra_v &&
		({1'b0, r_ra_m} >= SA_NMEM[2:0] || {1'b0, r_ra_s} >= SA_MACC[2:0]);
	wire err_u_rb_rng = u_f_o && r_rb_v &&
		({1'b0, r_rb_m} >= SA_NMEM[2:0] || {1'b0, r_rb_s} >= SA_MACC[2:0]);
	wire err_u_w_rng  = u_f_o && r_w_v &&
		({1'b0, r_w_m} >= SA_NMEM[2:0] || {1'b0, r_w_s} >= SA_MACC[2:0]);
	wire err_u_exp    = u_f_o && r_u_ev && ({1'b0, r_u_en} >= SA_NEXP[EW:0]);
	wire ld_exp_v     = load_match && r_ev;
	wire err_exp_coll = (ld_exp_v && u_e1_v) || (ld_exp_v && u_e2_v) || (u_e1_v && u_e2_v);

	wire unit_err = !is_kill && (err_u_ra_rng || err_u_rb_rng || err_u_w_rng ||
	                             err_u_exp || err_all_coll || err_exp_coll || u_bad);

	wire tok_err = r_v && (base_err || unit_err);
	wire tok_ok  = r_v && !tok_err;

	wire is_mac   = tok_ok && (r_op == TOP_MAC);
	wire is_drn   = tok_ok && (r_op == TOP_DRN);
	wire is_clr   = tok_ok && (r_op == TOP_CLR);
	wire is_load  = tok_ok && load_match;
	wire is_const = tok_ok && (r_op == TOP_CONST);

	wire clr_all  = is_kill && (r_x == 2'd0);
	wire clr_sums = is_kill;

	/* --------------------------------------------------------------------
	 * LOAD write data & exponent extraction from r_col
	 * -------------------------------------------------------------------- */
	wire [WORD_W-1:0] load_wdata;
	wire [EXP_W-1:0]  load_wexp;

	genvar gr;
	generate
		for (gr = 0; gr < SA_C; gr = gr + 1) begin : g_load_row
			wire [15:0] h = r_col[gr*19 +: 16];
			assign load_wdata[gr*16 +: 16] = h;
			assign load_wexp[gr*5 +: 5]    = (h[14:10] != 5'd0) ? h[14:10] : 5'd1;
		end
	endgenerate

	/* One-hot row masks for unit writes and exponent updates */
	reg [SA_C-1:0] w1_row_oh, w2_row_oh, e1_row_oh, e2_row_oh;
	integer ri;
	always @(*) begin
		w1_row_oh = {SA_C{1'b0}};
		w2_row_oh = {SA_C{1'b0}};
		e1_row_oh = {SA_C{1'b0}};
		e2_row_oh = {SA_C{1'b0}};
		for (ri = 0; ri < SA_C; ri = ri + 1) begin
			if (u_w1_row == ri[CW-1:0]) w1_row_oh[ri] = 1'b1;
			if (u_w2_row == ri[CW-1:0]) w2_row_oh[ri] = 1'b1;
			if (u_e1_row == ri[CW-1:0]) e1_row_oh[ri] = 1'b1;
			if (u_e2_row == ri[CW-1:0]) e2_row_oh[ri] = 1'b1;
		end
	end

	/* --------------------------------------------------------------------
	 * ttb_tile_mem
	 * -------------------------------------------------------------------- */
	wire [NRQ-1:0]           mem_rq_v;
	wire [NRQ-1:0]           mem_rq_we;
	wire [NRQ*2-1:0]         mem_rq_m;
	wire [NRQ*2-1:0]         mem_rq_s;
	wire [NRQ*SA_MEM_AW-1:0] mem_rq_a;
	wire [NRQ*WORD_W-1:0]    mem_rq_d;
	wire [NRQ*SA_C-1:0]      mem_rq_mask;

	/* Source 0: feed read */
	assign mem_rq_v[0]                        = r_fd_v;
	assign mem_rq_we[0]                       = 1'b0;
	assign mem_rq_m[0 +: 2]                   = r_fd_m;
	assign mem_rq_s[0 +: 2]                   = r_fd_s;
	assign mem_rq_a[0 +: SA_MEM_AW]           = r_fd_a;
	assign mem_rq_d[0 +: WORD_W]              = {WORD_W{1'b0}};
	assign mem_rq_mask[0 +: SA_C]             = {SA_C{1'b0}};

	/* Source 1: LOAD write */
	assign mem_rq_v[1]                        = load_match;
	assign mem_rq_we[1]                       = 1'b1;
	assign mem_rq_m[2 +: 2]                   = r_m;
	assign mem_rq_s[2 +: 2]                   = r_s;
	assign mem_rq_a[SA_MEM_AW +: SA_MEM_AW]   = r_a;
	assign mem_rq_d[WORD_W +: WORD_W]         = load_wdata;
	assign mem_rq_mask[SA_C +: SA_C]          = {SA_C{1'b1}};

	/* Sources 2 .. 2+SA_NLANE-1: return reads (SRAM) */
	generate
		for (gl = 0; gl < SA_NLANE; gl = gl + 1) begin : g_mem_rt
			assign mem_rq_v[2 + gl]                          = rt_sram_req[gl];
			assign mem_rq_we[2 + gl]                         = 1'b0;
			assign mem_rq_m[(2 + gl)*2 +: 2]                 = r_rt_m[gl*2 +: 2];
			assign mem_rq_s[(2 + gl)*2 +: 2]                 = r_rt_s[gl*2 +: 2];
			assign mem_rq_a[(2 + gl)*SA_MEM_AW +: SA_MEM_AW] = r_rt_a[gl*SA_MEM_AW +: SA_MEM_AW];
			assign mem_rq_d[(2 + gl)*WORD_W +: WORD_W]       = {WORD_W{1'b0}};
			assign mem_rq_mask[(2 + gl)*SA_C +: SA_C]        = {SA_C{1'b0}};
		end
	endgenerate

	/* Unit SRAM requests (suppressed on kill) */
	assign mem_rq_v[BASE_NRQ + 0]                          = !is_kill && u_ra_req;
	assign mem_rq_we[BASE_NRQ + 0]                         = 1'b0;
	assign mem_rq_m[(BASE_NRQ + 0)*2 +: 2]                 = r_ra_m;
	assign mem_rq_s[(BASE_NRQ + 0)*2 +: 2]                 = r_ra_s;
	assign mem_rq_a[(BASE_NRQ + 0)*SA_MEM_AW +: SA_MEM_AW] = r_ra_a;
	assign mem_rq_d[(BASE_NRQ + 0)*WORD_W +: WORD_W]       = {WORD_W{1'b0}};
	assign mem_rq_mask[(BASE_NRQ + 0)*SA_C +: SA_C]        = {SA_C{1'b0}};

	assign mem_rq_v[BASE_NRQ + 1]                          = !is_kill && u_rb_req;
	assign mem_rq_we[BASE_NRQ + 1]                         = 1'b0;
	assign mem_rq_m[(BASE_NRQ + 1)*2 +: 2]                 = r_rb_m;
	assign mem_rq_s[(BASE_NRQ + 1)*2 +: 2]                 = r_rb_s;
	assign mem_rq_a[(BASE_NRQ + 1)*SA_MEM_AW +: SA_MEM_AW] = r_rb_a;
	assign mem_rq_d[(BASE_NRQ + 1)*WORD_W +: WORD_W]       = {WORD_W{1'b0}};
	assign mem_rq_mask[(BASE_NRQ + 1)*SA_C +: SA_C]        = {SA_C{1'b0}};

	assign mem_rq_v[BASE_NRQ + 2]                          = !is_kill && u_r2_v;
	assign mem_rq_we[BASE_NRQ + 2]                         = 1'b0;
	assign mem_rq_m[(BASE_NRQ + 2)*2 +: 2]                 = u_r2_m;
	assign mem_rq_s[(BASE_NRQ + 2)*2 +: 2]                 = u_r2_s;
	assign mem_rq_a[(BASE_NRQ + 2)*SA_MEM_AW +: SA_MEM_AW] = u_r2_a;
	assign mem_rq_d[(BASE_NRQ + 2)*WORD_W +: WORD_W]       = {WORD_W{1'b0}};
	assign mem_rq_mask[(BASE_NRQ + 2)*SA_C +: SA_C]        = {SA_C{1'b0}};

	assign mem_rq_v[BASE_NRQ + 3]                          = !is_kill && u_w1_v;
	assign mem_rq_we[BASE_NRQ + 3]                         = 1'b1;
	assign mem_rq_m[(BASE_NRQ + 3)*2 +: 2]                 = u_w1_m;
	assign mem_rq_s[(BASE_NRQ + 3)*2 +: 2]                 = u_w1_s;
	assign mem_rq_a[(BASE_NRQ + 3)*SA_MEM_AW +: SA_MEM_AW] = u_w1_a;
	assign mem_rq_d[(BASE_NRQ + 3)*WORD_W +: WORD_W]       = {SA_C{u_w1_d}};
	assign mem_rq_mask[(BASE_NRQ + 3)*SA_C +: SA_C]        = w1_row_oh;

	assign mem_rq_v[BASE_NRQ + 4]                          = !is_kill && u_w2_v;
	assign mem_rq_we[BASE_NRQ + 4]                         = 1'b1;
	assign mem_rq_m[(BASE_NRQ + 4)*2 +: 2]                 = u_w2_m;
	assign mem_rq_s[(BASE_NRQ + 4)*2 +: 2]                 = u_w2_s;
	assign mem_rq_a[(BASE_NRQ + 4)*SA_MEM_AW +: SA_MEM_AW] = u_w2_a;
	assign mem_rq_d[(BASE_NRQ + 4)*WORD_W +: WORD_W]       = {SA_C{u_w2_d}};
	assign mem_rq_mask[(BASE_NRQ + 4)*SA_C +: SA_C]        = w2_row_oh;

	wire [NER*EW-1:0]    mem_ex_ra;
	wire [NER*EXP_W-1:0] mem_ex_rd;
	assign mem_ex_ra[0 +: EW] = r_fd_n;
	generate
		for (gl = 0; gl < SA_NLANE; gl = gl + 1) begin : g_ex_rt
			assign mem_ex_ra[(1 + gl)*EW +: EW] = r_rt_a[gl*SA_MEM_AW +: EW];
		end
	endgenerate

	wire u_e1_en = tok_ok && !is_kill && u_e1_v;
	wire u_e2_en = tok_ok && !is_kill && u_e2_v;
	wire ld_e_en = is_load && r_ev;

	wire             mem_ex_wv   = ld_e_en || u_e1_en || u_e2_en;
	wire [EW-1:0]    mem_ex_wa   = ld_e_en ? r_en : (u_e1_en ? u_e1_n : u_e2_n);
	wire [SA_C-1:0]  mem_ex_wen  = ld_e_en ? {SA_C{1'b1}} : (u_e1_en ? e1_row_oh : e2_row_oh);
	wire [SA_C-1:0]  mem_ex_wclr = ld_e_en ? {SA_C{r_eclr}} :
		(u_e1_en ? (u_e1_clr ? e1_row_oh : {SA_C{1'b0}}) :
		           (u_e2_clr ? e2_row_oh : {SA_C{1'b0}}));
	wire [EXP_W-1:0] mem_ex_wd   = ld_e_en ? load_wexp :
		(u_e1_en ? {SA_C{u_e1_max ? u_e1_e : 5'd1}} :
		           {SA_C{u_e2_max ? u_e2_e : 5'd1}});

	wire [SA_NMEM*SA_MACC*WORD_W-1:0] mem_q;

	ttb_tile_mem #(
		.SA_C(SA_C),
		.TTB_FR(TTB_FR),
		.SA_MACC(SA_MACC),
		.SA_NMEM(SA_NMEM),
		.SA_MEM_AW(SA_MEM_AW),
		.SA_NEXP(SA_NEXP),
		.NRQ(NRQ),
		.NER(NER)
	) u_mem (
		.clk_a   (clk_a),
		.clk_f   (clk_f),
		.rst_n   (rst_n),
		.beat    (beat),
		.adv     (r_v),
		.rq_ok   (tok_ok),
		.rq_v    (mem_rq_v),
		.rq_we   (mem_rq_we),
		.rq_m    (mem_rq_m),
		.rq_s    (mem_rq_s),
		.rq_a    (mem_rq_a),
		.rq_d    (mem_rq_d),
		.rq_mask (mem_rq_mask),
		.q       (mem_q),
		.ex_ra   (mem_ex_ra),
		.ex_rd   (mem_ex_rd),
		.ex_wv   (mem_ex_wv),
		.ex_wa   (mem_ex_wa),
		.ex_wen  (mem_ex_wen),
		.ex_wclr (mem_ex_wclr),
		.ex_wd   (mem_ex_wd),
		.clr_all (clr_all)
	);

	/* --------------------------------------------------------------------
	 * ttb_feed
	 * -------------------------------------------------------------------- */
	wire               feed_x_v;
	wire [SA_C-1:0]    feed_x_sign;
	wire [SA_C*11-1:0] feed_x_sig;
	wire [SA_C*6-1:0]  feed_x_sh;
	wire [EXP_W-1:0]   feed_rowexp;

	ttb_feed #(
		.SA_C(SA_C),
		.SA_NMEM(SA_NMEM),
		.SA_MACC(SA_MACC),
		.SA_LF(SA_LF)
	) u_feed (
		.clk    (clk_a),
		.rst_n  (rst_n),
		.adv    (r_v),
		.kill   (clr_sums),
		.rd_v   (tok_ok && r_fd_v),
		.rd_m   (r_fd_m),
		.rd_s   (r_fd_s),
		.rd_exp (mem_ex_rd[0 +: EXP_W]),
		.q      (mem_q),
		.x_v    (feed_x_v),
		.x_sign (feed_x_sign),
		.x_sig  (feed_x_sig),
		.x_sh   (feed_x_sh),
		.rowexp (feed_rowexp)
	);

	/* --------------------------------------------------------------------
	 * SA_C x SA_C PE array and per-column delay lines
	 * -------------------------------------------------------------------- */
	wire [1:0] pe_op_tok = is_mac ? PE_MAC :
	                       is_drn ? PE_DRN : PE_NOP;

	reg [1:0] dl_op [1:SA_C-1];
	reg [3:0] dl_sh [1:SA_C-1];
	reg [5:0] dl_g  [1:SA_C-1];

	integer di_op;
	always @(posedge clk_a or negedge rst_n) begin
		if (!rst_n) begin
			for (di_op = 1; di_op < SA_C; di_op = di_op + 1)
				dl_op[di_op] <= PE_NOP;
		end else if (r_v) begin
			if (clr_sums) begin
				for (di_op = 1; di_op < SA_C; di_op = di_op + 1)
					dl_op[di_op] <= PE_NOP;
			end else begin
				dl_op[1] <= pe_op_tok;
				for (di_op = 2; di_op < SA_C; di_op = di_op + 1)
					dl_op[di_op] <= dl_op[di_op - 1];
			end
		end
	end

	integer di_dat;
	always @(posedge clk_a) begin
		if (r_v) begin
			dl_sh[1] <= r_sh;
			dl_g[1]  <= r_g;
			for (di_dat = 2; di_dat < SA_C; di_dat = di_dat + 1) begin
				dl_sh[di_dat] <= dl_sh[di_dat - 1];
				dl_g[di_dat]  <= dl_g[di_dat - 1];
			end
		end
	end

	wire [1:0]  col_op [0:SA_C-1];
	wire [3:0]  col_sh [0:SA_C-1];
	wire [5:0]  col_g  [0:SA_C-1];
	wire [18:0] col_w  [0:SA_C-1];

	genvar gj;
	generate
		for (gj = 0; gj < SA_C; gj = gj + 1) begin : g_col_dl
			if (gj == 0) begin : g_col0
				assign col_op[0] = clr_sums ? PE_CLR : pe_op_tok;
				assign col_sh[0] = r_sh;
				assign col_g[0]  = r_g;
				assign col_w[0]  = r_col[0 +: 19];
			end else begin : g_colj
				assign col_op[gj] = clr_sums ? PE_CLR : dl_op[gj];
				assign col_sh[gj] = dl_sh[gj];
				assign col_g[gj]  = dl_g[gj];

				reg [18:0] col_dl [1:gj];
				integer ci;
				always @(posedge clk_a) begin
					if (r_v) begin
						col_dl[1] <= r_col[gj*19 +: 19];
						for (ci = 2; ci <= gj; ci = ci + 1)
							col_dl[ci] <= col_dl[ci - 1];
					end
				end
				assign col_w[gj] = col_dl[gj];
			end
		end
	endgenerate

	wire [SA_C*SA_C*SA_ACC_W-1:0] pe_acc;

	generate
		for (gr = 0; gr < SA_C; gr = gr + 1) begin : g_pe_row
			wire        x_sign_c [0:SA_C];
			wire [10:0] x_sig_c  [0:SA_C];
			wire [5:0]  x_sh_c   [0:SA_C];

			assign x_sign_c[0] = feed_x_v ? feed_x_sign[gr]         : 1'b0;
			assign x_sig_c[0]  = feed_x_v ? feed_x_sig[gr*11 +: 11] : 11'd0;
			assign x_sh_c[0]   = feed_x_v ? feed_x_sh[gr*6 +: 6]    : 6'd0;

			for (gj = 0; gj < SA_C; gj = gj + 1) begin : g_pe_col
				localparam integer PE_HAS_XO = (gj < SA_C - 1) ? 1 : 0;
				wire [18:0] col_j = col_w[gj];
				ttb_pe #(
					.SA_ACC_W(SA_ACC_W),
					.HAS_XO  (PE_HAS_XO)
				) u_pe (
					.clk     (clk_a),
					.rst_n   (rst_n),
					.adv     (r_v),
					.op      (col_op[gj]),
					.x_sign  (x_sign_c[gj]),
					.x_sig   (x_sig_c[gj]),
					.x_sh    (x_sh_c[gj]),
					.w_sign  (col_j[18]),
					.w_sig   (col_j[17:6]),
					.w_sh    (col_j[5:0]),
					.tok_sh  (col_sh[gj]),
					.g       (col_g[gj]),
					.acc     (pe_acc[(gj * SA_C + gr) * SA_ACC_W +: SA_ACC_W]),
					.xo_sign (x_sign_c[gj + 1]),
					.xo_sig  (x_sig_c[gj + 1]),
					.xo_sh   (x_sh_c[gj + 1])
				);
			end

			/* verilator lint_off UNUSEDSIGNAL */
			wire unused_xo_last = &{1'b0, x_sign_c[SA_C], x_sig_c[SA_C], x_sh_c[SA_C]};
			/* verilator lint_on UNUSEDSIGNAL */
		end
	endgenerate

	/* --------------------------------------------------------------------
	 * ttb_drain
	 * -------------------------------------------------------------------- */
	wire u_v_in = tok_ok && !is_kill && u_f_o;

	ttb_drain #(
		.SA_C(SA_C),
		.SA_ACC_W(SA_ACC_W)
	) u_drain (
		.clk    (clk_a),
		.rst_n  (rst_n),
		.adv    (r_v),
		.kill   (clr_sums),
		.drn    (is_drn),
		.first  (r_cexp),
		.g      (r_g),
		.colv   (r_col),
		.rowexp (feed_rowexp),
		.acc    (pe_acc),
		.u_v    (u_v_in),
		.u_ud   (u_ud_raw),
		.u_idx  (u_idx_raw),
		.ux_v   (ux_v),
		.ux_s   (ux_s),
		.ux_e   (ux_e)
	);

	/* --------------------------------------------------------------------
	 * ttb_unit
	 * -------------------------------------------------------------------- */
	wire        cw_v   = is_const;
	wire        cw_tab = r_x[0];
	wire [9:0]  cw_a   = r_col[2*19 +: 10];
	wire [31:0] cw_d   = {r_col[1*19 +: 13], r_col[0*19 +: 19]};

	ttb_unit #(
		.SA_C      (SA_C),
		.SA_NT     (SA_NT),
		.SA_NGRP   (SA_NGRP),
		.SA_NCONST (SA_NCONST),
		.SA_MEM_AW (SA_MEM_AW),
		.SA_NEXP   (SA_NEXP),
		.SA_ACC_W  (SA_ACC_W),
		.SA_MACC   (SA_MACC),
		.SA_NMEM   (SA_NMEM),
		.SA_LD     (SA_LD),
		.SA_LDIV   (SA_LDIV)
	) u_unit (
		.clk_a   (clk_a),
		.rst_n   (rst_n),
		.tile_id (tile_id),
		.ntok    (ntok),
		.adv     (r_v),
		.kill    (is_kill),
		.clr_all (clr_all),
		.f_o     (u_f_o),
		.f_v     (u_v_in),
		.ud      (u_ud_raw),
		.idx     (u_idx_raw),
		.op      (r_u_op),
		.fl      (r_u_fl),
		.grp     (r_u_grp),
		.ra_v    (r_ra_v),
		.ra_m    (r_ra_m),
		.ra_s    (r_ra_s),
		.ra_a    (r_ra_a),
		.rb_v    (r_rb_v),
		.rb_m    (r_rb_m),
		.rb_s    (r_rb_s),
		.w_v     (r_w_v),
		.w_m     (r_w_m),
		.w_s     (r_w_s),
		.w_a     (r_w_a),
		.ev      (r_u_ev),
		.en      (r_u_en),
		.eclr    (r_u_eclr),
		.c0      (r_c0),
		.c1      (r_c1),
		.c2      (r_c2),
		.c3      (r_c3),
		.key     (r_key),
		.word    (load_wdata),
		.ux_s    (ux_s),
		.ux_e    (ux_e),
		.q       (mem_q),
		.cw_v    (cw_v),
		.cw_tab  (cw_tab),
		.cw_a    (cw_a),
		.cw_d    (cw_d),
		.bad     (u_bad),
		.r2_v    (u_r2_v),
		.r2_m    (u_r2_m),
		.r2_s    (u_r2_s),
		.r2_a    (u_r2_a),
		.w1_v    (u_w1_v),
		.w1_m    (u_w1_m),
		.w1_s    (u_w1_s),
		.w1_a    (u_w1_a),
		.w1_row  (u_w1_row),
		.w1_d    (u_w1_d),
		.w2_v    (u_w2_v),
		.w2_m    (u_w2_m),
		.w2_s    (u_w2_s),
		.w2_a    (u_w2_a),
		.w2_row  (u_w2_row),
		.w2_d    (u_w2_d),
		.e1_v    (u_e1_v),
		.e1_n    (u_e1_n),
		.e1_row  (u_e1_row),
		.e1_clr  (u_e1_clr),
		.e1_max  (u_e1_max),
		.e1_e    (u_e1_e),
		.e2_v    (u_e2_v),
		.e2_n    (u_e2_n),
		.e2_row  (u_e2_row),
		.e2_clr  (u_e2_clr),
		.e2_max  (u_e2_max),
		.e2_e    (u_e2_e),
		.st      (u_st)
	);

	/* --------------------------------------------------------------------
	 * Return-read staging -> ttb_lane (never stalled by bubbles or CLR)
	 * -------------------------------------------------------------------- */
	reg [SA_NLANE-1:0]       rt_p_v;
	reg [1:0]                rt_p_kind [0:SA_NLANE-1];
	reg [SA_NLANE-1:0]       rt_p_exp;
	reg [1:0]                rt_p_m    [0:SA_NLANE-1];
	reg [1:0]                rt_p_s    [0:SA_NLANE-1];
	reg [EXP_W-1:0]          rt_p_exd  [0:SA_NLANE-1];

	integer rl;
	always @(posedge clk_a or negedge rst_n) begin
		if (!rst_n) begin
			rt_p_v <= {SA_NLANE{1'b0}};
		end else begin
			for (rl = 0; rl < SA_NLANE; rl = rl + 1)
				rt_p_v[rl] <= tok_ok && rt_match[rl];
		end
	end

	always @(posedge clk_a) begin
		for (rl = 0; rl < SA_NLANE; rl = rl + 1) begin
			if (tok_ok && rt_match[rl]) begin
				rt_p_kind[rl] <= r_rt_kind[rl*2 +: 2];
				rt_p_exp[rl]  <= r_rt_exp[rl];
				rt_p_m[rl]    <= r_rt_m[rl*2 +: 2];
				rt_p_s[rl]    <= r_rt_s[rl*2 +: 2];
				rt_p_exd[rl]  <= mem_ex_rd[(1 + rl)*EXP_W +: EXP_W];
			end
		end
	end

	/* Bridge rt_p_* (clk_a) -> clk_f directly reg-to-reg when TTB_FR >= 2 */
	wire [SA_NLANE-1:0]        ent_load;
	wire [SA_NLANE*2-1:0]      ent_kind;
	wire [SA_NLANE*WORD_W-1:0] ent_data;

	generate
		for (gl = 0; gl < SA_NLANE; gl = gl + 1) begin : g_rt_lane
			wire             use_v;
			wire [1:0]       use_kind;
			wire             use_exp;
			wire [1:0]       use_m;
			wire [1:0]       use_s;
			wire [EXP_W-1:0] use_exd;

			if (TTB_FR == 1) begin : g_rt_fr1
				assign use_v    = rt_p_v[gl];
				assign use_kind = rt_p_kind[gl];
				assign use_exp  = rt_p_exp[gl];
				assign use_m    = rt_p_m[gl];
				assign use_s    = rt_p_s[gl];
				assign use_exd  = rt_p_exd[gl];
			end else begin : g_rt_frmulti
				reg             rt_f_v;
				reg [1:0]       rt_f_kind;
				reg             rt_f_exp;
				reg [1:0]       rt_f_m;
				reg [1:0]       rt_f_s;
				reg [EXP_W-1:0] rt_f_exd;

				always @(posedge clk_f or negedge rst_n) begin
					if (!rst_n)
						rt_f_v <= 1'b0;
					else if (beat == 2'd0)
						rt_f_v <= rt_p_v[gl];
				end

				always @(posedge clk_f) begin
					if (beat == 2'd0) begin
						rt_f_kind <= rt_p_kind[gl];
						rt_f_exp  <= rt_p_exp[gl];
						rt_f_m    <= rt_p_m[gl];
						rt_f_s    <= rt_p_s[gl];
						rt_f_exd  <= rt_p_exd[gl];
					end
				end

				assign use_v    = rt_f_v;
				assign use_kind = rt_f_kind;
				assign use_exp  = rt_f_exp;
				assign use_m    = rt_f_m;
				assign use_s    = rt_f_s;
				assign use_exd  = rt_f_exd;
			end

			wire [WORD_W-1:0] exp_packed;
			for (gr = 0; gr < SA_C; gr = gr + 1) begin : g_exp_pack
				assign exp_packed[gr*16 +: 16] = {11'd0, use_exd[gr*5 +: 5]};
			end

			reg [WORD_W-1:0] q_rt_sel;
			integer mi, si;
			always @(*) begin
				q_rt_sel = {WORD_W{1'b0}};
				for (mi = 0; mi < SA_NMEM; mi = mi + 1) begin
					for (si = 0; si < SA_MACC; si = si + 1) begin
						if (use_m == mi[1:0] && use_s == si[1:0])
							q_rt_sel = mem_q[(mi * SA_MACC + si) * WORD_W +: WORD_W];
					end
				end
			end

			assign ent_load[gl]                   = use_v && (beat == LAST_BEAT);
			assign ent_kind[gl*2 +: 2]            = use_kind;
			assign ent_data[gl*WORD_W +: WORD_W]  = use_exp ? exp_packed : q_rt_sel;
		end
	endgenerate

	wire lane_err;

	ttb_lane #(
		.SA_C(SA_C),
		.TTB_FR(TTB_FR)
	) u_lane (
		.clk       (clk_f),
		.rst_n     (rst_n),
		.beat      (beat),
		.ent_load  (ent_load),
		.ent_kind  (ent_kind),
		.ent_data  (ent_data),
		.dn_i_v    (dn_i_v),
		.dn_i_kind (dn_i_kind),
		.dn_i_data (dn_i_data),
		.dn_o_v    (dn_o_v),
		.dn_o_kind (dn_o_kind),
		.dn_o_data (dn_o_data),
		.up_i_v    (up_i_v),
		.up_i_kind (up_i_kind),
		.up_i_data (up_i_data),
		.up_o_v    (up_o_v),
		.up_o_kind (up_o_kind),
		.up_o_data (up_o_data),
		.err       (lane_err)
	);

	/* --------------------------------------------------------------------
	 * Sticky error and status upward marks (t_err_o, t_stat_o)
	 * -------------------------------------------------------------------- */
	reg       lane_err_lat;
	reg       err_sticky;
	reg [2:0] stat_sticky;
	reg       r_err_o;
	reg [3:0] r_stat_o;

	always @(posedge clk_f or negedge rst_n) begin
		if (!rst_n) begin
			lane_err_lat <= 1'b0;
		end else if (beat == LAST_BEAT) begin
			lane_err_lat <= 1'b0;
		end else if (lane_err) begin
			lane_err_lat <= 1'b1;
		end
	end

	wire sticky_now = err_sticky || lane_err_lat;

	always @(posedge clk_a or negedge rst_n) begin
		if (!rst_n) begin
			err_sticky  <= 1'b0;
			stat_sticky <= 3'd0;
			r_err_o     <= 1'b0;
			r_stat_o    <= 4'd0;
		end else begin
			r_err_o  <= sticky_now || t_err_i;
			r_stat_o <= {1'b0, stat_sticky} | t_stat_i;
			if (is_clr)
				err_sticky <= 1'b0;
			else if (sticky_now || lane_err || tok_err)
				err_sticky <= 1'b1;

			if (is_clr)
				stat_sticky <= 3'd0;
			else if (r_v && !is_kill)
				stat_sticky <= stat_sticky | u_st;
		end
	end

	assign t_err_o  = r_err_o;
	assign t_stat_o = r_stat_o;
endmodule

`default_nettype wire
