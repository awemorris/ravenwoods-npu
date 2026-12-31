/*
 * Lumiere GPU
 * Copyright (C) 2026 Awe Morris
 *
 * SPDX-License-Identifier: Zlib
 */

`timescale 1ns / 1ps
`default_nettype none

module tb_ttb_unit;
	parameter SA_C = 4;
	parameter SA_NT = 3;
	parameter [7:0] TILE_ID = 8'd1;
	parameter SA_NGRP = 4;
	parameter SA_NCONST = 32;
	parameter SA_MEM_AW = 6;
	parameter SA_NEXP = 8;
	parameter SA_ACC_W = 61;
	parameter SA_MACC = 2;
	parameter SA_NMEM = 2;
	parameter SA_LD = 16;
	parameter SA_LDIV = 192;
	parameter VEC_MAX = 65536;

	localparam GW = 6;
	localparam RW = (SA_C == 16) ? 4 : (SA_C == 8) ? 3 : 2;
	localparam IW = 2 * RW;
	localparam EW = (SA_NEXP <= 2) ? 1 : $clog2(SA_NEXP);
	localparam WORD_W = SA_C * 16;
	localparam Q_W = SA_NMEM * SA_MACC * WORD_W;

	/* Bit layout from LSB */
	localparam ST_LSB     = 0;
	localparam E2_E_LSB   = ST_LSB + 3;
	localparam E2_MAX_LSB = E2_E_LSB + 5;
	localparam E2_CLR_LSB = E2_MAX_LSB + 1;
	localparam E2_ROW_LSB = E2_CLR_LSB + 1;
	localparam E2_N_LSB   = E2_ROW_LSB + RW;
	localparam E2_V_LSB   = E2_N_LSB + EW;
	localparam E1_E_LSB   = E2_V_LSB + 1;
	localparam E1_MAX_LSB = E1_E_LSB + 5;
	localparam E1_CLR_LSB = E1_MAX_LSB + 1;
	localparam E1_ROW_LSB = E1_CLR_LSB + 1;
	localparam E1_N_LSB   = E1_ROW_LSB + RW;
	localparam E1_V_LSB   = E1_N_LSB + EW;
	localparam W2_D_LSB   = E1_V_LSB + 1;
	localparam W2_ROW_LSB = W2_D_LSB + 16;
	localparam W2_A_LSB   = W2_ROW_LSB + RW;
	localparam W2_S_LSB   = W2_A_LSB + SA_MEM_AW;
	localparam W2_M_LSB   = W2_S_LSB + 2;
	localparam W2_V_LSB   = W2_M_LSB + 2;
	localparam W1_D_LSB   = W2_V_LSB + 1;
	localparam W1_ROW_LSB = W1_D_LSB + 16;
	localparam W1_A_LSB   = W1_ROW_LSB + RW;
	localparam W1_S_LSB   = W1_A_LSB + SA_MEM_AW;
	localparam W1_M_LSB   = W1_S_LSB + 2;
	localparam W1_V_LSB   = W1_M_LSB + 2;
	localparam R2_A_LSB   = W1_V_LSB + 1;
	localparam R2_S_LSB   = R2_A_LSB + SA_MEM_AW;
	localparam R2_M_LSB   = R2_S_LSB + 2;
	localparam R2_V_LSB   = R2_M_LSB + 2;
	localparam BAD_LSB    = R2_V_LSB + 1;

	localparam NTOK_LSB   = BAD_LSB + 1;
	localparam CW_D_LSB   = NTOK_LSB + 32;
	localparam CW_A_LSB   = CW_D_LSB + 32;
	localparam CW_TAB_LSB = CW_A_LSB + 10;
	localparam CW_V_LSB   = CW_TAB_LSB + 1;
	localparam Q_LSB      = CW_V_LSB + 1;
	localparam UX_E_LSB   = Q_LSB + Q_W;
	localparam UX_S_LSB   = UX_E_LSB + 18;
	localparam WORD_LSB   = UX_S_LSB + SA_ACC_W;
	localparam KEY_LSB    = WORD_LSB + WORD_W;
	localparam C3_LSB     = KEY_LSB + 16;
	localparam C2_LSB     = C3_LSB + 8;
	localparam C1_LSB     = C2_LSB + 8;
	localparam C0_LSB     = C1_LSB + 8;
	localparam ECLR_LSB   = C0_LSB + 8;
	localparam EN_LSB     = ECLR_LSB + 1;
	localparam EV_LSB     = EN_LSB + EW;
	localparam W_A_LSB    = EV_LSB + 1;
	localparam W_S_LSB    = W_A_LSB + SA_MEM_AW;
	localparam W_M_LSB    = W_S_LSB + 2;
	localparam W_V_LSB    = W_M_LSB + 2;
	localparam RB_S_LSB   = W_V_LSB + 1;
	localparam RB_M_LSB   = RB_S_LSB + 2;
	localparam RB_V_LSB   = RB_M_LSB + 2;
	localparam RA_A_LSB   = RB_V_LSB + 1;
	localparam RA_S_LSB   = RA_A_LSB + SA_MEM_AW;
	localparam RA_M_LSB   = RA_S_LSB + 2;
	localparam RA_V_LSB   = RA_M_LSB + 2;
	localparam GRP_LSB    = RA_V_LSB + 1;
	localparam FL_LSB     = GRP_LSB + GW;
	localparam OP_LSB     = FL_LSB + 4;
	localparam IDX_LSB    = OP_LSB + 4;
	localparam UD_LSB     = IDX_LSB + IW;
	localparam F_V_LSB    = UD_LSB + 1;
	localparam F_O_LSB    = F_V_LSB + 1;
	localparam CLR_LSB    = F_O_LSB + 1;
	localparam KILL_LSB   = CLR_LSB + 1;
	localparam ADV_LSB    = KILL_LSB + 1;
	localparam RST_LSB    = ADV_LSB + 1;
	localparam VEC_W      = RST_LSB + 1;

	reg clk_a;
	reg rst_n;
	reg [31:0] ntok;
	reg adv, kill, clr_all, f_o, f_v, ud;
	reg [IW-1:0] idx;
	reg [3:0] op, fl;
	reg [GW-1:0] grp;
	reg ra_v, rb_v, w_v;
	reg [1:0] ra_m, ra_s, rb_m, rb_s, w_m, w_s;
	reg [SA_MEM_AW-1:0] ra_a, w_a;
	reg ev, eclr;
	reg [EW-1:0] en;
	reg [7:0] c0, c1, c2, c3;
	reg [15:0] key;
	reg [WORD_W-1:0] word;
	reg [SA_ACC_W-1:0] ux_s;
	reg [17:0] ux_e;
	reg [Q_W-1:0] q;
	reg cw_v, cw_tab;
	reg [9:0] cw_a;
	reg [31:0] cw_d;

	wire bad;
	wire r2_v;
	wire [1:0] r2_m, r2_s;
	wire [SA_MEM_AW-1:0] r2_a;
	wire w1_v, w2_v;
	wire [1:0] w1_m, w1_s, w2_m, w2_s;
	wire [SA_MEM_AW-1:0] w1_a, w2_a;
	wire [RW-1:0] w1_row, w2_row;
	wire [15:0] w1_d, w2_d;
	wire e1_v, e2_v;
	wire [EW-1:0] e1_n, e2_n;
	wire [RW-1:0] e1_row, e2_row;
	wire e1_clr, e1_max, e2_clr, e2_max;
	wire [4:0] e1_e, e2_e;
	wire [2:0] st;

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
	) dut (
		.clk_a   (clk_a),
		.rst_n   (rst_n),
		.tile_id (TILE_ID),
		.ntok    (ntok),
		.adv     (adv),
		.kill    (kill),
		.clr_all (clr_all),
		.f_o     (f_o),
		.f_v     (f_v),
		.ud      (ud),
		.idx     (idx),
		.op      (op),
		.fl      (fl),
		.grp     (grp),
		.ra_v    (ra_v),
		.ra_m    (ra_m),
		.ra_s    (ra_s),
		.ra_a    (ra_a),
		.rb_v    (rb_v),
		.rb_m    (rb_m),
		.rb_s    (rb_s),
		.w_v     (w_v),
		.w_m     (w_m),
		.w_s     (w_s),
		.w_a     (w_a),
		.ev      (ev),
		.en      (en),
		.eclr    (eclr),
		.c0      (c0),
		.c1      (c1),
		.c2      (c2),
		.c3      (c3),
		.key     (key),
		.word    (word),
		.ux_s    (ux_s),
		.ux_e    (ux_e),
		.q       (q),
		.cw_v    (cw_v),
		.cw_tab  (cw_tab),
		.cw_a    (cw_a),
		.cw_d    (cw_d),
		.bad     (bad),
		.r2_v    (r2_v),
		.r2_m    (r2_m),
		.r2_s    (r2_s),
		.r2_a    (r2_a),
		.w1_v    (w1_v),
		.w1_m    (w1_m),
		.w1_s    (w1_s),
		.w1_a    (w1_a),
		.w1_row  (w1_row),
		.w1_d    (w1_d),
		.w2_v    (w2_v),
		.w2_m    (w2_m),
		.w2_s    (w2_s),
		.w2_a    (w2_a),
		.w2_row  (w2_row),
		.w2_d    (w2_d),
		.e1_v    (e1_v),
		.e1_n    (e1_n),
		.e1_row  (e1_row),
		.e1_clr  (e1_clr),
		.e1_max  (e1_max),
		.e1_e    (e1_e),
		.e2_v    (e2_v),
		.e2_n    (e2_n),
		.e2_row  (e2_row),
		.e2_clr  (e2_clr),
		.e2_max  (e2_max),
		.e2_e    (e2_e),
		.st      (st)
	);

	reg [VEC_W-1:0] vecs [0:VEC_MAX-1];
	reg [1023:0] vec_file;
	integer vec_n;
	reg [31:0] n_err;
	integer i, qm, qs, slot_idx, rev_idx;
	reg [VEC_W-1:0] v;
	reg exp_rst;

	initial begin
		clk_a = 1'b0;
		forever #5 clk_a = ~clk_a;
	end

	initial begin
		if (!$value$plusargs("VEC=%s", vec_file)) begin
			$display("ERROR: +VEC=<path> required");
			$fatal(1);
		end
		if (!$value$plusargs("N=%d", vec_n)) begin
			$display("ERROR: +N=<count> required");
			$fatal(1);
		end
		$readmemh(vec_file, vecs, 0, vec_n - 1);
		n_err = 32'd0;
		rst_n = 1'b0;
		adv = 1'b0; kill = 1'b0; clr_all = 1'b0;
		f_o = 1'b0; f_v = 1'b0; ud = 1'b0; idx = {IW{1'b0}};
		op = 4'd0; fl = 4'd0; grp = {GW{1'b0}};
		ra_v = 1'b0; ra_m = 2'd0; ra_s = 2'd0; ra_a = {SA_MEM_AW{1'b0}};
		rb_v = 1'b0; rb_m = 2'd0; rb_s = 2'd0;
		w_v = 1'b0; w_m = 2'd0; w_s = 2'd0; w_a = {SA_MEM_AW{1'b0}};
		ev = 1'b0; en = {EW{1'b0}}; eclr = 1'b0;
		c0 = 8'd0; c1 = 8'd0; c2 = 8'd0; c3 = 8'd0;
		key = 16'd0; word = {WORD_W{1'b0}};
		ux_s = {SA_ACC_W{1'b0}}; ux_e = 18'd0;
		q = {Q_W{1'b0}};
		cw_v = 1'b0; cw_tab = 1'b0; cw_a = 10'd0; cw_d = 32'd0;
		ntok = 32'd0;

		@(negedge clk_a);
		for (i = 0; i < vec_n; i = i + 1) begin
			v = vecs[i];
			exp_rst = v[RST_LSB];
			rst_n   = ~exp_rst;
			adv     = v[ADV_LSB];
			kill    = v[KILL_LSB];
			clr_all = v[CLR_LSB];
			f_o     = v[F_O_LSB];
			f_v     = v[F_V_LSB];
			ud      = v[UD_LSB];
			idx     = v[IDX_LSB +: IW];
			op      = v[OP_LSB +: 4];
			fl      = v[FL_LSB +: 4];
			grp     = v[GRP_LSB +: GW];
			ra_v    = v[RA_V_LSB];
			ra_m    = v[RA_M_LSB +: 2];
			ra_s    = v[RA_S_LSB +: 2];
			ra_a    = v[RA_A_LSB +: SA_MEM_AW];
			rb_v    = v[RB_V_LSB];
			rb_m    = v[RB_M_LSB +: 2];
			rb_s    = v[RB_S_LSB +: 2];
			w_v     = v[W_V_LSB];
			w_m     = v[W_M_LSB +: 2];
			w_s     = v[W_S_LSB +: 2];
			w_a     = v[W_A_LSB +: SA_MEM_AW];
			ev      = v[EV_LSB];
			en      = v[EN_LSB +: EW];
			eclr    = v[ECLR_LSB];
			c0      = v[C0_LSB +: 8];
			c1      = v[C1_LSB +: 8];
			c2      = v[C2_LSB +: 8];
			c3      = v[C3_LSB +: 8];
			key     = v[KEY_LSB +: 16];
			word    = v[WORD_LSB +: WORD_W];
			ux_s    = v[UX_S_LSB +: SA_ACC_W];
			ux_e    = v[UX_E_LSB +: 18];
			for (qm = 0; qm < SA_NMEM; qm = qm + 1) begin
				for (qs = 0; qs < SA_MACC; qs = qs + 1) begin
					slot_idx = qm * SA_MACC + qs;
					rev_idx  = (SA_NMEM * SA_MACC - 1) - slot_idx;
					q[slot_idx*WORD_W +: WORD_W] = v[Q_LSB + rev_idx*WORD_W +: WORD_W];
				end
			end
			cw_v    = v[CW_V_LSB];
			cw_tab  = v[CW_TAB_LSB];
			cw_a    = v[CW_A_LSB +: 10];
			cw_d    = v[CW_D_LSB +: 32];
			ntok    = v[NTOK_LSB +: 32];

			#1;
			if (!exp_rst) begin
				if (bad !== v[BAD_LSB]) begin
					$display("MISMATCH rec %0d bad: got=%b exp=%b", i, bad, v[BAD_LSB]);
					n_err = n_err + 32'd1;
				end
				if (st !== v[ST_LSB +: 3]) begin
					$display("MISMATCH rec %0d st: got=%b exp=%b", i, st, v[ST_LSB +: 3]);
					n_err = n_err + 32'd1;
				end
				if (r2_v !== v[R2_V_LSB]) begin
					$display("MISMATCH rec %0d r2_v: got=%b exp=%b", i, r2_v, v[R2_V_LSB]);
					n_err = n_err + 32'd1;
				end else if (r2_v) begin
					if (r2_m !== v[R2_M_LSB +: 2] || r2_s !== v[R2_S_LSB +: 2] ||
					    r2_a !== v[R2_A_LSB +: SA_MEM_AW]) begin
						$display("MISMATCH rec %0d r2: got=(%0d,%0d,%0d) exp=(%0d,%0d,%0d)",
							i, r2_m, r2_s, r2_a,
							v[R2_M_LSB +: 2], v[R2_S_LSB +: 2], v[R2_A_LSB +: SA_MEM_AW]);
						n_err = n_err + 32'd1;
					end
				end
				if (w1_v !== v[W1_V_LSB]) begin
					$display("MISMATCH rec %0d w1_v: got=%b exp=%b", i, w1_v, v[W1_V_LSB]);
					n_err = n_err + 32'd1;
				end else if (w1_v) begin
					if (w1_m !== v[W1_M_LSB +: 2] || w1_s !== v[W1_S_LSB +: 2] ||
					    w1_a !== v[W1_A_LSB +: SA_MEM_AW] || w1_row !== v[W1_ROW_LSB +: RW] ||
					    w1_d !== v[W1_D_LSB +: 16]) begin
						$display("MISMATCH rec %0d w1: got=(m=%0d s=%0d a=%0d r=%0d d=%04x) exp=(m=%0d s=%0d a=%0d r=%0d d=%04x)",
							i, w1_m, w1_s, w1_a, w1_row, w1_d,
							v[W1_M_LSB +: 2], v[W1_S_LSB +: 2], v[W1_A_LSB +: SA_MEM_AW],
							v[W1_ROW_LSB +: RW], v[W1_D_LSB +: 16]);
						n_err = n_err + 32'd1;
					end
				end
				if (w2_v !== v[W2_V_LSB]) begin
					$display("MISMATCH rec %0d w2_v: got=%b exp=%b", i, w2_v, v[W2_V_LSB]);
					n_err = n_err + 32'd1;
				end else if (w2_v) begin
					if (w2_m !== v[W2_M_LSB +: 2] || w2_s !== v[W2_S_LSB +: 2] ||
					    w2_a !== v[W2_A_LSB +: SA_MEM_AW] || w2_row !== v[W2_ROW_LSB +: RW] ||
					    w2_d !== v[W2_D_LSB +: 16]) begin
						$display("MISMATCH rec %0d w2: got=(m=%0d s=%0d a=%0d r=%0d d=%04x) exp=(m=%0d s=%0d a=%0d r=%0d d=%04x)",
							i, w2_m, w2_s, w2_a, w2_row, w2_d,
							v[W2_M_LSB +: 2], v[W2_S_LSB +: 2], v[W2_A_LSB +: SA_MEM_AW],
							v[W2_ROW_LSB +: RW], v[W2_D_LSB +: 16]);
						n_err = n_err + 32'd1;
					end
				end
				if (e1_v !== v[E1_V_LSB]) begin
					$display("MISMATCH rec %0d e1_v: got=%b exp=%b", i, e1_v, v[E1_V_LSB]);
					n_err = n_err + 32'd1;
				end else if (e1_v) begin
					if (e1_n !== v[E1_N_LSB +: EW] || e1_row !== v[E1_ROW_LSB +: RW] ||
					    e1_clr !== v[E1_CLR_LSB] || e1_max !== v[E1_MAX_LSB] ||
					    (e1_max && (e1_e !== v[E1_E_LSB +: 5]))) begin
						$display("MISMATCH rec %0d e1: got=(n=%0d r=%0d clr=%b max=%b e=%0d) exp=(n=%0d r=%0d clr=%b max=%b e=%0d)",
							i, e1_n, e1_row, e1_clr, e1_max, e1_e,
							v[E1_N_LSB +: EW], v[E1_ROW_LSB +: RW], v[E1_CLR_LSB],
							v[E1_MAX_LSB], v[E1_E_LSB +: 5]);
						n_err = n_err + 32'd1;
					end
				end
				if (e2_v !== v[E2_V_LSB]) begin
					$display("MISMATCH rec %0d e2_v: got=%b exp=%b", i, e2_v, v[E2_V_LSB]);
					n_err = n_err + 32'd1;
				end else if (e2_v) begin
					if (e2_n !== v[E2_N_LSB +: EW] || e2_row !== v[E2_ROW_LSB +: RW] ||
					    e2_clr !== v[E2_CLR_LSB] || e2_max !== v[E2_MAX_LSB] ||
					    (e2_max && (e2_e !== v[E2_E_LSB +: 5]))) begin
						$display("MISMATCH rec %0d e2: got=(n=%0d r=%0d clr=%b max=%b e=%0d) exp=(n=%0d r=%0d clr=%b max=%b e=%0d)",
							i, e2_n, e2_row, e2_clr, e2_max, e2_e,
							v[E2_N_LSB +: EW], v[E2_ROW_LSB +: RW], v[E2_CLR_LSB],
							v[E2_MAX_LSB], v[E2_E_LSB +: 5]);
						n_err = n_err + 32'd1;
					end
				end
				if (n_err >= 32'd20) begin
					$display("FAIL tb_ttb_unit: too many mismatches (%0d)", n_err);
					$fatal(1);
				end
			end
			@(negedge clk_a);
		end

		if (n_err != 32'd0) begin
			$display("FAIL tb_ttb_unit: %0d mismatches across %0d records", n_err, vec_n);
			$fatal(1);
		end
		$display("PASS tb_ttb_unit: %0d records, 0 mismatches", vec_n);
		$finish;
	end
endmodule

`default_nettype wire
