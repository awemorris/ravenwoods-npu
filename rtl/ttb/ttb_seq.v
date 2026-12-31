/*
 * Lumiere GPU
 * Copyright (C) 2026 Awe Morris
 *
 * SPDX-License-Identifier: Zlib
 */

/*
 * ttb_seq: single-clock (TTB_FR = 1) plan sequencer.
 */

`timescale 1ns / 1ps
`default_nettype none

module ttb_seq #(
	parameter SA_C       = 8,
	parameter SA_NT      = 1,
	parameter SA_ACC_W   = 61,
	parameter TTB_FR     = 1,
	parameter SA_MACC    = 1,
	parameter SA_NMEM    = 3,
	parameter SA_MEM_AW  = 12,
	parameter SA_NGRP    = 4,
	parameter SA_NEXP    = 64,
	parameter SA_NCONST  = 64,
	parameter SA_LF      = 3,
	parameter SA_LD      = 16,
	parameter SA_LDIV    = 192,
	parameter SA_LR      = 4,
	parameter TTB_PAGE_W = 1024,
	parameter LD_DLY     = 1
) (
	input  wire                                                        clk,
	input  wire                                                        rst_n,
	input  wire                                                        start,
	input  wire                                                        stop,

	input  wire [1:0]                                                  pg_full,
	input  wire                                                        pg_none,
	output reg  [1:0]                                                  pg_free,

	output reg                                                         sp_re,
	output reg  [$clog2(TTB_PAGE_W):0]                                 sp_addr,
	input  wire [63:0]                                                 sp_q,

	input  wire                                                        ld_w_ok,
	input  wire                                                        ld_in_ok,
	input  wire                                                        ld_out_ok,

	/* Token bus */
	output reg                                                         t_v,
	output reg  [2:0]                                                  t_op,
	output reg  [5:0]                                                  t_g,
	output reg  [3:0]                                                  t_sh,
	output reg                                                         t_cexp,
	output reg  [7:0]                                                  t_tile,
	output reg  [1:0]                                                  t_x,
	output reg  [1:0]                                                  t_m,
	output reg  [1:0]                                                  t_s,
	output reg  [SA_MEM_AW-1:0]                                        t_a,
	output reg                                                         t_ev,
	output reg  [((SA_NEXP <= 1) ? 1 : $clog2(SA_NEXP))-1:0]           t_en,
	output reg                                                         t_eclr,
	output reg                                                         t_fd_v,
	output reg  [1:0]                                                  t_fd_m,
	output reg  [1:0]                                                  t_fd_s,
	output reg  [SA_MEM_AW-1:0]                                        t_fd_a,
	output reg  [((SA_NEXP <= 1) ? 1 : $clog2(SA_NEXP))-1:0]           t_fd_n,
	output reg  [2+2*$clog2(SA_C)-1:0]                                 t_u,
	output reg  [((TTB_FR == 1) ? 1 : 2)-1:0]                          t_rt_v,
	output reg  [((TTB_FR == 1) ? 1 : 2)*8-1:0]                        t_rt_tile,
	output reg  [((TTB_FR == 1) ? 1 : 2)*2-1:0]                        t_rt_kind,
	output reg  [((TTB_FR == 1) ? 1 : 2)-1:0]                          t_rt_exp,
	output reg  [((TTB_FR == 1) ? 1 : 2)*2-1:0]                        t_rt_m,
	output reg  [((TTB_FR == 1) ? 1 : 2)*2-1:0]                        t_rt_s,
	output reg  [((TTB_FR == 1) ? 1 : 2)*SA_MEM_AW-1:0]                t_rt_a,
	output reg  [3:0]                                                  t_u_op,
	output reg  [3:0]                                                  t_u_fl,
	output reg  [5:0]                                                  t_u_grp,
	output reg                                                         t_ra_v,
	output reg  [1:0]                                                  t_ra_m,
	output reg  [1:0]                                                  t_ra_s,
	output reg  [SA_MEM_AW-1:0]                                        t_ra_a,
	output reg                                                         t_rb_v,
	output reg  [1:0]                                                  t_rb_m,
	output reg  [1:0]                                                  t_rb_s,
	output reg  [SA_MEM_AW-1:0]                                        t_rb_a,
	output reg                                                         t_w_v,
	output reg  [1:0]                                                  t_w_m,
	output reg  [1:0]                                                  t_w_s,
	output reg  [SA_MEM_AW-1:0]                                        t_w_a,
	output reg                                                         t_u_ev,
	output reg  [((SA_NEXP <= 1) ? 1 : $clog2(SA_NEXP))-1:0]           t_u_en,
	output reg                                                         t_u_eclr,
	output reg  [7:0]                                                  t_c0,
	output reg  [7:0]                                                  t_c1,
	output reg  [7:0]                                                  t_c2,
	output reg  [7:0]                                                  t_c3,
	output reg  [15:0]                                                 t_key,

	/* Loader control */
	output reg                                                         ld_v,
	output reg  [2:0]                                                  ld_src,
	output reg  [2:0]                                                  ld_fmt,
	output reg                                                         ld_first,
	output reg                                                         ld_last,
	output reg                                                         ld_rewind,
	output reg                                                         ld_w0_pop,
	output reg                                                         ld_e_pop,
	output reg                                                         ld_e_dst,
	output reg                                                         ld_vmax_clr,
	output reg  [$clog2(SA_C)-1:0]                                     ld_tkey_sel,
	output reg                                                         ld_tkey_first,
	output reg  [1:0]                                                  ld_io,
	output reg  [9:0]                                                  ld_ca,
	output reg                                                         ld_store,

	output reg  [31:0]                                                 ntok,
	output reg                                                         chk_on,
	output reg                                                         done,
	output reg                                                         bad,
	/* verilator lint_off SYMRSVDWORD */
	output reg                                                         short,
	/* verilator lint_on SYMRSVDWORD */
	output reg  [47:0]                                                 n_cyc,
	output reg  [47:0]                                                 n_bub
);
	localparam integer CW       = $clog2(SA_C);
	localparam integer CW1      = CW + 1;
	localparam integer IW       = 2 * CW;
	localparam integer UW       = 2 + IW;
	localparam integer EW       = (SA_NEXP <= 1) ? 1 : $clog2(SA_NEXP);
	localparam integer PW       = $clog2(TTB_PAGE_W);
	localparam integer PW1      = PW + 1;
	localparam integer PW_M3    = PW - 3;
	localparam integer NSLOTS   = SA_MACC * SA_NMEM;

	localparam integer MEM_D    = (1 << SA_MEM_AW);
	localparam integer MAX_C0   = (MEM_D > SA_NEXP) ? MEM_D : SA_NEXP;
	localparam integer MAX_C1   = (MAX_C0 > SA_NGRP) ? MAX_C0 : SA_NGRP;
	localparam integer MAX_C2   = (MAX_C1 > SA_NCONST) ? MAX_C1 : SA_NCONST;
	localparam integer MAX_C3   = (MAX_C2 > 513) ? MAX_C2 : 513;
	localparam integer N_INIT_NOP = 2 * SA_NT + 2 + MAX_C3;
	localparam integer N_END_NOP  = 2 * SA_NT + 2 + SA_LR + SA_LD + SA_LDIV;
	localparam integer CHK_DLY    = 2 * SA_NT + 4 + LD_DLY;
	localparam integer CHK_DLY_M1 = CHK_DLY - 1;

	localparam [2:0] T_NOP   = 3'd0;
	localparam [2:0] T_MAC   = 3'd1;
	localparam [2:0] T_DRN   = 3'd2;
	localparam [2:0] T_CLR   = 3'd3;
	localparam [2:0] T_LOAD  = 3'd4;
	localparam [2:0] T_CONST = 3'd5;

	localparam [1:0] CLR_ALL  = 2'd0;
	localparam [1:0] CLR_SUMS = 2'd1;

	localparam [2:0] SRC_NONE   = 3'd0;
	localparam [2:0] SRC_DRAM   = 3'd1;
	localparam [2:0] SRC_CONST  = 3'd5;
	localparam [2:0] SRC_LOAD   = 3'd6;
	localparam [2:0] SRC_CEXP   = 3'd7;

	localparam [3:0] U_SCORE = 4'd8;
	localparam [3:0] U_ROT   = 4'd12;
	localparam [3:0] U_LSTAT = 4'd14;

	localparam [4:0] OPC_MAC   = 5'd1;
	localparam [4:0] OPC_DRN   = 5'd2;
	localparam [4:0] OPC_NOP   = 5'd3;
	localparam [4:0] OPC_CONST = 5'd4;
	localparam [4:0] OPC_LOAD  = 5'd5;
	localparam [4:0] OPC_POP   = 5'd6;
	localparam [4:0] OPC_NEXT  = 5'd7;
	localparam [4:0] OPC_END   = 5'd8;
	localparam [4:0] OPC_UD    = 5'd9;
	localparam [4:0] OPC_UP    = 5'd10;
	localparam [4:0] OPC_U1    = 5'd11;
	localparam [4:0] OPC_RD    = 5'd12;
	localparam [4:0] OPC_LOOP  = 5'd13;
	localparam [4:0] OPC_ENDL  = 5'd14;
	localparam [4:0] OPC_WAIT  = 5'd15;

	localparam [1:0] K_STORE = 2'd2;

	localparam [2:0] PH_IDLE     = 3'd0;
	localparam [2:0] PH_INIT_CLR = 3'd1;
	localparam [2:0] PH_INIT_NOP = 3'd2;
	localparam [2:0] PH_PLAN     = 3'd3;
	localparam [2:0] PH_END_NOP  = 3'd4;
	localparam [2:0] PH_END_CLR  = 3'd5;
	localparam [2:0] PH_FINISH   = 3'd6;

	localparam [1:0] PS_EMPTY   = 2'd0;
	localparam [1:0] PS_READY   = 2'd1;
	localparam [1:0] PS_ACTIVE  = 2'd2;
	localparam [1:0] PS_FREEING = 2'd3;

	localparam [2:0] TS_WAIT_PAGE = 3'd0;
	localparam [2:0] TS_FETCH_HD  = 3'd1;
	localparam [2:0] TS_FETCH_EXT = 3'd2;
	localparam [2:0] TS_SETUP     = 3'd3;
	localparam [2:0] TS_MUL_OFF   = 3'd4;
	localparam [2:0] TS_EMIT      = 3'd5;
	localparam [2:0] TS_NOP_CALC  = 3'd6;
	localparam [2:0] TS_DONE_PAGE = 3'd7;

	localparam [1:0] WHO_HDR = 2'd0;
	localparam [1:0] WHO_TOK = 2'd1;
	localparam [1:0] WHO_UOP = 2'd2;
	localparam [1:0] WHO_RET = 2'd3;

	generate
		if ((TTB_FR != 1) ||
		    (SA_C != 4 && SA_C != 8 && SA_C != 16) ||
		    (SA_NT < 1 || SA_NT > 255) ||
		    (SA_ACC_W < 48 || SA_ACC_W > 80) ||
		    (SA_MACC != 1) ||
		    (SA_NMEM < 1 || SA_NMEM > 3 || NSLOTS < 3) ||
		    (SA_MEM_AW < 1 || SA_MEM_AW > 20) ||
		    (SA_NGRP < 1 || SA_NGRP > 64) ||
		    (SA_NEXP < 1 || SA_NEXP > 1024 || EW > SA_MEM_AW) ||
		    (SA_NCONST < 1 || SA_NCONST > 256) ||
		    (SA_LF < 1 || SA_LF > 255) ||
		    (SA_LD > 255 || SA_LDIV > 255 || SA_LR > 255) ||
		    (TTB_PAGE_W < 16 || TTB_PAGE_W > 65535) ||
		    (LD_DLY < 1)) begin : g_bad_param
			ttb_invalid_seq_param u_invalid_seq_param();
		end
	endgenerate

	/* Top-level job state */
	reg [1:0]  pl_bad;
	reg [2:0]  phase;
	reg        running;
	reg [20:0] ph_cnt;
	reg        chk_armed;
	reg [11:0] chk_cnt;

	reg [47:0] p_idx;
	reg [47:0] n_idx;
	reg        n_valid;

	/* Plane lifecycle and page metadata */
	reg [1:0]  pstate      [0:1];
	reg [15:0] pl_tok_s    [0:1];
	reg [15:0] pl_tok_e    [0:1];
	reg [15:0] pl_uop_s    [0:1];
	reg [15:0] pl_uop_e    [0:1];
	reg [15:0] pl_ret_s    [0:1];
	reg [15:0] pl_ret_e    [0:1];
	reg        pg_x_v      [0:1];
	reg [47:0] pg_x        [0:1];
	reg        pg_is_end   [0:1];

	reg        seen_page0;
	reg        hdr_busy;
	reg        hdr_pl;
	reg        hdr_first;
	reg [2:0]  hdr_req_i;
	reg [2:0]  hdr_rcv_i;
	reg [1:0]  sp_rr;

	reg        sp_d0_v;
	reg [1:0]  sp_d0_who;
	reg        sp_d1_v;
	reg [1:0]  sp_d1_who;

	reg        tok_plane;
	reg        ur_plane;
	reg [47:0] ur_start_cur;
	reg        tok_ended;
	reg [47:0] tok_end_p;

	/* Prefetch FIFOs (8 x 64-bit per track via am_ram_dist) */
	reg [2:0]  pf_tok_wr, pf_tok_rd;
	reg [3:0]  pf_tok_cnt;
	reg [15:0] pf_tok_pc, pf_tok_end;
	reg        pf_tok_pl, pf_tok_act;
	wire [63:0] pf_tok_head;

	reg [2:0]  pf_uop_wr, pf_uop_rd;
	reg [3:0]  pf_uop_cnt;
	reg [15:0] pf_uop_pc, pf_uop_end;
	reg        pf_uop_pl, pf_uop_act;
	wire [63:0] pf_uop_head;

	reg [2:0]  pf_ret_wr, pf_ret_rd;
	reg [3:0]  pf_ret_cnt;
	reg [15:0] pf_ret_pc, pf_ret_end;
	reg        pf_ret_pl, pf_ret_act;
	wire [63:0] pf_ret_head;

	/* TOK expander state */
	reg [2:0]  tk_st;
	reg [15:0] tk_pc;
	reg [47:0] tk_cur;
	reg [1:0]  tk_ldep;
	reg [15:0] tk_lpc  [0:1];
	reg [15:0] tk_lk   [0:1];
	reg [15:0] tk_li   [0:1];
	reg [4:0]  tk_opc;
	reg [7:0]  tk_d;
	reg [11:0] tk_n;
	reg [3:0]  tk_iv;
	/* verilator lint_off UNUSEDSIGNAL */
	reg [34:0] tk_p;
	reg [63:0] tk_ext0, tk_ext1;
	/* verilator lint_on UNUSEDSIGNAL */
	reg [1:0]  tk_egot, tk_eneed;
	reg        tk_out_v;
	reg [47:0] tk_out_t;
	reg [11:0] tk_rem;
	reg        tk_first_item;
	reg        tk_first_iter;
	reg [31:0] tk_addr;
	reg [3:0]  tk_sel;
	reg [9:0]  tk_ca;
	reg [7:0]  tk_toff, tk_tile, tk_tneff;
	reg        tk_jzero;
	reg [1:0]  tk_mph;
	reg [15:0] tk_mcnt;
	reg [31:0] tk_mstep;

	/* UOP expander state */
	reg [2:0]  uo_st;
	reg [15:0] uo_pc;
	reg [47:0] uo_cur;
	reg [1:0]  uo_ldep;
	reg [15:0] uo_lpc  [0:1];
	reg [15:0] uo_lk   [0:1];
	reg [15:0] uo_li   [0:1];
	reg [4:0]  uo_opc;
	reg [11:0] uo_n;
	reg [3:0]  uo_iv;
	/* verilator lint_off UNUSEDSIGNAL */
	reg [34:0] uo_p;
	reg [63:0] uo_ext0, uo_ext1, uo_ext2, uo_ext3;
	/* verilator lint_on UNUSEDSIGNAL */
	reg [2:0]  uo_egot, uo_eneed;
	reg        uo_out_v;
	reg        uo_done_pg;
	reg [47:0] uo_out_t;
	reg        uo_min_v;
	reg [47:0] uo_min_t;
	reg [11:0] uo_rem;
	reg        uo_first_iter;
	reg [31:0] uo_ra_a, uo_rb_a, uo_w_a;
	reg [7:0]  uo_c0, uo_c1, uo_c2, uo_c3;
	reg [15:0] uo_key;
	reg [13:0] uo_q;
	reg [13:0] uo_j;
	reg [1:0]  uo_mph;
	reg [15:0] uo_mcnt;
	reg [31:0] uo_ms_ra, uo_ms_rb, uo_ms_w;

	/* RET expander state */
	reg [2:0]  rt_st;
	reg [15:0] rt_pc;
	reg [47:0] rt_cur;
	reg [1:0]  rt_ldep;
	reg [15:0] rt_lpc  [0:1];
	reg [15:0] rt_lk   [0:1];
	reg [15:0] rt_li   [0:1];
	reg [11:0] rt_n;
	reg [3:0]  rt_iv;
	/* verilator lint_off UNUSEDSIGNAL */
	reg [34:0] rt_p;
	reg [63:0] rt_ext0, rt_ext1;
	/* verilator lint_on UNUSEDSIGNAL */
	reg [1:0]  rt_egot, rt_eneed;
	reg        rt_out_v;
	reg        rt_done_pg;
	reg [47:0] rt_out_t;
	reg        rt_min_v;
	reg [47:0] rt_min_t;
	reg [11:0] rt_rem;
	reg [31:0] rt_addr;
	reg [7:0]  rt_toff, rt_tile, rt_tneff;
	reg [1:0]  rt_mph;
	reg [15:0] rt_mcnt;
	reg [31:0] rt_mstep;

	/* SA_LF-stage TOK delay pipe (index 0 = oldest, SA_LF-1 = newest) */
	reg                pp_v       [0:SA_LF-1];
	reg [2:0]          pp_op      [0:SA_LF-1];
	reg [5:0]          pp_g       [0:SA_LF-1];
	reg [3:0]          pp_sh      [0:SA_LF-1];
	reg                pp_cexp    [0:SA_LF-1];
	reg [7:0]          pp_tile    [0:SA_LF-1];
	reg [1:0]          pp_x       [0:SA_LF-1];
	reg [1:0]          pp_m       [0:SA_LF-1];
	reg [1:0]          pp_s       [0:SA_LF-1];
	reg [SA_MEM_AW-1:0] pp_a      [0:SA_LF-1];
	reg                pp_ev      [0:SA_LF-1];
	reg [EW-1:0]       pp_en      [0:SA_LF-1];
	reg                pp_eclr    [0:SA_LF-1];
	reg [2:0]          pp_src     [0:SA_LF-1];
	reg [2:0]          pp_fmt     [0:SA_LF-1];
	reg                pp_first   [0:SA_LF-1];
	reg                pp_last    [0:SA_LF-1];
	reg                pp_rew     [0:SA_LF-1];
	reg                pp_w0pop   [0:SA_LF-1];
	reg                pp_epop    [0:SA_LF-1];
	reg                pp_edst    [0:SA_LF-1];
	reg                pp_vclr    [0:SA_LF-1];
	reg [CW-1:0]       pp_tksel   [0:SA_LF-1];
	reg                pp_tkfirst [0:SA_LF-1];
	reg [1:0]          pp_io      [0:SA_LF-1];
	reg [9:0]          pp_ca      [0:SA_LF-1];
	reg                pp_st      [0:SA_LF-1];
	reg                pp_mu      [0:SA_LF-1];
	reg                pp_fi      [0:SA_LF-1];
	reg [5:0]          pp_grp     [0:SA_LF-1];

	/* ------------------------------------------------------------
	 * Arithmetic primitives (am_add / am_sub)
	 * ------------------------------------------------------------ */
	wire [47:0] n_cyc_inc, n_bub_inc, p_idx_inc, n_idx_inc;
	/* verilator lint_off UNUSEDSIGNAL */
	wire        nc_c0, nc_c1, nc_c2, nc_c3;
	/* verilator lint_on UNUSEDSIGNAL */
	am_add #(.W(48)) u_ncyc  (.a(n_cyc), .b(48'd1), .ci(1'b0), .s(n_cyc_inc), .co(nc_c0));
	am_add #(.W(48)) u_nbub  (.a(n_bub), .b(48'd1), .ci(1'b0), .s(n_bub_inc), .co(nc_c1));
	am_add #(.W(48)) u_pinc  (.a(p_idx), .b(48'd1), .ci(1'b0), .s(p_idx_inc), .co(nc_c2));
	am_add #(.W(48)) u_ninc  (.a(n_idx), .b(48'd1), .ci(1'b0), .s(n_idx_inc), .co(nc_c3));

	wire [20:0] ph_cnt_inc;
	wire [11:0] chk_cnt_inc;
	wire [2:0]  hdr_req_inc, hdr_rcv_inc;
	/* verilator lint_off UNUSEDSIGNAL */
	wire        nc_c4, nc_c5, nc_c6, nc_c7;
	/* verilator lint_on UNUSEDSIGNAL */
	am_add #(.W(21)) u_phinc  (.a(ph_cnt),    .b(21'd1), .ci(1'b0), .s(ph_cnt_inc),  .co(nc_c4));
	am_add #(.W(12)) u_chkinc (.a(chk_cnt),   .b(12'd1), .ci(1'b0), .s(chk_cnt_inc), .co(nc_c5));
	am_add #(.W(3))  u_hrinc  (.a(hdr_req_i), .b(3'd1),  .ci(1'b0), .s(hdr_req_inc), .co(nc_c6));
	am_add #(.W(3))  u_hvinc  (.a(hdr_rcv_i), .b(3'd1),  .ci(1'b0), .s(hdr_rcv_inc), .co(nc_c7));

	/* Header address sums */
	wire [15:0] hdr_base = hdr_first ? 16'd5 : 16'd1;
	wire [15:0] hdr_tok_e, hdr_uop_e, hdr_ret_e;
	wire        hdr_co0, hdr_co1, hdr_co2;
	am_add #(.W(16)) u_htok (.a(hdr_base),  .b(sp_q[15:0]),  .ci(1'b0), .s(hdr_tok_e), .co(hdr_co0));
	am_add #(.W(16)) u_huop (.a(hdr_tok_e), .b(sp_q[31:16]), .ci(1'b0), .s(hdr_uop_e), .co(hdr_co1));
	am_add #(.W(16)) u_hret (.a(hdr_uop_e), .b(sp_q[47:32]), .ci(1'b0), .s(hdr_ret_e), .co(hdr_co2));

	/* Prefetch FIFO pointer & count arithmetic */
	wire [2:0]  pf_tok_wr_inc, pf_tok_rd_inc, pf_uop_wr_inc, pf_uop_rd_inc, pf_ret_wr_inc, pf_ret_rd_inc;
	wire [3:0]  pf_tok_cnt_inc, pf_tok_cnt_dec, pf_uop_cnt_inc, pf_uop_cnt_dec, pf_ret_cnt_inc, pf_ret_cnt_dec;
	wire [15:0] pf_tok_pc_inc, pf_uop_pc_inc, pf_ret_pc_inc;
	/* verilator lint_off UNUSEDSIGNAL */
	wire        nc_pf [0:14];
	/* verilator lint_on UNUSEDSIGNAL */
	am_add #(.W(3))  u_ptw (.a(pf_tok_wr),  .b(3'd1),  .ci(1'b0), .s(pf_tok_wr_inc),  .co(nc_pf[0]));
	am_add #(.W(3))  u_ptr (.a(pf_tok_rd),  .b(3'd1),  .ci(1'b0), .s(pf_tok_rd_inc),  .co(nc_pf[1]));
	am_add #(.W(4))  u_ptci(.a(pf_tok_cnt), .b(4'd1),  .ci(1'b0), .s(pf_tok_cnt_inc), .co(nc_pf[2]));
	am_sub #(.W(4))  u_ptcd(.a(pf_tok_cnt), .b(4'd1),  .bi(1'b0), .d(pf_tok_cnt_dec), .bo(nc_pf[3]));
	am_add #(.W(16)) u_ptp (.a(pf_tok_pc),  .b(16'd1), .ci(1'b0), .s(pf_tok_pc_inc),  .co(nc_pf[4]));

	am_add #(.W(3))  u_puw (.a(pf_uop_wr),  .b(3'd1),  .ci(1'b0), .s(pf_uop_wr_inc),  .co(nc_pf[5]));
	am_add #(.W(3))  u_pur (.a(pf_uop_rd),  .b(3'd1),  .ci(1'b0), .s(pf_uop_rd_inc),  .co(nc_pf[6]));
	am_add #(.W(4))  u_puci(.a(pf_uop_cnt), .b(4'd1),  .ci(1'b0), .s(pf_uop_cnt_inc), .co(nc_pf[7]));
	am_sub #(.W(4))  u_pucd(.a(pf_uop_cnt), .b(4'd1),  .bi(1'b0), .d(pf_uop_cnt_dec), .bo(nc_pf[8]));
	am_add #(.W(16)) u_pup (.a(pf_uop_pc),  .b(16'd1), .ci(1'b0), .s(pf_uop_pc_inc),  .co(nc_pf[9]));

	am_add #(.W(3))  u_prw (.a(pf_ret_wr),  .b(3'd1),  .ci(1'b0), .s(pf_ret_wr_inc),  .co(nc_pf[10]));
	am_add #(.W(3))  u_prr (.a(pf_ret_rd),  .b(3'd1),  .ci(1'b0), .s(pf_ret_rd_inc),  .co(nc_pf[11]));
	am_add #(.W(4))  u_prci(.a(pf_ret_cnt), .b(4'd1),  .ci(1'b0), .s(pf_ret_cnt_inc), .co(nc_pf[12]));
	am_sub #(.W(4))  u_prcd(.a(pf_ret_cnt), .b(4'd1),  .bi(1'b0), .d(pf_ret_cnt_dec), .bo(nc_pf[13]));
	am_add #(.W(16)) u_prp (.a(pf_ret_pc),  .b(16'd1), .ci(1'b0), .s(pf_ret_pc_inc),  .co(nc_pf[14]));

	/* TOK arithmetic */
	wire [15:0] tk_pc_inc;
	wire [1:0]  tk_ldep_inc, tk_ldep_dec;
	wire [15:0] tk_li_cur = (tk_ldep == 2'd2) ? tk_li[1] : tk_li[0];
	wire [15:0] tk_li_inc;
	wire [47:0] tk_cur_plus_w, tk_cur_plus_d, tk_t_step, tk_t_plus1, tk_end_plus_lf;
	wire [11:0] tk_rem_dec;
	wire [31:0] tk_addr_plus_sn, tk_addr_plus_m;
	wire [3:0]  tk_sel_inc;
	wire [9:0]  tk_ca_inc;
	wire [7:0]  tk_toff_inc, tk_tile_inc;
	wire [1:0]  tk_egot_inc;
	wire [4:0]  tk_iv_p1;
	wire [11:0] tk_n_m1;
	wire [15:0] tk_nop_p0, tk_nop_p1, tk_nop_p2, tk_nop_p3, tk_nop_s01, tk_nop_s23, tk_nop_prod;
	wire [47:0] tk_nop_step, tk_nop_end;
	/* verilator lint_off UNUSEDSIGNAL */
	wire        nc_tk [0:22];
	/* verilator lint_on UNUSEDSIGNAL */

	am_add #(.W(16)) u_tk_pc   (.a(tk_pc), .b(16'd1), .ci(1'b0), .s(tk_pc_inc), .co(nc_tk[0]));
	am_add #(.W(2))  u_tk_ldi  (.a(tk_ldep), .b(2'd1), .ci(1'b0), .s(tk_ldep_inc), .co(nc_tk[1]));
	am_sub #(.W(2))  u_tk_ldd  (.a(tk_ldep), .b(2'd1), .bi(1'b0), .d(tk_ldep_dec), .bo(nc_tk[2]));
	am_add #(.W(16)) u_tk_lii  (.a(tk_li_cur), .b(16'd1), .ci(1'b0), .s(tk_li_inc), .co(nc_tk[3]));
	am_add #(.W(48)) u_tk_cw   (.a(tk_cur), .b({16'd0, pf_tok_head[60:29]}), .ci(1'b0), .s(tk_cur_plus_w), .co(nc_tk[4]));
	am_add #(.W(48)) u_tk_cd   (.a(tk_cur), .b({40'd0, tk_d}), .ci(1'b0), .s(tk_cur_plus_d), .co(nc_tk[5]));
	am_add #(.W(5))  u_tk_iv1  (.a({1'b0, tk_iv}), .b(5'd1), .ci(1'b0), .s(tk_iv_p1), .co(nc_tk[6]));
	am_add #(.W(48)) u_tk_tst  (.a(tk_out_t), .b({43'd0, tk_iv_p1}), .ci(1'b0), .s(tk_t_step), .co(nc_tk[7]));
	am_add #(.W(48)) u_tk_tp1  (.a(tk_out_t), .b(48'd1), .ci(1'b0), .s(tk_t_plus1), .co(nc_tk[8]));
	am_add #(.W(48)) u_tk_elf  (.a(tk_cur), .b({40'd0, SA_LF[7:0]}), .ci(1'b0), .s(tk_end_plus_lf), .co(nc_tk[9]));
	am_sub #(.W(12)) u_tk_rem  (.a(tk_rem), .b(12'd1), .bi(1'b0), .d(tk_rem_dec), .bo(nc_tk[10]));
	am_add #(.W(32)) u_tk_asn  (.a(tk_addr), .b({{22{tk_ext0[34]}}, tk_ext0[34:25]}), .ci(1'b0), .s(tk_addr_plus_sn), .co(nc_tk[11]));
	am_add #(.W(32)) u_tk_am   (.a(tk_addr), .b(tk_mstep), .ci(1'b0), .s(tk_addr_plus_m), .co(nc_tk[12]));
	am_add #(.W(4))  u_tk_sel  (.a(tk_sel), .b(4'd1), .ci(1'b0), .s(tk_sel_inc), .co(nc_tk[13]));
	am_add #(.W(10)) u_tk_ca   (.a(tk_ca), .b(10'd1), .ci(1'b0), .s(tk_ca_inc), .co(nc_tk[14]));
	am_add #(.W(8))  u_tk_tof  (.a(tk_toff), .b(8'd1), .ci(1'b0), .s(tk_toff_inc), .co(nc_tk[15]));
	am_add #(.W(8))  u_tk_til  (.a(tk_tile), .b(8'd1), .ci(1'b0), .s(tk_tile_inc), .co(nc_tk[16]));
	am_add #(.W(2))  u_tk_ego  (.a(tk_egot), .b(2'd1), .ci(1'b0), .s(tk_egot_inc), .co(nc_tk[17]));

	/* NOP advance: cursor + d + (n - 1) * (iv + 1) + 1 */
	am_sub #(.W(12)) u_tk_nm1  (.a(tk_n), .b(12'd1), .bi(1'b0), .d(tk_n_m1), .bo(nc_tk[18]));
	assign tk_nop_p0 = tk_iv_p1[0] ? {4'd0, tk_n_m1}         : 16'd0;
	assign tk_nop_p1 = tk_iv_p1[1] ? {3'd0, tk_n_m1, 1'b0}   : 16'd0;
	assign tk_nop_p2 = tk_iv_p1[2] ? {2'd0, tk_n_m1, 2'b0}   : 16'd0;
	assign tk_nop_p3 = tk_iv_p1[3] ? {1'd0, tk_n_m1, 3'b0}   : 16'd0;
	wire [15:0] tk_nop_p4 = tk_iv_p1[4] ? {tk_n_m1, 4'b0}    : 16'd0;
	am_add #(.W(16)) u_tk_np01 (.a(tk_nop_p0), .b(tk_nop_p1), .ci(1'b0), .s(tk_nop_s01), .co(nc_tk[19]));
	am_add #(.W(16)) u_tk_np23 (.a(tk_nop_p2), .b(tk_nop_p3), .ci(1'b0), .s(tk_nop_s23), .co(nc_tk[20]));
	wire [15:0] tk_nop_s0123;
	/* verilator lint_off UNUSEDSIGNAL */
	wire nc_tk_np0, nc_tk_np1;
	/* verilator lint_on UNUSEDSIGNAL */
	am_add #(.W(16)) u_tk_np03 (.a(tk_nop_s01), .b(tk_nop_s23), .ci(1'b0), .s(tk_nop_s0123), .co(nc_tk_np0));
	am_add #(.W(16)) u_tk_npp  (.a(tk_nop_s0123), .b(tk_nop_p4), .ci(1'b0), .s(tk_nop_prod), .co(nc_tk_np1));
	am_add #(.W(48)) u_tk_nst  (.a(tk_cur_plus_d), .b({32'd0, tk_nop_prod}), .ci(1'b0), .s(tk_nop_step), .co(nc_tk[21]));
	am_add #(.W(48)) u_tk_nen  (.a(tk_nop_step), .b(48'd1), .ci(1'b0), .s(tk_nop_end), .co(nc_tk[22]));

	/* UOP arithmetic */
	wire [15:0] uo_pc_inc;
	wire [1:0]  uo_ldep_inc, uo_ldep_dec;
	wire [15:0] uo_li_cur = (uo_ldep == 2'd2) ? uo_li[1] : uo_li[0];
	wire [15:0] uo_li_inc;
	wire [47:0] uo_cur_plus_w, uo_cur_plus_d, uo_t_step, uo_t_plus1;
	wire [4:0]  uo_iv_p1;
	wire [11:0] uo_rem_dec;
	wire [2:0]  uo_egot_inc;
	wire [31:0] uo_ra_plus_sn, uo_rb_plus_sn, uo_w_plus_sn;
	wire [31:0] uo_ra_plus_m, uo_rb_plus_m, uo_w_plus_m;
	wire [7:0]  uo_c0_inc, uo_c1_inc, uo_c2_inc, uo_c3_inc;
	wire [15:0] uo_key_inc;
	wire [13:0] uo_q_inc, uo_j_inc;
	wire [7:0]  uo_c0_init, uo_c1_init, uo_c2_init, uo_c3_init;
	wire [15:0] uo_key_init;
	wire [SA_MEM_AW-1:0] uo_ra_half, uo_rb_half, uo_w_half;
	/* verilator lint_off UNUSEDSIGNAL */
	wire        nc_uo [0:31];
	/* verilator lint_on UNUSEDSIGNAL */

	wire        uo_is_rot = (uo_opc == OPC_UP) && (uo_p[3:0] == U_ROT);
	wire [7:0]  uo_i0     = (uo_opc == OPC_U1) ? uo_ext0[63:56] : uo_ext3[63:56];
	wire [7:0]  uo_ic0    = (uo_opc == OPC_U1) ? 8'd0 :
	                        (uo_is_rot ? {{CW1{1'b0}}, uo_i0[7:CW+1]} : {{CW{1'b0}}, uo_i0[7:CW]});
	/* verilator lint_off UNUSEDSIGNAL */
	wire [63:0] uo_misc   = (uo_opc == OPC_U1) ? uo_ext0 : uo_ext3;
	/* verilator lint_on UNUSEDSIGNAL */
	wire        uo_half   = uo_is_rot ? uo_q[0] : 1'b0;

	am_add #(.W(16)) u_uo_pc  (.a(uo_pc), .b(16'd1), .ci(1'b0), .s(uo_pc_inc), .co(nc_uo[0]));
	am_add #(.W(2))  u_uo_ldi (.a(uo_ldep), .b(2'd1), .ci(1'b0), .s(uo_ldep_inc), .co(nc_uo[1]));
	am_sub #(.W(2))  u_uo_ldd (.a(uo_ldep), .b(2'd1), .bi(1'b0), .d(uo_ldep_dec), .bo(nc_uo[2]));
	am_add #(.W(16)) u_uo_lii (.a(uo_li_cur), .b(16'd1), .ci(1'b0), .s(uo_li_inc), .co(nc_uo[3]));
	am_add #(.W(48)) u_uo_cw  (.a(uo_cur), .b({16'd0, pf_uop_head[60:29]}), .ci(1'b0), .s(uo_cur_plus_w), .co(nc_uo[4]));
	am_add #(.W(48)) u_uo_cd  (.a(uo_cur), .b({40'd0, pf_uop_head[12:5]}), .ci(1'b0), .s(uo_cur_plus_d), .co(nc_uo[5]));
	am_add #(.W(5))  u_uo_iv1 (.a({1'b0, uo_iv}), .b(5'd1), .ci(1'b0), .s(uo_iv_p1), .co(nc_uo[6]));
	am_add #(.W(48)) u_uo_tst (.a(uo_out_t), .b({43'd0, uo_iv_p1}), .ci(1'b0), .s(uo_t_step), .co(nc_uo[7]));
	am_add #(.W(48)) u_uo_tp1 (.a(uo_out_t), .b(48'd1), .ci(1'b0), .s(uo_t_plus1), .co(nc_uo[8]));
	am_sub #(.W(12)) u_uo_rem (.a(uo_rem), .b(12'd1), .bi(1'b0), .d(uo_rem_dec), .bo(nc_uo[9]));
	am_add #(.W(3))  u_uo_ego (.a(uo_egot), .b(3'd1), .ci(1'b0), .s(uo_egot_inc), .co(nc_uo[10]));

	am_add #(.W(32)) u_uo_rasn(.a(uo_ra_a), .b({{22{uo_ext0[34]}}, uo_ext0[34:25]}), .ci(1'b0), .s(uo_ra_plus_sn), .co(nc_uo[11]));
	am_add #(.W(32)) u_uo_rbsn(.a(uo_rb_a), .b({{22{uo_ext1[34]}}, uo_ext1[34:25]}), .ci(1'b0), .s(uo_rb_plus_sn), .co(nc_uo[12]));
	am_add #(.W(32)) u_uo_wsn (.a(uo_w_a),  .b({{22{uo_ext2[34]}}, uo_ext2[34:25]}), .ci(1'b0), .s(uo_w_plus_sn),  .co(nc_uo[13]));
	am_add #(.W(32)) u_uo_ram (.a(uo_ra_a), .b(uo_ms_ra), .ci(1'b0), .s(uo_ra_plus_m), .co(nc_uo[14]));
	am_add #(.W(32)) u_uo_rbm (.a(uo_rb_a), .b(uo_ms_rb), .ci(1'b0), .s(uo_rb_plus_m), .co(nc_uo[15]));
	am_add #(.W(32)) u_uo_wm  (.a(uo_w_a),  .b(uo_ms_w),  .ci(1'b0), .s(uo_w_plus_m),  .co(nc_uo[16]));

	am_add #(.W(8))  u_uo_c0i (.a(uo_c0), .b(8'd1), .ci(1'b0), .s(uo_c0_inc), .co(nc_uo[17]));
	am_add #(.W(8))  u_uo_c1i (.a(uo_c1), .b(8'd1), .ci(1'b0), .s(uo_c1_inc), .co(nc_uo[18]));
	am_add #(.W(8))  u_uo_c2i (.a(uo_c2), .b(8'd1), .ci(1'b0), .s(uo_c2_inc), .co(nc_uo[19]));
	am_add #(.W(8))  u_uo_c3i (.a(uo_c3), .b(8'd1), .ci(1'b0), .s(uo_c3_inc), .co(nc_uo[20]));
	am_add #(.W(16)) u_uo_ki  (.a(uo_key), .b(16'd1), .ci(1'b0), .s(uo_key_inc), .co(nc_uo[21]));
	am_add #(.W(14)) u_uo_qi  (.a(uo_q), .b(14'd1), .ci(1'b0), .s(uo_q_inc), .co(nc_uo[22]));
	am_add #(.W(14)) u_uo_ji  (.a(uo_j), .b(14'd1), .ci(1'b0), .s(uo_j_inc), .co(nc_uo[23]));

	am_add #(.W(8))  u_uo_c00 (.a(uo_misc[7:0]),   .b(uo_misc[32] ? uo_ic0 : 8'd0), .ci(1'b0), .s(uo_c0_init), .co(nc_uo[24]));
	am_add #(.W(8))  u_uo_c10 (.a(uo_misc[15:8]),  .b(uo_misc[33] ? uo_ic0 : 8'd0), .ci(1'b0), .s(uo_c1_init), .co(nc_uo[25]));
	am_add #(.W(8))  u_uo_c20 (.a(uo_misc[23:16]), .b(uo_misc[34] ? uo_ic0 : 8'd0), .ci(1'b0), .s(uo_c2_init), .co(nc_uo[26]));
	am_add #(.W(8))  u_uo_c30 (.a(uo_misc[31:24]), .b(uo_misc[35] ? uo_ic0 : 8'd0), .ci(1'b0), .s(uo_c3_init), .co(nc_uo[27]));
	am_add #(.W(16)) u_uo_k0  (.a(uo_misc[55:40]), .b((uo_p[3:0] == U_SCORE) ? {8'd0, uo_ic0} : 16'd0), .ci(1'b0), .s(uo_key_init), .co(nc_uo[28]));

	am_add #(.W(SA_MEM_AW)) u_uo_rah (.a(uo_ra_a[SA_MEM_AW-1:0]), .b({SA_MEM_AW{1'b0}}), .ci(uo_half), .s(uo_ra_half), .co(nc_uo[29]));
	am_add #(.W(SA_MEM_AW)) u_uo_rbh (.a(uo_rb_a[SA_MEM_AW-1:0]), .b({SA_MEM_AW{1'b0}}), .ci(uo_half), .s(uo_rb_half), .co(nc_uo[30]));
	am_add #(.W(SA_MEM_AW)) u_uo_wh  (.a(uo_w_a[SA_MEM_AW-1:0]),  .b({SA_MEM_AW{1'b0}}), .ci(uo_half), .s(uo_w_half),  .co(nc_uo[31]));

	/* RET arithmetic */
	wire [15:0] rt_pc_inc;
	wire [1:0]  rt_ldep_inc, rt_ldep_dec;
	wire [15:0] rt_li_cur = (rt_ldep == 2'd2) ? rt_li[1] : rt_li[0];
	wire [15:0] rt_li_inc;
	wire [47:0] rt_cur_plus_w, rt_cur_m1, rt_cur_eff, rt_cur_plus_d, rt_t_step, rt_t_plus1;
	wire [4:0]  rt_iv_p1;
	wire [11:0] rt_rem_dec;
	wire [31:0] rt_addr_plus_sn, rt_addr_plus_m;
	wire [7:0]  rt_toff_inc, rt_tile_inc;
	wire [1:0]  rt_egot_inc;
	/* verilator lint_off UNUSEDSIGNAL */
	wire        nc_rt [0:15];
	/* verilator lint_on UNUSEDSIGNAL */

	am_add #(.W(16)) u_rt_pc  (.a(rt_pc), .b(16'd1), .ci(1'b0), .s(rt_pc_inc), .co(nc_rt[0]));
	am_add #(.W(2))  u_rt_ldi (.a(rt_ldep), .b(2'd1), .ci(1'b0), .s(rt_ldep_inc), .co(nc_rt[1]));
	am_sub #(.W(2))  u_rt_ldd (.a(rt_ldep), .b(2'd1), .bi(1'b0), .d(rt_ldep_dec), .bo(nc_rt[2]));
	am_add #(.W(16)) u_rt_lii (.a(rt_li_cur), .b(16'd1), .ci(1'b0), .s(rt_li_inc), .co(nc_rt[3]));
	am_add #(.W(48)) u_rt_cw  (.a(rt_cur), .b({16'd0, pf_ret_head[60:29]}), .ci(1'b0), .s(rt_cur_plus_w), .co(nc_rt[4]));
	am_sub #(.W(48)) u_rt_cm1 (.a(rt_cur), .b(48'd1), .bi(1'b0), .d(rt_cur_m1), .bo(nc_rt[5]));
	assign rt_cur_eff = pf_ret_head[34] ? rt_cur_m1 : rt_cur;
	am_add #(.W(48)) u_rt_cd  (.a(rt_cur_eff), .b({40'd0, pf_ret_head[12:5]}), .ci(1'b0), .s(rt_cur_plus_d), .co(nc_rt[6]));
	am_add #(.W(5))  u_rt_iv1 (.a({1'b0, rt_iv}), .b(5'd1), .ci(1'b0), .s(rt_iv_p1), .co(nc_rt[7]));
	am_add #(.W(48)) u_rt_tst (.a(rt_out_t), .b({43'd0, rt_iv_p1}), .ci(1'b0), .s(rt_t_step), .co(nc_rt[8]));
	am_add #(.W(48)) u_rt_tp1 (.a(rt_out_t), .b(48'd1), .ci(1'b0), .s(rt_t_plus1), .co(nc_rt[9]));
	am_sub #(.W(12)) u_rt_rem (.a(rt_rem), .b(12'd1), .bi(1'b0), .d(rt_rem_dec), .bo(nc_rt[10]));
	am_add #(.W(32)) u_rt_asn (.a(rt_addr), .b({{22{rt_ext0[34]}}, rt_ext0[34:25]}), .ci(1'b0), .s(rt_addr_plus_sn), .co(nc_rt[11]));
	am_add #(.W(32)) u_rt_am  (.a(rt_addr), .b(rt_mstep), .ci(1'b0), .s(rt_addr_plus_m), .co(nc_rt[12]));
	am_add #(.W(8))  u_rt_tof (.a(rt_toff), .b(8'd1), .ci(1'b0), .s(rt_toff_inc), .co(nc_rt[13]));
	am_add #(.W(8))  u_rt_til (.a(rt_tile), .b(8'd1), .ci(1'b0), .s(rt_tile_inc), .co(nc_rt[14]));
	am_add #(.W(2))  u_rt_ego (.a(rt_egot), .b(2'd1), .ci(1'b0), .s(rt_egot_inc), .co(nc_rt[15]));

	/* ------------------------------------------------------------
	 * Token issue decision (1-cycle decision-to-output)
	 * ------------------------------------------------------------ */
	wire tk_hit  = (!tok_ended) && tk_out_v && (tk_out_t == p_idx);
	wire tk_rdy  = tok_ended ||
	               (tk_out_v && (tk_out_t >= p_idx)) ||
	               (!tk_out_v && (p_idx < tk_cur));

	wire uo_hit  = n_valid && uo_out_v && (uo_out_t == n_idx);
	wire uo_rdy  = (!n_valid) || uo_done_pg || (uo_out_v && (uo_out_t >= n_idx)) ||
	               (!uo_out_v && uo_min_v && (n_idx < uo_min_t));

	wire rt_hit  = n_valid && rt_out_v && (rt_out_t == n_idx);
	wire rt_rdy  = (!n_valid) || rt_done_pg || (rt_out_v && (rt_out_t >= n_idx)) ||
	               (!rt_out_v && rt_min_v && (n_idx < rt_min_t));

	wire [2:0] next_ld_src = pp_v[0] ? pp_src[0] : SRC_NONE;
	wire need_w   = (next_ld_src == SRC_DRAM) || (next_ld_src == SRC_CONST);
	wire need_in  = (next_ld_src == SRC_LOAD);
	wire need_out = rt_hit && (rt_p[1:0] == K_STORE);
	wire ok_pass  = (!need_w || ld_w_ok) && (!need_in || ld_in_ok) && (!need_out || ld_out_ok);

	wire plan_done = tok_ended && (p_idx == tok_end_p);
	wire can_run   = running && !stop && !bad && !short;
	wire emit_plan = can_run && (phase == PH_PLAN) && !plan_done && tk_rdy && uo_rdy && rt_rdy && ok_pass;

	/* UOP current output fields */
	wire [CW-1:0] uo_row  = (uo_opc == OPC_U1) ? uo_q[CW-1:0] :
	                        (uo_is_rot ? uo_q[CW:1] : uo_q[CW-1:0]);
	wire [IW-1:0] uo_idx  = (uo_opc == OPC_UD) ? {uo_j[CW-1:0], uo_row} : {{CW{1'b0}}, uo_row};
	wire          uo_f    = (uo_j == 14'd0) && uo_first_iter;
	wire [3:0]    uo_fl_o = {uo_is_rot ? uo_half : uo_p[7], uo_p[6] & uo_f, uo_p[5:4]};
	wire          uo_j_wrap = (uo_opc == OPC_U1) ? 1'b0 :
	                          (uo_is_rot ? (&uo_q[CW:0]) : (&uo_q[CW-1:0]));

	/* Prefetch FIFO flush and space signals */
	wire tk_endl_jump = (tk_st == TS_FETCH_HD) && (tk_pc != pf_tok_end) && (pf_tok_cnt != 4'd0) &&
	                    (pf_tok_head[4:0] == OPC_ENDL) && (tk_li_inc < ((tk_ldep == 2'd2) ? tk_lk[1] : tk_lk[0]));
	wire tk_next_cmd  = (tk_st == TS_FETCH_HD) && (tk_pc != pf_tok_end) && (pf_tok_cnt != 4'd0) &&
	                    (pf_tok_head[4:0] == OPC_NEXT);
	wire tk_end_cmd   = (tk_st == TS_FETCH_HD) && (tk_pc != pf_tok_end) && (pf_tok_cnt != 4'd0) &&
	                    (pf_tok_head[4:0] == OPC_END);
	wire tk_flush     = tk_endl_jump || tk_next_cmd || tk_end_cmd;

	wire uo_endl_jump = (uo_st == TS_FETCH_HD) && (uo_pc != pf_uop_end) && (pf_uop_cnt != 4'd0) &&
	                    (pf_uop_head[4:0] == OPC_ENDL) && (uo_li_inc < ((uo_ldep == 2'd2) ? uo_lk[1] : uo_lk[0]));

	wire rt_endl_jump = (rt_st == TS_FETCH_HD) && (rt_pc != pf_ret_end) && (pf_ret_cnt != 4'd0) &&
	                    (pf_ret_head[4:0] == OPC_ENDL) && (rt_li_inc < ((rt_ldep == 2'd2) ? rt_lk[1] : rt_lk[0]));

	wire ur_switch_pg = emit_plan && n_valid && pg_x_v[ur_plane] && !pg_is_end[ur_plane] && (n_idx_inc == pg_x[ur_plane]);

	wire uo_flush = uo_endl_jump || ur_switch_pg;
	wire rt_flush = rt_endl_jump || ur_switch_pg;

	/* Prefetch FIFO push/pop */
	wire tk_pf_push = sp_d1_v && (sp_d1_who == WHO_TOK) && !tk_flush;
	wire uo_pf_push = sp_d1_v && (sp_d1_who == WHO_UOP) && !uo_flush;
	wire rt_pf_push = sp_d1_v && (sp_d1_who == WHO_RET) && !rt_flush;

	wire tk_pf_pop = ((tk_st == TS_FETCH_HD) && (tk_pc != pf_tok_end) && (pf_tok_cnt != 4'd0)) ||
	                 ((tk_st == TS_FETCH_EXT) && (pf_tok_cnt != 4'd0));
	wire uo_pf_pop = ((uo_st == TS_FETCH_HD) && (uo_pc != pf_uop_end) && (pf_uop_cnt != 4'd0)) ||
	                 ((uo_st == TS_FETCH_EXT) && (pf_uop_cnt != 4'd0));
	wire rt_pf_pop = ((rt_st == TS_FETCH_HD) && (rt_pc != pf_ret_end) && (pf_ret_cnt != 4'd0)) ||
	                 ((rt_st == TS_FETCH_EXT) && (pf_ret_cnt != 4'd0));

	/* Scratchpad read arbiter */
	wire hdr_need = hdr_busy && (hdr_req_i < (hdr_first ? 3'd5 : 3'd1));
	wire tk_pf_need = pf_tok_act && !tk_flush && (pf_tok_pc < pf_tok_end) && (pf_tok_cnt <= 4'd5);
	wire uo_pf_need = pf_uop_act && !uo_flush && (pf_uop_pc < pf_uop_end) && (pf_uop_cnt <= 4'd5);
	wire rt_pf_need = pf_ret_act && !rt_flush && (pf_ret_pc < pf_ret_end) && (pf_ret_cnt <= 4'd5);

	reg       arb_v;
	reg [1:0] arb_who;
	always @(*) begin
		arb_v   = 1'b0;
		arb_who = WHO_HDR;
		if (hdr_need) begin
			arb_v   = 1'b1;
			arb_who = WHO_HDR;
		end else begin
			case (sp_rr)
				2'd0: begin
					if (tk_pf_need)      begin arb_v = 1'b1; arb_who = WHO_TOK; end
					else if (uo_pf_need) begin arb_v = 1'b1; arb_who = WHO_UOP; end
					else if (rt_pf_need) begin arb_v = 1'b1; arb_who = WHO_RET; end
				end
				2'd1: begin
					if (uo_pf_need)      begin arb_v = 1'b1; arb_who = WHO_UOP; end
					else if (rt_pf_need) begin arb_v = 1'b1; arb_who = WHO_RET; end
					else if (tk_pf_need) begin arb_v = 1'b1; arb_who = WHO_TOK; end
				end
				default: begin
					if (rt_pf_need)      begin arb_v = 1'b1; arb_who = WHO_RET; end
					else if (tk_pf_need) begin arb_v = 1'b1; arb_who = WHO_TOK; end
					else if (uo_pf_need) begin arb_v = 1'b1; arb_who = WHO_UOP; end
				end
			endcase
		end
	end

	/* Header plane start candidate */
	wire hdr_start_0 = running && !bad && !short && !hdr_busy && (pstate[0] == PS_EMPTY) && pg_full[0] && (!seen_page0 || (pstate[1] != PS_EMPTY));
	wire hdr_start_1 = running && !bad && !short && !hdr_busy && (pstate[1] == PS_EMPTY) && pg_full[1] && seen_page0;

	/* Valid opcode checks */
	wire [4:0] tk_w0_opc = pf_tok_head[4:0];
	wire [4:0] uo_w0_opc = pf_uop_head[4:0];
	wire [4:0] rt_w0_opc = pf_ret_head[4:0];

	wire pf_tok_we = !start && !tk_flush && tk_pf_push;
	wire pf_uop_we = !start && !uo_flush && uo_pf_push;
	wire pf_ret_we = !start && !rt_flush && rt_pf_push;

	am_ram_dist #(.W(64), .ADDR_W(3), .DEPTH(8), .PIPE(0), .FWD_WRITE(0), .INIT_ZERO(0)) u_pf_tok_ram (
		.clk(clk), .rst_n(rst_n), .we(pf_tok_we), .waddr(pf_tok_wr), .wdata(sp_q),
		.re(1'b1), .raddr(pf_tok_rd), .rdata(pf_tok_head)
	);
	am_ram_dist #(.W(64), .ADDR_W(3), .DEPTH(8), .PIPE(0), .FWD_WRITE(0), .INIT_ZERO(0)) u_pf_uop_ram (
		.clk(clk), .rst_n(rst_n), .we(pf_uop_we), .waddr(pf_uop_wr), .wdata(sp_q),
		.re(1'b1), .raddr(pf_uop_rd), .rdata(pf_uop_head)
	);
	am_ram_dist #(.W(64), .ADDR_W(3), .DEPTH(8), .PIPE(0), .FWD_WRITE(0), .INIT_ZERO(0)) u_pf_ret_ram (
		.clk(clk), .rst_n(rst_n), .we(pf_ret_we), .waddr(pf_ret_wr), .wdata(sp_q),
		.re(1'b1), .raddr(pf_ret_rd), .rdata(pf_ret_head)
	);

	wire tk_opc_ok = (tk_w0_opc == OPC_MAC) || (tk_w0_opc == OPC_DRN) || (tk_w0_opc == OPC_NOP) ||
	                 (tk_w0_opc == OPC_CONST) || (tk_w0_opc == OPC_LOAD) || (tk_w0_opc == OPC_POP) ||
	                 (tk_w0_opc == OPC_NEXT) || (tk_w0_opc == OPC_END) ||
	                 (tk_w0_opc == OPC_LOOP) || (tk_w0_opc == OPC_ENDL) || (tk_w0_opc == OPC_WAIT);
	wire uo_opc_ok = (uo_w0_opc == OPC_UD) || (uo_w0_opc == OPC_UP) || (uo_w0_opc == OPC_U1) ||
	                 (uo_w0_opc == OPC_LOOP) || (uo_w0_opc == OPC_ENDL) || (uo_w0_opc == OPC_WAIT);
	wire rt_opc_ok = (rt_w0_opc == OPC_RD) ||
	                 (rt_w0_opc == OPC_LOOP) || (rt_w0_opc == OPC_ENDL) || (rt_w0_opc == OPC_WAIT);

	/* Header validation for page 0 */
	wire hdr_w2_ok = (sp_q[7:0]   == SA_C[7:0]) &&
	                 (sp_q[15:8]  == SA_NT[7:0]) &&
	                 (sp_q[23:16] == SA_LF[7:0]) &&
	                 (sp_q[31:24] == SA_LD[7:0]) &&
	                 (sp_q[39:32] == SA_LDIV[7:0]) &&
	                 (sp_q[47:40] == SA_LR[7:0]) &&
	                 (sp_q[51:48] == TTB_FR[3:0]) &&
	                 (sp_q[55:52] == SA_MACC[3:0]) &&
	                 (sp_q[59:56] == SA_NMEM[3:0]) &&
	                 (sp_q[63:60] == 4'd1);
	wire hdr_w3_ok = (sp_q[7:0]   <= SA_MEM_AW[7:0]) &&
	                 (sp_q[23:8]  <= SA_NGRP[15:0]) &&
	                 (sp_q[39:24] <= SA_NEXP[15:0]) &&
	                 (sp_q[55:40] <= SA_NCONST[15:0]);
	wire hdr_w4_ok = (sp_q[7:0]   == SA_ACC_W[7:0]) &&
	                 (sp_q[23:8]  == TTB_PAGE_W[15:0]);

	/* Loop iteration values */
	wire [15:0] tk_i1 = (tk_ldep == 2'd0) ? 16'd0 : ((tk_ldep == 2'd1) ? tk_li[0] : tk_li[1]);
	wire [15:0] tk_i2 = (tk_ldep == 2'd2) ? tk_li[0] : 16'd0;
	wire        tk_fi = (tk_ldep == 2'd0) || ((tk_ldep == 2'd1) && (tk_li[0] == 16'd0)) ||
	                    ((tk_ldep == 2'd2) && (tk_li[0] == 16'd0) && (tk_li[1] == 16'd0));

	wire [15:0] uo_i1 = (uo_ldep == 2'd0) ? 16'd0 : ((uo_ldep == 2'd1) ? uo_li[0] : uo_li[1]);
	wire [15:0] uo_i2 = (uo_ldep == 2'd2) ? uo_li[0] : 16'd0;
	wire        uo_fi = (uo_ldep == 2'd0) || ((uo_ldep == 2'd1) && (uo_li[0] == 16'd0)) ||
	                    ((uo_ldep == 2'd2) && (uo_li[0] == 16'd0) && (uo_li[1] == 16'd0));

	wire [15:0] rt_i1 = (rt_ldep == 2'd0) ? 16'd0 : ((rt_ldep == 2'd1) ? rt_li[0] : rt_li[1]);
	wire [15:0] rt_i2 = (rt_ldep == 2'd2) ? rt_li[0] : 16'd0;

	/* Next-stage TOK delay pipe values */
	reg                nxt_pp_v;
	reg [2:0]          nxt_pp_op;
	reg [5:0]          nxt_pp_g;
	reg [3:0]          nxt_pp_sh;
	reg                nxt_pp_cexp;
	reg [7:0]          nxt_pp_tile;
	reg [1:0]          nxt_pp_x;
	reg [1:0]          nxt_pp_m;
	reg [1:0]          nxt_pp_s;
	reg [SA_MEM_AW-1:0] nxt_pp_a;
	reg                nxt_pp_ev;
	reg [EW-1:0]       nxt_pp_en;
	reg                nxt_pp_eclr;
	reg [2:0]          nxt_pp_src;
	reg [2:0]          nxt_pp_fmt;
	reg                nxt_pp_first;
	reg                nxt_pp_last;
	reg                nxt_pp_rew;
	reg                nxt_pp_w0pop;
	reg                nxt_pp_epop;
	reg                nxt_pp_edst;
	reg                nxt_pp_vclr;
	reg [CW-1:0]       nxt_pp_tksel;
	reg                nxt_pp_tkfirst;
	reg [1:0]          nxt_pp_io;
	reg [9:0]          nxt_pp_ca;
	reg                nxt_pp_st;
	reg                nxt_pp_mu;
	reg                nxt_pp_fi;
	reg [5:0]          nxt_pp_grp;

	always @(*) begin
		nxt_pp_v       = 1'b0;
		nxt_pp_op      = T_NOP;
		nxt_pp_g       = 6'd0;
		nxt_pp_sh      = 4'd0;
		nxt_pp_cexp    = 1'b0;
		nxt_pp_tile    = 8'd0;
		nxt_pp_x       = 2'd0;
		nxt_pp_m       = 2'd0;
		nxt_pp_s       = 2'd0;
		nxt_pp_a       = {SA_MEM_AW{1'b0}};
		nxt_pp_ev      = 1'b0;
		nxt_pp_en      = {EW{1'b0}};
		nxt_pp_eclr    = 1'b0;
		nxt_pp_src     = SRC_NONE;
		nxt_pp_fmt     = 3'd0;
		nxt_pp_first   = 1'b0;
		nxt_pp_last    = 1'b0;
		nxt_pp_rew     = 1'b0;
		nxt_pp_w0pop   = 1'b0;
		nxt_pp_epop    = 1'b0;
		nxt_pp_edst    = 1'b0;
		nxt_pp_vclr    = 1'b0;
		nxt_pp_tksel   = {CW{1'b0}};
		nxt_pp_tkfirst = 1'b0;
		nxt_pp_io      = 2'd0;
		nxt_pp_ca      = 10'd0;
		nxt_pp_st      = 1'b0;
		nxt_pp_mu      = 1'b0;
		nxt_pp_fi      = 1'b0;
		nxt_pp_grp     = 6'd0;
		if (tk_hit) begin
			case (tk_opc)
				OPC_MAC: begin
					nxt_pp_v       = 1'b1;
					nxt_pp_op      = T_MAC;
					nxt_pp_g       = tk_p[5:0];
					nxt_pp_sh      = tk_p[9:6];
					nxt_pp_src     = tk_p[12:10];
					nxt_pp_fmt     = tk_p[15:13];
					nxt_pp_first   = tk_p[16] & tk_first_item;
					nxt_pp_last    = tk_p[17] & (tk_rem == 12'd1);
					nxt_pp_rew     = tk_p[18] & tk_first_item;
					nxt_pp_w0pop   = tk_p[19];
					nxt_pp_tkfirst = tk_p[20] & tk_first_item;
					nxt_pp_tksel   = tk_sel[CW-1:0];
				end
				OPC_DRN: begin
					nxt_pp_v    = 1'b1;
					nxt_pp_op   = T_DRN;
					nxt_pp_g    = tk_p[5:0];
					nxt_pp_cexp = 1'b1;
					nxt_pp_src  = SRC_CEXP;
					nxt_pp_fmt  = tk_p[8:6];
				end
				OPC_CONST: begin
					nxt_pp_v   = 1'b1;
					nxt_pp_op  = T_CONST;
					nxt_pp_x   = {1'b0, tk_p[0]};
					nxt_pp_src = SRC_CONST;
					nxt_pp_ca  = tk_ca;
				end
				OPC_LOAD: begin
					nxt_pp_v    = 1'b1;
					nxt_pp_op   = T_LOAD;
					nxt_pp_tile = tk_tile;
					nxt_pp_m    = tk_ext0[2:1];
					nxt_pp_s    = tk_ext0[4:3];
					nxt_pp_a    = tk_addr[SA_MEM_AW-1:0];
					nxt_pp_ev   = tk_p[2];
					nxt_pp_en   = tk_p[4+EW-1:4];
					nxt_pp_eclr = tk_p[3] & tk_jzero & tk_first_iter;
					nxt_pp_src  = SRC_LOAD;
					nxt_pp_io   = tk_p[1:0];
					nxt_pp_st   = tk_p[14];
					nxt_pp_mu   = tk_p[15];
					nxt_pp_fi   = tk_p[16] & tk_jzero & tk_first_iter;
					nxt_pp_grp  = tk_ext1[21:16];
				end
				OPC_POP: begin
					nxt_pp_v     = 1'b1;
					nxt_pp_w0pop = (tk_p[1:0] == 2'd0);
					nxt_pp_epop  = (tk_p[1:0] != 2'd0);
					nxt_pp_edst  = (tk_p[1:0] == 2'd2);
					nxt_pp_vclr  = (tk_p[1:0] == 2'd2) & tk_p[2] & tk_first_item;
				end
				default: begin
					nxt_pp_v = 1'b0;
				end
			endcase
		end
	end

	integer k;

	always @(posedge clk or negedge rst_n) begin
		if (!rst_n) begin
			pl_bad       <= 2'b00;
			phase        <= PH_IDLE;
			running      <= 1'b0;
			ph_cnt       <= 21'd0;
			chk_armed    <= 1'b0;
			chk_cnt      <= 12'd0;
			p_idx        <= 48'd0;
			n_idx        <= 48'd0;
			n_valid      <= 1'b0;
			pstate[0]    <= PS_EMPTY;
			pstate[1]    <= PS_EMPTY;
			pg_x_v[0]    <= 1'b0;
			pg_x_v[1]    <= 1'b0;
			pg_is_end[0] <= 1'b0;
			pg_is_end[1] <= 1'b0;
			seen_page0   <= 1'b0;
			hdr_busy     <= 1'b0;
			hdr_pl       <= 1'b0;
			hdr_first    <= 1'b0;
			hdr_req_i    <= 3'd0;
			hdr_rcv_i    <= 3'd0;
			sp_rr        <= 2'd0;
			sp_re        <= 1'b0;
			sp_addr      <= {PW1{1'b0}};
			sp_d0_v      <= 1'b0;
			sp_d0_who    <= 2'd0;
			sp_d1_v      <= 1'b0;
			sp_d1_who    <= 2'd0;
			pg_free      <= 2'b00;
			tok_plane    <= 1'b0;
			ur_plane     <= 1'b0;
			ur_start_cur <= 48'd0;
			tok_ended    <= 1'b0;
			tok_end_p    <= 48'd0;

			pf_tok_wr <= 3'd0; pf_tok_rd <= 3'd0; pf_tok_cnt <= 4'd0; pf_tok_act <= 1'b0;
			pf_uop_wr <= 3'd0; pf_uop_rd <= 3'd0; pf_uop_cnt <= 4'd0; pf_uop_act <= 1'b0;
			pf_ret_wr <= 3'd0; pf_ret_rd <= 3'd0; pf_ret_cnt <= 4'd0; pf_ret_act <= 1'b0;

			tk_st <= TS_WAIT_PAGE; tk_cur <= 48'd0; tk_ldep <= 2'd0; tk_out_v <= 1'b0;
			uo_st <= TS_WAIT_PAGE; uo_cur <= 48'd0; uo_ldep <= 2'd0; uo_out_v <= 1'b0; uo_done_pg <= 1'b0; uo_min_v <= 1'b0;
			rt_st <= TS_WAIT_PAGE; rt_cur <= 48'd0; rt_ldep <= 2'd0; rt_out_v <= 1'b0; rt_done_pg <= 1'b0; rt_min_v <= 1'b0;

			for (k = 0; k < SA_LF; k = k + 1) begin
				pp_v[k] <= 1'b0;
			end

			t_v <= 1'b0;
			ld_v <= 1'b0;
			ntok <= 32'd0;
			chk_on <= 1'b0;
			done <= 1'b0;
			bad <= 1'b0;
			short <= 1'b0;
			n_cyc <= 48'd0;
			n_bub <= 48'd0;
		end else begin
			pg_free <= 2'b00;

			/* Advance PS_FREEING -> PS_EMPTY after 1 cycle */
			if (pstate[0] == PS_FREEING) pstate[0] <= PS_EMPTY;
			if (pstate[1] == PS_FREEING) pstate[1] <= PS_EMPTY;

			if (start) begin
				pl_bad       <= 2'b00;
				phase        <= PH_INIT_CLR;
				running      <= 1'b1;
				ph_cnt       <= 21'd0;
				chk_armed    <= 1'b0;
				chk_cnt      <= 12'd0;
				p_idx        <= 48'd0;
				n_idx        <= 48'd0;
				n_valid      <= 1'b0;
				pstate[0]    <= PS_EMPTY;
				pstate[1]    <= PS_EMPTY;
				pg_x_v[0]    <= 1'b0;
				pg_x_v[1]    <= 1'b0;
				pg_is_end[0] <= 1'b0;
				pg_is_end[1] <= 1'b0;
				seen_page0   <= 1'b0;
				hdr_busy     <= 1'b0;
				sp_rr        <= 2'd0;
				sp_re        <= 1'b0;
				sp_d0_v      <= 1'b0;
				sp_d1_v      <= 1'b0;
				tok_plane    <= 1'b0;
				ur_plane     <= 1'b0;
				ur_start_cur <= 48'd0;
				tok_ended    <= 1'b0;
				tok_end_p    <= 48'd0;

				pf_tok_wr <= 3'd0; pf_tok_rd <= 3'd0; pf_tok_cnt <= 4'd0; pf_tok_act <= 1'b0;
				pf_uop_wr <= 3'd0; pf_uop_rd <= 3'd0; pf_uop_cnt <= 4'd0; pf_uop_act <= 1'b0;
				pf_ret_wr <= 3'd0; pf_ret_rd <= 3'd0; pf_ret_cnt <= 4'd0; pf_ret_act <= 1'b0;

				tk_st <= TS_WAIT_PAGE; tk_cur <= 48'd0; tk_ldep <= 2'd0; tk_out_v <= 1'b0;
				uo_st <= TS_WAIT_PAGE; uo_cur <= 48'd0; uo_ldep <= 2'd0; uo_out_v <= 1'b0; uo_done_pg <= 1'b0; uo_min_v <= 1'b0;
				rt_st <= TS_WAIT_PAGE; rt_cur <= 48'd0; rt_ldep <= 2'd0; rt_out_v <= 1'b0; rt_done_pg <= 1'b0; rt_min_v <= 1'b0;

				for (k = 0; k < SA_LF; k = k + 1) begin
					pp_v[k] <= 1'b0;
				end

				t_v    <= 1'b0;
				ld_v   <= 1'b0;
				chk_on <= 1'b0;
				done   <= 1'b0;
				bad    <= 1'b0;
				short  <= 1'b0;
				n_cyc  <= 48'd0;
				n_bub  <= 48'd0;
			end else begin
				/* Cycle and bubble counters */
				if (running) begin
					n_cyc <= n_cyc_inc;
					if (!t_v) begin
						n_bub <= n_bub_inc;
					end
				end

				/* chk_on delay counter */
				if (chk_armed && !chk_on) begin
					if (chk_cnt == CHK_DLY_M1[11:0]) begin
						chk_on <= 1'b1;
					end else begin
						chk_cnt <= chk_cnt_inc;
					end
				end

				/* ------------------------------------------------
				 * Scratchpad read pipeline & arbiter
				 * ------------------------------------------------ */
				sp_d1_v <= sp_d0_v &&
				           !((sp_d0_who == WHO_TOK) && tk_flush) &&
				           !((sp_d0_who == WHO_UOP) && uo_flush) &&
				           !((sp_d0_who == WHO_RET) && rt_flush);
				sp_d1_who <= sp_d0_who;

				if (running && !bad && !short && arb_v) begin
					sp_re     <= 1'b1;
					sp_d0_v   <= 1'b1;
					sp_d0_who <= arb_who;
					case (arb_who)
						WHO_HDR: begin
							sp_addr   <= {hdr_pl, {PW_M3{1'b0}}, hdr_req_i};
							hdr_req_i <= hdr_req_inc;
						end
						WHO_TOK: begin
							sp_addr   <= {pf_tok_pl, pf_tok_pc[PW-1:0]};
							pf_tok_pc <= pf_tok_pc_inc;
							sp_rr     <= 2'd1;
						end
						WHO_UOP: begin
							sp_addr   <= {pf_uop_pl, pf_uop_pc[PW-1:0]};
							pf_uop_pc <= pf_uop_pc_inc;
							sp_rr     <= 2'd2;
						end
						default: begin
							sp_addr   <= {pf_ret_pl, pf_ret_pc[PW-1:0]};
							pf_ret_pc <= pf_ret_pc_inc;
							sp_rr     <= 2'd0;
						end
					endcase
				end else begin
					sp_re   <= 1'b0;
					sp_d0_v <= 1'b0;
				end

				/* ------------------------------------------------
				 * Header reader
				 * ------------------------------------------------ */
				if (hdr_start_0) begin
					hdr_busy  <= 1'b1;
					hdr_pl    <= 1'b0;
					hdr_first <= !seen_page0;
					hdr_req_i <= 3'd0;
					hdr_rcv_i <= 3'd0;
				end else if (hdr_start_1) begin
					hdr_busy  <= 1'b1;
					hdr_pl    <= 1'b1;
					hdr_first <= 1'b0;
					hdr_req_i <= 3'd0;
					hdr_rcv_i <= 3'd0;
				end

				if (sp_d1_v && (sp_d1_who == WHO_HDR) && hdr_busy) begin
					case (hdr_rcv_i)
						3'd0: begin
							if ((sp_q[63:48] != 16'h5450) || hdr_co0 || hdr_co1 || hdr_co2 || (hdr_ret_e > TTB_PAGE_W[15:0])) begin
								pl_bad[hdr_pl] <= 1'b1;
								pstate[hdr_pl] <= PS_READY;
								hdr_busy       <= 1'b0;
							end else begin
								pl_bad[hdr_pl]   <= 1'b0;
								pl_tok_s[hdr_pl] <= hdr_base;
								pl_tok_e[hdr_pl] <= hdr_tok_e;
								pl_uop_s[hdr_pl] <= hdr_tok_e;
								pl_uop_e[hdr_pl] <= hdr_uop_e;
								pl_ret_s[hdr_pl] <= hdr_uop_e;
								pl_ret_e[hdr_pl] <= hdr_ret_e;
								if (!hdr_first) begin
									hdr_busy       <= 1'b0;
									pstate[hdr_pl] <= PS_READY;
								end else begin
									hdr_rcv_i <= hdr_rcv_inc;
								end
							end
						end
						3'd1: begin
							if (sp_q[31:0] != 32'h4E4C5054) begin
								pl_bad[hdr_pl] <= 1'b1;
								pstate[hdr_pl] <= PS_READY;
								hdr_busy       <= 1'b0;
							end else begin
								ntok      <= sp_q[63:32];
								hdr_rcv_i <= hdr_rcv_inc;
							end
						end
						3'd2: begin
							if (!hdr_w2_ok) begin
								pl_bad[hdr_pl] <= 1'b1;
								pstate[hdr_pl] <= PS_READY;
								hdr_busy       <= 1'b0;
							end else begin
								hdr_rcv_i <= hdr_rcv_inc;
							end
						end
						3'd3: begin
							if (!hdr_w3_ok) begin
								pl_bad[hdr_pl] <= 1'b1;
								pstate[hdr_pl] <= PS_READY;
								hdr_busy       <= 1'b0;
							end else begin
								hdr_rcv_i <= hdr_rcv_inc;
							end
						end
						default: begin
							if (!hdr_w4_ok) begin
								pl_bad[hdr_pl] <= 1'b1;
								pstate[hdr_pl] <= PS_READY;
								hdr_busy       <= 1'b0;
							end else begin
								hdr_busy       <= 1'b0;
								seen_page0     <= 1'b1;
								pstate[hdr_pl] <= PS_READY;
							end
						end
					endcase
				end

				/* ------------------------------------------------
				 * Prefetch FIFO updates (TOK / UOP / RET)
				 * ------------------------------------------------ */
				if (tk_flush) begin
					pf_tok_wr  <= 3'd0;
					pf_tok_rd  <= 3'd0;
					pf_tok_cnt <= 4'd0;
				end else begin
					if (tk_pf_push)
						pf_tok_wr <= pf_tok_wr_inc;
					if (tk_pf_pop) begin
						pf_tok_rd <= pf_tok_rd_inc;
					end
					if (tk_pf_push && !tk_pf_pop)      pf_tok_cnt <= pf_tok_cnt_inc;
					else if (!tk_pf_push && tk_pf_pop) pf_tok_cnt <= pf_tok_cnt_dec;
				end

				if (uo_flush) begin
					pf_uop_wr  <= 3'd0;
					pf_uop_rd  <= 3'd0;
					pf_uop_cnt <= 4'd0;
				end else begin
					if (uo_pf_push)
						pf_uop_wr <= pf_uop_wr_inc;
					if (uo_pf_pop) begin
						pf_uop_rd <= pf_uop_rd_inc;
					end
					if (uo_pf_push && !uo_pf_pop)      pf_uop_cnt <= pf_uop_cnt_inc;
					else if (!uo_pf_push && uo_pf_pop) pf_uop_cnt <= pf_uop_cnt_dec;
				end

				if (rt_flush) begin
					pf_ret_wr  <= 3'd0;
					pf_ret_rd  <= 3'd0;
					pf_ret_cnt <= 4'd0;
				end else begin
					if (rt_pf_push)
						pf_ret_wr <= pf_ret_wr_inc;
					if (rt_pf_pop) begin
						pf_ret_rd <= pf_ret_rd_inc;
					end
					if (rt_pf_push && !rt_pf_pop)      pf_ret_cnt <= pf_ret_cnt_inc;
					else if (!rt_pf_push && rt_pf_pop) pf_ret_cnt <= pf_ret_cnt_dec;
				end

				/* ------------------------------------------------
				 * TOK expander FSM
				 * ------------------------------------------------ */
				if (running && !bad && !short) begin
					case (tk_st)
						TS_WAIT_PAGE: begin
							if (pstate[tok_plane] == PS_READY) begin
								if (pl_bad[tok_plane]) begin
									bad <= 1'b1;
								end else begin
									pstate[tok_plane] <= PS_ACTIVE;
									pf_tok_pl  <= tok_plane;
									pf_tok_pc  <= pl_tok_s[tok_plane];
									pf_tok_end <= pl_tok_e[tok_plane];
									pf_tok_act <= 1'b1;
									tk_pc      <= pl_tok_s[tok_plane];
									tk_ldep    <= 2'd0;
									tk_st      <= TS_FETCH_HD;
								end
							end else if ((phase == PH_PLAN) && (pstate[tok_plane] == PS_EMPTY) && !pg_full[tok_plane] && pg_none && !hdr_busy) begin
								short <= 1'b1;
							end
						end
						TS_FETCH_HD: begin
							if (tk_pc == pf_tok_end) begin
								bad        <= 1'b1;
								pf_tok_act <= 1'b0;
							end else if (pf_tok_cnt != 4'd0) begin
								tk_pc <= tk_pc_inc;
								if (!tk_opc_ok) begin
									bad        <= 1'b1;
									pf_tok_act <= 1'b0;
								end else begin
									tk_opc <= pf_tok_head[4:0];
									tk_d   <= pf_tok_head[12:5];
									tk_n   <= pf_tok_head[24:13];
									tk_iv  <= pf_tok_head[28:25];
									tk_p   <= pf_tok_head[63:29];
									case (pf_tok_head[4:0])
										OPC_LOOP: begin
											tk_lpc[tk_ldep[0]] <= tk_pc_inc;
											tk_lk[tk_ldep[0]]  <= pf_tok_head[44:29];
											tk_li[tk_ldep[0]]  <= 16'd0;
											tk_ldep            <= tk_ldep_inc;
										end
										OPC_ENDL: begin
											if (tk_li_inc < ((tk_ldep == 2'd2) ? tk_lk[1] : tk_lk[0])) begin
												if (tk_ldep == 2'd2) begin
													tk_li[1]  <= tk_li_inc;
													tk_pc     <= tk_lpc[1];
													pf_tok_pc <= tk_lpc[1];
												end else begin
													tk_li[0]  <= tk_li_inc;
													tk_pc     <= tk_lpc[0];
													pf_tok_pc <= tk_lpc[0];
												end
											end else begin
												tk_ldep <= tk_ldep_dec;
											end
										end
										OPC_WAIT: begin
											tk_cur <= tk_cur_plus_w;
										end
										OPC_NEXT: begin
											pg_x_v[tok_plane]    <= 1'b1;
											pg_x[tok_plane]      <= tk_cur;
											pg_is_end[tok_plane] <= 1'b0;
											pf_tok_act           <= 1'b0;
											tok_plane            <= ~tok_plane;
											tk_st                <= TS_WAIT_PAGE;
										end
										OPC_END: begin
											pg_x_v[tok_plane]    <= 1'b1;
											pg_x[tok_plane]      <= tk_cur;
											pg_is_end[tok_plane] <= 1'b1;
											tok_ended            <= 1'b1;
											tok_end_p            <= tk_end_plus_lf;
											pf_tok_act           <= 1'b0;
											tk_st                <= TS_DONE_PAGE;
										end
										OPC_NOP: begin
											tk_st <= TS_NOP_CALC;
										end
										OPC_MAC: begin
											tk_egot  <= 2'd0;
											tk_eneed <= 2'd1;
											tk_st    <= TS_FETCH_EXT;
										end
										OPC_LOAD: begin
											tk_egot  <= 2'd0;
											tk_eneed <= 2'd2;
											tk_st    <= TS_FETCH_EXT;
										end
										default: begin
											/* DRN, CONST, POP */
											tk_st <= TS_SETUP;
										end
									endcase
								end
							end
						end
						TS_FETCH_EXT: begin
							if (pf_tok_cnt != 4'd0) begin
								tk_pc <= tk_pc_inc;
								if (tk_egot == 2'd0) tk_ext0 <= pf_tok_head;
								else                 tk_ext1 <= pf_tok_head;
								if (tk_egot_inc == tk_eneed) begin
									tk_st <= TS_SETUP;
								end else begin
									tk_egot <= tk_egot_inc;
								end
							end
						end
						TS_NOP_CALC: begin
							tk_cur <= tk_nop_end;
							tk_st  <= TS_FETCH_HD;
						end
						TS_SETUP: begin
							tk_out_t      <= tk_cur_plus_d;
							tk_rem        <= tk_n;
							tk_first_item <= 1'b1;
							tk_first_iter <= tk_fi;
							tk_sel        <= tk_p[24:21];
							tk_ca         <= tk_p[10:1];
							tk_toff       <= 8'd0;
							tk_tile       <= tk_ext1[7:0];
							tk_tneff      <= (tk_ext1[15:8] == 8'd0) ? 8'd1 : tk_ext1[15:8];
							tk_jzero      <= 1'b1;
							tk_addr       <= {12'd0, tk_ext0[24:5]};
							if (((tk_opc == OPC_MAC) || (tk_opc == OPC_LOAD)) &&
							    (((tk_i1 != 16'd0) && (tk_ext0[46:35] != 12'd0)) ||
							     ((tk_i2 != 16'd0) && (tk_ext0[58:47] != 12'd0)))) begin
								if ((tk_i1 != 16'd0) && (tk_ext0[46:35] != 12'd0)) begin
									tk_mph   <= 2'd0;
									tk_mcnt  <= tk_i1;
									tk_mstep <= {{20{tk_ext0[46]}}, tk_ext0[46:35]};
								end else begin
									tk_mph   <= 2'd1;
									tk_mcnt  <= tk_i2;
									tk_mstep <= {{20{tk_ext0[58]}}, tk_ext0[58:47]};
								end
								tk_st <= TS_MUL_OFF;
							end else begin
								tk_out_v <= 1'b1;
								tk_st    <= TS_EMIT;
							end
						end
						TS_MUL_OFF: begin
							if (tk_mcnt[0]) begin
								tk_addr <= tk_addr_plus_m;
							end
							if (tk_mcnt[15:1] != 15'd0) begin
								tk_mcnt  <= {1'b0, tk_mcnt[15:1]};
								tk_mstep <= {tk_mstep[30:0], 1'b0};
							end else if ((tk_mph == 2'd0) && (tk_i2 != 16'd0) && (tk_ext0[58:47] != 12'd0)) begin
								tk_mph   <= 2'd1;
								tk_mcnt  <= tk_i2;
								tk_mstep <= {{20{tk_ext0[58]}}, tk_ext0[58:47]};
							end else begin
								tk_out_v <= 1'b1;
								tk_st    <= TS_EMIT;
							end
						end
						TS_EMIT: begin
							if (emit_plan && tk_hit) begin
								if (tk_rem == 12'd1) begin
									tk_cur   <= tk_t_plus1;
									tk_out_v <= 1'b0;
									tk_st    <= TS_FETCH_HD;
								end else begin
									tk_rem        <= tk_rem_dec;
									tk_first_item <= 1'b0;
									tk_out_t      <= tk_t_step;
									if (tk_opc == OPC_MAC) begin
										tk_addr <= tk_addr_plus_sn;
										tk_sel  <= tk_sel_inc;
									end else if (tk_opc == OPC_CONST) begin
										tk_ca <= tk_ca_inc;
									end else if (tk_opc == OPC_LOAD) begin
										if (tk_toff_inc == tk_tneff) begin
											tk_toff  <= 8'd0;
											tk_tile  <= tk_ext1[7:0];
											tk_addr  <= tk_addr_plus_sn;
											tk_jzero <= 1'b0;
										end else begin
											tk_toff <= tk_toff_inc;
											tk_tile <= tk_tile_inc;
										end
									end
								end
							end
						end
						default: begin
							/* TS_DONE_PAGE */
						end
					endcase
				end

				/* ------------------------------------------------
				 * UOP expander FSM
				 * ------------------------------------------------ */
				if (running && !bad && !short) begin
					if (ur_switch_pg) begin
						uo_cur     <= pg_x[ur_plane];
						uo_out_v   <= 1'b0;
						uo_done_pg <= 1'b0;
						uo_min_v   <= 1'b0;
						pf_uop_act <= 1'b0;
						uo_st      <= TS_WAIT_PAGE;
					end else begin
						case (uo_st)
							TS_WAIT_PAGE: begin
								if (pstate[ur_plane] == PS_ACTIVE) begin
									pf_uop_pl  <= ur_plane;
									pf_uop_pc  <= pl_uop_s[ur_plane];
									pf_uop_end <= pl_uop_e[ur_plane];
									pf_uop_act <= 1'b1;
									uo_pc      <= pl_uop_s[ur_plane];
									uo_cur     <= ur_start_cur;
									uo_min_t   <= ur_start_cur;
									uo_min_v   <= 1'b1;
									uo_ldep    <= 2'd0;
									uo_st      <= TS_FETCH_HD;
								end
							end
							TS_FETCH_HD: begin
								if (uo_pc == pf_uop_end) begin
									uo_done_pg <= 1'b1;
									uo_min_v   <= 1'b0;
									pf_uop_act <= 1'b0;
									uo_st      <= TS_DONE_PAGE;
								end else if (pf_uop_cnt != 4'd0) begin
									uo_pc <= uo_pc_inc;
									if (!uo_opc_ok) begin
										bad        <= 1'b1;
										pf_uop_act <= 1'b0;
									end else begin
										uo_opc <= pf_uop_head[4:0];
										uo_n   <= pf_uop_head[24:13];
										uo_iv  <= pf_uop_head[28:25];
										uo_p   <= pf_uop_head[63:29];
										case (pf_uop_head[4:0])
											OPC_LOOP: begin
												uo_lpc[uo_ldep[0]] <= uo_pc_inc;
												uo_lk[uo_ldep[0]]  <= pf_uop_head[44:29];
												uo_li[uo_ldep[0]]  <= 16'd0;
												uo_ldep            <= uo_ldep_inc;
											end
											OPC_ENDL: begin
												if (uo_li_inc < ((uo_ldep == 2'd2) ? uo_lk[1] : uo_lk[0])) begin
													if (uo_ldep == 2'd2) begin
														uo_li[1]  <= uo_li_inc;
														uo_pc     <= uo_lpc[1];
														pf_uop_pc <= uo_lpc[1];
													end else begin
														uo_li[0]  <= uo_li_inc;
														uo_pc     <= uo_lpc[0];
														pf_uop_pc <= uo_lpc[0];
													end
												end else begin
													uo_ldep <= uo_ldep_dec;
												end
											end
											OPC_WAIT: begin
												uo_cur   <= uo_cur_plus_w;
												uo_min_t <= uo_cur_plus_w;
												uo_min_v <= 1'b1;
											end
											OPC_U1: begin
												uo_min_t <= uo_cur_plus_d;
												uo_min_v <= 1'b1;
												uo_egot  <= 3'd0;
												uo_eneed <= 3'd1;
												uo_st    <= TS_FETCH_EXT;
											end
											default: begin
												/* UD, UP */
												uo_min_t <= uo_cur_plus_d;
												uo_min_v <= 1'b1;
												uo_egot  <= 3'd0;
												uo_eneed <= 3'd4;
												uo_st    <= TS_FETCH_EXT;
											end
										endcase
									end
								end
							end
							TS_FETCH_EXT: begin
								if (pf_uop_cnt != 4'd0) begin
									uo_pc <= uo_pc_inc;
									case (uo_egot)
										3'd0: uo_ext0 <= pf_uop_head;
										3'd1: uo_ext1 <= pf_uop_head;
										3'd2: uo_ext2 <= pf_uop_head;
										default: uo_ext3 <= pf_uop_head;
									endcase
									if (uo_egot_inc == uo_eneed) begin
										uo_st <= TS_SETUP;
									end else begin
										uo_egot <= uo_egot_inc;
									end
								end
							end
							TS_SETUP: begin
								uo_out_t      <= uo_min_t;
								uo_rem        <= uo_n;
								uo_first_iter <= uo_fi;
								uo_q          <= {6'd0, uo_i0};
								uo_j          <= {6'd0, uo_ic0};
								uo_c0         <= uo_c0_init;
								uo_c1         <= uo_c1_init;
								uo_c2         <= uo_c2_init;
								uo_c3         <= uo_c3_init;
								uo_key        <= uo_key_init;
								uo_ra_a       <= {12'd0, uo_ext0[24:5]};
								uo_rb_a       <= {12'd0, uo_ext1[24:5]};
								uo_w_a        <= {12'd0, uo_ext2[24:5]};
								if ((uo_opc != OPC_U1) && ((uo_i1 != 16'd0) || (uo_i2 != 16'd0) || (uo_ic0 != 8'd0))) begin
									if (uo_i1 != 16'd0) begin
										uo_mph   <= 2'd0;
										uo_mcnt  <= uo_i1;
										uo_ms_ra <= {{20{uo_ext0[46]}}, uo_ext0[46:35]};
										uo_ms_rb <= {{20{uo_ext1[46]}}, uo_ext1[46:35]};
										uo_ms_w  <= {{20{uo_ext2[46]}}, uo_ext2[46:35]};
									end else if (uo_i2 != 16'd0) begin
										uo_mph   <= 2'd1;
										uo_mcnt  <= uo_i2;
										uo_ms_ra <= {{20{uo_ext0[58]}}, uo_ext0[58:47]};
										uo_ms_rb <= {{20{uo_ext1[58]}}, uo_ext1[58:47]};
										uo_ms_w  <= {{20{uo_ext2[58]}}, uo_ext2[58:47]};
									end else begin
										uo_mph   <= 2'd2;
										uo_mcnt  <= {8'd0, uo_ic0};
										uo_ms_ra <= {{22{uo_ext0[34]}}, uo_ext0[34:25]};
										uo_ms_rb <= {{22{uo_ext1[34]}}, uo_ext1[34:25]};
										uo_ms_w  <= {{22{uo_ext2[34]}}, uo_ext2[34:25]};
									end
									uo_st <= TS_MUL_OFF;
								end else begin
									uo_out_v <= 1'b1;
									uo_min_v <= 1'b0;
									uo_st    <= TS_EMIT;
								end
							end
							TS_MUL_OFF: begin
								if (uo_mcnt[0]) begin
									uo_ra_a <= uo_ra_plus_m;
									uo_rb_a <= uo_rb_plus_m;
									uo_w_a  <= uo_w_plus_m;
								end
								if (uo_mcnt[15:1] != 15'd0) begin
									uo_mcnt  <= {1'b0, uo_mcnt[15:1]};
									uo_ms_ra <= {uo_ms_ra[30:0], 1'b0};
									uo_ms_rb <= {uo_ms_rb[30:0], 1'b0};
									uo_ms_w  <= {uo_ms_w[30:0],  1'b0};
								end else if ((uo_mph == 2'd0) && (uo_i2 != 16'd0)) begin
									uo_mph   <= 2'd1;
									uo_mcnt  <= uo_i2;
									uo_ms_ra <= {{20{uo_ext0[58]}}, uo_ext0[58:47]};
									uo_ms_rb <= {{20{uo_ext1[58]}}, uo_ext1[58:47]};
									uo_ms_w  <= {{20{uo_ext2[58]}}, uo_ext2[58:47]};
								end else if ((uo_mph != 2'd2) && (uo_ic0 != 8'd0)) begin
									uo_mph   <= 2'd2;
									uo_mcnt  <= {8'd0, uo_ic0};
									uo_ms_ra <= {{22{uo_ext0[34]}}, uo_ext0[34:25]};
									uo_ms_rb <= {{22{uo_ext1[34]}}, uo_ext1[34:25]};
									uo_ms_w  <= {{22{uo_ext2[34]}}, uo_ext2[34:25]};
								end else begin
									uo_out_v <= 1'b1;
									uo_min_v <= 1'b0;
									uo_st    <= TS_EMIT;
								end
							end
							TS_EMIT: begin
								if (emit_plan && uo_hit) begin
									if (uo_rem == 12'd1) begin
										uo_cur   <= uo_t_plus1;
										uo_min_t <= uo_t_plus1;
										uo_min_v <= 1'b1;
										uo_out_v <= 1'b0;
										uo_st    <= TS_FETCH_HD;
									end else begin
										uo_rem   <= uo_rem_dec;
										uo_out_t <= uo_t_step;
										uo_q     <= uo_q_inc;
										if (uo_j_wrap) begin
											uo_j    <= uo_j_inc;
											uo_ra_a <= uo_ra_plus_sn;
											uo_rb_a <= uo_rb_plus_sn;
											uo_w_a  <= uo_w_plus_sn;
											if (uo_misc[32]) uo_c0 <= uo_c0_inc;
											if (uo_misc[33]) uo_c1 <= uo_c1_inc;
											if (uo_misc[34]) uo_c2 <= uo_c2_inc;
											if (uo_misc[35]) uo_c3 <= uo_c3_inc;
											if (uo_p[3:0] == U_SCORE) uo_key <= uo_key_inc;
										end
									end
								end
							end
							default: begin
								/* TS_DONE_PAGE */
							end
						endcase
					end
				end

				/* ------------------------------------------------
				 * RET expander FSM
				 * ------------------------------------------------ */
				if (running && !bad && !short) begin
					if (ur_switch_pg) begin
						rt_cur     <= pg_x[ur_plane];
						rt_out_v   <= 1'b0;
						rt_done_pg <= 1'b0;
						rt_min_v   <= 1'b0;
						pf_ret_act <= 1'b0;
						rt_st      <= TS_WAIT_PAGE;
					end else begin
						case (rt_st)
							TS_WAIT_PAGE: begin
								if (pstate[ur_plane] == PS_ACTIVE) begin
									pf_ret_pl  <= ur_plane;
									pf_ret_pc  <= pl_ret_s[ur_plane];
									pf_ret_end <= pl_ret_e[ur_plane];
									pf_ret_act <= 1'b1;
									rt_pc      <= pl_ret_s[ur_plane];
									rt_cur     <= ur_start_cur;
									rt_min_v   <= 1'b0;
									rt_ldep    <= 2'd0;
									rt_st      <= TS_FETCH_HD;
								end
							end
							TS_FETCH_HD: begin
								if (rt_pc == pf_ret_end) begin
									rt_done_pg <= 1'b1;
									rt_min_v   <= 1'b0;
									pf_ret_act <= 1'b0;
									rt_st      <= TS_DONE_PAGE;
								end else if (pf_ret_cnt != 4'd0) begin
									rt_pc <= rt_pc_inc;
									if (!rt_opc_ok) begin
										bad        <= 1'b1;
										pf_ret_act <= 1'b0;
									end else begin
										rt_n   <= pf_ret_head[24:13];
										rt_iv  <= pf_ret_head[28:25];
										rt_p   <= pf_ret_head[63:29];
										case (pf_ret_head[4:0])
											OPC_LOOP: begin
												rt_lpc[rt_ldep[0]] <= rt_pc_inc;
												rt_lk[rt_ldep[0]]  <= pf_ret_head[44:29];
												rt_li[rt_ldep[0]]  <= 16'd0;
												rt_ldep            <= rt_ldep_inc;
											end
											OPC_ENDL: begin
												if (rt_li_inc < ((rt_ldep == 2'd2) ? rt_lk[1] : rt_lk[0])) begin
													if (rt_ldep == 2'd2) begin
														rt_li[1]  <= rt_li_inc;
														rt_pc     <= rt_lpc[1];
														pf_ret_pc <= rt_lpc[1];
													end else begin
														rt_li[0]  <= rt_li_inc;
														rt_pc     <= rt_lpc[0];
														pf_ret_pc <= rt_lpc[0];
													end
												end else begin
													rt_ldep <= rt_ldep_dec;
												end
											end
											OPC_WAIT: begin
												rt_cur   <= rt_cur_plus_w;
												rt_min_v <= 1'b0;
											end
											default: begin
												/* RD */
												rt_min_t <= rt_cur_plus_d;
												rt_min_v <= 1'b1;
												rt_egot  <= 2'd0;
												rt_eneed <= 2'd2;
												rt_st    <= TS_FETCH_EXT;
											end
										endcase
									end
								end
							end
							TS_FETCH_EXT: begin
								if (pf_ret_cnt != 4'd0) begin
									rt_pc <= rt_pc_inc;
									if (rt_egot == 2'd0) rt_ext0 <= pf_ret_head;
									else                 rt_ext1 <= pf_ret_head;
									if (rt_egot_inc == rt_eneed) begin
										rt_st <= TS_SETUP;
									end else begin
										rt_egot <= rt_egot_inc;
									end
								end
							end
							TS_SETUP: begin
								rt_out_t <= rt_min_t;
								rt_rem   <= rt_n;
								rt_toff  <= 8'd0;
								rt_tile  <= rt_ext1[7:0];
								rt_tneff <= (rt_ext1[15:8] == 8'd0) ? 8'd1 : rt_ext1[15:8];
								rt_addr  <= {12'd0, rt_ext0[24:5]};
								if (((rt_i1 != 16'd0) && (rt_ext0[46:35] != 12'd0)) ||
								    ((rt_i2 != 16'd0) && (rt_ext0[58:47] != 12'd0))) begin
									if ((rt_i1 != 16'd0) && (rt_ext0[46:35] != 12'd0)) begin
										rt_mph   <= 2'd0;
										rt_mcnt  <= rt_i1;
										rt_mstep <= {{20{rt_ext0[46]}}, rt_ext0[46:35]};
									end else begin
										rt_mph   <= 2'd1;
										rt_mcnt  <= rt_i2;
										rt_mstep <= {{20{rt_ext0[58]}}, rt_ext0[58:47]};
									end
									rt_st <= TS_MUL_OFF;
								end else begin
									rt_out_v <= 1'b1;
									rt_min_v <= 1'b0;
									rt_st    <= TS_EMIT;
								end
							end
							TS_MUL_OFF: begin
								if (rt_mcnt[0]) begin
									rt_addr <= rt_addr_plus_m;
								end
								if (rt_mcnt[15:1] != 15'd0) begin
									rt_mcnt  <= {1'b0, rt_mcnt[15:1]};
									rt_mstep <= {rt_mstep[30:0], 1'b0};
								end else if ((rt_mph == 2'd0) && (rt_i2 != 16'd0) && (rt_ext0[58:47] != 12'd0)) begin
									rt_mph   <= 2'd1;
									rt_mcnt  <= rt_i2;
									rt_mstep <= {{20{rt_ext0[58]}}, rt_ext0[58:47]};
								end else begin
									rt_out_v <= 1'b1;
									rt_min_v <= 1'b0;
									rt_st    <= TS_EMIT;
								end
							end
							TS_EMIT: begin
								if (emit_plan && rt_hit) begin
									if (rt_rem == 12'd1) begin
										rt_cur   <= rt_t_plus1;
										rt_min_v <= 1'b0;
										rt_out_v <= 1'b0;
										rt_st    <= TS_FETCH_HD;
									end else begin
										rt_rem   <= rt_rem_dec;
										rt_out_t <= rt_t_step;
										if (rt_toff_inc == rt_tneff) begin
											rt_toff <= 8'd0;
											rt_tile <= rt_ext1[7:0];
											rt_addr <= rt_addr_plus_sn;
										end else begin
											rt_toff <= rt_toff_inc;
											rt_tile <= rt_tile_inc;
										end
									end
								end
							end
							default: begin
								/* TS_DONE_PAGE */
							end
						endcase
					end
				end

				/* Plane handover for UOP/RET */
				if (ur_switch_pg) begin
					pg_free[ur_plane]  <= 1'b1;
					pstate[ur_plane]   <= PS_FREEING;
					pg_x_v[ur_plane]   <= 1'b0;
					ur_start_cur       <= pg_x[ur_plane];
					ur_plane           <= ~ur_plane;
				end

				/* ------------------------------------------------
				 * Main token emission (1-cycle decision-to-output)
				 * ------------------------------------------------ */
				t_v  <= 1'b0;
				ld_v <= 1'b0;

				if (can_run) begin
					case (phase)
						PH_INIT_CLR: begin
							t_v        <= 1'b1;
							ld_v       <= 1'b1;
							t_op       <= T_CLR;
							t_x        <= CLR_ALL;
							t_cexp     <= 1'b0;
							t_fd_v     <= 1'b0;
							t_u        <= {UW{1'b0}};
							t_rt_v     <= 1'b0;
							ld_src     <= SRC_NONE;
							ld_w0_pop  <= 1'b0;
							ld_e_pop   <= 1'b0;
							ld_store   <= 1'b0;
							chk_armed  <= 1'b1;
							chk_cnt    <= 12'd0;
							ph_cnt     <= 21'd0;
							phase      <= PH_INIT_NOP;
						end
						PH_INIT_NOP: begin
							t_v       <= 1'b1;
							ld_v      <= 1'b1;
							t_op      <= T_NOP;
							t_cexp    <= 1'b0;
							t_fd_v    <= 1'b0;
							t_u       <= {UW{1'b0}};
							t_rt_v    <= 1'b0;
							ld_src    <= SRC_NONE;
							ld_w0_pop <= 1'b0;
							ld_e_pop  <= 1'b0;
							ld_store  <= 1'b0;
							if (ph_cnt_inc == N_INIT_NOP[20:0]) begin
								ph_cnt <= 21'd0;
								phase  <= PH_PLAN;
							end else begin
								ph_cnt <= ph_cnt_inc;
							end
						end
						PH_PLAN: begin
							if (plan_done) begin
								ph_cnt <= 21'd0;
								phase  <= PH_END_NOP;
							end else if (emit_plan) begin
								t_v  <= 1'b1;
								ld_v <= 1'b1;

								/* Delayed TOK fields (n = p - SA_LF) */
								if (pp_v[0]) begin
									t_op          <= pp_op[0];
									t_g           <= pp_g[0];
									t_sh          <= pp_sh[0];
									t_cexp        <= pp_cexp[0];
									t_tile        <= pp_tile[0];
									t_x           <= pp_x[0];
									t_m           <= pp_m[0];
									t_s           <= pp_s[0];
									t_a           <= pp_a[0];
									t_ev          <= pp_ev[0];
									t_en          <= pp_en[0];
									t_eclr        <= pp_eclr[0];
									ld_src        <= pp_src[0];
									ld_fmt        <= pp_fmt[0];
									ld_first      <= pp_first[0];
									ld_last       <= pp_last[0];
									ld_rewind     <= pp_rew[0];
									ld_w0_pop     <= pp_w0pop[0];
									ld_e_pop      <= pp_epop[0];
									ld_e_dst      <= pp_edst[0];
									ld_vmax_clr   <= pp_vclr[0];
									ld_tkey_sel   <= pp_tksel[0];
									ld_tkey_first <= pp_tkfirst[0];
									ld_io         <= pp_io[0];
									ld_ca         <= pp_ca[0];
								end else begin
									t_op          <= T_NOP;
									t_cexp        <= 1'b0;
									ld_src        <= SRC_NONE;
									ld_w0_pop     <= 1'b0;
									ld_e_pop      <= 1'b0;
									ld_first      <= 1'b0;
									ld_last       <= 1'b0;
									ld_rewind     <= 1'b0;
									ld_e_dst      <= 1'b0;
									ld_vmax_clr   <= 1'b0;
									ld_tkey_first <= 1'b0;
									ld_io         <= 2'd0;
									ld_ca         <= 10'd0;
								end

								/* Feed read from current TOK item at p */
								if (tk_hit && (tk_opc == OPC_MAC)) begin
									t_fd_v <= 1'b1;
									t_fd_m <= tk_ext0[2:1];
									t_fd_s <= tk_ext0[4:3];
									t_fd_a <= tk_addr[SA_MEM_AW-1:0];
									t_fd_n <= tk_p[25+EW-1:25];
								end else begin
									t_fd_v <= 1'b0;
								end

								/* Edge unit op: LOAD st=1 (LSTAT) or UOP track */
								if (pp_v[0] && (pp_op[0] == T_LOAD) && pp_st[0]) begin
									t_u      <= {1'b1, 1'b0, {IW{1'b0}}};
									t_u_op   <= U_LSTAT;
									t_u_fl   <= {1'b0, pp_fi[0], pp_mu[0], 1'b1};
									t_u_grp  <= pp_grp[0];
									t_ra_v   <= 1'b0;
									t_rb_v   <= 1'b0;
									t_w_v    <= 1'b0;
									t_u_ev   <= 1'b0;
									t_u_en   <= {EW{1'b0}};
									t_u_eclr <= 1'b0;
								end else if (uo_hit) begin
									t_u      <= {1'b1, (uo_opc == OPC_UD), uo_idx};
									t_u_op   <= uo_p[3:0];
									t_u_fl   <= uo_fl_o;
									t_u_grp  <= uo_p[17:12];
									t_ra_v   <= (uo_opc != OPC_U1) && uo_ext0[0];
									t_ra_m   <= uo_ext0[2:1];
									t_ra_s   <= uo_ext0[4:3];
									t_ra_a   <= uo_ra_half;
									t_rb_v   <= (uo_opc != OPC_U1) && uo_ext1[0];
									t_rb_m   <= uo_ext1[2:1];
									t_rb_s   <= uo_ext1[4:3];
									t_rb_a   <= uo_rb_half;
									t_w_v    <= (uo_opc != OPC_U1) && uo_ext2[0];
									t_w_m    <= uo_ext2[2:1];
									t_w_s    <= uo_ext2[4:3];
									t_w_a    <= uo_w_half;
									t_u_ev   <= uo_p[18];
									t_u_en   <= uo_p[20+EW-1:20];
									t_u_eclr <= uo_p[19] & uo_f;
									t_c0     <= uo_c0;
									t_c1     <= uo_c1;
									t_c2     <= uo_c2;
									t_c3     <= uo_c3;
									t_key    <= uo_key;
								end else begin
									t_u    <= {UW{1'b0}};
									t_ra_v <= 1'b0;
									t_rb_v <= 1'b0;
									t_w_v  <= 1'b0;
									t_u_ev <= 1'b0;
								end

								/* Return read from RET track */
								if (rt_hit) begin
									t_rt_v    <= 1'b1;
									t_rt_tile <= rt_tile;
									t_rt_kind <= rt_p[1:0];
									t_rt_exp  <= rt_p[2];
									t_rt_m    <= rt_ext0[2:1];
									t_rt_s    <= rt_ext0[4:3];
									t_rt_a    <= rt_addr[SA_MEM_AW-1:0];
									ld_store  <= (rt_p[1:0] == K_STORE);
								end else begin
									t_rt_v   <= 1'b0;
									ld_store <= 1'b0;
								end

								/* Shift SA_LF-stage TOK delay pipe */
								for (k = 0; k < SA_LF - 1; k = k + 1) begin
									pp_v[k]       <= pp_v[k+1];
									pp_op[k]      <= pp_op[k+1];
									pp_g[k]       <= pp_g[k+1];
									pp_sh[k]      <= pp_sh[k+1];
									pp_cexp[k]    <= pp_cexp[k+1];
									pp_tile[k]    <= pp_tile[k+1];
									pp_x[k]       <= pp_x[k+1];
									pp_m[k]       <= pp_m[k+1];
									pp_s[k]       <= pp_s[k+1];
									pp_a[k]       <= pp_a[k+1];
									pp_ev[k]      <= pp_ev[k+1];
									pp_en[k]      <= pp_en[k+1];
									pp_eclr[k]    <= pp_eclr[k+1];
									pp_src[k]     <= pp_src[k+1];
									pp_fmt[k]     <= pp_fmt[k+1];
									pp_first[k]   <= pp_first[k+1];
									pp_last[k]    <= pp_last[k+1];
									pp_rew[k]     <= pp_rew[k+1];
									pp_w0pop[k]   <= pp_w0pop[k+1];
									pp_epop[k]    <= pp_epop[k+1];
									pp_edst[k]    <= pp_edst[k+1];
									pp_vclr[k]    <= pp_vclr[k+1];
									pp_tksel[k]   <= pp_tksel[k+1];
									pp_tkfirst[k] <= pp_tkfirst[k+1];
									pp_io[k]      <= pp_io[k+1];
									pp_ca[k]      <= pp_ca[k+1];
									pp_st[k]      <= pp_st[k+1];
									pp_mu[k]      <= pp_mu[k+1];
									pp_fi[k]      <= pp_fi[k+1];
									pp_grp[k]     <= pp_grp[k+1];
								end

								pp_v[SA_LF-1]       <= nxt_pp_v;
								pp_op[SA_LF-1]      <= nxt_pp_op;
								pp_g[SA_LF-1]       <= nxt_pp_g;
								pp_sh[SA_LF-1]      <= nxt_pp_sh;
								pp_cexp[SA_LF-1]    <= nxt_pp_cexp;
								pp_tile[SA_LF-1]    <= nxt_pp_tile;
								pp_x[SA_LF-1]       <= nxt_pp_x;
								pp_m[SA_LF-1]       <= nxt_pp_m;
								pp_s[SA_LF-1]       <= nxt_pp_s;
								pp_a[SA_LF-1]       <= nxt_pp_a;
								pp_ev[SA_LF-1]      <= nxt_pp_ev;
								pp_en[SA_LF-1]      <= nxt_pp_en;
								pp_eclr[SA_LF-1]    <= nxt_pp_eclr;
								pp_src[SA_LF-1]     <= nxt_pp_src;
								pp_fmt[SA_LF-1]     <= nxt_pp_fmt;
								pp_first[SA_LF-1]   <= nxt_pp_first;
								pp_last[SA_LF-1]    <= nxt_pp_last;
								pp_rew[SA_LF-1]     <= nxt_pp_rew;
								pp_w0pop[SA_LF-1]   <= nxt_pp_w0pop;
								pp_epop[SA_LF-1]    <= nxt_pp_epop;
								pp_edst[SA_LF-1]    <= nxt_pp_edst;
								pp_vclr[SA_LF-1]    <= nxt_pp_vclr;
								pp_tksel[SA_LF-1]   <= nxt_pp_tksel;
								pp_tkfirst[SA_LF-1] <= nxt_pp_tkfirst;
								pp_io[SA_LF-1]      <= nxt_pp_io;
								pp_ca[SA_LF-1]      <= nxt_pp_ca;
								pp_st[SA_LF-1]      <= nxt_pp_st;
								pp_mu[SA_LF-1]      <= nxt_pp_mu;
								pp_fi[SA_LF-1]      <= nxt_pp_fi;
								pp_grp[SA_LF-1]     <= nxt_pp_grp;

								/* Advance physical token index p and logical index n */
								p_idx <= p_idx_inc;
								if (n_valid) begin
									n_idx <= n_idx_inc;
								end else if (p_idx_inc == {40'd0, SA_LF[7:0]}) begin
									n_valid <= 1'b1;
									n_idx   <= 48'd0;
								end

								/* Check if this was the last plan token */
								if (tok_ended && (p_idx_inc == tok_end_p)) begin
									ph_cnt <= 21'd0;
									phase  <= PH_END_NOP;
								end
							end
						end
						PH_END_NOP: begin
							t_v       <= 1'b1;
							ld_v      <= 1'b1;
							t_op      <= T_NOP;
							t_cexp    <= 1'b0;
							t_fd_v    <= 1'b0;
							t_u       <= {UW{1'b0}};
							t_rt_v    <= 1'b0;
							ld_src    <= SRC_NONE;
							ld_w0_pop <= 1'b0;
							ld_e_pop  <= 1'b0;
							ld_store  <= 1'b0;
							if (ph_cnt_inc == N_END_NOP[20:0]) begin
								phase <= PH_END_CLR;
							end else begin
								ph_cnt <= ph_cnt_inc;
							end
						end
						PH_END_CLR: begin
							t_v       <= 1'b1;
							ld_v      <= 1'b1;
							t_op      <= T_CLR;
							t_x       <= CLR_SUMS;
							t_cexp    <= 1'b0;
							t_fd_v    <= 1'b0;
							t_u       <= {UW{1'b0}};
							t_rt_v    <= 1'b0;
							ld_src    <= SRC_NONE;
							ld_w0_pop <= 1'b0;
							ld_e_pop  <= 1'b0;
							ld_store  <= 1'b0;
							phase     <= PH_FINISH;
						end
						PH_FINISH: begin
							done      <= 1'b1;
							chk_on    <= 1'b0;
							chk_armed <= 1'b0;
							running   <= 1'b0;
							phase     <= PH_IDLE;
						end
						default: begin
							/* PH_IDLE */
						end
					endcase
				end
			end
		end
	end
endmodule

`default_nettype wire
