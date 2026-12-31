/*
 * Lumiere GPU
 * Copyright (C) 2026 Awe Morris
 *
 * SPDX-License-Identifier: Zlib
 */

/*
 * ttb_array: vertical chain of SA_NT ttb_tile instances.
 *
 * - Token bus flows downward from tile 0 to tile SA_NT - 1.
 * - Read-return lane flows downward from tile 0 (dn_i tied invalid), loops
 *   back at the bottom tile (up_i = dn_o with zero added stages, including
 *   when SA_NT = 1), and flows upward to tile 0's up_o_*.
 * - Upward error/status marks flow from tile SA_NT - 1 (tied 0) to tile 0.
 * - Per-tile unit box outputs ux_v/ux_s/ux_e are packed with tile 0 in LSB.
 */

`timescale 1ns / 1ps
`default_nettype none

module ttb_array #(
	parameter SA_NT     = 2,
	parameter SA_C      = 4,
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
	input  wire [31:0]                                                 ntok,

	/* Token bus into tile 0 */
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

	/* Tile 0 upward return lane output */
	output wire                                                        up_o_v,
	output wire [1:0]                                                  up_o_kind,
	output wire [SA_C*16-1:0]                                          up_o_data,

	/* Tile 0 upward marks */
	output wire                                                        t_err_o,
	output wire [3:0]                                                  t_stat_o,

	/* Per-tile unit box outputs (tile 0 in LSB) */
	output wire [SA_NT-1:0]                                            ux_v,
	output wire [SA_NT*SA_ACC_W-1:0]                                   ux_s,
	output wire [SA_NT*18-1:0]                                         ux_e
);
	localparam integer SA_NLANE    = (TTB_FR == 1) ? 1 : 2;
	localparam integer CW          = $clog2(SA_C);
	localparam integer IW          = 2 * CW;
	localparam integer UW          = 2 + IW;
	localparam integer EW          = (SA_NEXP <= 1) ? 1 : $clog2(SA_NEXP);
	localparam integer WORD_W      = SA_C * 16;
	localparam integer NSLOTS      = SA_MACC * SA_NMEM;
	localparam integer FR_MOD_MACC = TTB_FR % SA_MACC;

	generate
		if ((SA_NT < 1 || SA_NT > 255) ||
		    (SA_C != 4 && SA_C != 8 && SA_C != 16) ||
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
			ttb_invalid_array_param u_invalid_array_param();
		end
	endgenerate

	/* Inter-tile token bus wires (0 = top input, SA_NT = bottom unused output) */
	/* verilator lint_off UNUSEDSIGNAL */
	wire                          tb_v       [0:SA_NT];
	wire [2:0]                    tb_op      [0:SA_NT];
	wire [5:0]                    tb_g       [0:SA_NT];
	wire [3:0]                    tb_sh      [0:SA_NT];
	wire                          tb_cexp    [0:SA_NT];
	wire [7:0]                    tb_tile    [0:SA_NT];
	wire [1:0]                    tb_x       [0:SA_NT];
	wire [1:0]                    tb_m       [0:SA_NT];
	wire [1:0]                    tb_s       [0:SA_NT];
	wire [SA_MEM_AW-1:0]          tb_a       [0:SA_NT];
	wire                          tb_ev      [0:SA_NT];
	wire [EW-1:0]                 tb_en      [0:SA_NT];
	wire                          tb_eclr    [0:SA_NT];
	wire [SA_C*19-1:0]            tb_col     [0:SA_NT];
	wire                          tb_fd_v    [0:SA_NT];
	wire [1:0]                    tb_fd_m    [0:SA_NT];
	wire [1:0]                    tb_fd_s    [0:SA_NT];
	wire [SA_MEM_AW-1:0]          tb_fd_a    [0:SA_NT];
	wire [EW-1:0]                 tb_fd_n    [0:SA_NT];
	wire [UW-1:0]                 tb_u       [0:SA_NT];
	wire [SA_NLANE-1:0]           tb_rt_v    [0:SA_NT];
	wire [SA_NLANE*8-1:0]         tb_rt_tile [0:SA_NT];
	wire [SA_NLANE*2-1:0]         tb_rt_kind [0:SA_NT];
	wire [SA_NLANE-1:0]           tb_rt_exp  [0:SA_NT];
	wire [SA_NLANE*2-1:0]         tb_rt_m    [0:SA_NT];
	wire [SA_NLANE*2-1:0]         tb_rt_s    [0:SA_NT];
	wire [SA_NLANE*SA_MEM_AW-1:0] tb_rt_a    [0:SA_NT];
	wire [3:0]                    tb_u_op    [0:SA_NT];
	wire [3:0]                    tb_u_fl    [0:SA_NT];
	wire [5:0]                    tb_u_grp   [0:SA_NT];
	wire                          tb_ra_v    [0:SA_NT];
	wire [1:0]                    tb_ra_m    [0:SA_NT];
	wire [1:0]                    tb_ra_s    [0:SA_NT];
	wire [SA_MEM_AW-1:0]          tb_ra_a    [0:SA_NT];
	wire                          tb_rb_v    [0:SA_NT];
	wire [1:0]                    tb_rb_m    [0:SA_NT];
	wire [1:0]                    tb_rb_s    [0:SA_NT];
	wire [SA_MEM_AW-1:0]          tb_rb_a    [0:SA_NT];
	wire                          tb_w_v     [0:SA_NT];
	wire [1:0]                    tb_w_m     [0:SA_NT];
	wire [1:0]                    tb_w_s     [0:SA_NT];
	wire [SA_MEM_AW-1:0]          tb_w_a     [0:SA_NT];
	wire                          tb_u_ev    [0:SA_NT];
	wire [EW-1:0]                 tb_u_en    [0:SA_NT];
	wire                          tb_u_eclr  [0:SA_NT];
	wire [7:0]                    tb_c0      [0:SA_NT];
	wire [7:0]                    tb_c1      [0:SA_NT];
	wire [7:0]                    tb_c2      [0:SA_NT];
	wire [7:0]                    tb_c3      [0:SA_NT];
	wire [15:0]                   tb_key     [0:SA_NT];
	/* verilator lint_on UNUSEDSIGNAL */

	assign tb_v[0]       = i_v;
	assign tb_op[0]      = i_op;
	assign tb_g[0]       = i_g;
	assign tb_sh[0]      = i_sh;
	assign tb_cexp[0]    = i_cexp;
	assign tb_tile[0]    = i_tile;
	assign tb_x[0]       = i_x;
	assign tb_m[0]       = i_m;
	assign tb_s[0]       = i_s;
	assign tb_a[0]       = i_a;
	assign tb_ev[0]      = i_ev;
	assign tb_en[0]      = i_en;
	assign tb_eclr[0]    = i_eclr;
	assign tb_col[0]     = i_col;
	assign tb_fd_v[0]    = i_fd_v;
	assign tb_fd_m[0]    = i_fd_m;
	assign tb_fd_s[0]    = i_fd_s;
	assign tb_fd_a[0]    = i_fd_a;
	assign tb_fd_n[0]    = i_fd_n;
	assign tb_u[0]       = i_u;
	assign tb_rt_v[0]    = i_rt_v;
	assign tb_rt_tile[0] = i_rt_tile;
	assign tb_rt_kind[0] = i_rt_kind;
	assign tb_rt_exp[0]  = i_rt_exp;
	assign tb_rt_m[0]    = i_rt_m;
	assign tb_rt_s[0]    = i_rt_s;
	assign tb_rt_a[0]    = i_rt_a;
	assign tb_u_op[0]    = i_u_op;
	assign tb_u_fl[0]    = i_u_fl;
	assign tb_u_grp[0]   = i_u_grp;
	assign tb_ra_v[0]    = i_ra_v;
	assign tb_ra_m[0]    = i_ra_m;
	assign tb_ra_s[0]    = i_ra_s;
	assign tb_ra_a[0]    = i_ra_a;
	assign tb_rb_v[0]    = i_rb_v;
	assign tb_rb_m[0]    = i_rb_m;
	assign tb_rb_s[0]    = i_rb_s;
	assign tb_rb_a[0]    = i_rb_a;
	assign tb_w_v[0]     = i_w_v;
	assign tb_w_m[0]     = i_w_m;
	assign tb_w_s[0]     = i_w_s;
	assign tb_w_a[0]     = i_w_a;
	assign tb_u_ev[0]    = i_u_ev;
	assign tb_u_en[0]    = i_u_en;
	assign tb_u_eclr[0]  = i_u_eclr;
	assign tb_c0[0]      = i_c0;
	assign tb_c1[0]      = i_c1;
	assign tb_c2[0]      = i_c2;
	assign tb_c3[0]      = i_c3;
	assign tb_key[0]     = i_key;

	/* Downward and upward lane chains */
	wire              dn_v    [0:SA_NT];
	wire [1:0]        dn_kind [0:SA_NT];
	wire [WORD_W-1:0] dn_data [0:SA_NT];

	wire              up_v    [0:SA_NT];
	wire [1:0]        up_kind [0:SA_NT];
	wire [WORD_W-1:0] up_data [0:SA_NT];

	assign dn_v[0]    = 1'b0;
	assign dn_kind[0] = 2'd0;
	assign dn_data[0] = {WORD_W{1'b0}};

	/* Bottom turnaround: up_i of tile SA_NT-1 = dn_o of tile SA_NT-1 */
	assign up_v[SA_NT]    = dn_v[SA_NT];
	assign up_kind[SA_NT] = dn_kind[SA_NT];
	assign up_data[SA_NT] = dn_data[SA_NT];

	assign up_o_v    = up_v[0];
	assign up_o_kind = up_kind[0];
	assign up_o_data = up_data[0];

	/* Upward error/status chain */
	wire       err_c  [0:SA_NT];
	wire [3:0] stat_c [0:SA_NT];

	assign err_c[SA_NT]  = 1'b0;
	assign stat_c[SA_NT] = 4'd0;

	assign t_err_o  = err_c[0];
	assign t_stat_o = stat_c[0];

	genvar gt;
	generate
		for (gt = 0; gt < SA_NT; gt = gt + 1) begin : g_tile
			localparam [7:0] TID = gt[7:0];
			ttb_tile #(
				.SA_C(SA_C),
				.SA_NT(SA_NT),
				.SA_ACC_W(SA_ACC_W),
				.TTB_FR(TTB_FR),
				.SA_MACC(SA_MACC),
				.SA_NMEM(SA_NMEM),
				.SA_MEM_AW(SA_MEM_AW),
				.SA_NGRP(SA_NGRP),
				.SA_NEXP(SA_NEXP),
				.SA_NCONST(SA_NCONST),
				.SA_LF(SA_LF),
				.SA_LD(SA_LD),
				.SA_LDIV(SA_LDIV)
			) u_tile (
				.clk_a     (clk_a),
				.clk_f     (clk_f),
				.rst_n     (rst_n),
				.beat      (beat),
				.tile_id   (TID),
				.ntok      (ntok),
				.i_v       (tb_v[gt]),
				.i_op      (tb_op[gt]),
				.i_g       (tb_g[gt]),
				.i_sh      (tb_sh[gt]),
				.i_cexp    (tb_cexp[gt]),
				.i_tile    (tb_tile[gt]),
				.i_x       (tb_x[gt]),
				.i_m       (tb_m[gt]),
				.i_s       (tb_s[gt]),
				.i_a       (tb_a[gt]),
				.i_ev      (tb_ev[gt]),
				.i_en      (tb_en[gt]),
				.i_eclr    (tb_eclr[gt]),
				.i_col     (tb_col[gt]),
				.i_fd_v    (tb_fd_v[gt]),
				.i_fd_m    (tb_fd_m[gt]),
				.i_fd_s    (tb_fd_s[gt]),
				.i_fd_a    (tb_fd_a[gt]),
				.i_fd_n    (tb_fd_n[gt]),
				.i_u       (tb_u[gt]),
				.i_rt_v    (tb_rt_v[gt]),
				.i_rt_tile (tb_rt_tile[gt]),
				.i_rt_kind (tb_rt_kind[gt]),
				.i_rt_exp  (tb_rt_exp[gt]),
				.i_rt_m    (tb_rt_m[gt]),
				.i_rt_s    (tb_rt_s[gt]),
				.i_rt_a    (tb_rt_a[gt]),
				.i_u_op    (tb_u_op[gt]),
				.i_u_fl    (tb_u_fl[gt]),
				.i_u_grp   (tb_u_grp[gt]),
				.i_ra_v    (tb_ra_v[gt]),
				.i_ra_m    (tb_ra_m[gt]),
				.i_ra_s    (tb_ra_s[gt]),
				.i_ra_a    (tb_ra_a[gt]),
				.i_rb_v    (tb_rb_v[gt]),
				.i_rb_m    (tb_rb_m[gt]),
				.i_rb_s    (tb_rb_s[gt]),
				.i_rb_a    (tb_rb_a[gt]),
				.i_w_v     (tb_w_v[gt]),
				.i_w_m     (tb_w_m[gt]),
				.i_w_s     (tb_w_s[gt]),
				.i_w_a     (tb_w_a[gt]),
				.i_u_ev    (tb_u_ev[gt]),
				.i_u_en    (tb_u_en[gt]),
				.i_u_eclr  (tb_u_eclr[gt]),
				.i_c0      (tb_c0[gt]),
				.i_c1      (tb_c1[gt]),
				.i_c2      (tb_c2[gt]),
				.i_c3      (tb_c3[gt]),
				.i_key     (tb_key[gt]),
				.o_v       (tb_v[gt + 1]),
				.o_op      (tb_op[gt + 1]),
				.o_g       (tb_g[gt + 1]),
				.o_sh      (tb_sh[gt + 1]),
				.o_cexp    (tb_cexp[gt + 1]),
				.o_tile    (tb_tile[gt + 1]),
				.o_x       (tb_x[gt + 1]),
				.o_m       (tb_m[gt + 1]),
				.o_s       (tb_s[gt + 1]),
				.o_a       (tb_a[gt + 1]),
				.o_ev      (tb_ev[gt + 1]),
				.o_en      (tb_en[gt + 1]),
				.o_eclr    (tb_eclr[gt + 1]),
				.o_col     (tb_col[gt + 1]),
				.o_fd_v    (tb_fd_v[gt + 1]),
				.o_fd_m    (tb_fd_m[gt + 1]),
				.o_fd_s    (tb_fd_s[gt + 1]),
				.o_fd_a    (tb_fd_a[gt + 1]),
				.o_fd_n    (tb_fd_n[gt + 1]),
				.o_u       (tb_u[gt + 1]),
				.o_rt_v    (tb_rt_v[gt + 1]),
				.o_rt_tile (tb_rt_tile[gt + 1]),
				.o_rt_kind (tb_rt_kind[gt + 1]),
				.o_rt_exp  (tb_rt_exp[gt + 1]),
				.o_rt_m    (tb_rt_m[gt + 1]),
				.o_rt_s    (tb_rt_s[gt + 1]),
				.o_rt_a    (tb_rt_a[gt + 1]),
				.o_u_op    (tb_u_op[gt + 1]),
				.o_u_fl    (tb_u_fl[gt + 1]),
				.o_u_grp   (tb_u_grp[gt + 1]),
				.o_ra_v    (tb_ra_v[gt + 1]),
				.o_ra_m    (tb_ra_m[gt + 1]),
				.o_ra_s    (tb_ra_s[gt + 1]),
				.o_ra_a    (tb_ra_a[gt + 1]),
				.o_rb_v    (tb_rb_v[gt + 1]),
				.o_rb_m    (tb_rb_m[gt + 1]),
				.o_rb_s    (tb_rb_s[gt + 1]),
				.o_rb_a    (tb_rb_a[gt + 1]),
				.o_w_v     (tb_w_v[gt + 1]),
				.o_w_m     (tb_w_m[gt + 1]),
				.o_w_s     (tb_w_s[gt + 1]),
				.o_w_a     (tb_w_a[gt + 1]),
				.o_u_ev    (tb_u_ev[gt + 1]),
				.o_u_en    (tb_u_en[gt + 1]),
				.o_u_eclr  (tb_u_eclr[gt + 1]),
				.o_c0      (tb_c0[gt + 1]),
				.o_c1      (tb_c1[gt + 1]),
				.o_c2      (tb_c2[gt + 1]),
				.o_c3      (tb_c3[gt + 1]),
				.o_key     (tb_key[gt + 1]),
				.dn_i_v    (dn_v[gt]),
				.dn_i_kind (dn_kind[gt]),
				.dn_i_data (dn_data[gt]),
				.dn_o_v    (dn_v[gt + 1]),
				.dn_o_kind (dn_kind[gt + 1]),
				.dn_o_data (dn_data[gt + 1]),
				.up_i_v    (up_v[gt + 1]),
				.up_i_kind (up_kind[gt + 1]),
				.up_i_data (up_data[gt + 1]),
				.up_o_v    (up_v[gt]),
				.up_o_kind (up_kind[gt]),
				.up_o_data (up_data[gt]),
				.t_err_i   (err_c[gt + 1]),
				.t_stat_i  (stat_c[gt + 1]),
				.t_err_o   (err_c[gt]),
				.t_stat_o  (stat_c[gt]),
				.ux_v      (ux_v[gt]),
				.ux_s      (ux_s[gt*SA_ACC_W +: SA_ACC_W]),
				.ux_e      (ux_e[gt*18 +: 18])
			);
		end
	endgenerate
endmodule

`default_nettype wire
