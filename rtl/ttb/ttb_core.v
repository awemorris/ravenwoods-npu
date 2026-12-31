/*
 * Lumiere GPU
 * Copyright (C) 2026 Awe Morris
 *
 * SPDX-License-Identifier: Zlib
 */

/*
 * ttb_core: top-level single-clock TTB core integrating ttb_seq, ttb_loader,
 * ttb_array, ttb_dma, ttb_job, ttb_regs, and the 2-plane plan scratchpad.
 */

`timescale 1ns / 1ps
`default_nettype none

module ttb_core #(
	parameter SA_C            = 8,
	parameter SA_NT           = 1,
	parameter SA_ACC_W        = 61,
	parameter TTB_FR          = 1,
	parameter SA_MACC         = 1,
	parameter SA_NMEM         = 3,
	parameter SA_MEM_AW       = 12,
	parameter SA_NGRP         = 4,
	parameter SA_NEXP         = 64,
	parameter SA_NCONST       = 64,
	parameter SA_LF           = 3,
	parameter SA_LD           = 16,
	parameter SA_LDIV         = 192,
	parameter SA_LR           = 4,
	parameter LD_DLY          = 1,
	parameter TTB_PAGE_W      = 1024,
	parameter TTB_LINE        = 64,
	parameter TTB_AW          = 36,
	parameter SA_FIFO_BYTES   = 1024,
	parameter SA_IFIFO_BYTES  = 512,
	parameter SA_OFIFO_BYTES  = 512,
	parameter SA_REPLAY_BYTES = 16384,
	parameter SA_TOPBUF       = 25,
	parameter REG_ADDR_BITS   = 12
) (
	input  wire                     clk,
	input  wire                     rst_n,

	/* AMB memory master port */
	output wire                     m_valid,
	input  wire                     m_ready,
	output wire                     m_write,
	output wire [TTB_AW-7:0]        m_line,
	output wire [511:0]             m_wdata,
	output wire [63:0]              m_be,
	output wire [2:0]               m_tag,
	input  wire                     r_valid,
	input  wire                     r_write,
	input  wire [2:0]               r_tag,
	input  wire [511:0]             r_data,
	input  wire                     r_error,

	/* 32-bit register bus */
	input  wire                     reg_wr,
	input  wire [REG_ADDR_BITS-1:0] reg_waddr,
	input  wire [31:0]              reg_wdata,
	input  wire [3:0]               reg_wstrb,
	input  wire                     reg_rd,
	input  wire [REG_ADDR_BITS-1:0] reg_raddr,
	output wire [31:0]              reg_rdata,

	output wire                     irq
);
	localparam integer CW         = $clog2(SA_C);
	localparam integer UW         = 2 + 2 * CW;
	localparam integer EW         = (SA_NEXP <= 1) ? 1 : $clog2(SA_NEXP);
	localparam integer PW         = $clog2(TTB_PAGE_W);
	localparam integer PAGE_LINES = TTB_PAGE_W / 8;
	localparam integer SP_LINE_W  = $clog2(PAGE_LINES);
	localparam integer SP_AW      = SP_LINE_W + 1;
	localparam integer LINE_AW    = TTB_AW - 6;
	localparam integer TOK_DLY    = 1 + LD_DLY;
	localparam integer MIN_LR     = 3 + LD_DLY;
	localparam integer SP_DEPTH   = 2 * PAGE_LINES;
	localparam integer MEM_D      = (1 << SA_MEM_AW);
	localparam integer MAX_C0     = (MEM_D > SA_NEXP) ? MEM_D : SA_NEXP;
	localparam integer MAX_C1     = (MAX_C0 > SA_NGRP) ? MAX_C0 : SA_NGRP;
	localparam integer MAX_C2     = (MAX_C1 > SA_NCONST) ? MAX_C1 : SA_NCONST;
	localparam integer MAX_C3     = (MAX_C2 > 513) ? MAX_C2 : 513;
	localparam integer N_INIT_NOP = 2 * SA_NT + 2 + MAX_C3;
	localparam integer N_END_NOP  = 2 * SA_NT + 2 + SA_LR + SA_LD + SA_LDIV;
	localparam integer PLAN_OVHD  = 2 + N_INIT_NOP + SA_LF + N_END_NOP;
	localparam integer SA_LM      = 2;
	localparam integer SA_LACC    = 4;

	generate
		if ((TTB_FR != 1) ||
		    (TTB_LINE != 64) ||
		    (LD_DLY < 1) ||
		    (SA_LR < MIN_LR)) begin : g_bad_param
			ttb_invalid_core_param u_invalid_core_param();
		end
	endgenerate

	/* Reset synchronizer (async assert, sync deassert) */
	reg [1:0] r_rst_sync;
	always @(posedge clk or negedge rst_n) begin
		if (!rst_n)
			r_rst_sync <= 2'b00;
		else
			r_rst_sync <= {r_rst_sync[0], 1'b1};
	end
	wire sync_rst_n = r_rst_sync[1];

	/* Regs <-> Job signals */
	wire        job_req;
	wire [63:0] job_addr;
	wire        job_busy;
	wire        ans_valid;
	wire [2:0]  ans_result;
	wire [2:0]  ans_fault;
	wire [3:0]  sticky_ev;
	wire [63:0] info_cycles;
	wire [63:0] info_bubbles;
	wire [15:0] info_wmin;
	wire [15:0] info_imin;
	wire [63:0] info_plan_pos;
	wire [63:0] info_sat_pos;
	wire [63:0] info_fault_addr;

	/* Job <-> DMA signals */
	wire               j_valid;
	wire               j_ready;
	wire               j_write;
	wire [LINE_AW-1:0] j_line;
	wire [511:0]       j_wdata;
	wire               j_done;
	wire [511:0]       j_data;
	wire               j_error;

	wire               dma_go;
	wire [LINE_AW-1:0] plan_line;
	wire [25:0]        plan_nline;
	wire [LINE_AW-1:0] wgt_line;
	wire [25:0]        wgt_nline;
	wire [LINE_AW-1:0] in_line;
	wire [25:0]        in_nline;
	wire [LINE_AW-1:0] out_line;
	wire [25:0]        out_nline;
	wire               end_read;
	wire               end_out;
	wire               dma_idle;
	wire               dma_err;
	wire               dma_err_range;

	/* DMA <-> Loader FIFO signals */
	wire         wf_push;
	wire [511:0] wf_line;
	wire         wf_done;
	wire [15:0]  wf_cnt;
	wire         if_push;
	wire [511:0] if_line;
	wire         if_done;
	wire [15:0]  if_cnt;
	wire         of_pop;
	wire [511:0] of_line;
	wire [15:0]  of_cnt;

	/* DMA <-> Scratchpad <-> Seq signals */
	wire               sp_we;
	wire [SP_AW-1:0]   sp_waddr;
	wire [511:0]       sp_wdata;
	wire [1:0]         pg_full;
	wire               pg_none;
	wire [1:0]         seq_pg_free;
	wire               sp_re;
	wire [PW:0]        sp_addr;
	wire [63:0]        sp_q;

	/* Job <-> Seq / Loader / Array signals */
	wire        seq_start;
	wire        seq_stop;
	wire [31:0] seq_ntok;
	wire        seq_chk_on;
	wire        seq_done;
	wire        seq_bad;
	wire        seq_short;
	wire [47:0] seq_n_cyc;
	wire [47:0] seq_n_bub;
	wire        job_flush;

	/* Seq -> Loader & Token bus */
	wire                t_v;
	wire [2:0]          t_op;
	wire [5:0]          t_g;
	wire [3:0]          t_sh;
	wire                t_cexp;
	wire [7:0]          t_tile;
	wire [1:0]          t_x;
	wire [1:0]          t_m;
	wire [1:0]          t_s;
	wire [SA_MEM_AW-1:0] t_a;
	wire                t_ev;
	wire [EW-1:0]       t_en;
	wire                t_eclr;
	wire                t_fd_v;
	wire [1:0]          t_fd_m;
	wire [1:0]          t_fd_s;
	wire [SA_MEM_AW-1:0] t_fd_a;
	wire [EW-1:0]       t_fd_n;
	wire [UW-1:0]       t_u;
	wire                t_rt_v;
	wire [7:0]          t_rt_tile;
	wire [1:0]          t_rt_kind;
	wire                t_rt_exp;
	wire [1:0]          t_rt_m;
	wire [1:0]          t_rt_s;
	wire [SA_MEM_AW-1:0] t_rt_a;
	wire [3:0]          t_u_op;
	wire [3:0]          t_u_fl;
	wire [5:0]          t_u_grp;
	wire                t_ra_v;
	wire [1:0]          t_ra_m;
	wire [1:0]          t_ra_s;
	wire [SA_MEM_AW-1:0] t_ra_a;
	wire                t_rb_v;
	wire [1:0]          t_rb_m;
	wire [1:0]          t_rb_s;
	wire [SA_MEM_AW-1:0] t_rb_a;
	wire                t_w_v;
	wire [1:0]          t_w_m;
	wire [1:0]          t_w_s;
	wire [SA_MEM_AW-1:0] t_w_a;
	wire                t_u_ev;
	wire [EW-1:0]       t_u_en;
	wire                t_u_eclr;
	wire [7:0]          t_c0;
	wire [7:0]          t_c1;
	wire [7:0]          t_c2;
	wire [7:0]          t_c3;
	wire [15:0]         t_key;

	wire                ld_v;
	wire [2:0]          ld_src;
	wire [2:0]          ld_fmt;
	wire                ld_first;
	wire                ld_last;
	wire                ld_rewind;
	wire                ld_w0_pop;
	wire                ld_e_pop;
	wire                ld_e_dst;
	wire                ld_vmax_clr;
	wire [CW-1:0]       ld_tkey_sel;
	wire                ld_tkey_first;
	wire [1:0]          ld_io;
	wire [9:0]          ld_ca;
	wire                ld_store;

	/* Loader <-> Array */
	wire                col_v;
	wire [SA_C*19-1:0]  col;
	wire                wnan;
	wire                ld_w_ok;
	wire                ld_in_ok;
	wire                ld_out_ok;
	wire                ld_err;
	wire                ld_rng;

	wire                up_o_v;
	wire [1:0]          up_o_kind;
	wire [SA_C*16-1:0]  up_o_data;
	wire                t_err_o;
	wire [3:0]          t_stat_o;
	wire [SA_NT-1:0]          ux_v;
	wire [SA_NT*SA_ACC_W-1:0] ux_s;
	wire [SA_NT*18-1:0]       ux_e;

	/* 2-plane plan scratchpad: 8 banks of 64-bit SDP BRAM */
	wire [SP_AW-1:0] sp_raddr_line = {sp_addr[PW], sp_addr[PW-1:3]};
	wire [63:0]      sp_bank_q [0:7];
	reg  [2:0]       r_sp_bank;

	always @(posedge clk) begin
		if (sp_re)
			r_sp_bank <= sp_addr[2:0];
	end

	genvar gb;
	generate
		for (gb = 0; gb < 8; gb = gb + 1) begin : g_sp_bank
			am_bram_sdp_be_en #(
				.W(64),
				.AW(SP_AW),
				.DEPTH(SP_DEPTH),
				.WE_W(8),
				.PIPE(1),
				.INIT_ZERO(0)
			) u_sp_bank (
				.clk   (clk),
				.ena   (sp_we),
				.wstrb (8'hFF),
				.waddr (sp_waddr),
				.wdata (sp_wdata[gb*64 +: 64]),
				.re    (sp_re && (sp_addr[2:0] == gb[2:0])),
				.raddr (sp_raddr_line),
				.rdata (sp_bank_q[gb])
			);
		end
	endgenerate

	assign sp_q = sp_bank_q[r_sp_bank];

	/* Token delay line: 1 + LD_DLY cycles (bubbles included) */
	localparam integer TOK_PAY_A = 3 + 6 + 4 + 1 + 8 + 2 + 2 + 2 + SA_MEM_AW + 1 + EW + 1;
	localparam integer TOK_PAY_B = 1 + 2 + 2 + SA_MEM_AW + EW + UW + 1 + 8 + 2 + 1 + 2 + 2 + SA_MEM_AW;
	localparam integer TOK_PAY_C = 4 + 4 + 6 + 3 * (1 + 2 + 2 + SA_MEM_AW) + 1 + EW + 1 + 48;
	localparam integer TOK_PAY_W = TOK_PAY_A + TOK_PAY_B + TOK_PAY_C;

	wire [TOK_PAY_W-1:0] tok_pay_in = {
		t_op, t_g, t_sh, t_cexp, t_tile, t_x, t_m, t_s, t_a, t_ev, t_en, t_eclr,
		t_fd_v, t_fd_m, t_fd_s, t_fd_a, t_fd_n, t_u,
		t_rt_v, t_rt_tile, t_rt_kind, t_rt_exp, t_rt_m, t_rt_s, t_rt_a,
		t_u_op, t_u_fl, t_u_grp,
		t_ra_v, t_ra_m, t_ra_s, t_ra_a,
		t_rb_v, t_rb_m, t_rb_s, t_rb_a,
		t_w_v, t_w_m, t_w_s, t_w_a,
		t_u_ev, t_u_en, t_u_eclr,
		t_c0, t_c1, t_c2, t_c3, t_key
	};

	reg                 d_v   [0:TOK_DLY-1];
	reg [TOK_PAY_W-1:0] d_pay [0:TOK_DLY-1];

	integer di;
	always @(posedge clk or negedge sync_rst_n) begin
		if (!sync_rst_n) begin
			for (di = 0; di < TOK_DLY; di = di + 1)
				d_v[di] <= 1'b0;
		end else begin
			d_v[0] <= t_v;
			for (di = 1; di < TOK_DLY; di = di + 1)
				d_v[di] <= d_v[di - 1];
		end
	end

	always @(posedge clk) begin
		d_pay[0] <= tok_pay_in;
		for (di = 1; di < TOK_DLY; di = di + 1)
			d_pay[di] <= d_pay[di - 1];
	end

	wire                 i_v = d_v[TOK_DLY-1];
	wire [2:0]           i_op;
	wire [5:0]           i_g;
	wire [3:0]           i_sh;
	wire                 i_cexp;
	wire [7:0]           i_tile;
	wire [1:0]           i_x;
	wire [1:0]           i_m;
	wire [1:0]           i_s;
	wire [SA_MEM_AW-1:0] i_a;
	wire                 i_ev;
	wire [EW-1:0]        i_en;
	wire                 i_eclr;
	wire                 i_fd_v;
	wire [1:0]           i_fd_m;
	wire [1:0]           i_fd_s;
	wire [SA_MEM_AW-1:0] i_fd_a;
	wire [EW-1:0]        i_fd_n;
	wire [UW-1:0]        i_u;
	wire                 i_rt_v;
	wire [7:0]           i_rt_tile;
	wire [1:0]           i_rt_kind;
	wire                 i_rt_exp;
	wire [1:0]           i_rt_m;
	wire [1:0]           i_rt_s;
	wire [SA_MEM_AW-1:0] i_rt_a;
	wire [3:0]           i_u_op;
	wire [3:0]           i_u_fl;
	wire [5:0]           i_u_grp;
	wire                 i_ra_v;
	wire [1:0]           i_ra_m;
	wire [1:0]           i_ra_s;
	wire [SA_MEM_AW-1:0] i_ra_a;
	wire                 i_rb_v;
	wire [1:0]           i_rb_m;
	wire [1:0]           i_rb_s;
	wire [SA_MEM_AW-1:0] i_rb_a;
	wire                 i_w_v;
	wire [1:0]           i_w_m;
	wire [1:0]           i_w_s;
	wire [SA_MEM_AW-1:0] i_w_a;
	wire                 i_u_ev;
	wire [EW-1:0]        i_u_en;
	wire                 i_u_eclr;
	wire [7:0]           i_c0;
	wire [7:0]           i_c1;
	wire [7:0]           i_c2;
	wire [7:0]           i_c3;
	wire [15:0]          i_key;

	assign {
		i_op, i_g, i_sh, i_cexp, i_tile, i_x, i_m, i_s, i_a, i_ev, i_en, i_eclr,
		i_fd_v, i_fd_m, i_fd_s, i_fd_a, i_fd_n, i_u,
		i_rt_v, i_rt_tile, i_rt_kind, i_rt_exp, i_rt_m, i_rt_s, i_rt_a,
		i_u_op, i_u_fl, i_u_grp,
		i_ra_v, i_ra_m, i_ra_s, i_ra_a,
		i_rb_v, i_rb_m, i_rb_s, i_rb_a,
		i_w_v, i_w_m, i_w_s, i_w_a,
		i_u_ev, i_u_en, i_u_eclr,
		i_c0, i_c1, i_c2, i_c3, i_key
	} = d_pay[TOK_DLY-1];

	/* FIFO pop indicators for min-occupancy tracking */
	wire wf_pop_en = ld_v && ((ld_src == 3'd1) || (ld_src == 3'd5));
	wire if_pop_en = ld_v && (ld_src == 3'd6);

	/* Submodule instances */
	ttb_regs #(
		.ADDR_BITS       (REG_ADDR_BITS),
		.SA_C            (SA_C),
		.SA_NT           (SA_NT),
		.SA_ACC_W        (SA_ACC_W),
		.SA_NMEM         (SA_NMEM),
		.SA_MEM_AW       (SA_MEM_AW),
		.SA_NGRP         (SA_NGRP),
		.SA_NEXP         (SA_NEXP),
		.SA_FIFO_BYTES   (SA_FIFO_BYTES),
		.SA_IFIFO_BYTES  (SA_IFIFO_BYTES),
		.SA_OFIFO_BYTES  (SA_OFIFO_BYTES),
		.SA_REPLAY_BYTES (SA_REPLAY_BYTES),
		.SA_TOPBUF       (SA_TOPBUF),
		.SA_LF           (SA_LF),
		.SA_LD           (SA_LD),
		.SA_LDIV         (SA_LDIV),
		.SA_LR           (SA_LR),
		.SA_LM           (SA_LM),
		.SA_LACC         (SA_LACC),
		.TTB_FR          (TTB_FR),
		.SA_MACC         (SA_MACC),
		.TTB_PAGE_W      (TTB_PAGE_W),
		.SA_NCONST       (SA_NCONST),
		.TTB_LINE        (TTB_LINE),
		.TTB_AW          (TTB_AW)
	) u_regs (
		.clk             (clk),
		.rst_n           (sync_rst_n),
		.reg_wr          (reg_wr),
		.reg_waddr       (reg_waddr),
		.reg_wdata       (reg_wdata),
		.reg_wstrb       (reg_wstrb),
		.reg_rd          (reg_rd),
		.reg_raddr       (reg_raddr),
		.reg_rdata       (reg_rdata),
		.job_req         (job_req),
		.job_addr        (job_addr),
		.job_busy        (job_busy),
		.ans_valid       (ans_valid),
		.ans_result      (ans_result),
		.ans_fault       (ans_fault),
		.sticky_ev       (sticky_ev),
		.info_cycles     (info_cycles),
		.info_bubbles    (info_bubbles),
		.info_wmin       (info_wmin),
		.info_imin       (info_imin),
		.info_plan_pos   (info_plan_pos),
		.info_sat_pos    (info_sat_pos),
		.info_fault_addr (info_fault_addr),
		.irq             (irq)
	);

	ttb_job #(
		.TTB_AW         (TTB_AW),
		.TTB_LINE       (TTB_LINE),
		.TTB_PAGE_W     (TTB_PAGE_W),
		.SA_FIFO_BYTES  (SA_FIFO_BYTES),
		.SA_IFIFO_BYTES (SA_IFIFO_BYTES),
		.PLAN_OVERHEAD  (PLAN_OVHD)
	) u_job (
		.clk             (clk),
		.rst_n           (sync_rst_n),
		.req             (job_req),
		.req_addr        (job_addr),
		.busy            (job_busy),
		.ans_valid       (ans_valid),
		.ans_result      (ans_result),
		.ans_fault       (ans_fault),
		.sticky_ev       (sticky_ev),
		.info_cycles     (info_cycles),
		.info_bubbles    (info_bubbles),
		.info_wmin       (info_wmin),
		.info_imin       (info_imin),
		.info_plan_pos   (info_plan_pos),
		.info_sat_pos    (info_sat_pos),
		.info_fault_addr (info_fault_addr),
		.j_valid         (j_valid),
		.j_ready         (j_ready),
		.j_write         (j_write),
		.j_line          (j_line),
		.j_wdata         (j_wdata),
		.j_done          (j_done),
		.j_data          (j_data),
		.j_error         (j_error),
		.dma_go          (dma_go),
		.plan_line       (plan_line),
		.plan_nline      (plan_nline),
		.wgt_line        (wgt_line),
		.wgt_nline       (wgt_nline),
		.in_line         (in_line),
		.in_nline        (in_nline),
		.out_line        (out_line),
		.out_nline       (out_nline),
		.end_read        (end_read),
		.end_out         (end_out),
		.dma_idle        (dma_idle),
		.dma_err         (dma_err),
		.dma_err_range   (dma_err_range),
		.seq_start       (seq_start),
		.seq_stop        (seq_stop),
		.seq_ntok        (seq_ntok),
		.seq_chk_on      (seq_chk_on),
		.seq_done        (seq_done),
		.seq_bad         (seq_bad),
		.seq_short       (seq_short),
		.seq_n_cyc       (seq_n_cyc),
		.seq_n_bub       (seq_n_bub),
		.flush           (job_flush),
		.ld_err          (ld_err),
		.ld_rng          (ld_rng),
		.wnan            (wnan && col_v),
		.t_err_o         (t_err_o),
		.t_stat_o        (t_stat_o),
		.wf_cnt          (wf_cnt),
		.wf_done         (wf_done),
		.wf_pop_en       (wf_pop_en),
		.if_cnt          (if_cnt),
		.if_done         (if_done),
		.if_pop_en       (if_pop_en)
	);

	ttb_dma #(
		.TTB_AW         (TTB_AW),
		.TTB_LINE       (TTB_LINE),
		.TTB_PAGE_W     (TTB_PAGE_W),
		.SA_FIFO_BYTES  (SA_FIFO_BYTES),
		.SA_IFIFO_BYTES (SA_IFIFO_BYTES)
	) u_dma (
		.clk        (clk),
		.rst_n      (sync_rst_n),
		.m_valid    (m_valid),
		.m_ready    (m_ready),
		.m_write    (m_write),
		.m_line     (m_line),
		.m_wdata    (m_wdata),
		.m_be       (m_be),
		.m_tag      (m_tag),
		.r_valid    (r_valid),
		.r_write    (r_write),
		.r_tag      (r_tag),
		.r_data     (r_data),
		.r_error    (r_error),
		.wf_push    (wf_push),
		.wf_line    (wf_line),
		.wf_done    (wf_done),
		.wf_cnt     (wf_cnt),
		.if_push    (if_push),
		.if_line    (if_line),
		.if_done    (if_done),
		.if_cnt     (if_cnt),
		.of_pop     (of_pop),
		.of_line    (of_line),
		.of_cnt     (of_cnt),
		.sp_we      (sp_we),
		.sp_waddr   (sp_waddr),
		.sp_wdata   (sp_wdata),
		.pg_full    (pg_full),
		.pg_none    (pg_none),
		.pg_free    (seq_pg_free),
		.j_valid    (j_valid),
		.j_ready    (j_ready),
		.j_write    (j_write),
		.j_line     (j_line),
		.j_wdata    (j_wdata),
		.j_done     (j_done),
		.j_data     (j_data),
		.j_error    (j_error),
		.go         (dma_go),
		.plan_line  (plan_line),
		.plan_nline (plan_nline),
		.wgt_line   (wgt_line),
		.wgt_nline  (wgt_nline),
		.in_line    (in_line),
		.in_nline   (in_nline),
		.out_line   (out_line),
		.out_nline  (out_nline),
		.end_read   (end_read),
		.end_out    (end_out),
		.idle       (dma_idle),
		.err        (dma_err),
		.err_range  (dma_err_range)
	);

	ttb_seq #(
		.SA_C       (SA_C),
		.SA_NT      (SA_NT),
		.SA_ACC_W   (SA_ACC_W),
		.TTB_FR     (TTB_FR),
		.SA_MACC    (SA_MACC),
		.SA_NMEM    (SA_NMEM),
		.SA_MEM_AW  (SA_MEM_AW),
		.SA_NGRP    (SA_NGRP),
		.SA_NEXP    (SA_NEXP),
		.SA_NCONST  (SA_NCONST),
		.SA_LF      (SA_LF),
		.SA_LD      (SA_LD),
		.SA_LDIV    (SA_LDIV),
		.SA_LR      (SA_LR),
		.TTB_PAGE_W (TTB_PAGE_W),
		.LD_DLY     (LD_DLY)
	) u_seq (
		.clk           (clk),
		.rst_n         (sync_rst_n),
		.start         (seq_start),
		.stop          (seq_stop),
		.pg_full       (pg_full),
		.pg_none       (pg_none),
		.pg_free       (seq_pg_free),
		.sp_re         (sp_re),
		.sp_addr       (sp_addr),
		.sp_q          (sp_q),
		.ld_w_ok       (ld_w_ok),
		.ld_in_ok      (ld_in_ok),
		.ld_out_ok     (ld_out_ok),
		.t_v           (t_v),
		.t_op          (t_op),
		.t_g           (t_g),
		.t_sh          (t_sh),
		.t_cexp        (t_cexp),
		.t_tile        (t_tile),
		.t_x           (t_x),
		.t_m           (t_m),
		.t_s           (t_s),
		.t_a           (t_a),
		.t_ev          (t_ev),
		.t_en          (t_en),
		.t_eclr        (t_eclr),
		.t_fd_v        (t_fd_v),
		.t_fd_m        (t_fd_m),
		.t_fd_s        (t_fd_s),
		.t_fd_a        (t_fd_a),
		.t_fd_n        (t_fd_n),
		.t_u           (t_u),
		.t_rt_v        (t_rt_v),
		.t_rt_tile     (t_rt_tile),
		.t_rt_kind     (t_rt_kind),
		.t_rt_exp      (t_rt_exp),
		.t_rt_m        (t_rt_m),
		.t_rt_s        (t_rt_s),
		.t_rt_a        (t_rt_a),
		.t_u_op        (t_u_op),
		.t_u_fl        (t_u_fl),
		.t_u_grp       (t_u_grp),
		.t_ra_v        (t_ra_v),
		.t_ra_m        (t_ra_m),
		.t_ra_s        (t_ra_s),
		.t_ra_a        (t_ra_a),
		.t_rb_v        (t_rb_v),
		.t_rb_m        (t_rb_m),
		.t_rb_s        (t_rb_s),
		.t_rb_a        (t_rb_a),
		.t_w_v         (t_w_v),
		.t_w_m         (t_w_m),
		.t_w_s         (t_w_s),
		.t_w_a         (t_w_a),
		.t_u_ev        (t_u_ev),
		.t_u_en        (t_u_en),
		.t_u_eclr      (t_u_eclr),
		.t_c0          (t_c0),
		.t_c1          (t_c1),
		.t_c2          (t_c2),
		.t_c3          (t_c3),
		.t_key         (t_key),
		.ld_v          (ld_v),
		.ld_src        (ld_src),
		.ld_fmt        (ld_fmt),
		.ld_first      (ld_first),
		.ld_last       (ld_last),
		.ld_rewind     (ld_rewind),
		.ld_w0_pop     (ld_w0_pop),
		.ld_e_pop      (ld_e_pop),
		.ld_e_dst      (ld_e_dst),
		.ld_vmax_clr   (ld_vmax_clr),
		.ld_tkey_sel   (ld_tkey_sel),
		.ld_tkey_first (ld_tkey_first),
		.ld_io         (ld_io),
		.ld_ca         (ld_ca),
		.ld_store      (ld_store),
		.ntok          (seq_ntok),
		.chk_on        (seq_chk_on),
		.done          (seq_done),
		.bad           (seq_bad),
		.short         (seq_short),
		.n_cyc         (seq_n_cyc),
		.n_bub         (seq_n_bub)
	);

	ttb_loader #(
		.SA_C            (SA_C),
		.TTB_FR          (TTB_FR),
		.TTB_LINE        (TTB_LINE),
		.SA_FIFO_BYTES   (SA_FIFO_BYTES),
		.SA_IFIFO_BYTES  (SA_IFIFO_BYTES),
		.SA_OFIFO_BYTES  (SA_OFIFO_BYTES),
		.SA_REPLAY_BYTES (SA_REPLAY_BYTES),
		.SA_TOPBUF       (SA_TOPBUF),
		.LD_DLY          (LD_DLY)
	) u_loader (
		.clk_a         (clk),
		.clk_f         (clk),
		.rst_n         (sync_rst_n),
		.beat          (2'd0),
		.flush         (job_flush),
		.ld_v          (ld_v),
		.ld_src        (ld_src),
		.ld_fmt        (ld_fmt),
		.ld_first      (ld_first),
		.ld_last       (ld_last),
		.ld_rewind     (ld_rewind),
		.ld_w0_pop     (ld_w0_pop),
		.ld_e_pop      (ld_e_pop),
		.ld_e_dst      (ld_e_dst),
		.ld_vmax_clr   (ld_vmax_clr),
		.ld_tkey_sel   (ld_tkey_sel),
		.ld_tkey_first (ld_tkey_first),
		.ld_io         (ld_io),
		.ld_ca         (ld_ca),
		.ld_store      (ld_store),
		.in_v          (up_o_v),
		.in_kind       (up_o_kind),
		.in_data       (up_o_data),
		.wf_push       (wf_push),
		.wf_line       (wf_line),
		.wf_done       (wf_done),
		.if_push       (if_push),
		.if_line       (if_line),
		.if_done       (if_done),
		.of_pop        (of_pop),
		.col_v         (col_v),
		.col           (col),
		.wnan          (wnan),
		.ld_w_ok       (ld_w_ok),
		.ld_in_ok      (ld_in_ok),
		.ld_out_ok     (ld_out_ok),
		.ld_err        (ld_err),
		.ld_rng        (ld_rng),
		.wf_cnt        (wf_cnt),
		.if_cnt        (if_cnt),
		.of_cnt        (of_cnt),
		.of_line       (of_line)
	);

	ttb_array #(
		.SA_NT     (SA_NT),
		.SA_C      (SA_C),
		.SA_ACC_W  (SA_ACC_W),
		.TTB_FR    (TTB_FR),
		.SA_MACC   (SA_MACC),
		.SA_NMEM   (SA_NMEM),
		.SA_MEM_AW (SA_MEM_AW),
		.SA_NGRP   (SA_NGRP),
		.SA_NEXP   (SA_NEXP),
		.SA_NCONST (SA_NCONST),
		.SA_LF     (SA_LF),
		.SA_LD     (SA_LD),
		.SA_LDIV   (SA_LDIV)
	) u_array (
		.clk_a     (clk),
		.clk_f     (clk),
		.rst_n     (sync_rst_n),
		.beat      (2'd0),
		.ntok      (seq_ntok),
		.i_v       (i_v),
		.i_op      (i_op),
		.i_g       (i_g),
		.i_sh      (i_sh),
		.i_cexp    (i_cexp),
		.i_tile    (i_tile),
		.i_x       (i_x),
		.i_m       (i_m),
		.i_s       (i_s),
		.i_a       (i_a),
		.i_ev      (i_ev),
		.i_en      (i_en),
		.i_eclr    (i_eclr),
		.i_col     (col),
		.i_fd_v    (i_fd_v),
		.i_fd_m    (i_fd_m),
		.i_fd_s    (i_fd_s),
		.i_fd_a    (i_fd_a),
		.i_fd_n    (i_fd_n),
		.i_u       (i_u),
		.i_rt_v    (i_rt_v),
		.i_rt_tile (i_rt_tile),
		.i_rt_kind (i_rt_kind),
		.i_rt_exp  (i_rt_exp),
		.i_rt_m    (i_rt_m),
		.i_rt_s    (i_rt_s),
		.i_rt_a    (i_rt_a),
		.i_u_op    (i_u_op),
		.i_u_fl    (i_u_fl),
		.i_u_grp   (i_u_grp),
		.i_ra_v    (i_ra_v),
		.i_ra_m    (i_ra_m),
		.i_ra_s    (i_ra_s),
		.i_ra_a    (i_ra_a),
		.i_rb_v    (i_rb_v),
		.i_rb_m    (i_rb_m),
		.i_rb_s    (i_rb_s),
		.i_rb_a    (i_rb_a),
		.i_w_v     (i_w_v),
		.i_w_m     (i_w_m),
		.i_w_s     (i_w_s),
		.i_w_a     (i_w_a),
		.i_u_ev    (i_u_ev),
		.i_u_en    (i_u_en),
		.i_u_eclr  (i_u_eclr),
		.i_c0      (i_c0),
		.i_c1      (i_c1),
		.i_c2      (i_c2),
		.i_c3      (i_c3),
		.i_key     (i_key),
		.up_o_v    (up_o_v),
		.up_o_kind (up_o_kind),
		.up_o_data (up_o_data),
		.t_err_o   (t_err_o),
		.t_stat_o  (t_stat_o),
		.ux_v      (ux_v),
		.ux_s      (ux_s),
		.ux_e      (ux_e)
	);

	wire unused_ok = &{1'b0, col_v, ux_v, ux_s, ux_e};
endmodule

`default_nettype wire
