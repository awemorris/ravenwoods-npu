/*
 * Lumiere GPU
 * Copyright (C) 2026 Awe Morris
 *
 * SPDX-License-Identifier: Zlib
 */

/*
 * ttb_loader: top-of-array loader with weight/input/output FIFOs, replay store,
 * return top buffer, transpose unit, and column input formatter.
 */

`timescale 1ns / 1ps
`default_nettype none

module ttb_loader #(
	parameter SA_C            = 4,
	parameter TTB_FR          = 4,
	parameter TTB_LINE        = 64,
	parameter SA_FIFO_BYTES   = 1024,
	parameter SA_IFIFO_BYTES  = 512,
	parameter SA_OFIFO_BYTES  = 512,
	parameter SA_REPLAY_BYTES = 16384,
	parameter SA_TOPBUF       = 18,
	parameter LD_DLY          = 1
) (
	input  wire                     clk_a,
	input  wire                     clk_f,
	input  wire                     rst_n,
	input  wire [1:0]               beat,
	input  wire                     flush,
	input  wire                     ld_v,
	input  wire [2:0]               ld_src,
	input  wire [2:0]               ld_fmt,
	input  wire                     ld_first,
	input  wire                     ld_last,
	input  wire                     ld_rewind,
	input  wire                     ld_w0_pop,
	input  wire                     ld_e_pop,
	input  wire                     ld_e_dst,
	input  wire                     ld_vmax_clr,
	input  wire [$clog2(SA_C)-1:0]  ld_tkey_sel,
	input  wire                     ld_tkey_first,
	input  wire [1:0]               ld_io,
	input  wire [9:0]               ld_ca,
	input  wire                     ld_store,
	input  wire                     in_v,
	input  wire [1:0]               in_kind,
	input  wire [SA_C*16-1:0]       in_data,
	input  wire                     wf_push,
	input  wire [TTB_LINE*8-1:0]    wf_line,
	input  wire                     wf_done,
	input  wire                     if_push,
	input  wire [TTB_LINE*8-1:0]    if_line,
	input  wire                     if_done,
	input  wire                     of_pop,
	output wire                     col_v,
	output wire [SA_C*19-1:0]       col,
	output wire                     wnan,
	output wire                     ld_w_ok,
	output wire                     ld_in_ok,
	output wire                     ld_out_ok,
	output wire                     ld_err,
	output wire                     ld_rng,
	output wire [15:0]              wf_cnt,
	output wire [15:0]              if_cnt,
	output wire [15:0]              of_cnt,
	output wire [TTB_LINE*8-1:0]    of_line
);
	localparam integer MIN_LD_DLY = 1;
	localparam integer SA_NLANE   = (TTB_FR == 1) ? 1 : 2;
	localparam integer LE_INT     = SA_NLANE - 1;
	localparam integer SA_WLVL    = 16 * SA_C;
	localparam integer SA_ILVL    = 8 * SA_C;
	localparam integer DATA_W     = SA_C * 16;
	localparam integer LINE_W     = TTB_LINE * 8;
	localparam integer OFF_W      = $clog2(TTB_LINE);
	localparam integer LAST_BEAT_INT = TTB_FR - 1;
	localparam [1:0]   LAST_BEAT  = LAST_BEAT_INT[1:0];

	localparam integer WF_MIN_BYTES  = SA_WLVL + 2 * TTB_LINE;
	localparam integer WF_MOD_LINE   = SA_FIFO_BYTES % TTB_LINE;
	localparam integer IF_MIN_BYTES  = SA_ILVL + 2 * TTB_LINE;
	localparam integer IF_MOD_LINE   = SA_IFIFO_BYTES % TTB_LINE;
	localparam integer OF_MIN_BYTES  = 4 * SA_C + 2 * TTB_LINE;
	localparam integer OF_MOD_LINE   = SA_OFIFO_BYTES % TTB_LINE;
	localparam integer REP_MIN_BYTES = 4 * SA_C;
	localparam integer REP_MOD_WORD  = SA_REPLAY_BYTES % (4 * SA_C);
	localparam integer COL_W         = SA_C * 19;
	localparam integer W1_BITS       = SA_C * 8;
	localparam integer W2_BITS       = 2 * SA_C * 8;
	localparam integer B2_BYTES      = 2 * SA_C;
	localparam integer B3_BYTES      = 3 * SA_C;

	/* Parameter validation */
	generate
		if ((SA_C != 4 && SA_C != 8 && SA_C != 16) ||
		    (TTB_FR != 1 && TTB_FR != 2 && TTB_FR != 4) ||
		    (TTB_LINE != 32 && TTB_LINE != 64) ||
		    (SA_FIFO_BYTES < WF_MIN_BYTES) ||
		    (WF_MOD_LINE != 0) ||
		    (SA_FIFO_BYTES > 65535) ||
		    (SA_IFIFO_BYTES < IF_MIN_BYTES) ||
		    (IF_MOD_LINE != 0) ||
		    (SA_IFIFO_BYTES > 65535) ||
		    (SA_OFIFO_BYTES < OF_MIN_BYTES) ||
		    (OF_MOD_LINE != 0) ||
		    (SA_OFIFO_BYTES > 65535) ||
		    (SA_REPLAY_BYTES < REP_MIN_BYTES) ||
		    (REP_MOD_WORD != 0) ||
		    (SA_TOPBUF < 2) ||
		    (LD_DLY < MIN_LD_DLY)) begin : g_bad_param
			ttb_invalid_loader_param u_invalid_loader_param();
		end
	endgenerate

	localparam [2:0] SRC_DRAM   = 3'd1;
	localparam [2:0] SRC_REPLAY = 3'd2;
	localparam [2:0] SRC_WORD   = 3'd3;
	localparam [2:0] SRC_TKEY   = 3'd4;
	localparam [2:0] SRC_CONST  = 3'd5;
	localparam [2:0] SRC_LOAD   = 3'd6;
	localparam [2:0] SRC_CEXP   = 3'd7;

	localparam [1:0] K_DATA = 2'd0;
	localparam [1:0] K_EXP  = 2'd1;

	/* Weight FIFO sizing */
	localparam integer WF_NLINES    = SA_FIFO_BYTES / TTB_LINE;
	localparam integer WF_PTR_W     = (WF_NLINES <= 2) ? 1 : $clog2(WF_NLINES);
	localparam integer WF_PADD_W    = (WF_PTR_W >= 3) ? (WF_PTR_W + 1) : 4;
	localparam integer WF_MAX_BYTES = 6 * SA_C;
	localparam integer WF_WIN_LINES = 1 + (WF_MAX_BYTES + TTB_LINE - 5) / TTB_LINE;
	localparam integer WF_WIN_W     = WF_WIN_LINES * LINE_W;
	localparam integer WF_MAX_W32   = WF_MAX_BYTES / 4;

	/* Input FIFO sizing */
	localparam integer IF_NLINES    = SA_IFIFO_BYTES / TTB_LINE;
	localparam integer IF_PTR_W     = (IF_NLINES <= 2) ? 1 : $clog2(IF_NLINES);
	localparam integer IF_PADD_W    = (IF_PTR_W >= 3) ? (IF_PTR_W + 1) : 4;
	localparam integer IF_MAX_BYTES = 2 * SA_C;
	localparam integer IF_WIN_LINES = 1 + (IF_MAX_BYTES + TTB_LINE - 5) / TTB_LINE;
	localparam integer IF_WIN_W     = IF_WIN_LINES * LINE_W;
	localparam integer IF_MAX_W32   = IF_MAX_BYTES / 4;

	/* Output FIFO sizing (chunk = 2 * SA_C bytes) */
	localparam integer OF_CHUNK     = 2 * SA_C;
	localparam integer OF_CHUNK_W   = OF_CHUNK * 8;
	localparam integer OF_CSHIFT    = $clog2(OF_CHUNK);
	localparam integer OF_NCHUNKS   = SA_OFIFO_BYTES / OF_CHUNK;
	localparam integer OF_LPC       = TTB_LINE / OF_CHUNK;
	localparam integer OF_PTR_W     = (OF_NCHUNKS <= 2) ? 1 : $clog2(OF_NCHUNKS);
	localparam integer OF_CNT_W     = $clog2(OF_NCHUNKS + 1);
	localparam integer OF_PADD_W    = OF_CNT_W + 1;

	/* Replay buffer sizing (word = 4 * SA_C bytes) */
	localparam integer REP_WBYTES   = 4 * SA_C;
	localparam integer REP_W        = REP_WBYTES * 8;
	localparam integer REP_SHIFT    = $clog2(REP_WBYTES);
	localparam integer REP_DEPTH    = SA_REPLAY_BYTES / REP_WBYTES;
	localparam integer REP_AW       = (REP_DEPTH <= 1) ? 1 : $clog2(REP_DEPTH);
	localparam integer RCNT_W       = $clog2(SA_REPLAY_BYTES + 1);
	localparam integer RADD_W       = (RCNT_W >= 8) ? (RCNT_W + 1) : 9;

	/* =========================================================================
	 * clk_a state declarations referenced by clk_f (registered crossings for FR>=2)
	 * ========================================================================= */
	reg [RCNT_W-1:0] r_rlen;
	reg              r_rok;
	reg [RCNT_W-1:0] r_rpos;
	wire             xpose_full;

	/* =========================================================================
	 * clk_f domain: clk_a -> clk_f receiving registers (FR >= 2) or direct (FR == 1)
	 * ========================================================================= */
	wire              f_clr;
	wire              tok_v;
	wire [2:0]        tok_src;
	wire [2:0]        tok_fmt;
	wire              tok_first;
	wire              tok_rewind;
	wire              tok_w0_pop;
	wire              tok_e_pop;
	wire              tok_tkey_first;
	wire              tok_store;
	wire [RCNT_W-1:0] tok_rlen;
	wire              tok_rok;
	wire [RCNT_W-1:0] tok_rpos;
	wire              tok_xpose_full;

	generate
		if (TTB_FR == 1) begin : g_rx_fr1
			assign f_clr          = flush;
			assign tok_v          = ld_v;
			assign tok_src        = ld_src;
			assign tok_fmt        = ld_fmt;
			assign tok_first      = ld_first;
			assign tok_rewind     = ld_rewind;
			assign tok_w0_pop     = ld_w0_pop;
			assign tok_e_pop      = ld_e_pop;
			assign tok_tkey_first = ld_tkey_first;
			assign tok_store      = ld_store;
			assign tok_rlen       = r_rlen;
			assign tok_rok        = r_rok;
			assign tok_rpos       = r_rpos;
			assign tok_xpose_full = xpose_full;
		end else begin : g_rx_frn
			reg              rx_flush;
			reg              rx_ld_v;
			reg [2:0]        rx_ld_src;
			reg [2:0]        rx_ld_fmt;
			reg              rx_ld_first;
			reg              rx_ld_rewind;
			reg              rx_ld_w0_pop;
			reg              rx_ld_e_pop;
			reg              rx_ld_tkey_first;
			reg              rx_ld_store;
			reg [RCNT_W-1:0] rx_rlen;
			reg              rx_rok;
			reg [RCNT_W-1:0] rx_rpos;
			reg              rx_xpose_full;

			always @(posedge clk_f or negedge rst_n) begin
				if (!rst_n) begin
					rx_flush <= 1'b0;
					rx_ld_v  <= 1'b0;
					rx_rlen  <= {RCNT_W{1'b0}};
					rx_rok   <= 1'b0;
					rx_rpos  <= {RCNT_W{1'b0}};
				end else if (beat == 2'd0) begin
					rx_flush <= flush;
					rx_ld_v  <= ld_v;
					rx_rlen  <= r_rlen;
					rx_rok   <= r_rok;
					rx_rpos  <= r_rpos;
				end
			end

			always @(posedge clk_f) begin
				if (beat == 2'd0) begin
					rx_ld_src        <= ld_src;
					rx_ld_fmt        <= ld_fmt;
					rx_ld_first      <= ld_first;
					rx_ld_rewind     <= ld_rewind;
					rx_ld_w0_pop     <= ld_w0_pop;
					rx_ld_e_pop      <= ld_e_pop;
					rx_ld_tkey_first <= ld_tkey_first;
					rx_ld_store      <= ld_store;
					rx_xpose_full    <= xpose_full;
				end
			end

			assign f_clr          = rx_flush && (beat != 2'd0);
			assign tok_v          = rx_ld_v;
			assign tok_src        = rx_ld_src;
			assign tok_fmt        = rx_ld_fmt;
			assign tok_first      = rx_ld_first;
			assign tok_rewind     = rx_ld_rewind;
			assign tok_w0_pop     = rx_ld_w0_pop;
			assign tok_e_pop      = rx_ld_e_pop;
			assign tok_tkey_first = rx_ld_tkey_first;
			assign tok_store      = rx_ld_store;
			assign tok_rlen       = rx_rlen;
			assign tok_rok        = rx_rok;
			assign tok_rpos       = rx_rpos;
			assign tok_xpose_full = rx_xpose_full;
		end
	endgenerate

	wire at_last_beat = (beat == LAST_BEAT);
	wire tok_fire     = at_last_beat && (!f_clr) && tok_v;

	/* =========================================================================
	 * clk_f domain: ttb_topbuf instance
	 * ========================================================================= */
	wire do_w0_req = tok_w0_pop || (tok_src == SRC_WORD);
	wire do_e_req  = tok_e_pop;

	wire topbuf_pop_w0 = (!f_clr) && tok_v && do_w0_req;
	wire topbuf_pop_e  = (!f_clr) && tok_v && do_e_req;

	wire [SA_NLANE-1:0]        topbuf_head_v;
	wire [SA_NLANE*2-1:0]      topbuf_head_kind;
	wire [SA_NLANE*DATA_W-1:0] topbuf_head_data;
	wire                       topbuf_store_v;
	wire [DATA_W-1:0]          topbuf_store_data;
	wire                       topbuf_err;

	ttb_topbuf #(
		.SA_C      (SA_C),
		.TTB_FR    (TTB_FR),
		.SA_TOPBUF (SA_TOPBUF)
	) u_topbuf (
		.clk        (clk_f),
		.rst_n      (rst_n),
		.beat       (beat),
		.clr        (f_clr),
		.in_v       (in_v),
		.in_kind    (in_kind),
		.in_data    (in_data),
		.pop_w0     (topbuf_pop_w0),
		.pop_e      (topbuf_pop_e),
		.head_v     (topbuf_head_v),
		.head_kind  (topbuf_head_kind),
		.head_data  (topbuf_head_data),
		.store_v    (topbuf_store_v),
		.store_data (topbuf_store_data),
		.err        (topbuf_err)
	);

	/* =========================================================================
	 * clk_f domain: FIFO counters, head snapshots, ring, and ok flags
	 * ========================================================================= */
	reg [15:0]          r_wf_cnt;
	reg [WF_PTR_W-1:0]  r_wf_rd_line;
	reg [WF_PTR_W-1:0]  r_wf_wr_line;
	reg [OFF_W-1:0]     r_wf_rd_off;
	reg [WF_WIN_W-1:0]  r_wf_win;

	reg [15:0]          r_if_cnt;
	reg [IF_PTR_W-1:0]  r_if_rd_line;
	reg [IF_PTR_W-1:0]  r_if_wr_line;
	reg [OFF_W-1:0]     r_if_rd_off;
	reg [IF_WIN_W-1:0]  r_if_win;

	reg [OF_CNT_W-1:0]  r_of_ccnt;
	reg [OF_PTR_W-1:0]  r_of_rd;
	reg [OF_PTR_W-1:0]  r_of_wr;
	reg [LINE_W-1:0]    r_of_line;

	reg [15:0]          r_ring;

	/* Cycle-head snapshots (direct for FR==1, latched on beat 0 for FR>=2) */
	wire [15:0] head_wf_cnt;
	wire [15:0] head_if_cnt;
	wire        head_wf_done;
	wire        head_if_done;
	wire        w_ok_src;
	wire        in_ok_src;
	wire        out_ok0_src;
	wire        out_ok1_src;

	/* Free output chunks and ring + 2 / ring + 3 comparisons (at beat 0) */
	wire [16:0] of_free_chunks;
	wire        of_free_bo;
	am_sub #(
		.W(17)
	) u_of_free (
		.a  (OF_NCHUNKS[16:0]),
		.b  ({{(17-OF_CNT_W){1'b0}}, r_of_ccnt}),
		.bi (1'b0),
		.d  (of_free_chunks),
		.bo (of_free_bo)
	);

	wire [16:0] ring_p2;
	wire        ring_p2_co;
	am_add #(
		.W(17)
	) u_ring_p2 (
		.a  ({1'b0, r_ring}),
		.b  (17'd2),
		.ci (1'b0),
		.s  (ring_p2),
		.co (ring_p2_co)
	);

	wire [16:0] ring_p3;
	wire        ring_p3_co;
	am_add #(
		.W(17)
	) u_ring_p3 (
		.a  ({1'b0, r_ring}),
		.b  (17'd3),
		.ci (1'b0),
		.s  (ring_p3),
		.co (ring_p3_co)
	);

	wire w_ok_b0    = (r_wf_cnt >= SA_WLVL[15:0]) || wf_done;
	wire in_ok_b0   = (r_if_cnt >= SA_ILVL[15:0]) || if_done;
	wire out_ok0_b0 = (of_free_chunks >= ring_p2);
	wire out_ok1_b0 = (of_free_chunks >= ring_p3);

	generate
		if (TTB_FR == 1) begin : g_head_fr1
			assign head_wf_cnt  = r_wf_cnt;
			assign head_if_cnt  = r_if_cnt;
			assign head_wf_done = wf_done;
			assign head_if_done = if_done;
			assign w_ok_src     = w_ok_b0;
			assign in_ok_src    = in_ok_b0;
			assign out_ok0_src  = out_ok0_b0;
			assign out_ok1_src  = out_ok1_b0;
		end else begin : g_head_frn
			reg [15:0] r_head_wf_cnt;
			reg [15:0] r_head_if_cnt;
			reg        r_head_wf_done;
			reg        r_head_if_done;
			reg        r_w_ok_f;
			reg        r_in_ok_f;
			reg        r_out_ok0_f;
			reg        r_out_ok1_f;

			always @(posedge clk_f or negedge rst_n) begin
				if (!rst_n) begin
					r_head_wf_cnt  <= 16'd0;
					r_head_if_cnt  <= 16'd0;
					r_head_wf_done <= 1'b0;
					r_head_if_done <= 1'b0;
					r_w_ok_f       <= 1'b0;
					r_in_ok_f      <= 1'b0;
					r_out_ok0_f    <= 1'b0;
					r_out_ok1_f    <= 1'b0;
				end else if (beat == 2'd0) begin
					r_head_wf_cnt  <= r_wf_cnt;
					r_head_if_cnt  <= r_if_cnt;
					r_head_wf_done <= wf_done;
					r_head_if_done <= if_done;
					r_w_ok_f       <= w_ok_b0;
					r_in_ok_f      <= in_ok_b0;
					r_out_ok0_f    <= out_ok0_b0;
					r_out_ok1_f    <= out_ok1_b0;
				end
			end

			assign head_wf_cnt  = r_head_wf_cnt;
			assign head_if_cnt  = r_head_if_cnt;
			assign head_wf_done = r_head_wf_done;
			assign head_if_done = r_head_if_done;
			assign w_ok_src     = r_w_ok_f;
			assign in_ok_src    = r_in_ok_f;
			assign out_ok0_src  = r_out_ok0_f;
			assign out_ok1_src  = r_out_ok1_f;
		end
	endgenerate

	/* =========================================================================
	 * clk_f domain: token pop byte counts and error/range checks
	 * ========================================================================= */
	localparam integer NB2_INT   = 2 * SA_C;
	localparam integer NB3_INT   = 3 * SA_C;
	localparam integer NB4_INT   = 4 * SA_C;
	localparam integer NB6_INT   = 6 * SA_C;
	localparam [7:0]   NB1_BYTES = SA_C[7:0];
	localparam [7:0]   NB2_BYTES = NB2_INT[7:0];
	localparam [7:0]   NB3_BYTES = NB3_INT[7:0];
	localparam [7:0]   NB4_BYTES = NB4_INT[7:0];
	localparam [7:0]   NB6_BYTES = NB6_INT[7:0];

	wire [7:0] tok_nb_bytes = (tok_fmt <= 3'd1) ? NB1_BYTES :
		(tok_fmt <= 3'd3) ? NB2_BYTES : NB4_BYTES;

	wire [7:0] dram_wf_need = tok_first ?
		((tok_fmt <= 3'd1) ? NB4_BYTES : (tok_fmt <= 3'd3) ? NB4_BYTES : NB6_BYTES) :
		tok_nb_bytes;

	wire [7:0] wf_need = (tok_src == SRC_DRAM)  ? dram_wf_need :
		(tok_src == SRC_CONST) ? 8'd4 : 8'd0;

	wire [7:0] if_need = (tok_src == SRC_LOAD) ? NB2_BYTES : 8'd0;

	wire wf_underflow = tok_fire && (wf_need != 8'd0) && ({8'd0, wf_need} > head_wf_cnt);
	wire if_underflow = tok_fire && (if_need != 8'd0) && ({8'd0, if_need} > head_if_cnt);

	wire wf_do_pop = tok_fire && (wf_need != 8'd0) && ({8'd0, wf_need} <= head_wf_cnt);
	wire if_do_pop = tok_fire && (if_need != 8'd0) && ({8'd0, if_need} <= head_if_cnt);

	/* Replay error checks (clk_f) */
	wire [RADD_W-1:0] dram_base_rlen = tok_first ? {RADD_W{1'b0}} : {{(RADD_W-RCNT_W){1'b0}}, tok_rlen};
	wire [RADD_W-1:0] dram_end_rlen;
	wire              dram_end_co;
	am_add #(
		.W(RADD_W)
	) u_dram_end (
		.a  (dram_base_rlen),
		.b  ({{(RADD_W-8){1'b0}}, tok_nb_bytes}),
		.ci (1'b0),
		.s  (dram_end_rlen),
		.co (dram_end_co)
	);
	wire err_rep_ovf = tok_fire && (tok_src == SRC_DRAM) && (dram_end_rlen > SA_REPLAY_BYTES[RADD_W-1:0]);

	wire [RADD_W-1:0] rep_base_pos = tok_rewind ? {RADD_W{1'b0}} : {{(RADD_W-RCNT_W){1'b0}}, tok_rpos};
	wire [RADD_W-1:0] rep_end_pos;
	wire              rep_end_co;
	am_add #(
		.W(RADD_W)
	) u_rep_end (
		.a  (rep_base_pos),
		.b  ({{(RADD_W-8){1'b0}}, tok_nb_bytes}),
		.ci (1'b0),
		.s  (rep_end_pos),
		.co (rep_end_co)
	);
	wire err_rep_rd = tok_fire && (tok_src == SRC_REPLAY) &&
		((!tok_rok) || (rep_end_pos > {{(RADD_W-RCNT_W){1'b0}}, tok_rlen}));

	/* Topbuf pop error checks on beat == TTB_FR - 1 */
	wire w0_ok_f  = topbuf_head_v[0] && (topbuf_head_kind[1:0] == K_DATA);
	wire e_ok_f   = topbuf_head_v[LE_INT] && (topbuf_head_kind[2*LE_INT +: 2] == K_EXP);
	wire err_pop0 = tok_fire && do_w0_req && (!w0_ok_f);
	wire err_pope = tok_fire && do_e_req && ((!e_ok_f) || ((SA_NLANE == 1) && do_w0_req));

	/* Transpose error checks on beat == TTB_FR - 1 */
	wire do_xpose_first_f = (tok_src == SRC_TKEY) && tok_tkey_first;
	wire do_xpose_ld_f    = do_w0_req && (tok_src != SRC_WORD);
	wire err_xpose_first  = tok_fire && do_xpose_first_f && (!tok_xpose_full);
	wire err_xpose_ovf    = tok_fire && do_xpose_ld_f && tok_xpose_full && (!do_xpose_first_f);

	/* =========================================================================
	 * clk_f domain: Weight FIFO
	 * ========================================================================= */
	wire [16:0] wf_push_sum;
	wire        wf_push_co;
	am_add #(
		.W(17)
	) u_wf_push_sum (
		.a  ({1'b0, r_wf_cnt}),
		.b  (TTB_LINE[16:0]),
		.ci (1'b0),
		.s  (wf_push_sum),
		.co (wf_push_co)
	);
	wire err_wf_ovf = (!f_clr) && wf_push && (wf_push_sum > SA_FIFO_BYTES[16:0]);
	wire wf_do_push = (!f_clr) && wf_push && (wf_push_sum <= SA_FIFO_BYTES[16:0]);

	wire [15:0] wf_cnt_ap = wf_do_push ? wf_push_sum[15:0] : r_wf_cnt;
	wire [15:0] wf_cnt_sub;
	wire        wf_cnt_sub_bo;
	am_sub #(
		.W(16)
	) u_wf_cnt_sub (
		.a  (wf_cnt_ap),
		.b  ({8'd0, wf_need}),
		.bi (1'b0),
		.d  (wf_cnt_sub),
		.bo (wf_cnt_sub_bo)
	);
	wire [15:0] wf_cnt_next = wf_do_pop ? wf_cnt_sub : wf_cnt_ap;

	/* Weight FIFO write line pointer */
	wire [WF_PTR_W-1:0] wf_wr_inc;
	wire                wf_wr_inc_co;
	am_add #(
		.W(WF_PTR_W)
	) u_wf_wr_inc (
		.a  (r_wf_wr_line),
		.b  ({WF_PTR_W{1'b0}}),
		.ci (1'b1),
		.s  (wf_wr_inc),
		.co (wf_wr_inc_co)
	);
	localparam integer WF_MAX_PTR_INT = WF_NLINES - 1;
	localparam [WF_PTR_W-1:0] WF_MAX_PTR = WF_MAX_PTR_INT[WF_PTR_W-1:0];
	wire [WF_PTR_W-1:0] wf_wr_next = wf_do_push ?
		((r_wf_wr_line == WF_MAX_PTR) ? {WF_PTR_W{1'b0}} : wf_wr_inc) : r_wf_wr_line;

	/* Weight FIFO read offset and read line pointer */
	localparam integer WF_OFF_SUM_W = 9;
	wire [WF_OFF_SUM_W-1:0] wf_off_sum;
	wire                    wf_off_sum_co;
	am_add #(
		.W(WF_OFF_SUM_W)
	) u_wf_off_sum (
		.a  ({{(WF_OFF_SUM_W-OFF_W){1'b0}}, r_wf_rd_off}),
		.b  ({1'b0, wf_need}),
		.ci (1'b0),
		.s  (wf_off_sum),
		.co (wf_off_sum_co)
	);
	wire [OFF_W-1:0] wf_rd_off_next = wf_do_pop ? wf_off_sum[OFF_W-1:0] : r_wf_rd_off;
	wire [2:0]       wf_adv_lines   = wf_do_pop ? wf_off_sum[OFF_W +: 3] : 3'd0;

	wire [WF_PADD_W-1:0] wf_rd_sum;
	wire                 wf_rd_sum_co;
	am_add #(
		.W(WF_PADD_W)
	) u_wf_rd_sum (
		.a  ({{(WF_PADD_W-WF_PTR_W){1'b0}}, r_wf_rd_line}),
		.b  ({{(WF_PADD_W-3){1'b0}}, wf_adv_lines}),
		.ci (1'b0),
		.s  (wf_rd_sum),
		.co (wf_rd_sum_co)
	);
	wire [WF_PADD_W-1:0] wf_rd_wrap;
	wire                 wf_rd_wrap_bo;
	am_sub #(
		.W(WF_PADD_W)
	) u_wf_rd_wrap (
		.a  (wf_rd_sum),
		.b  (WF_NLINES[WF_PADD_W-1:0]),
		.bi (1'b0),
		.d  (wf_rd_wrap),
		.bo (wf_rd_wrap_bo)
	);
	wire [WF_PTR_W-1:0] wf_rd_next = (wf_rd_sum >= WF_NLINES[WF_PADD_W-1:0]) ?
		wf_rd_wrap[WF_PTR_W-1:0] : wf_rd_sum[WF_PTR_W-1:0];

	/* Weight FIFO backing distributed RAMs (one read port per head window line) */
	wire [WF_WIN_W-1:0] wf_win_next;
	genvar gwk;
	generate
		for (gwk = 0; gwk < WF_WIN_LINES; gwk = gwk + 1) begin : g_wf_win
			wire [WF_PADD_W-1:0] idx_sum;
			wire                 idx_sum_co;
			am_add #(
				.W(WF_PADD_W)
			) u_idx_sum (
				.a  ({{(WF_PADD_W-WF_PTR_W){1'b0}}, wf_rd_next}),
				.b  (gwk[WF_PADD_W-1:0]),
				.ci (1'b0),
				.s  (idx_sum),
				.co (idx_sum_co)
			);
			wire [WF_PADD_W-1:0] idx_wrap;
			wire                 idx_wrap_bo;
			am_sub #(
				.W(WF_PADD_W)
			) u_idx_wrap (
				.a  (idx_sum),
				.b  (WF_NLINES[WF_PADD_W-1:0]),
				.bi (1'b0),
				.d  (idx_wrap),
				.bo (idx_wrap_bo)
			);
			wire [WF_PTR_W-1:0] ridx = (idx_sum >= WF_NLINES[WF_PADD_W-1:0]) ?
				idx_wrap[WF_PTR_W-1:0] : idx_sum[WF_PTR_W-1:0];

			wire [LINE_W-1:0] ram_q;
			am_ram_dist #(
				.W         (LINE_W),
				.ADDR_W    (WF_PTR_W),
				.DEPTH     (WF_NLINES),
				.PIPE      (0),
				.FWD_WRITE (1),
				.INIT_ZERO (0)
			) u_wf_ram (
				.clk   (clk_f),
				.rst_n (rst_n),
				.we    (wf_do_push),
				.waddr (r_wf_wr_line),
				.wdata (wf_line),
				.re    (1'b1),
				.raddr (ridx),
				.rdata (ram_q)
			);

			assign wf_win_next[gwk*LINE_W +: LINE_W] = ram_q;
			wire unused_gwk = &{1'b0, idx_sum_co, idx_wrap_bo, idx_wrap[WF_PADD_W-1:WF_PTR_W]};
		end
	endgenerate

	always @(posedge clk_f or negedge rst_n) begin
		if (!rst_n) begin
			r_wf_cnt     <= 16'd0;
			r_wf_rd_line <= {WF_PTR_W{1'b0}};
			r_wf_wr_line <= {WF_PTR_W{1'b0}};
			r_wf_rd_off  <= {OFF_W{1'b0}};
		end else if (f_clr) begin
			r_wf_cnt     <= 16'd0;
			r_wf_rd_line <= {WF_PTR_W{1'b0}};
			r_wf_wr_line <= {WF_PTR_W{1'b0}};
			r_wf_rd_off  <= {OFF_W{1'b0}};
		end else begin
			r_wf_cnt     <= wf_cnt_next;
			r_wf_rd_line <= wf_rd_next;
			r_wf_wr_line <= wf_wr_next;
			r_wf_rd_off  <= wf_rd_off_next;
		end
	end

	always @(posedge clk_f) begin
		if (!f_clr && (wf_do_push || wf_do_pop))
			r_wf_win <= wf_win_next;
	end

	/* =========================================================================
	 * clk_f domain: Input FIFO
	 * ========================================================================= */
	wire [16:0] if_push_sum;
	wire        if_push_co;
	am_add #(
		.W(17)
	) u_if_push_sum (
		.a  ({1'b0, r_if_cnt}),
		.b  (TTB_LINE[16:0]),
		.ci (1'b0),
		.s  (if_push_sum),
		.co (if_push_co)
	);
	wire err_if_ovf = (!f_clr) && if_push && (if_push_sum > SA_IFIFO_BYTES[16:0]);
	wire if_do_push = (!f_clr) && if_push && (if_push_sum <= SA_IFIFO_BYTES[16:0]);

	wire [15:0] if_cnt_ap = if_do_push ? if_push_sum[15:0] : r_if_cnt;
	wire [15:0] if_cnt_sub;
	wire        if_cnt_sub_bo;
	am_sub #(
		.W(16)
	) u_if_cnt_sub (
		.a  (if_cnt_ap),
		.b  ({8'd0, if_need}),
		.bi (1'b0),
		.d  (if_cnt_sub),
		.bo (if_cnt_sub_bo)
	);
	wire [15:0] if_cnt_next = if_do_pop ? if_cnt_sub : if_cnt_ap;

	wire [IF_PTR_W-1:0] if_wr_inc;
	wire                if_wr_inc_co;
	am_add #(
		.W(IF_PTR_W)
	) u_if_wr_inc (
		.a  (r_if_wr_line),
		.b  ({IF_PTR_W{1'b0}}),
		.ci (1'b1),
		.s  (if_wr_inc),
		.co (if_wr_inc_co)
	);
	localparam integer IF_MAX_PTR_INT = IF_NLINES - 1;
	localparam [IF_PTR_W-1:0] IF_MAX_PTR = IF_MAX_PTR_INT[IF_PTR_W-1:0];
	wire [IF_PTR_W-1:0] if_wr_next = if_do_push ?
		((r_if_wr_line == IF_MAX_PTR) ? {IF_PTR_W{1'b0}} : if_wr_inc) : r_if_wr_line;

	localparam integer IF_OFF_SUM_W = 9;
	wire [IF_OFF_SUM_W-1:0] if_off_sum;
	wire                    if_off_sum_co;
	am_add #(
		.W(IF_OFF_SUM_W)
	) u_if_off_sum (
		.a  ({{(IF_OFF_SUM_W-OFF_W){1'b0}}, r_if_rd_off}),
		.b  ({1'b0, if_need}),
		.ci (1'b0),
		.s  (if_off_sum),
		.co (if_off_sum_co)
	);
	wire [OFF_W-1:0] if_rd_off_next = if_do_pop ? if_off_sum[OFF_W-1:0] : r_if_rd_off;
	wire [1:0]       if_adv_lines   = if_do_pop ? if_off_sum[OFF_W +: 2] : 2'd0;

	wire [IF_PADD_W-1:0] if_rd_sum;
	wire                 if_rd_sum_co;
	am_add #(
		.W(IF_PADD_W)
	) u_if_rd_sum (
		.a  ({{(IF_PADD_W-IF_PTR_W){1'b0}}, r_if_rd_line}),
		.b  ({{(IF_PADD_W-2){1'b0}}, if_adv_lines}),
		.ci (1'b0),
		.s  (if_rd_sum),
		.co (if_rd_sum_co)
	);
	wire [IF_PADD_W-1:0] if_rd_wrap;
	wire                 if_rd_wrap_bo;
	am_sub #(
		.W(IF_PADD_W)
	) u_if_rd_wrap (
		.a  (if_rd_sum),
		.b  (IF_NLINES[IF_PADD_W-1:0]),
		.bi (1'b0),
		.d  (if_rd_wrap),
		.bo (if_rd_wrap_bo)
	);
	wire [IF_PTR_W-1:0] if_rd_next = (if_rd_sum >= IF_NLINES[IF_PADD_W-1:0]) ?
		if_rd_wrap[IF_PTR_W-1:0] : if_rd_sum[IF_PTR_W-1:0];

	wire [IF_WIN_W-1:0] if_win_next;
	genvar gik;
	generate
		for (gik = 0; gik < IF_WIN_LINES; gik = gik + 1) begin : g_if_win
			wire [IF_PADD_W-1:0] idx_sum;
			wire                 idx_sum_co;
			am_add #(
				.W(IF_PADD_W)
			) u_idx_sum (
				.a  ({{(IF_PADD_W-IF_PTR_W){1'b0}}, if_rd_next}),
				.b  (gik[IF_PADD_W-1:0]),
				.ci (1'b0),
				.s  (idx_sum),
				.co (idx_sum_co)
			);
			wire [IF_PADD_W-1:0] idx_wrap;
			wire                 idx_wrap_bo;
			am_sub #(
				.W(IF_PADD_W)
			) u_idx_wrap (
				.a  (idx_sum),
				.b  (IF_NLINES[IF_PADD_W-1:0]),
				.bi (1'b0),
				.d  (idx_wrap),
				.bo (idx_wrap_bo)
			);
			wire [IF_PTR_W-1:0] ridx = (idx_sum >= IF_NLINES[IF_PADD_W-1:0]) ?
				idx_wrap[IF_PTR_W-1:0] : idx_sum[IF_PTR_W-1:0];

			wire [LINE_W-1:0] ram_q;
			am_ram_dist #(
				.W         (LINE_W),
				.ADDR_W    (IF_PTR_W),
				.DEPTH     (IF_NLINES),
				.PIPE      (0),
				.FWD_WRITE (1),
				.INIT_ZERO (0)
			) u_if_ram (
				.clk   (clk_f),
				.rst_n (rst_n),
				.we    (if_do_push),
				.waddr (r_if_wr_line),
				.wdata (if_line),
				.re    (1'b1),
				.raddr (ridx),
				.rdata (ram_q)
			);

			assign if_win_next[gik*LINE_W +: LINE_W] = ram_q;
			wire unused_gik = &{1'b0, idx_sum_co, idx_wrap_bo, idx_wrap[IF_PADD_W-1:IF_PTR_W]};
		end
	endgenerate

	always @(posedge clk_f or negedge rst_n) begin
		if (!rst_n) begin
			r_if_cnt     <= 16'd0;
			r_if_rd_line <= {IF_PTR_W{1'b0}};
			r_if_wr_line <= {IF_PTR_W{1'b0}};
			r_if_rd_off  <= {OFF_W{1'b0}};
		end else if (f_clr) begin
			r_if_cnt     <= 16'd0;
			r_if_rd_line <= {IF_PTR_W{1'b0}};
			r_if_wr_line <= {IF_PTR_W{1'b0}};
			r_if_rd_off  <= {OFF_W{1'b0}};
		end else begin
			r_if_cnt     <= if_cnt_next;
			r_if_rd_line <= if_rd_next;
			r_if_wr_line <= if_wr_next;
			r_if_rd_off  <= if_rd_off_next;
		end
	end

	always @(posedge clk_f) begin
		if (!f_clr && (if_do_push || if_do_pop))
			r_if_win <= if_win_next;
	end

	/* =========================================================================
	 * clk_f domain: Output FIFO and ring counter
	 * ========================================================================= */
	wire err_of_ovf = (!f_clr) && topbuf_store_v && (r_of_ccnt >= OF_NCHUNKS[OF_CNT_W-1:0]);
	wire of_do_push = (!f_clr) && topbuf_store_v && (r_of_ccnt < OF_NCHUNKS[OF_CNT_W-1:0]);
	wire of_do_pop  = (!f_clr) && of_pop;

	wire [OF_CNT_W-1:0] of_pop_chunks = of_do_pop ?
		((r_of_ccnt >= OF_LPC[OF_CNT_W-1:0]) ? OF_LPC[OF_CNT_W-1:0] : r_of_ccnt) :
		{OF_CNT_W{1'b0}};

	wire [OF_CNT_W-1:0] of_ccnt_ap;
	wire                of_ccnt_ap_bo;
	am_sub #(
		.W(OF_CNT_W)
	) u_of_ccnt_ap (
		.a  (r_of_ccnt),
		.b  (of_pop_chunks),
		.bi (1'b0),
		.d  (of_ccnt_ap),
		.bo (of_ccnt_ap_bo)
	);

	wire [OF_CNT_W-1:0] of_ccnt_inc;
	wire                of_ccnt_inc_co;
	am_add #(
		.W(OF_CNT_W)
	) u_of_ccnt_inc (
		.a  (of_ccnt_ap),
		.b  ({OF_CNT_W{1'b0}}),
		.ci (1'b1),
		.s  (of_ccnt_inc),
		.co (of_ccnt_inc_co)
	);
	wire [OF_CNT_W-1:0] of_ccnt_next = of_do_push ? of_ccnt_inc : of_ccnt_ap;

	/* Output FIFO write chunk pointer */
	wire [OF_PTR_W-1:0] of_wr_inc;
	wire                of_wr_inc_co;
	am_add #(
		.W(OF_PTR_W)
	) u_of_wr_inc (
		.a  (r_of_wr),
		.b  ({OF_PTR_W{1'b0}}),
		.ci (1'b1),
		.s  (of_wr_inc),
		.co (of_wr_inc_co)
	);
	localparam integer OF_MAX_PTR_INT = OF_NCHUNKS - 1;
	localparam [OF_PTR_W-1:0] OF_MAX_PTR = OF_MAX_PTR_INT[OF_PTR_W-1:0];
	wire [OF_PTR_W-1:0] of_wr_next = of_do_push ?
		((r_of_wr == OF_MAX_PTR) ? {OF_PTR_W{1'b0}} : of_wr_inc) : r_of_wr;

	/* Output FIFO read chunk pointer */
	wire [OF_PADD_W-1:0] of_rd_sum;
	wire                 of_rd_sum_co;
	am_add #(
		.W(OF_PADD_W)
	) u_of_rd_sum (
		.a  ({{(OF_PADD_W-OF_PTR_W){1'b0}}, r_of_rd}),
		.b  ({{(OF_PADD_W-OF_CNT_W){1'b0}}, of_pop_chunks}),
		.ci (1'b0),
		.s  (of_rd_sum),
		.co (of_rd_sum_co)
	);
	wire [OF_PADD_W-1:0] of_rd_wrap;
	wire                 of_rd_wrap_bo;
	am_sub #(
		.W(OF_PADD_W)
	) u_of_rd_wrap (
		.a  (of_rd_sum),
		.b  (OF_NCHUNKS[OF_PADD_W-1:0]),
		.bi (1'b0),
		.d  (of_rd_wrap),
		.bo (of_rd_wrap_bo)
	);
	wire [OF_PTR_W-1:0] of_rd_next = (of_rd_sum >= OF_NCHUNKS[OF_PADD_W-1:0]) ?
		of_rd_wrap[OF_PTR_W-1:0] : of_rd_sum[OF_PTR_W-1:0];

	wire [LINE_W-1:0] of_line_next;
	genvar gok;
	generate
		for (gok = 0; gok < OF_LPC; gok = gok + 1) begin : g_of_line
			wire [OF_PADD_W-1:0] idx_sum;
			wire                 idx_sum_co;
			am_add #(
				.W(OF_PADD_W)
			) u_idx_sum (
				.a  ({{(OF_PADD_W-OF_PTR_W){1'b0}}, of_rd_next}),
				.b  (gok[OF_PADD_W-1:0]),
				.ci (1'b0),
				.s  (idx_sum),
				.co (idx_sum_co)
			);
			wire [OF_PADD_W-1:0] idx_wrap;
			wire                 idx_wrap_bo;
			am_sub #(
				.W(OF_PADD_W)
			) u_idx_wrap (
				.a  (idx_sum),
				.b  (OF_NCHUNKS[OF_PADD_W-1:0]),
				.bi (1'b0),
				.d  (idx_wrap),
				.bo (idx_wrap_bo)
			);
			wire [OF_PTR_W-1:0] ridx = (idx_sum >= OF_NCHUNKS[OF_PADD_W-1:0]) ?
				idx_wrap[OF_PTR_W-1:0] : idx_sum[OF_PTR_W-1:0];

			wire [OF_CHUNK_W-1:0] ram_q;
			am_ram_dist #(
				.W         (OF_CHUNK_W),
				.ADDR_W    (OF_PTR_W),
				.DEPTH     (OF_NCHUNKS),
				.PIPE      (0),
				.FWD_WRITE (1),
				.INIT_ZERO (0)
			) u_of_ram (
				.clk   (clk_f),
				.rst_n (rst_n),
				.we    (of_do_push),
				.waddr (r_of_wr),
				.wdata (topbuf_store_data),
				.re    (1'b1),
				.raddr (ridx),
				.rdata (ram_q)
			);

			assign of_line_next[gok*OF_CHUNK_W +: OF_CHUNK_W] =
				(gok[OF_CNT_W-1:0] < of_ccnt_next) ? ram_q : {OF_CHUNK_W{1'b0}};
			wire unused_gok = &{1'b0, idx_sum_co, idx_wrap_bo, idx_wrap[OF_PADD_W-1:OF_PTR_W]};
		end
	endgenerate

	always @(posedge clk_f or negedge rst_n) begin
		if (!rst_n) begin
			r_of_ccnt <= {OF_CNT_W{1'b0}};
			r_of_rd   <= {OF_PTR_W{1'b0}};
			r_of_wr   <= {OF_PTR_W{1'b0}};
			r_of_line <= {LINE_W{1'b0}};
		end else if (f_clr) begin
			r_of_ccnt <= {OF_CNT_W{1'b0}};
			r_of_rd   <= {OF_PTR_W{1'b0}};
			r_of_wr   <= {OF_PTR_W{1'b0}};
			r_of_line <= {LINE_W{1'b0}};
		end else begin
			r_of_ccnt <= of_ccnt_next;
			r_of_rd   <= of_rd_next;
			r_of_wr   <= of_wr_next;
			if (of_do_push || of_do_pop)
				r_of_line <= of_line_next;
		end
	end

	/* Ring counter update: decrement on store_v (if > 0), then increment on ld_store token */
	wire ring_dec = (!f_clr) && topbuf_store_v && (r_ring != 16'd0);
	wire ring_inc = tok_fire && tok_store;
	wire [15:0] ring_next_val;
	wire        ring_next_co;
	am_addsub #(
		.W(16)
	) u_ring_upd (
		.a   (r_ring),
		.b   (16'd1),
		.sub (ring_dec),
		.s   (ring_next_val),
		.co  (ring_next_co)
	);

	always @(posedge clk_f or negedge rst_n) begin
		if (!rst_n) begin
			r_ring <= 16'd0;
		end else if (f_clr) begin
			r_ring <= 16'd0;
		end else if (ring_dec ^ ring_inc) begin
			r_ring <= ring_next_val;
		end
	end

	/* =========================================================================
	 * clk_f domain: ld_err and ld_rng latching
	 * ========================================================================= */
	wire err_wf_und = wf_underflow && (!head_wf_done);
	wire rng_wf_und = wf_underflow && head_wf_done;
	wire err_if_und = if_underflow && (!head_if_done);
	wire rng_if_und = if_underflow && head_if_done;

	wire err_cond = err_wf_ovf || err_if_ovf || err_of_ovf || topbuf_err ||
		err_wf_und || err_if_und || err_rep_ovf || err_rep_rd ||
		err_pop0 || err_pope || err_xpose_first || err_xpose_ovf;
	wire rng_cond = rng_wf_und || rng_if_und;

	reg r_ld_err;
	reg r_ld_rng;

	always @(posedge clk_f or negedge rst_n) begin
		if (!rst_n) begin
			r_ld_err <= 1'b0;
			r_ld_rng <= 1'b0;
		end else if (f_clr) begin
			r_ld_err <= 1'b0;
			r_ld_rng <= 1'b0;
		end else if (!r_ld_err && !r_ld_rng) begin
			if (err_cond)
				r_ld_err <= 1'b1;
			else if (rng_cond)
				r_ld_rng <= 1'b1;
		end
	end

	wire [16:0] of_cnt_ext = {{(17-OF_CNT_W-OF_CSHIFT){1'b0}}, r_of_ccnt, {OF_CSHIFT{1'b0}}};

	assign ld_err  = r_ld_err;
	assign ld_rng  = r_ld_rng;
	assign wf_cnt  = r_wf_cnt;
	assign if_cnt  = r_if_cnt;
	assign of_cnt  = of_cnt_ext[15:0];
	assign of_line = r_of_line;

	/* =========================================================================
	 * clk_a domain: ld_*_ok outputs
	 * ========================================================================= */
	reg r_ld_w_ok;
	reg r_ld_in_ok;
	reg r_ld_out_ok;

	wire a_tok_store = ld_v && ld_store;
	wire out_ok_sel  = a_tok_store ? out_ok1_src : out_ok0_src;

	always @(posedge clk_a or negedge rst_n) begin
		if (!rst_n) begin
			r_ld_w_ok   <= 1'b0;
			r_ld_in_ok  <= 1'b0;
			r_ld_out_ok <= 1'b0;
		end else if (flush) begin
			r_ld_w_ok   <= 1'b0;
			r_ld_in_ok  <= 1'b0;
			r_ld_out_ok <= 1'b0;
		end else begin
			r_ld_w_ok   <= w_ok_src;
			r_ld_in_ok  <= in_ok_src;
			r_ld_out_ok <= out_ok_sel;
		end
	end

	assign ld_w_ok   = r_ld_w_ok;
	assign ld_in_ok  = r_ld_in_ok;
	assign ld_out_ok = r_ld_out_ok;

	/* =========================================================================
	 * clk_a domain: ttb_xpose instance
	 * ========================================================================= */
	wire xpose_ld    = ld_w0_pop && (ld_src != SRC_WORD);
	wire xpose_first = (ld_src == SRC_TKEY) && ld_tkey_first;
	wire [DATA_W-1:0] xpose_q;
	wire              xpose_tv;

	ttb_xpose #(
		.SA_C(SA_C)
	) u_xpose (
		.clk   (clk_a),
		.rst_n (rst_n),
		.clr   (flush),
		.v     (ld_v),
		.ld    (xpose_ld),
		.d     (topbuf_head_data[0 +: DATA_W]),
		.first (xpose_first),
		.sel   (ld_tkey_sel),
		.q     (xpose_q),
		.full  (xpose_full),
		.tv    (xpose_tv)
	);

	/* =========================================================================
	 * clk_a domain: rlen, rok, rpos and replay BRAM
	 * ========================================================================= */
	wire [7:0] a_nb_bytes = (ld_fmt <= 3'd1) ? NB1_BYTES :
		(ld_fmt <= 3'd3) ? NB2_BYTES : NB4_BYTES;

	wire [RCNT_W-1:0] a_dram_base = ld_first ? {RCNT_W{1'b0}} : r_rlen;
	wire [RADD_W-1:0] a_dram_next;
	wire              a_dram_next_co;
	am_add #(
		.W(RADD_W)
	) u_a_dram_next (
		.a  ({{(RADD_W-RCNT_W){1'b0}}, a_dram_base}),
		.b  ({{(RADD_W-8){1'b0}}, a_nb_bytes}),
		.ci (1'b0),
		.s  (a_dram_next),
		.co (a_dram_next_co)
	);

	wire [RCNT_W-1:0] a_rep_base = ld_rewind ? {RCNT_W{1'b0}} : r_rpos;
	wire [RADD_W-1:0] a_rep_next;
	wire              a_rep_next_co;
	am_add #(
		.W(RADD_W)
	) u_a_rep_next (
		.a  ({{(RADD_W-RCNT_W){1'b0}}, a_rep_base}),
		.b  ({{(RADD_W-8){1'b0}}, a_nb_bytes}),
		.ci (1'b0),
		.s  (a_rep_next),
		.co (a_rep_next_co)
	);

	always @(posedge clk_a or negedge rst_n) begin
		if (!rst_n) begin
			r_rlen <= {RCNT_W{1'b0}};
			r_rok  <= 1'b0;
			r_rpos <= {RCNT_W{1'b0}};
		end else if (flush) begin
			r_rlen <= {RCNT_W{1'b0}};
			r_rok  <= 1'b0;
			r_rpos <= {RCNT_W{1'b0}};
		end else if (ld_v) begin
			if (ld_src == SRC_DRAM) begin
				if (a_dram_next <= SA_REPLAY_BYTES[RADD_W-1:0])
					r_rlen <= a_dram_next[RCNT_W-1:0];
				r_rok <= ld_last ? 1'b1 : (ld_first ? 1'b0 : r_rok);
			end else if (ld_src == SRC_REPLAY) begin
				if (r_rok && (a_rep_next <= {{(RADD_W-RCNT_W){1'b0}}, r_rlen}))
					r_rpos <= a_rep_next[RCNT_W-1:0];
			end
		end
	end

	/* Stage 1 registers (clk_a) */
	reg                  s1_v;
	reg [2:0]            s1_src;
	reg [2:0]            s1_fmt;
	reg                  s1_first;
	reg [9:0]            s1_ca;
	reg                  s1_e_pop;
	reg                  s1_e_dst;
	reg                  s1_vmax_clr;
	reg [REP_AW-1:0]     s1_rep_waddr;
	reg [1:0]            s1_rep_wsub;
	reg [1:0]            s1_rep_rsub;

	/* Direct clk_f -> clk_a data capture registers */
	reg [WF_WIN_W-1:0]   s1_wf_win;
	reg [OFF_W-1:0]      s1_wf_off;
	reg [IF_WIN_W-1:0]   s1_if_win;
	reg [OFF_W-1:0]      s1_if_off;
	reg [DATA_W-1:0]     s1_word_d;
	reg [DATA_W-1:0]     s1_exp_d;

	/* Replay BRAM signals (written from s1, read from cycle n) */
	wire                  s1_rep_we;
	wire [REP_WBYTES-1:0] s1_rep_wstrb;
	wire [REP_W-1:0]      s1_rep_wdata;

	wire                  a_rep_re    = (!flush) && ld_v && (ld_src == SRC_REPLAY);
	wire [REP_AW-1:0]     a_rep_raddr = a_rep_base[REP_SHIFT +: REP_AW];
	wire [1:0]            a_rep_rsub  = a_rep_base[REP_SHIFT-1 -: 2];
	wire [REP_AW-1:0]     a_dram_waddr = a_dram_base[REP_SHIFT +: REP_AW];
	wire [1:0]            a_dram_wsub  = a_dram_base[REP_SHIFT-1 -: 2];

	wire [REP_W-1:0] rep_bram_rdata;
	am_bram_sdp_be_en #(
		.W         (REP_W),
		.AW        (REP_AW),
		.DEPTH     (REP_DEPTH),
		.WE_W      (REP_WBYTES),
		.PIPE      (1),
		.INIT_ZERO (0)
	) u_replay_bram (
		.clk   (clk_a),
		.ena   (s1_rep_we),
		.wstrb (s1_rep_wstrb),
		.waddr (s1_rep_waddr),
		.wdata (s1_rep_wdata),
		.re    (a_rep_re),
		.raddr (a_rep_raddr),
		.rdata (rep_bram_rdata)
	);

	/* Same-cycle write-to-read bypass for replay BRAM */
	reg [REP_WBYTES-1:0] s1_rep_fwd_mask;
	reg [REP_W-1:0]      s1_rep_fwd_data;
	wire rep_fwd_hit = s1_rep_we && a_rep_re && (s1_rep_waddr == a_rep_raddr);

	always @(posedge clk_a or negedge rst_n) begin
		if (!rst_n) begin
			s1_v            <= 1'b0;
			s1_rep_fwd_mask <= {REP_WBYTES{1'b0}};
		end else if (flush) begin
			s1_v            <= 1'b0;
			s1_rep_fwd_mask <= {REP_WBYTES{1'b0}};
		end else begin
			s1_v            <= ld_v;
			s1_rep_fwd_mask <= rep_fwd_hit ? s1_rep_wstrb : {REP_WBYTES{1'b0}};
		end
	end

	always @(posedge clk_a) begin
		if (!flush && ld_v) begin
			s1_src       <= ld_src;
			s1_fmt       <= ld_fmt;
			s1_first     <= ld_first;
			s1_ca        <= ld_ca;
			s1_e_pop     <= ld_e_pop;
			s1_e_dst     <= ld_e_dst;
			s1_vmax_clr  <= ld_vmax_clr;
			s1_rep_waddr <= a_dram_waddr;
			s1_rep_wsub  <= a_dram_wsub;
			s1_rep_rsub  <= a_rep_rsub;
		end
		if (!flush && rep_fwd_hit)
			s1_rep_fwd_data <= s1_rep_wdata;
	end

	/* Direct clk_f -> clk_a registers without combinational logic on data */
	always @(posedge clk_a) begin
		if (!flush && ld_v && (ld_src == SRC_DRAM || ld_src == SRC_CONST)) begin
			s1_wf_win <= r_wf_win;
			s1_wf_off <= r_wf_rd_off;
		end
		if (!flush && ld_v && (ld_src == SRC_LOAD)) begin
			s1_if_win <= r_if_win;
			s1_if_off <= r_if_rd_off;
		end
		if (!flush && ld_v && (ld_src == SRC_WORD)) begin
			s1_word_d <= topbuf_head_data[0 +: DATA_W];
		end
		if (!flush && ld_v && ld_e_pop) begin
			s1_exp_d <= topbuf_head_data[LE_INT*DATA_W +: DATA_W];
		end
	end

	/* =========================================================================
	 * clk_a domain: Stage 1 datapath (byte selection, unpack, wfmt, hsplit, CEXP)
	 * ========================================================================= */
	/* Select 6*SA_C bytes from s1_wf_win at 32-bit word offset s1_wf_off[OFF_W-1:2] */
	localparam integer W32_OFF_W = OFF_W - 2;
	wire [W32_OFF_W-1:0] wf_w32_off = s1_wf_off[OFF_W-1:2];
	wire [WF_MAX_BYTES*8-1:0] wf_sel;
	genvar gw;
	generate
		for (gw = 0; gw < WF_MAX_W32; gw = gw + 1) begin : g_wf_sel
			assign wf_sel[gw*32 +: 32] = s1_wf_win[{wf_w32_off, 5'd0} + gw*32 +: 32];
		end
	endgenerate

	/* Select 2*SA_C bytes from s1_if_win at 32-bit word offset s1_if_off[OFF_W-1:2] */
	wire [W32_OFF_W-1:0] if_w32_off = s1_if_off[OFF_W-1:2];
	wire [IF_MAX_BYTES*8-1:0] if_sel;
	genvar gi;
	generate
		for (gi = 0; gi < IF_MAX_W32; gi = gi + 1) begin : g_if_sel
			assign if_sel[gi*32 +: 32] = s1_if_win[{if_w32_off, 5'd0} + gi*32 +: 32];
		end
	endgenerate

	/* DRAM header and weight bytes extraction */
	wire [DATA_W-1:0] hdr_cmax_flat = wf_sel[0 +: DATA_W];
	wire [SA_C*8-1:0] hdr_z_flat    = wf_sel[DATA_W +: SA_C*8];

	/* DRAM weight bytes (avoid upper zero-fill; strobe selects write lane) */
	wire [W1_BITS-1:0] dram_nb1 = s1_first ? wf_sel[NB3_BYTES*8 +: W1_BITS] : wf_sel[0 +: W1_BITS];
	wire [W2_BITS-1:0] dram_nb2 = s1_first ? wf_sel[NB2_BYTES*8 +: W2_BITS] : wf_sel[0 +: W2_BITS];
	wire [REP_W-1:0]   dram_nb4 = s1_first ? wf_sel[NB2_BYTES*8 +: REP_W]   : wf_sel[0 +: REP_W];

	/* Replay BRAM write formatting: replicate data and select lane via wstrb */
	assign s1_rep_we = (!flush) && s1_v && (s1_src == SRC_DRAM);

	wire [REP_W-1:0] rep_wdata_i8 = {4{dram_nb1}};

	wire [REP_WBYTES-1:0] rep_wstrb_i8 =
		(s1_rep_wsub == 2'd0) ? {{B3_BYTES{1'b0}}, {SA_C{1'b1}}} :
		(s1_rep_wsub == 2'd1) ? {{B2_BYTES{1'b0}}, {SA_C{1'b1}}, {SA_C{1'b0}}} :
		(s1_rep_wsub == 2'd2) ? {{SA_C{1'b0}}, {SA_C{1'b1}}, {B2_BYTES{1'b0}}} :
		{{SA_C{1'b1}}, {B3_BYTES{1'b0}}};

	wire [REP_W-1:0] rep_wdata_16 = {2{dram_nb2}};

	wire [REP_WBYTES-1:0] rep_wstrb_16 = s1_rep_wsub[1] ?
		{{B2_BYTES{1'b1}}, {B2_BYTES{1'b0}}} : {{B2_BYTES{1'b0}}, {B2_BYTES{1'b1}}};

	assign s1_rep_wdata = (s1_fmt <= 3'd1) ? rep_wdata_i8 :
		(s1_fmt <= 3'd3) ? rep_wdata_16 : dram_nb4;
	assign s1_rep_wstrb = (s1_fmt <= 3'd1) ? rep_wstrb_i8 :
		(s1_fmt <= 3'd3) ? rep_wstrb_16 : {REP_WBYTES{1'b1}};

	/* Replay read merge with same-cycle bypass */
	wire [REP_W-1:0] rep_word;
	genvar gb;
	generate
		for (gb = 0; gb < REP_WBYTES; gb = gb + 1) begin : g_rep_fwd
			assign rep_word[gb*8 +: 8] = s1_rep_fwd_mask[gb] ?
				s1_rep_fwd_data[gb*8 +: 8] : rep_bram_rdata[gb*8 +: 8];
		end
	endgenerate

	wire [W2_BITS-1:0] rep_nb2 = s1_rep_rsub[1] ?
		rep_word[W2_BITS +: W2_BITS] : rep_word[0 +: W2_BITS];

	wire [W1_BITS-1:0] rep_nb1 = s1_rep_rsub[0] ?
		rep_nb2[W1_BITS +: W1_BITS] : rep_nb2[0 +: W1_BITS];

	wire [W1_BITS-1:0] w_nb1 = (s1_src == SRC_DRAM) ? dram_nb1 : rep_nb1;
	wire [W2_BITS-1:0] w_nb2 = (s1_src == SRC_DRAM) ? dram_nb2 : rep_nb2;
	wire [REP_W-1:0]   w_nb4 = (s1_src == SRC_DRAM) ? dram_nb4 : rep_word;

	/* cmax, z, kbase, vmax registers (clk_a) */
	reg [15:0] r_cmax [0:SA_C-1];
	reg [7:0]  r_z    [0:SA_C-1];
	reg [4:0]  r_kbase [0:SA_C-1];
	reg [4:0]  r_vmax;

	/* vmax max-reduction */
	wire [4:0] exp_x [0:SA_C-1];
	genvar gv;
	generate
		for (gv = 0; gv < SA_C; gv = gv + 1) begin : g_vmax
			assign exp_x[gv] = s1_exp_d[16*gv +: 5];
		end
	endgenerate

	reg [4:0] vmax_next;
	integer vi;
	always @(*) begin
		vmax_next = s1_vmax_clr ? 5'd1 : r_vmax;
		for (vi = 0; vi < SA_C; vi = vi + 1) begin
			if (exp_x[vi] > vmax_next)
				vmax_next = exp_x[vi];
		end
	end

	always @(posedge clk_a or negedge rst_n) begin
		if (!rst_n) begin
			r_vmax <= 5'd1;
		end else if (flush) begin
			r_vmax <= 5'd1;
		end else if (s1_v && s1_e_pop && s1_e_dst) begin
			r_vmax <= vmax_next;
		end
	end

	/* Per-column datapath: wfmt, hsplit, CEXP, kbase/cmax/z update */
	wire [SA_C*19-1:0] w_col;
	wire [SA_C-1:0]    w_flag;
	wire [SA_C*19-1:0] h_col;
	wire [SA_C*19-1:0] load_col;
	wire [SA_C*19-1:0] const_col;
	wire [SA_C*19-1:0] cexp_col;

	genvar gj;
	generate
		for (gj = 0; gj < SA_C; gj = gj + 1) begin : g_col
			wire [15:0] hdr_cmax_j = hdr_cmax_flat[16*gj +: 16];
			wire [7:0]  hdr_z_j    = hdr_z_flat[8*gj +: 8];

			always @(posedge clk_a) begin
				if (!flush && s1_v && (s1_src == SRC_DRAM) && s1_first) begin
					r_cmax[gj] <= hdr_cmax_j;
					if (s1_fmt <= 3'd1)
						r_z[gj] <= hdr_z_j;
				end
			end

			always @(posedge clk_a or negedge rst_n) begin
				if (!rst_n) begin
					r_kbase[gj] <= 5'd1;
				end else if (flush) begin
					r_kbase[gj] <= 5'd1;
				end else if (s1_v && s1_e_pop && (!s1_e_dst)) begin
					r_kbase[gj] <= exp_x[gj];
				end
			end

			wire [15:0] eff_cmax = ((s1_src == SRC_DRAM) && s1_first) ? hdr_cmax_j : r_cmax[gj];
			wire [7:0]  eff_z    = ((s1_src == SRC_DRAM) && s1_first && (s1_fmt <= 3'd1)) ? hdr_z_j : r_z[gj];

			wire [7:0]  w_raw_b0 = (s1_fmt <= 3'd1) ? w_nb1[8*gj +: 8] :
				(s1_fmt <= 3'd3) ? w_nb2[16*gj +: 8] : w_nb4[32*gj +: 8];
			wire [7:0]  w_raw_b1 = (s1_fmt <= 3'd3) ? w_nb2[16*gj + 8 +: 8] : w_nb4[32*gj + 8 +: 8];
			wire [31:0] w_raw = {w_nb4[32*gj + 16 +: 16], w_raw_b1, w_raw_b0};

			wire        wf_sign;
			wire [11:0] wf_sig;
			wire [5:0]  wf_sh;
			ttb_wfmt u_wfmt (
				.fmt  (s1_fmt),
				.raw  (w_raw),
				.cmax (eff_cmax),
				.z    (eff_z),
				.sign (wf_sign),
				.sig  (wf_sig),
				.sh   (wf_sh),
				.flag (w_flag[gj])
			);
			assign w_col[19*gj +: 19] = {wf_sign, wf_sig, wf_sh};

			/* WORD / TKEY FP16 split */
			wire [15:0] h_in = (s1_src == SRC_WORD) ? s1_word_d[16*gj +: 16] : xpose_q[16*gj +: 16];
			wire        hs_sign;
			wire [10:0] hs_sig;
			wire [4:0]  hs_exp;
			ttb_hsplit u_hsplit (
				.h    (h_in),
				.sign (hs_sign),
				.sig  (hs_sig),
				.exp  (hs_exp)
			);

			wire [4:0] h_base = (s1_src == SRC_WORD) ? r_kbase[gj] : r_vmax;
			wire [5:0] h_diff;
			wire       h_diff_bo;
			am_sub #(
				.W(6)
			) u_h_sh (
				.a  ({1'b0, h_base}),
				.b  ({1'b0, hs_exp}),
				.bi (1'b0),
				.d  (h_diff),
				.bo (h_diff_bo)
			);
			wire [5:0] h_sh = h_diff_bo ? 6'd0 : h_diff;
			assign h_col[19*gj +: 19] = {hs_sign, 1'b0, hs_sig, h_sh};

			/* LOAD frame */
			assign load_col[19*gj +: 19] = {3'd0, if_sel[16*gj +: 16]};

			/* CONST frame */
			if (gj == 0) begin : g_c0
				assign const_col[19*gj +: 19] = wf_sel[18:0];
			end else if (gj == 1) begin : g_c1
				assign const_col[19*gj +: 19] = {6'd0, wf_sel[31:19]};
			end else if (gj == 2) begin : g_c2
				assign const_col[19*gj +: 19] = {9'd0, s1_ca};
			end else begin : g_cn
				assign const_col[19*gj +: 19] = 19'd0;
			end

			/* CEXP frame */
			wire [18:0] cexp_a = (s1_fmt <= 3'd5) ? {{3{r_cmax[gj][15]}}, r_cmax[gj]} :
				(s1_fmt == 3'd6) ? {14'd0, r_kbase[gj]} : {14'd0, r_vmax};
			wire [18:0] cexp_b = (s1_fmt == 3'd2) ? 19'd10 :
				(s1_fmt == 3'd3) ? 19'd7 :
				(s1_fmt <= 3'd5) ? 19'd11 : 19'd25;
			wire [18:0] cexp_d;
			wire        cexp_bo;
			am_sub #(
				.W(19)
			) u_cexp (
				.a  (cexp_a),
				.b  (cexp_b),
				.bi (1'b0),
				.d  (cexp_d),
				.bo (cexp_bo)
			);
			assign cexp_col[19*gj +: 19] = (s1_fmt <= 3'd1) ? 19'd0 : cexp_d;

			wire unused_gj = &{1'b0, cexp_bo};
		end
	endgenerate

	reg [SA_C*19-1:0] s1_col_next;
	always @(*) begin
		case (s1_src)
			SRC_DRAM,
			SRC_REPLAY: s1_col_next = w_col;
			SRC_WORD,
			SRC_TKEY:   s1_col_next = h_col;
			SRC_CONST:  s1_col_next = const_col;
			SRC_LOAD:   s1_col_next = load_col;
			SRC_CEXP:   s1_col_next = cexp_col;
			default:    s1_col_next = {COL_W{1'b0}};
		endcase
	end

	wire s1_wnan_next = ((s1_src == SRC_DRAM) || (s1_src == SRC_REPLAY)) ? (|w_flag) : 1'b0;

	/* =========================================================================
	 * clk_a domain: output register and LD_DLY pipeline
	 * ========================================================================= */
	reg               r_col_v_0;
	reg [SA_C*19-1:0] r_col_0;
	reg               r_wnan_0;

	always @(posedge clk_a or negedge rst_n) begin
		if (!rst_n)
			r_col_v_0 <= 1'b0;
		else if (flush)
			r_col_v_0 <= 1'b0;
		else
			r_col_v_0 <= s1_v;
	end

	always @(posedge clk_a) begin
		if (!flush && s1_v) begin
			r_col_0  <= s1_col_next;
			r_wnan_0 <= s1_wnan_next;
		end
	end

	generate
		if (LD_DLY == 1) begin : g_dly1
			assign col_v = r_col_v_0;
			assign col   = r_col_0;
			assign wnan  = r_wnan_0;
		end else begin : g_dlyn
			reg               d_v [0:LD_DLY-2];
			reg [SA_C*19-1:0] d_c [0:LD_DLY-2];
			reg               d_w [0:LD_DLY-2];
			integer di;
			always @(posedge clk_a or negedge rst_n) begin
				if (!rst_n) begin
					for (di = 0; di < LD_DLY - 1; di = di + 1)
						d_v[di] <= 1'b0;
				end else if (flush) begin
					for (di = 0; di < LD_DLY - 1; di = di + 1)
						d_v[di] <= 1'b0;
				end else begin
					d_v[0] <= r_col_v_0;
					for (di = 1; di < LD_DLY - 1; di = di + 1)
						d_v[di] <= d_v[di - 1];
				end
			end
			always @(posedge clk_a) begin
				if (!flush) begin
					d_c[0] <= r_col_0;
					d_w[0] <= r_wnan_0;
					for (di = 1; di < LD_DLY - 1; di = di + 1) begin
						d_c[di] <= d_c[di - 1];
						d_w[di] <= d_w[di - 1];
					end
				end
			end
			assign col_v = d_v[LD_DLY - 2];
			assign col   = d_c[LD_DLY - 2];
			assign wnan  = d_w[LD_DLY - 2];
		end
	endgenerate

	wire unused_ok = &{
		1'b0, ld_io, xpose_tv,
		of_free_bo, ring_p2_co, ring_p3_co,
		dram_end_co, rep_end_co,
		wf_push_co, wf_cnt_sub_bo, wf_wr_inc_co, wf_off_sum_co, wf_rd_sum_co, wf_rd_wrap_bo,
		wf_off_sum[WF_OFF_SUM_W-1], wf_rd_wrap[WF_PADD_W-1:WF_PTR_W],
		if_push_co, if_cnt_sub_bo, if_wr_inc_co, if_off_sum_co, if_rd_sum_co, if_rd_wrap_bo,
		if_off_sum[IF_OFF_SUM_W-1:OFF_W+2], if_rd_wrap[IF_PADD_W-1:IF_PTR_W],
		of_ccnt_ap_bo, of_ccnt_inc_co, of_wr_inc_co, of_rd_sum_co, of_rd_wrap_bo,
		of_rd_wrap[OF_PADD_W-1:OF_PTR_W], of_cnt_ext[16],
		ring_next_co, a_dram_next_co, a_rep_next_co,
		s1_wf_off[1:0], s1_if_off[1:0], s1_exp_d
	};
endmodule

`default_nettype wire
