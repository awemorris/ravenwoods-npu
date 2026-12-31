/*
 * Lumiere GPU
 * Copyright (C) 2026 Awe Morris
 *
 * SPDX-License-Identifier: Zlib
 */

`timescale 1ns / 1ps
`default_nettype none

module tb_ttb_seq #(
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
	parameter LD_DLY     = 1,
	parameter MAX_TOK    = 65536,
	parameter MAX_PAGES  = 64
) ();
	localparam integer CW       = $clog2(SA_C);
	localparam integer IW       = 2 * CW;
	localparam integer UW       = 2 + IW;
	localparam integer EW       = (SA_NEXP <= 1) ? 1 : $clog2(SA_NEXP);
	localparam integer PW       = $clog2(TTB_PAGE_W);
	localparam integer COL_W    = SA_C * 19;
	localparam integer REC_W    = 1 + 3 + 6 + 4 + 1 + 8 + 2 + 2 + 2 + SA_MEM_AW + 1 + EW + 1
	                            + COL_W
	                            + 1 + 2 + 2 + SA_MEM_AW + EW
	                            + UW
	                            + 1 + 8 + 2 + 1 + 2 + 2 + SA_MEM_AW
	                            + 4 + 4 + 6
	                            + 3 * (1 + 2 + 2 + SA_MEM_AW)
	                            + 1 + EW + 1
	                            + 8 + 8 + 8 + 8 + 16
	                            + 3 + 3 + 1 + 1 + 1 + 1 + 1 + 1 + 1 + 4 + 1 + 10 + 1;
	localparam integer CHK_DLY  = 2 * SA_NT + 4 + LD_DLY;

	reg clk;
	reg rst_n;
	reg start;
	reg stop;
	reg [1:0] pg_full;
	reg pg_none;
	wire [1:0] pg_free;

	wire sp_re;
	wire [PW:0] sp_addr;
	reg [63:0] sp_q;

	reg ld_w_ok;
	reg ld_in_ok;
	reg ld_out_ok;

	wire t_v;
	wire [2:0] t_op;
	wire [5:0] t_g;
	wire [3:0] t_sh;
	wire t_cexp;
	wire [7:0] t_tile;
	wire [1:0] t_x;
	wire [1:0] t_m;
	wire [1:0] t_s;
	wire [SA_MEM_AW-1:0] t_a;
	wire t_ev;
	wire [EW-1:0] t_en;
	wire t_eclr;
	wire t_fd_v;
	wire [1:0] t_fd_m;
	wire [1:0] t_fd_s;
	wire [SA_MEM_AW-1:0] t_fd_a;
	wire [EW-1:0] t_fd_n;
	wire [UW-1:0] t_u;
	wire [0:0] t_rt_v;
	wire [7:0] t_rt_tile;
	wire [1:0] t_rt_kind;
	wire [0:0] t_rt_exp;
	wire [1:0] t_rt_m;
	wire [1:0] t_rt_s;
	wire [SA_MEM_AW-1:0] t_rt_a;
	wire [3:0] t_u_op;
	wire [3:0] t_u_fl;
	wire [5:0] t_u_grp;
	wire t_ra_v;
	wire [1:0] t_ra_m;
	wire [1:0] t_ra_s;
	wire [SA_MEM_AW-1:0] t_ra_a;
	wire t_rb_v;
	wire [1:0] t_rb_m;
	wire [1:0] t_rb_s;
	wire [SA_MEM_AW-1:0] t_rb_a;
	wire t_w_v;
	wire [1:0] t_w_m;
	wire [1:0] t_w_s;
	wire [SA_MEM_AW-1:0] t_w_a;
	wire t_u_ev;
	wire [EW-1:0] t_u_en;
	wire t_u_eclr;
	wire [7:0] t_c0;
	wire [7:0] t_c1;
	wire [7:0] t_c2;
	wire [7:0] t_c3;
	wire [15:0] t_key;

	wire ld_v;
	wire [2:0] ld_src;
	wire [2:0] ld_fmt;
	wire ld_first;
	wire ld_last;
	wire ld_rewind;
	wire ld_w0_pop;
	wire ld_e_pop;
	wire ld_e_dst;
	wire ld_vmax_clr;
	wire [CW-1:0] ld_tkey_sel;
	wire ld_tkey_first;
	wire [1:0] ld_io;
	wire [9:0] ld_ca;
	wire ld_store;

	wire [31:0] ntok;
	wire chk_on;
	wire done;
	wire bad;
	wire pg_short;
	wire [47:0] n_cyc;
	wire [47:0] n_bub;

	ttb_seq #(
		.SA_C      (SA_C),
		.SA_NT     (SA_NT),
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
		.SA_LDIV   (SA_LDIV),
		.SA_LR     (SA_LR),
		.TTB_PAGE_W(TTB_PAGE_W),
		.LD_DLY    (LD_DLY)
	) dut (
		.clk          (clk),
		.rst_n        (rst_n),
		.start        (start),
		.stop         (stop),
		.pg_full      (pg_full),
		.pg_none      (pg_none),
		.pg_free      (pg_free),
		.sp_re        (sp_re),
		.sp_addr      (sp_addr),
		.sp_q         (sp_q),
		.ld_w_ok      (ld_w_ok),
		.ld_in_ok     (ld_in_ok),
		.ld_out_ok    (ld_out_ok),
		.t_v          (t_v),
		.t_op         (t_op),
		.t_g          (t_g),
		.t_sh         (t_sh),
		.t_cexp       (t_cexp),
		.t_tile       (t_tile),
		.t_x          (t_x),
		.t_m          (t_m),
		.t_s          (t_s),
		.t_a          (t_a),
		.t_ev         (t_ev),
		.t_en         (t_en),
		.t_eclr       (t_eclr),
		.t_fd_v       (t_fd_v),
		.t_fd_m       (t_fd_m),
		.t_fd_s       (t_fd_s),
		.t_fd_a       (t_fd_a),
		.t_fd_n       (t_fd_n),
		.t_u          (t_u),
		.t_rt_v       (t_rt_v),
		.t_rt_tile    (t_rt_tile),
		.t_rt_kind    (t_rt_kind),
		.t_rt_exp     (t_rt_exp),
		.t_rt_m       (t_rt_m),
		.t_rt_s       (t_rt_s),
		.t_rt_a       (t_rt_a),
		.t_u_op       (t_u_op),
		.t_u_fl       (t_u_fl),
		.t_u_grp      (t_u_grp),
		.t_ra_v       (t_ra_v),
		.t_ra_m       (t_ra_m),
		.t_ra_s       (t_ra_s),
		.t_ra_a       (t_ra_a),
		.t_rb_v       (t_rb_v),
		.t_rb_m       (t_rb_m),
		.t_rb_s       (t_rb_s),
		.t_rb_a       (t_rb_a),
		.t_w_v        (t_w_v),
		.t_w_m        (t_w_m),
		.t_w_s        (t_w_s),
		.t_w_a        (t_w_a),
		.t_u_ev       (t_u_ev),
		.t_u_en       (t_u_en),
		.t_u_eclr     (t_u_eclr),
		.t_c0         (t_c0),
		.t_c1         (t_c1),
		.t_c2         (t_c2),
		.t_c3         (t_c3),
		.t_key        (t_key),
		.ld_v         (ld_v),
		.ld_src       (ld_src),
		.ld_fmt       (ld_fmt),
		.ld_first     (ld_first),
		.ld_last      (ld_last),
		.ld_rewind    (ld_rewind),
		.ld_w0_pop    (ld_w0_pop),
		.ld_e_pop     (ld_e_pop),
		.ld_e_dst     (ld_e_dst),
		.ld_vmax_clr  (ld_vmax_clr),
		.ld_tkey_sel  (ld_tkey_sel),
		.ld_tkey_first(ld_tkey_first),
		.ld_io        (ld_io),
		.ld_ca        (ld_ca),
		.ld_store     (ld_store),
		.ntok         (ntok),
		.chk_on       (chk_on),
		.done         (done),
		.bad          (bad),
		.short        (pg_short),
		.n_cyc        (n_cyc),
		.n_bub        (n_bub)
	);

	/* Scratchpad 2-plane memory */
	reg [63:0] sp_mem [0:2*TTB_PAGE_W-1];
	always @(posedge clk) begin
		if (sp_re) begin
			sp_q <= sp_mem[sp_addr];
		end
	end

	/* Vector memories */
	reg [REC_W-1:0] seq_mem   [0:MAX_TOK-1];
	reg [REC_W-1:0] mask_mem  [0:MAX_TOK-1];
	reg [63:0]      pages_mem [0:MAX_PAGES*TTB_PAGE_W-1];

	wire [3:0] tksel_ext = {{(4-CW){1'b0}}, ld_tkey_sel};
	wire [REC_W-1:0] got_rec = {
		t_v, t_op, t_g, t_sh, t_cexp, t_tile, t_x, t_m, t_s, t_a, t_ev, t_en, t_eclr,
		{COL_W{1'b0}},
		t_fd_v, t_fd_m, t_fd_s, t_fd_a, t_fd_n,
		t_u,
		t_rt_v, t_rt_tile, t_rt_kind, t_rt_exp, t_rt_m, t_rt_s, t_rt_a,
		t_u_op, t_u_fl, t_u_grp,
		t_ra_v, t_ra_m, t_ra_s, t_ra_a,
		t_rb_v, t_rb_m, t_rb_s, t_rb_a,
		t_w_v, t_w_m, t_w_s, t_w_a,
		t_u_ev, t_u_en, t_u_eclr,
		t_c0, t_c1, t_c2, t_c3, t_key,
		ld_src, ld_fmt, ld_first, ld_last, ld_rewind, ld_w0_pop, ld_e_pop, ld_e_dst, ld_vmax_clr,
		tksel_ext, ld_tkey_first, ld_ca, ld_store
	};

	always #5 clk = ~clk;

	reg [1023:0] seq_path, mask_path, pages_path, label;
	integer npages, ntok_exp, okzero, pgdelay, seed, errtest, exp_ntok, rerun, run_i, nruns;
	integer cyc, tok_cnt, next_pg, fill_pl, fill_wait;
	integer clr_cyc;
	reg got_clr, prev_was_last;
	reg [31:0] rng;

	function [31:0] xorshift32;
		input [31:0] s;
		reg [31:0] x;
		begin
			x = s;
			x = x ^ (x << 13);
			x = x ^ (x >> 17);
			x = x ^ (x << 5);
			xorshift32 = x;
		end
	endfunction

	task load_page;
		input integer pg_idx;
		input integer pl;
		integer j;
		begin
			for (j = 0; j < TTB_PAGE_W; j = j + 1) begin
				sp_mem[pl * TTB_PAGE_W + j] = pages_mem[pg_idx * TTB_PAGE_W + j];
			end
		end
	endtask

	initial begin
		clk       = 1'b0;
		rst_n     = 1'b0;
		start     = 1'b0;
		stop      = 1'b0;
		pg_full   = 2'b00;
		pg_none   = 1'b0;
		sp_q      = 64'd0;
		ld_w_ok   = 1'b1;
		ld_in_ok  = 1'b1;
		ld_out_ok = 1'b1;

		npages   = 0;
		ntok_exp = 0;
		okzero   = 0;
		pgdelay  = 0;
		seed     = 1;
		errtest  = 0;
		exp_ntok = -1;
		rerun    = 0;
		label    = "seq";

		void'($value$plusargs("errtest=%d", errtest));
		if (errtest != 0) begin
			/* Test 1: bad page magic -> bad=1 */
			sp_mem[0] = 64'hBAD0_0000_0000_0001;
			repeat (4) @(posedge clk);
			rst_n = 1'b1;
			repeat (2) @(posedge clk);
			@(negedge clk); start = 1'b1; pg_full = 2'b01; pg_none = 1'b1;
			@(negedge clk); start = 1'b0;
			repeat (30) @(posedge clk);
			if (!bad) $fatal(1, "FAIL errtest: bad page magic did not set bad");

			/* Test 2: bad plan head config -> bad=1 */
			@(negedge clk); rst_n = 1'b0; pg_full = 2'b00; pg_none = 1'b0;
			sp_mem[0] = 64'h5450_0000_0000_0001;
			sp_mem[1] = 64'h0000_0004_4E4C_5054;
			sp_mem[2] = 64'h1311_04C0_1003_01FF; /* wrong C=0xFF */
			sp_mem[3] = 64'h0000_4000_4000_040C;
			sp_mem[4] = 64'h0000_0000_0004_003D;
			repeat (4) @(posedge clk);
			rst_n = 1'b1;
			repeat (2) @(posedge clk);
			@(negedge clk); start = 1'b1; pg_full = 2'b01; pg_none = 1'b1;
			@(negedge clk); start = 1'b0;
			repeat (40) @(posedge clk);
			if (!bad) $fatal(1, "FAIL errtest: bad plan head did not set bad");

			/* Test 3: unknown opcode -> bad=1 */
			@(negedge clk); rst_n = 1'b0; pg_full = 2'b00; pg_none = 1'b0;
			sp_mem[0] = 64'h5450_0000_0000_0001;
			sp_mem[1] = 64'h0000_0004_4E4C_5054;
			sp_mem[2] = 64'h1311_04C0_1003_0108;
			sp_mem[3] = 64'h0000_4000_4000_040C;
			sp_mem[4] = 64'h0000_0000_0004_003D;
			sp_mem[5] = 64'h0000_0000_0000_001F; /* unknown opc 31 */
			repeat (4) @(posedge clk);
			rst_n = 1'b1;
			repeat (2) @(posedge clk);
			@(negedge clk); start = 1'b1; pg_full = 2'b01; pg_none = 1'b1;
			@(negedge clk); start = 1'b0;
			repeat (50) @(posedge clk);
			if (!bad) $fatal(1, "FAIL errtest: unknown opc did not set bad");

			/* Test 4: missing page after NEXT with pg_none=1 -> short=1 */
			@(negedge clk); rst_n = 1'b0; pg_full = 2'b00; pg_none = 1'b0;
			sp_mem[0] = 64'h5450_0000_0000_0002;
			sp_mem[1] = 64'h0000_0004_4E4C_5054;
			sp_mem[2] = 64'h1311_04C0_1003_0108;
			sp_mem[3] = 64'h0000_4000_4000_040C;
			sp_mem[4] = 64'h0000_0000_0004_003D;
			sp_mem[5] = 64'h0000_0010_0000_000F; /* WAIT 8 */
			sp_mem[6] = 64'h0000_0000_0000_0007; /* NEXT */
			repeat (4) @(posedge clk);
			rst_n = 1'b1;
			repeat (2) @(posedge clk);
			@(negedge clk); start = 1'b1; pg_full = 2'b01; pg_none = 1'b1;
			@(negedge clk); start = 1'b0;
			repeat (4200) @(posedge clk);
			if (!pg_short) $fatal(1, "FAIL errtest: missing next page did not set short");

			$display("PASS tb_ttb_seq: errtest (bad magic, bad plan head, unknown opc, short)");
			$finish;
		end else begin

		if (!$value$plusargs("seq=%s", seq_path))     $fatal(1, "missing +seq=");
		if (!$value$plusargs("mask=%s", mask_path))   $fatal(1, "missing +mask=");
		if (!$value$plusargs("pages=%s", pages_path)) $fatal(1, "missing +pages=");
		if (!$value$plusargs("npages=%d", npages))    $fatal(1, "missing +npages=");
		if (!$value$plusargs("ntok=%d", ntok_exp))    $fatal(1, "missing +ntok=");
		void'($value$plusargs("okzero=%d", okzero));
		void'($value$plusargs("pgdelay=%d", pgdelay));
		void'($value$plusargs("seed=%d", seed));
		void'($value$plusargs("exp_ntok=%d", exp_ntok));
		void'($value$plusargs("rerun=%d", rerun));
		void'($value$plusargs("name=%s", label));

		$readmemh(seq_path, seq_mem);
		$readmemh(mask_path, mask_mem);
		$readmemh(pages_path, pages_mem);

		rng = (seed == 0) ? 32'h12345678 : seed[31:0];

		repeat (4) @(posedge clk);
		rst_n = 1'b1;
		repeat (2) @(posedge clk);

		nruns = (rerun != 0) ? 2 : 1;
		for (run_i = 0; run_i < nruns; run_i = run_i + 1) begin
		/* Pulse start (second run has no reset in between) */
		@(negedge clk);
		pg_full   = 2'b00;
		pg_none   = 1'b0;
		ld_w_ok   = 1'b1;
		ld_in_ok  = 1'b1;
		ld_out_ok = 1'b1;
		start     = 1'b1;
		@(negedge clk);
		start     = 1'b0;

		cyc           = 0;
		tok_cnt       = 0;
		next_pg       = 0;
		fill_pl       = 0;
		fill_wait     = 0;
		got_clr       = 1'b0;
		clr_cyc       = 0;
		prev_was_last = 1'b0;

		while (!done && cyc < 2000000) begin
			@(posedge clk);
			#1;
			cyc = cyc + 1;

			if (t_v !== ld_v) begin
				$fatal(1, "FAIL cyc=%0d: t_v=%b != ld_v=%b", cyc, t_v, ld_v);
			end
			if (bad || pg_short) begin
				$fatal(1, "FAIL cyc=%0d: unexpected bad=%b short=%b", cyc, bad, pg_short);
			end

			/* Check chk_on timing */
			if (got_clr) begin
				if (done) begin
					if (chk_on !== 1'b0) begin
						$fatal(1, "FAIL cyc=%0d: chk_on=%b when done=1", cyc, chk_on);
					end
				end else if (cyc < clr_cyc + CHK_DLY) begin
					if (chk_on !== 1'b0) begin
						$fatal(1, "FAIL cyc=%0d: chk_on asserted early (clr_cyc=%0d CHK_DLY=%0d)", cyc, clr_cyc, CHK_DLY);
					end
				end else begin
					if (chk_on !== 1'b1) begin
						$fatal(1, "FAIL cyc=%0d: chk_on not asserted at clr_cyc+CHK_DLY (clr_cyc=%0d CHK_DLY=%0d)", cyc, clr_cyc, CHK_DLY);
					end
				end
			end

			if (t_v) begin
				if (!got_clr) begin
					got_clr = 1'b1;
					clr_cyc = cyc;
				end

				/* Assert 1-cycle decision-to-output rule */
				if ((ld_src == 3'd1 || ld_src == 3'd5) && !ld_w_ok) begin
					$fatal(1, "FAIL cyc=%0d tok=%0d: ld_src=%0d issued without prev-cycle ld_w_ok=1", cyc, tok_cnt, ld_src);
				end
				if ((ld_src == 3'd6) && !ld_in_ok) begin
					$fatal(1, "FAIL cyc=%0d tok=%0d: LOAD issued without prev-cycle ld_in_ok=1", cyc, tok_cnt);
				end
				if (ld_store && !ld_out_ok) begin
					$fatal(1, "FAIL cyc=%0d tok=%0d: STORE issued without prev-cycle ld_out_ok=1", cyc, tok_cnt);
				end

				if (tok_cnt >= ntok_exp) begin
					$fatal(1, "FAIL cyc=%0d: extra token beyond ntok=%0d", cyc, ntok_exp);
				end
				if ((got_rec & mask_mem[tok_cnt]) !== (seq_mem[tok_cnt] & mask_mem[tok_cnt])) begin
					$display("FAIL cyc=%0d tok=%0d mismatch!", cyc, tok_cnt);
					$display("  got  = %h", got_rec & mask_mem[tok_cnt]);
					$display("  exp  = %h", seq_mem[tok_cnt] & mask_mem[tok_cnt]);
					$display("  diff = %h", (got_rec ^ seq_mem[tok_cnt]) & mask_mem[tok_cnt]);
					$display("  mask = %h", mask_mem[tok_cnt]);
					$display("  DBG phase=%0d p=%0d n=%0d nv=%b pstate=%0d,%0d tk_st=%0d tk_v=%b tk_t=%0d tk_cur=%0d tk_opc=%0d pf_cnt=%0d pp_v=%b%b%b pp_op=%0d,%0d,%0d t_op=%0d ld_src=%0d",
					         dut.phase, dut.p_idx, dut.n_idx, dut.n_valid, dut.pstate[0], dut.pstate[1],
					         dut.tk_st, dut.tk_out_v, dut.tk_out_t, dut.tk_cur, dut.tk_opc, dut.pf_tok_cnt,
					         dut.pp_v[2], dut.pp_v[1], dut.pp_v[0], dut.pp_op[2], dut.pp_op[1], dut.pp_op[0], t_op, ld_src);
					$fatal(1, "Token mismatch at tok=%0d", tok_cnt);
				end
				tok_cnt = tok_cnt + 1;
				prev_was_last = (tok_cnt == ntok_exp) ? 1'b1 : 1'b0;
			end else begin
				if (done && !prev_was_last) begin
					$fatal(1, "FAIL cyc=%0d: done asserted without final token on previous cycle (tok_cnt=%0d/%0d)", cyc, tok_cnt, ntok_exp);
				end
				prev_was_last = 1'b0;
			end

			/* Handle pg_free pulses */
			if (pg_free[0]) pg_full[0] = 1'b0;
			if (pg_free[1]) pg_full[1] = 1'b0;

			/* Drive next cycle's page delivery and ld_*_ok at negedge */
			@(negedge clk);
			if (next_pg < npages && !pg_full[fill_pl]) begin
				if (fill_wait == 0) begin
					load_page(next_pg, fill_pl);
					pg_full[fill_pl] = 1'b1;
					next_pg = next_pg + 1;
					fill_pl = 1 - fill_pl;
					if (pgdelay > 0) begin
						rng = xorshift32(rng);
						fill_wait = rng % (pgdelay + 1);
					end
				end else begin
					fill_wait = fill_wait - 1;
				end
			end
			if (next_pg == npages) begin
				pg_none = 1'b1;
			end

			if (okzero > 0) begin
				rng = xorshift32(rng); ld_w_ok   = ((rng % 100) >= okzero);
				rng = xorshift32(rng); ld_in_ok  = ((rng % 100) >= okzero);
				rng = xorshift32(rng); ld_out_ok = ((rng % 100) >= okzero);
			end else begin
				ld_w_ok   = 1'b1;
				ld_in_ok  = 1'b1;
				ld_out_ok = 1'b1;
			end
		end

		if (!done) begin
			$fatal(1, "FAIL: timeout at cyc=%0d (tok_cnt=%0d/%0d)", cyc, tok_cnt, ntok_exp);
		end
		if (tok_cnt != ntok_exp) begin
			$fatal(1, "FAIL: done with tok_cnt=%0d != ntok_exp=%0d", tok_cnt, ntok_exp);
		end
		if (exp_ntok >= 0 && ntok !== exp_ntok[31:0]) begin
			$fatal(1, "FAIL: ntok=%0d != exp_ntok=%0d", ntok, exp_ntok);
		end

		$display("PASS tb_ttb_seq [%0s run=%0d]: tokens=%0d cyc=%0d n_cyc=%0d n_bub=%0d ntok=%0d okzero=%0d pgdelay=%0d seed=%0d",
		         label, run_i, tok_cnt, cyc, n_cyc, n_bub, ntok, okzero, pgdelay, seed);
		end
		$finish;
		end
	end
endmodule

`default_nettype wire
