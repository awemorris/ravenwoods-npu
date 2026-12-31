/*
 * Lumiere GPU
 * Copyright (C) 2026 Awe Morris
 *
 * SPDX-License-Identifier: Zlib
 */

/*
 * ttb_tile_mem: per-tile SRAM macros (am_bram_sdp_be_en) and row-max-exponent
 * table, with multi-slot fast-clock access scheduling and CLR(all) sweep.
 *
 * - SA_MACC == 1: SRAM captures access on edge TTB_FR (beat == TTB_FR - 1);
 *   q slot 0 is the SRAM output directly.
 * - SA_MACC >= 2: slot s captures access on edge TTB_FR - 1 + s * step and
 *   read data enters q[m, s] on edge TTB_FR - 1 + (s + 1) * step, where
 *   step = TTB_FR / SA_MACC. Requests for slot >= 1 are latched on clk_f
 *   at edge TTB_FR - 1 (beat == TTB_FR - 2).
 */

`timescale 1ns / 1ps
`default_nettype none

module ttb_tile_mem #(
	parameter SA_C      = 4,
	parameter TTB_FR    = 4,
	parameter SA_MACC   = 2,
	parameter SA_NMEM   = 2,
	parameter SA_MEM_AW = 15,
	parameter SA_NEXP   = 512,
	parameter NRQ       = 2 + ((TTB_FR == 1) ? 1 : 2),
	parameter NER       = 1 + ((TTB_FR == 1) ? 1 : 2)
) (
	input  wire                                                clk_a,
	input  wire                                                clk_f,
	input  wire                                                rst_n,
	input  wire [1:0]                                          beat,
	input  wire                                                adv,
	input  wire                                                rq_ok,
	input  wire [NRQ-1:0]                                      rq_v,
	input  wire [NRQ-1:0]                                      rq_we,
	input  wire [NRQ*2-1:0]                                    rq_m,
	input  wire [NRQ*2-1:0]                                    rq_s,
	input  wire [NRQ*SA_MEM_AW-1:0]                            rq_a,
	input  wire [NRQ*SA_C*16-1:0]                              rq_d,
	input  wire [NRQ*SA_C-1:0]                                 rq_mask,
	output wire [SA_NMEM*SA_MACC*SA_C*16-1:0]                  q,
	input  wire [NER*((SA_NEXP <= 1) ? 1 : $clog2(SA_NEXP))-1:0] ex_ra,
	output wire [NER*SA_C*5-1:0]                               ex_rd,
	input  wire                                                ex_wv,
	input  wire [((SA_NEXP <= 1) ? 1 : $clog2(SA_NEXP))-1:0]   ex_wa,
	input  wire [SA_C-1:0]                                     ex_wen,
	input  wire [SA_C-1:0]                                     ex_wclr,
	input  wire [SA_C*5-1:0]                                   ex_wd,
	input  wire                                                clr_all
);
	localparam integer WORD_W      = SA_C * 16;
	localparam integer EXP_W       = SA_C * 5;
	localparam integer WE_W        = SA_C * 2;
	localparam integer EW          = (SA_NEXP <= 1) ? 1 : $clog2(SA_NEXP);
	localparam integer NSLOTS      = SA_MACC * SA_NMEM;
	localparam integer FR_MOD_MACC = TTB_FR % SA_MACC;
	localparam integer STEP        = TTB_FR / SA_MACC;
	localparam integer MEM_DEPTH   = (1 << SA_MEM_AW);
	localparam integer CLR_MAX     = (MEM_DEPTH >= SA_NEXP) ? MEM_DEPTH : SA_NEXP;
	localparam integer CLR_CW      = (CLR_MAX <= 1) ? 1 : $clog2(CLR_MAX);
	localparam integer CLR_LAST_I  = CLR_MAX - 1;
	localparam [CLR_CW-1:0] CLR_LAST = CLR_LAST_I[CLR_CW-1:0];
	localparam integer LAST_BEAT_I = TTB_FR - 1;
	localparam [1:0] LAST_BEAT     = LAST_BEAT_I[1:0];
	localparam integer CAP_BEAT_I  = (TTB_FR >= 2) ? (TTB_FR - 2) : 0;
	localparam [1:0] CAP_BEAT      = CAP_BEAT_I[1:0];

	generate
		if ((SA_C != 4 && SA_C != 8 && SA_C != 16) ||
		    (TTB_FR != 1 && TTB_FR != 2 && TTB_FR != 4) ||
		    (SA_MACC != 1 && SA_MACC != 2 && SA_MACC != 4) ||
		    (FR_MOD_MACC != 0) ||
		    (SA_NMEM < 1 || SA_NMEM > 3) ||
		    (NSLOTS < 3) ||
		    (SA_MEM_AW < 1 || SA_MEM_AW > 20) ||
		    (SA_NEXP < 1 || SA_NEXP > 1024) ||
		    (EW > SA_MEM_AW)) begin : g_bad_param
			ttb_invalid_tile_mem_param u_invalid_tile_mem_param();
		end
	endgenerate

	/* --------------------------------------------------------------------
	 * CLR(all) sweep counter (clk_a domain)
	 * -------------------------------------------------------------------- */
	reg              clr_busy;
	reg [CLR_CW-1:0] clr_cnt;
	wire [CLR_CW-1:0] clr_cnt_next;
	/* verilator lint_off UNUSEDSIGNAL */
	wire              clr_cnt_co;
	/* verilator lint_on UNUSEDSIGNAL */

	am_add #(
		.W(CLR_CW)
	) u_clr_inc (
		.a  (clr_cnt),
		.b  ({{(CLR_CW-1){1'b0}}, 1'b1}),
		.ci (1'b0),
		.s  (clr_cnt_next),
		.co (clr_cnt_co)
	);

	always @(posedge clk_a or negedge rst_n) begin
		if (!rst_n) begin
			clr_busy <= 1'b0;
			clr_cnt  <= {CLR_CW{1'b0}};
		end else if (adv) begin
			if (clr_all) begin
				clr_busy <= 1'b1;
				clr_cnt  <= {CLR_CW{1'b0}};
			end else if (clr_busy) begin
				if (clr_cnt == CLR_LAST) begin
					clr_busy <= 1'b0;
					clr_cnt  <= {CLR_CW{1'b0}};
				end else begin
					clr_cnt <= clr_cnt_next;
				end
			end
		end
	end

	wire clr_mem_en = clr_busy && ({1'b0, clr_cnt} < MEM_DEPTH[CLR_CW:0]);
	wire clr_exp_en = clr_busy && ({1'b0, clr_cnt} < SA_NEXP[CLR_CW:0]);
	wire [SA_MEM_AW-1:0] clr_mem_a = clr_cnt[SA_MEM_AW-1:0];
	wire [EW-1:0]        clr_exp_a = clr_cnt[EW-1:0];

	/* --------------------------------------------------------------------
	 * Row-max-exponent table (am_ram_dist per read port, clk_a write)
	 * -------------------------------------------------------------------- */
	wire             ex_ram_we = adv && (clr_exp_en || (ex_wv && ({1'b0, ex_wa} < SA_NEXP[EW:0])));
	wire [EW-1:0]    ex_ram_wa = clr_exp_en ? clr_exp_a : ex_wa;
	wire [EXP_W-1:0] ex_upd_word;
	wire [EXP_W-1:0] ex_ram_wd = clr_exp_en ? {SA_C{5'd1}} : ex_upd_word;

	genvar gp;
	generate
		for (gp = 0; gp < NER; gp = gp + 1) begin : g_ex_rd
			wire [EW-1:0]    ra     = ex_ra[gp*EW +: EW];
			wire             ra_ok  = ({1'b0, ra} < SA_NEXP[EW:0]);
			wire [EW-1:0]    ra_cl  = ra_ok ? ra : {EW{1'b0}};
			wire [EXP_W-1:0] rd_raw;

			am_ram_dist #(
				.W(EXP_W),
				.ADDR_W(EW),
				.DEPTH(SA_NEXP),
				.PIPE(0),
				.FWD_WRITE(0),
				.INIT_ZERO(0)
			) u_exp_rd (
				.clk   (clk_a),
				.rst_n (rst_n),
				.we    (ex_ram_we),
				.waddr (ex_ram_wa),
				.wdata (ex_ram_wd),
				.re    (1'b1),
				.raddr (ra_cl),
				.rdata (rd_raw)
			);

			assign ex_rd[gp*EXP_W +: EXP_W] = ra_ok ? rd_raw : {EXP_W{1'b0}};
		end
	endgenerate

	wire             ex_wa_ok = ({1'b0, ex_wa} < SA_NEXP[EW:0]);
	wire [EW-1:0]    ex_wa_cl = ex_wa_ok ? ex_wa : {EW{1'b0}};
	wire [EXP_W-1:0] ex_upd_rd_raw;

	am_ram_dist #(
		.W(EXP_W),
		.ADDR_W(EW),
		.DEPTH(SA_NEXP),
		.PIPE(0),
		.FWD_WRITE(0),
		.INIT_ZERO(0)
	) u_exp_upd (
		.clk   (clk_a),
		.rst_n (rst_n),
		.we    (ex_ram_we),
		.waddr (ex_ram_wa),
		.wdata (ex_ram_wd),
		.re    (1'b1),
		.raddr (ex_wa_cl),
		.rdata (ex_upd_rd_raw)
	);

	wire [EXP_W-1:0] ex_cur_word = ex_wa_ok ? ex_upd_rd_raw : {EXP_W{1'b0}};

	genvar gr;
	generate
		for (gr = 0; gr < SA_C; gr = gr + 1) begin : g_ex_upd
			wire [4:0] cur_e  = ex_cur_word[gr*5 +: 5];
			wire [4:0] base_e = ex_wclr[gr] ? 5'd1 : cur_e;
			wire [4:0] wd_e   = ex_wd[gr*5 +: 5];
			wire [4:0] max_e  = (wd_e > base_e) ? wd_e : base_e;
			assign ex_upd_word[gr*5 +: 5] = ex_wen[gr] ? max_e : cur_e;
		end
	endgenerate

	/* --------------------------------------------------------------------
	 * Per-macro SRAM and multi-slot scheduling (clk_f domain)
	 * -------------------------------------------------------------------- */
	genvar gm, gs;
	generate
		for (gm = 0; gm < SA_NMEM; gm = gm + 1) begin : g_mem
			localparam [1:0] MID = gm[1:0];

			/* Decode incoming requests for each (gm, gs) */
			wire [SA_MACC-1:0]             dec_v;
			wire [SA_MACC-1:0]             dec_we;
			wire [SA_MACC*SA_MEM_AW-1:0]   dec_a;
			wire [SA_MACC*WORD_W-1:0]      dec_d;
			wire [SA_MACC*SA_C-1:0]        dec_mask;

			for (gs = 0; gs < SA_MACC; gs = gs + 1) begin : g_dec
				localparam [1:0] SID = gs[1:0];
				reg                sv;
				reg                swe;
				reg [SA_MEM_AW-1:0] sa;
				reg [WORD_W-1:0]   sd;
				reg [SA_C-1:0]     smask;
				integer qi;

				always @(*) begin
					sv    = 1'b0;
					swe   = 1'b0;
					sa    = {SA_MEM_AW{1'b0}};
					sd    = {WORD_W{1'b0}};
					smask = {SA_C{1'b0}};
					for (qi = 0; qi < NRQ; qi = qi + 1) begin
						if (rq_v[qi] &&
						    rq_m[qi*2 +: 2] == MID &&
						    rq_s[qi*2 +: 2] == SID) begin
							sv    = 1'b1;
							swe   = rq_we[qi];
							sa    = rq_a[qi*SA_MEM_AW +: SA_MEM_AW];
							sd    = rq_d[qi*WORD_W +: WORD_W];
							smask = rq_mask[qi*SA_C +: SA_C];
						end
					end
				end

				assign dec_v[gs]                         = sv;
				assign dec_we[gs]                        = swe;
				assign dec_a[gs*SA_MEM_AW +: SA_MEM_AW]  = sa;
				assign dec_d[gs*WORD_W +: WORD_W]        = sd;
				assign dec_mask[gs*SA_C +: SA_C]         = smask;
			end

			wire                 sram_we;
			wire                 sram_re;
			wire [SA_MEM_AW-1:0] sram_a;
			wire [WORD_W-1:0]    sram_wd;
			wire [SA_C-1:0]      sram_mask;
			wire [WE_W-1:0]      sram_wstrb;
			wire [WORD_W-1:0]    sram_rd;

			genvar gb;
			for (gb = 0; gb < SA_C; gb = gb + 1) begin : g_strb
				assign sram_wstrb[gb*2]     = sram_mask[gb];
				assign sram_wstrb[gb*2 + 1] = sram_mask[gb];
			end

			am_bram_sdp_be_en #(
				.W(WORD_W),
				.AW(SA_MEM_AW),
				.PIPE(1),
				.INIT_ZERO(0)
			) u_bram (
				.clk   (clk_f),
				.ena   (sram_we),
				.wstrb (sram_wstrb),
				.waddr (sram_a),
				.wdata (sram_wd),
				.re    (sram_re),
				.raddr (sram_a),
				.rdata (sram_rd)
			);

			if (SA_MACC == 1) begin : g_macc1
				wire fire = (beat == LAST_BEAT) && adv;

				assign sram_we   = fire && (clr_mem_en || (rq_ok && dec_v[0] && dec_we[0]));
				assign sram_re   = fire && !clr_mem_en && rq_ok && dec_v[0] && !dec_we[0];
				assign sram_a    = clr_mem_en ? clr_mem_a : dec_a[0 +: SA_MEM_AW];
				assign sram_wd   = clr_mem_en ? {WORD_W{1'b0}} : dec_d[0 +: WORD_W];
				assign sram_mask = clr_mem_en ? {SA_C{1'b1}} : dec_mask[0 +: SA_C];

				assign q[gm*WORD_W +: WORD_W] = sram_rd;
			end else begin : g_macc_multi
				/* Pending requests for slot 1 .. SA_MACC-1 (latched at CAP_BEAT) */
				reg [SA_MACC-1:1]   pend_v;
				reg [SA_MACC-1:1]   pend_we;
				reg [SA_MEM_AW-1:0] pend_a    [1:SA_MACC-1];
				reg [WORD_W-1:0]    pend_d    [1:SA_MACC-1];
				reg [SA_C-1:0]      pend_mask [1:SA_MACC-1];

				/* Pending read capture flags and output registers per slot */
				reg [SA_MACC-1:0]   rd_pend;
				reg [WORD_W-1:0]    q_slot    [0:SA_MACC-1];

				/* Beat decode for each slot's SRAM access and read capture */
				wire [SA_MACC-1:0] slot_acc_beat;
				wire [SA_MACC-1:0] slot_rd_cap;
				for (gs = 0; gs < SA_MACC; gs = gs + 1) begin : g_slot_beats
					localparam integer ACC_BEAT_I = (CAP_BEAT_I + gs * STEP) % TTB_FR;
					localparam [1:0]   ACC_BEAT   = ACC_BEAT_I[1:0];
					localparam integer RD_BEAT_I  = (CAP_BEAT_I + (gs + 1) * STEP) % TTB_FR;
					localparam [1:0]   RD_BEAT    = RD_BEAT_I[1:0];
					assign slot_acc_beat[gs] = (beat == ACC_BEAT);
					assign slot_rd_cap[gs]   = rd_pend[gs] && (beat == RD_BEAT);
				end

				/* Select which slot accesses SRAM on the current beat */
				reg                 m_en;
				reg                 m_we;
				reg [SA_MEM_AW-1:0] m_a;
				reg [WORD_W-1:0]    m_d;
				reg [SA_C-1:0]      m_mask;
				reg [SA_MACC-1:0]   slot_rd_start;
				integer si;

				always @(*) begin
					m_en          = 1'b0;
					m_we          = 1'b0;
					m_a           = {SA_MEM_AW{1'b0}};
					m_d           = {WORD_W{1'b0}};
					m_mask        = {SA_C{1'b0}};
					slot_rd_start = {SA_MACC{1'b0}};

					/* Slot 0: beat == CAP_BEAT */
					if (slot_acc_beat[0] && adv) begin
						if (clr_mem_en) begin
							m_en   = 1'b1;
							m_we   = 1'b1;
							m_a    = clr_mem_a;
							m_d    = {WORD_W{1'b0}};
							m_mask = {SA_C{1'b1}};
						end else begin
							m_a    = dec_a[0 +: SA_MEM_AW];
							m_d    = dec_d[0 +: WORD_W];
							m_mask = dec_mask[0 +: SA_C];
							if (rq_ok && dec_v[0]) begin
								m_en             = 1'b1;
								m_we             = dec_we[0];
								slot_rd_start[0] = !dec_we[0];
							end
						end
					end

					/* Slots 1 .. SA_MACC-1 */
					for (si = 1; si < SA_MACC; si = si + 1) begin
						if (slot_acc_beat[si]) begin
							if (pend_v[si]) begin
								m_en   = 1'b1;
								m_we   = pend_we[si];
								m_a    = pend_a[si];
								m_d    = pend_d[si];
								m_mask = pend_mask[si];
								slot_rd_start[si] = !pend_we[si];
							end
						end
					end
				end

				assign sram_we   = m_en && m_we;
				assign sram_re   = m_en && !m_we;
				assign sram_a    = m_a;
				assign sram_wd   = m_d;
				assign sram_mask = m_mask;

				integer sj;
				always @(posedge clk_f or negedge rst_n) begin
					if (!rst_n) begin
						pend_v  <= {(SA_MACC-1){1'b0}};
						rd_pend <= {SA_MACC{1'b0}};
					end else begin
						if (beat == CAP_BEAT) begin
							for (sj = 1; sj < SA_MACC; sj = sj + 1)
								pend_v[sj] <= adv && !clr_mem_en && rq_ok && dec_v[sj];
						end

						for (sj = 0; sj < SA_MACC; sj = sj + 1) begin
							if (slot_rd_start[sj])
								rd_pend[sj] <= 1'b1;
							else if (slot_rd_cap[sj])
								rd_pend[sj] <= 1'b0;
						end
					end
				end

				always @(posedge clk_f) begin
					if (beat == CAP_BEAT && adv) begin
						for (sj = 1; sj < SA_MACC; sj = sj + 1) begin
							if (dec_v[sj]) begin
								pend_we[sj]   <= dec_we[sj];
								pend_a[sj]    <= dec_a[sj*SA_MEM_AW +: SA_MEM_AW];
								pend_d[sj]    <= dec_d[sj*WORD_W +: WORD_W];
								pend_mask[sj] <= dec_mask[sj*SA_C +: SA_C];
							end
						end
					end

					for (sj = 0; sj < SA_MACC; sj = sj + 1) begin
						if (slot_rd_cap[sj])
							q_slot[sj] <= sram_rd;
					end
				end

				for (gs = 0; gs < SA_MACC; gs = gs + 1) begin : g_q_out
					assign q[(gm * SA_MACC + gs) * WORD_W +: WORD_W] = q_slot[gs];
				end
			end
		end
	endgenerate
endmodule

`default_nettype wire
