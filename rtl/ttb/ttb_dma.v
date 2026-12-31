/*
 * Lumiere GPU
 * Copyright (C) 2026 Awe Morris
 *
 * SPDX-License-Identifier: Zlib
 */

/*
 * ttb_dma: 4-stream DMA engine (PLAN, WGT, IN, OUT) and job-control port over AMB.
 *
 * WGT pop-to-m_valid latency: 0 cycles (m_valid asserts in the cycle immediately
 * following the clock edge on which wf_cnt updates).
 * Priority order: job, PLAN, OUT, IN, WGT.
 * Same-tag responses arrive in request order; cross-tag order is unconstrained.
 */

`timescale 1ns / 1ps
`default_nettype none

module ttb_dma #(
	parameter TTB_AW = 36,
	parameter TTB_LINE = 64,
	parameter TTB_PAGE_W = 1024,
	parameter SA_FIFO_BYTES = 1024,
	parameter SA_IFIFO_BYTES = 512
) (
	input wire clk,
	input wire rst_n,

	/* AMB memory master port */
	output wire m_valid,
	input wire m_ready,
	output wire m_write,
	output wire [TTB_AW-7:0] m_line,
	output wire [511:0] m_wdata,
	output wire [63:0] m_be,
	output wire [2:0] m_tag,
	input wire r_valid,
	input wire r_write,
	input wire [2:0] r_tag,
	input wire [511:0] r_data,
	input wire r_error,

	/* Loader FIFO ports */
	output wire wf_push,
	output wire [511:0] wf_line,
	output wire wf_done,
	input wire [15:0] wf_cnt,

	output wire if_push,
	output wire [511:0] if_line,
	output wire if_done,
	input wire [15:0] if_cnt,

	output wire of_pop,
	input wire [511:0] of_line,
	input wire [15:0] of_cnt,

	/* Scratchpad write port and page handshake */
	output wire sp_we,
	output wire [$clog2(TTB_PAGE_W / 8):0] sp_waddr,
	output wire [511:0] sp_wdata,
	output wire [1:0] pg_full,
	output wire pg_none,
	input wire [1:0] pg_free,

	/* Job control memory port (1 request at a time) */
	input wire j_valid,
	output wire j_ready,
	input wire j_write,
	input wire [TTB_AW-7:0] j_line,
	input wire [511:0] j_wdata,
	output wire j_done,
	output wire [511:0] j_data,
	output wire j_error,

	/* Stream configuration and control */
	input wire go,
	input wire [TTB_AW-7:0] plan_line,
	input wire [25:0] plan_nline,
	input wire [TTB_AW-7:0] wgt_line,
	input wire [25:0] wgt_nline,
	input wire [TTB_AW-7:0] in_line,
	input wire [25:0] in_nline,
	input wire [TTB_AW-7:0] out_line,
	input wire [25:0] out_nline,

	input wire end_read,
	input wire end_out,
	output wire idle,
	output wire err,
	output wire err_range
);
	localparam integer LINE_AW = TTB_AW - 6;
	localparam integer PAGE_LINES = TTB_PAGE_W / 8;
	localparam integer SP_LINE_W = $clog2(PAGE_LINES);
	localparam integer PAGE_LAST_INT = PAGE_LINES - 1;
	localparam [SP_LINE_W-1:0] PAGE_LAST = PAGE_LAST_INT[SP_LINE_W-1:0];

	localparam integer WF_SUM_W = 17;
	localparam integer IF_SUM_W = 17;

	localparam integer PLAN_FLY_W = $clog2(2 * PAGE_LINES + 1);
	localparam integer WGT_FLY_W = $clog2(SA_FIFO_BYTES / 64 + 1);
	localparam integer IN_FLY_W = $clog2(SA_IFIFO_BYTES / 64 + 1);
	localparam integer OUT_FLY_W = 16;

	localparam integer WGT_LIM_INT = SA_FIFO_BYTES - 64;
	localparam [WF_SUM_W-1:0] WGT_LIM = WGT_LIM_INT[WF_SUM_W-1:0];
	localparam integer IN_LIM_INT = SA_IFIFO_BYTES - 64;
	localparam [IF_SUM_W-1:0] IN_LIM = IN_LIM_INT[IF_SUM_W-1:0];

	localparam [2:0] TAG_PLAN = 3'd0;
	localparam [2:0] TAG_WGT  = 3'd1;
	localparam [2:0] TAG_IN   = 3'd2;
	localparam [2:0] TAG_OUT  = 3'd3;
	localparam [2:0] TAG_JOB  = 3'd4;

	localparam integer WF_FLY_PAD = WF_SUM_W - WGT_FLY_W - 6;
	localparam integer IF_FLY_PAD = IF_SUM_W - IN_FLY_W - 6;
	localparam [0:0] BAD_AW = (TTB_AW < 7) || (TTB_AW > 64) || (TTB_LINE != 64);
	localparam [0:0] BAD_PAGE = (TTB_PAGE_W < 16) || (TTB_PAGE_W > 65535) || ((TTB_PAGE_W % 8) != 0);
	localparam [0:0] BAD_WGT = (SA_FIFO_BYTES < 64) || (SA_FIFO_BYTES > 65535) || ((SA_FIFO_BYTES % 64) != 0);
	localparam [0:0] BAD_IN = (SA_IFIFO_BYTES < 64) || (SA_IFIFO_BYTES > 65535) || ((SA_IFIFO_BYTES % 64) != 0);
	localparam [0:0] BAD_PARAM = BAD_AW || BAD_PAGE || BAD_WGT || BAD_IN;

	generate
		if (BAD_PARAM) begin : g_bad_param
			ttb_invalid_dma_param u_invalid_dma_param();
		end
	endgenerate

	/* Stream address and remaining line counters */
	reg [LINE_AW-1:0] r_plan_addr;
	reg [25:0] r_plan_rem;
	reg [25:0] r_plan_rec_rem;
	reg [PLAN_FLY_W-1:0] r_plan_fly;

	reg [LINE_AW-1:0] r_wgt_addr;
	reg [25:0] r_wgt_rem;
	reg [25:0] r_wgt_rec_rem;
	reg [WGT_FLY_W-1:0] r_wgt_fly;

	reg [LINE_AW-1:0] r_in_addr;
	reg [25:0] r_in_rem;
	reg [25:0] r_in_rec_rem;
	reg [IN_FLY_W-1:0] r_in_fly;

	reg [LINE_AW-1:0] r_out_addr;
	reg [25:0] r_out_rem;
	reg [OUT_FLY_W-1:0] r_out_fly;

	/* PLAN page tracking */
	reg r_pg_iss_plane;
	reg [SP_LINE_W-1:0] r_pg_iss_cnt;
	reg r_pg_fill_plane;
	reg [SP_LINE_W-1:0] r_pg_fill_cnt;
	reg [1:0] r_pg_alloc;
	reg [1:0] r_pg_full;
	reg r_pg_none;

	/* Shared read-response line register (PLAN / WGT / IN are mutually exclusive) */
	reg [511:0] r_rsp_line;

	/* Scratchpad write output registers */
	reg r_sp_we;
	reg r_sp_plane;
	reg [SP_LINE_W-1:0] r_sp_line;
	reg r_sp_last;

	/* WGT / IN push output registers */
	reg r_wf_push;
	reg r_wf_drop;
	reg r_wf_done;

	reg r_if_push;
	reg r_if_drop;
	reg r_if_done;

	/* OUT prefetch buffer and pop register */
	reg r_out_buf_v;
	reg [511:0] r_out_buf_d;
	reg r_of_pop;

	/* Job port registers */
	reg r_j_pend;
	reg r_j_fly;
	reg r_j_write;
	reg [LINE_AW-1:0] r_j_line;
	reg [511:0] r_j_wdata;
	reg r_j_done;
	reg [511:0] r_j_data;
	reg r_j_error;

	/* AMB hold register (freezes request control while m_valid && !m_ready) */
	reg r_hold;
	reg r_h_write;
	reg [LINE_AW-1:0] r_h_line;
	reg [63:0] r_h_be;
	reg [2:0] r_h_tag;

	/* Error flags */
	reg r_err;
	reg r_err_range;

	/* WGT free-space check: wf_cnt + 64 * wf_fly <= SA_FIFO_BYTES - 64 */
	wire [WF_SUM_W-1:0] wf_cnt_ext = {1'b0, wf_cnt};
	wire [WF_SUM_W-1:0] wf_fly_bytes = {{WF_FLY_PAD{1'b0}}, r_wgt_fly, 6'b0};
	wire [WF_SUM_W-1:0] wf_used;
	wire wf_used_co;
	am_add #(
		.W(WF_SUM_W)
	) u_wf_used (
		.a  (wf_cnt_ext),
		.b  (wf_fly_bytes),
		.ci (1'b0),
		.s  (wf_used),
		.co (wf_used_co)
	);
	wire wgt_space_ok = !wf_used_co && (wf_used <= WGT_LIM);

	/* IN free-space check: if_cnt + 64 * if_fly <= SA_IFIFO_BYTES - 64 */
	wire [IF_SUM_W-1:0] if_cnt_ext = {1'b0, if_cnt};
	wire [IF_SUM_W-1:0] if_fly_bytes = {{IF_FLY_PAD{1'b0}}, r_in_fly, 6'b0};
	wire [IF_SUM_W-1:0] if_used;
	wire if_used_co;
	am_add #(
		.W(IF_SUM_W)
	) u_if_used (
		.a  (if_cnt_ext),
		.b  (if_fly_bytes),
		.ci (1'b0),
		.s  (if_used),
		.co (if_used_co)
	);
	wire in_space_ok = !if_used_co && (if_used <= IN_LIM);

	/* Stream request eligibility */
	wire req_job  = r_j_pend;
	wire req_plan = !go && !end_read && !r_err && (r_plan_rem != 26'd0) &&
	                ((r_pg_iss_cnt != {SP_LINE_W{1'b0}}) || !r_pg_alloc[r_pg_iss_plane]);
	wire req_out  = !go && r_out_buf_v && !r_err && (r_out_fly != {OUT_FLY_W{1'b1}});
	wire req_in   = !go && !end_read && !r_err && (r_in_rem != 26'd0) && in_space_ok;
	wire req_wgt  = !go && !end_read && !r_err && (r_wgt_rem != 26'd0) && wgt_space_ok;

	/* Combinational priority arbiter: job > PLAN > OUT > IN > WGT */
	wire comb_valid = req_job || req_plan || req_out || req_in || req_wgt;
	wire comb_write = req_job  ? r_j_write :
	                  req_plan ? 1'b0 :
	                  req_out  ? 1'b1 : 1'b0;
	wire [LINE_AW-1:0] comb_line = req_job  ? r_j_line :
	                               req_plan ? r_plan_addr :
	                               req_out  ? r_out_addr :
	                               req_in   ? r_in_addr : r_wgt_addr;
	wire [63:0] comb_be = comb_write ? 64'hFFFF_FFFF_FFFF_FFFF : 64'h0;
	wire [2:0] comb_tag = req_job  ? TAG_JOB :
	                      req_plan ? TAG_PLAN :
	                      req_out  ? TAG_OUT :
	                      req_in   ? TAG_IN : TAG_WGT;

	/* AMB output mux (hold register overrides arbiter while waiting for m_ready) */
	assign m_valid = r_hold ? 1'b1      : comb_valid;
	assign m_write = r_hold ? r_h_write : comb_write;
	assign m_line  = r_hold ? r_h_line  : comb_line;
	assign m_wdata = (r_hold ? (r_h_tag == TAG_JOB) : req_job) ? r_j_wdata : r_out_buf_d;
	assign m_be    = r_hold ? r_h_be    : comb_be;
	assign m_tag   = r_hold ? r_h_tag   : comb_tag;

	/* Request acceptance events */
	wire m_acc = m_valid && m_ready;
	wire acc_job  = m_acc && (m_tag == TAG_JOB);
	wire acc_plan = m_acc && !m_write && (m_tag == TAG_PLAN);
	wire acc_out  = m_acc && m_write && (m_tag == TAG_OUT);
	wire acc_in   = m_acc && !m_write && (m_tag == TAG_IN);
	wire acc_wgt  = m_acc && !m_write && (m_tag == TAG_WGT);

	/* Response events */
	wire rsp_job  = r_valid && (r_tag == TAG_JOB);
	wire rsp_plan = r_valid && !r_write && (r_tag == TAG_PLAN);
	wire rsp_out  = r_valid && r_write && (r_tag == TAG_OUT);
	wire rsp_in   = r_valid && !r_write && (r_tag == TAG_IN);
	wire rsp_wgt  = r_valid && !r_write && (r_tag == TAG_WGT);

	wire dec_wgt = r_wf_push || r_wf_drop;
	wire dec_in  = r_if_push || r_if_drop;

	/* OUT FIFO pop condition */
	wire out_want = !go && !r_err && ((of_cnt >= 16'd64) || (end_out && (of_cnt != 16'd0)));
	wire out_try_pop = !r_out_buf_v && !r_of_pop && out_want;
	wire out_range_err = out_try_pop && (r_out_rem == 26'd0);
	wire out_do_pop = out_try_pop && (r_out_rem != 26'd0);

	/* Arithmetic instances for address, remaining, and in-flight counters */
	wire [LINE_AW-1:0] plan_addr_inc;
	wire plan_addr_co;
	am_add #(.W(LINE_AW)) u_plan_addr_inc (
		.a(r_plan_addr), .b({LINE_AW{1'b0}}), .ci(1'b1), .s(plan_addr_inc), .co(plan_addr_co)
	);

	wire [25:0] plan_rem_dec;
	wire plan_rem_bo;
	am_sub #(.W(26)) u_plan_rem_dec (
		.a(r_plan_rem), .b(26'd1), .bi(1'b0), .d(plan_rem_dec), .bo(plan_rem_bo)
	);

	wire [25:0] plan_rec_dec;
	wire plan_rec_bo;
	am_sub #(.W(26)) u_plan_rec_dec (
		.a(r_plan_rec_rem), .b(26'd1), .bi(1'b0), .d(plan_rec_dec), .bo(plan_rec_bo)
	);

	wire [PLAN_FLY_W-1:0] plan_fly_next;
	wire plan_fly_co;
	am_addsub #(.W(PLAN_FLY_W)) u_plan_fly_upd (
		.a(r_plan_fly), .b({{(PLAN_FLY_W-1){1'b0}}, 1'b1}), .sub(rsp_plan), .s(plan_fly_next), .co(plan_fly_co)
	);

	wire [SP_LINE_W-1:0] pg_iss_inc;
	wire pg_iss_co;
	am_add #(.W(SP_LINE_W)) u_pg_iss_inc (
		.a(r_pg_iss_cnt), .b({SP_LINE_W{1'b0}}), .ci(1'b1), .s(pg_iss_inc), .co(pg_iss_co)
	);

	wire [SP_LINE_W-1:0] pg_fill_inc;
	wire pg_fill_co;
	am_add #(.W(SP_LINE_W)) u_pg_fill_inc (
		.a(r_pg_fill_cnt), .b({SP_LINE_W{1'b0}}), .ci(1'b1), .s(pg_fill_inc), .co(pg_fill_co)
	);

	wire [LINE_AW-1:0] wgt_addr_inc;
	wire wgt_addr_co;
	am_add #(.W(LINE_AW)) u_wgt_addr_inc (
		.a(r_wgt_addr), .b({LINE_AW{1'b0}}), .ci(1'b1), .s(wgt_addr_inc), .co(wgt_addr_co)
	);

	wire [25:0] wgt_rem_dec;
	wire wgt_rem_bo;
	am_sub #(.W(26)) u_wgt_rem_dec (
		.a(r_wgt_rem), .b(26'd1), .bi(1'b0), .d(wgt_rem_dec), .bo(wgt_rem_bo)
	);

	wire [25:0] wgt_rec_dec;
	wire wgt_rec_bo;
	am_sub #(.W(26)) u_wgt_rec_dec (
		.a(r_wgt_rec_rem), .b(26'd1), .bi(1'b0), .d(wgt_rec_dec), .bo(wgt_rec_bo)
	);

	wire [WGT_FLY_W-1:0] wgt_fly_next;
	wire wgt_fly_co;
	am_addsub #(.W(WGT_FLY_W)) u_wgt_fly_upd (
		.a(r_wgt_fly), .b({{(WGT_FLY_W-1){1'b0}}, 1'b1}), .sub(dec_wgt), .s(wgt_fly_next), .co(wgt_fly_co)
	);

	wire [LINE_AW-1:0] in_addr_inc;
	wire in_addr_co;
	am_add #(.W(LINE_AW)) u_in_addr_inc (
		.a(r_in_addr), .b({LINE_AW{1'b0}}), .ci(1'b1), .s(in_addr_inc), .co(in_addr_co)
	);

	wire [25:0] in_rem_dec;
	wire in_rem_bo;
	am_sub #(.W(26)) u_in_rem_dec (
		.a(r_in_rem), .b(26'd1), .bi(1'b0), .d(in_rem_dec), .bo(in_rem_bo)
	);

	wire [25:0] in_rec_dec;
	wire in_rec_bo;
	am_sub #(.W(26)) u_in_rec_dec (
		.a(r_in_rec_rem), .b(26'd1), .bi(1'b0), .d(in_rec_dec), .bo(in_rec_bo)
	);

	wire [IN_FLY_W-1:0] in_fly_next;
	wire in_fly_co;
	am_addsub #(.W(IN_FLY_W)) u_in_fly_upd (
		.a(r_in_fly), .b({{(IN_FLY_W-1){1'b0}}, 1'b1}), .sub(dec_in), .s(in_fly_next), .co(in_fly_co)
	);

	wire [LINE_AW-1:0] out_addr_inc;
	wire out_addr_co;
	am_add #(.W(LINE_AW)) u_out_addr_inc (
		.a(r_out_addr), .b({LINE_AW{1'b0}}), .ci(1'b1), .s(out_addr_inc), .co(out_addr_co)
	);

	wire [25:0] out_rem_dec;
	wire out_rem_bo;
	am_sub #(.W(26)) u_out_rem_dec (
		.a(r_out_rem), .b(26'd1), .bi(1'b0), .d(out_rem_dec), .bo(out_rem_bo)
	);

	wire [OUT_FLY_W-1:0] out_fly_next;
	wire out_fly_co;
	am_addsub #(.W(OUT_FLY_W)) u_out_fly_upd (
		.a(r_out_fly), .b({{(OUT_FLY_W-1){1'b0}}, 1'b1}), .sub(rsp_out), .s(out_fly_next), .co(out_fly_co)
	);

	/* Sequential state updates */
	always @(posedge clk or negedge rst_n) begin
		if (!rst_n) begin
			r_plan_addr     <= {LINE_AW{1'b0}};
			r_plan_rem      <= 26'd0;
			r_plan_rec_rem  <= 26'd0;
			r_plan_fly      <= {PLAN_FLY_W{1'b0}};
			r_wgt_addr      <= {LINE_AW{1'b0}};
			r_wgt_rem       <= 26'd0;
			r_wgt_rec_rem   <= 26'd0;
			r_wgt_fly       <= {WGT_FLY_W{1'b0}};
			r_in_addr       <= {LINE_AW{1'b0}};
			r_in_rem        <= 26'd0;
			r_in_rec_rem    <= 26'd0;
			r_in_fly        <= {IN_FLY_W{1'b0}};
			r_out_addr      <= {LINE_AW{1'b0}};
			r_out_rem       <= 26'd0;
			r_out_fly       <= {OUT_FLY_W{1'b0}};
			r_pg_iss_plane  <= 1'b0;
			r_pg_iss_cnt    <= {SP_LINE_W{1'b0}};
			r_pg_fill_plane <= 1'b0;
			r_pg_fill_cnt   <= {SP_LINE_W{1'b0}};
			r_pg_alloc      <= 2'b00;
			r_pg_full       <= 2'b00;
			r_pg_none       <= 1'b0;
			r_sp_we         <= 1'b0;
			r_sp_plane      <= 1'b0;
			r_sp_line       <= {SP_LINE_W{1'b0}};
			r_sp_last       <= 1'b0;
			r_wf_push       <= 1'b0;
			r_wf_drop       <= 1'b0;
			r_wf_done       <= 1'b0;
			r_if_push       <= 1'b0;
			r_if_drop       <= 1'b0;
			r_if_done       <= 1'b0;
			r_out_buf_v     <= 1'b0;
			r_of_pop        <= 1'b0;
			r_j_pend        <= 1'b0;
			r_j_fly         <= 1'b0;
			r_j_write       <= 1'b0;
			r_j_line        <= {LINE_AW{1'b0}};
			r_j_done        <= 1'b0;
			r_j_error       <= 1'b0;
			r_hold          <= 1'b0;
			r_h_write       <= 1'b0;
			r_h_line        <= {LINE_AW{1'b0}};
			r_h_be          <= 64'h0;
			r_h_tag         <= 3'd0;
			r_err           <= 1'b0;
			r_err_range     <= 1'b0;
		end else begin
			/* AMB hold register */
			if (!r_hold) begin
				if (comb_valid && !m_ready) begin
					r_hold    <= 1'b1;
					r_h_write <= comb_write;
					r_h_line  <= comb_line;
					r_h_be    <= comb_be;
					r_h_tag   <= comb_tag;
				end
			end else if (m_ready) begin
				r_hold <= 1'b0;
			end

			/* Job control port */
			r_j_done <= 1'b0;
			if (j_valid && j_ready) begin
				r_j_pend  <= 1'b1;
				r_j_write <= j_write;
				r_j_line  <= j_line;
			end
			if (acc_job) begin
				r_j_pend <= 1'b0;
				r_j_fly  <= 1'b1;
			end
			if (rsp_job) begin
				r_j_fly   <= 1'b0;
				r_j_done  <= 1'b1;
				r_j_error <= r_error;
			end

			/* Default 1-cycle response pulses */
			r_sp_we   <= 1'b0;
			r_sp_last <= 1'b0;
			r_wf_push <= 1'b0;
			r_wf_drop <= 1'b0;
			r_if_push <= 1'b0;
			r_if_drop <= 1'b0;
			r_of_pop  <= 1'b0;

			/* Error flags */
			if (r_valid && r_error)
				r_err <= 1'b1;
			if (out_range_err) begin
				r_err       <= 1'b1;
				r_err_range <= 1'b1;
			end

			/* In-flight counters */
			if (acc_plan ^ rsp_plan)
				r_plan_fly <= plan_fly_next;
			if (acc_wgt ^ dec_wgt)
				r_wgt_fly <= wgt_fly_next;
			if (acc_in ^ dec_in)
				r_in_fly <= in_fly_next;
			if (acc_out ^ rsp_out)
				r_out_fly <= out_fly_next;

			if (go) begin
				r_plan_addr     <= plan_line;
				r_plan_rem      <= plan_nline;
				r_plan_rec_rem  <= plan_nline;
				r_wgt_addr      <= wgt_line;
				r_wgt_rem       <= wgt_nline;
				r_wgt_rec_rem   <= wgt_nline;
				r_in_addr       <= in_line;
				r_in_rem        <= in_nline;
				r_in_rec_rem    <= in_nline;
				r_out_addr      <= out_line;
				r_out_rem       <= out_nline;
				r_pg_iss_plane  <= 1'b0;
				r_pg_iss_cnt    <= {SP_LINE_W{1'b0}};
				r_pg_fill_plane <= 1'b0;
				r_pg_fill_cnt   <= {SP_LINE_W{1'b0}};
				r_pg_alloc      <= 2'b00;
				r_pg_full       <= 2'b00;
				r_pg_none       <= (plan_nline == 26'd0);
				r_wf_done       <= (wgt_nline == 26'd0);
				r_if_done       <= (in_nline == 26'd0);
				r_out_buf_v     <= 1'b0;
				r_err           <= 1'b0;
				r_err_range     <= 1'b0;
			end else begin
				/* Page free from sequencer */
				if (pg_free[0]) begin
					r_pg_full[0]  <= 1'b0;
					r_pg_alloc[0] <= 1'b0;
				end
				if (pg_free[1]) begin
					r_pg_full[1]  <= 1'b0;
					r_pg_alloc[1] <= 1'b0;
				end

				/* PLAN issue */
				if (acc_plan) begin
					r_plan_addr <= plan_addr_inc;
					r_plan_rem  <= plan_rem_dec;
					if (r_pg_iss_cnt == {SP_LINE_W{1'b0}})
						r_pg_alloc[r_pg_iss_plane] <= 1'b1;
					if (r_pg_iss_cnt == PAGE_LAST) begin
						r_pg_iss_cnt   <= {SP_LINE_W{1'b0}};
						r_pg_iss_plane <= ~r_pg_iss_plane;
					end else begin
						r_pg_iss_cnt <= pg_iss_inc;
					end
				end

				/* PLAN response -> scratchpad write */
				if (rsp_plan && !r_error) begin
					r_sp_we    <= 1'b1;
					r_sp_plane <= r_pg_fill_plane;
					r_sp_line  <= r_pg_fill_cnt;
					r_sp_last  <= (r_pg_fill_cnt == PAGE_LAST);
					if (r_pg_fill_cnt == PAGE_LAST) begin
						r_pg_fill_cnt   <= {SP_LINE_W{1'b0}};
						r_pg_fill_plane <= ~r_pg_fill_plane;
					end else begin
						r_pg_fill_cnt <= pg_fill_inc;
					end
				end

				/* Scratchpad write completion -> pg_full / pg_none on next cycle */
				if (r_sp_we) begin
					r_plan_rec_rem <= plan_rec_dec;
					if (r_sp_last) begin
						r_pg_full[r_sp_plane] <= 1'b1;
						if (r_plan_rec_rem == 26'd1)
							r_pg_none <= 1'b1;
					end
				end

				/* WGT issue and response */
				if (acc_wgt) begin
					r_wgt_addr <= wgt_addr_inc;
					r_wgt_rem  <= wgt_rem_dec;
				end
				if (rsp_wgt) begin
					if (!r_error)
						r_wf_push <= 1'b1;
					else
						r_wf_drop <= 1'b1;
				end
				if (r_wf_push) begin
					r_wgt_rec_rem <= wgt_rec_dec;
					if (r_wgt_rec_rem == 26'd1)
						r_wf_done <= 1'b1;
				end

				/* IN issue and response */
				if (acc_in) begin
					r_in_addr <= in_addr_inc;
					r_in_rem  <= in_rem_dec;
				end
				if (rsp_in) begin
					if (!r_error)
						r_if_push <= 1'b1;
					else
						r_if_drop <= 1'b1;
				end
				if (r_if_push) begin
					r_in_rec_rem <= in_rec_dec;
					if (r_in_rec_rem == 26'd1)
						r_if_done <= 1'b1;
				end

				/* OUT prefetch and issue */
				if (out_do_pop) begin
					r_out_buf_v <= 1'b1;
					r_of_pop    <= 1'b1;
				end
				if (acc_out) begin
					r_out_buf_v <= 1'b0;
					r_out_addr  <= out_addr_inc;
					r_out_rem   <= out_rem_dec;
				end
			end
		end
	end

	/* Data registers without reset */
	always @(posedge clk) begin
		if (j_valid && j_ready)
			r_j_wdata <= j_wdata;
		if (rsp_job)
			r_j_data <= r_data;
		if ((rsp_plan || rsp_wgt || rsp_in) && !r_error)
			r_rsp_line <= r_data;
		if (out_do_pop)
			r_out_buf_d <= of_line;
	end

	/* Outputs */
	assign wf_push   = r_wf_push;
	assign wf_line   = r_rsp_line;
	assign wf_done   = r_wf_done;

	assign if_push   = r_if_push;
	assign if_line   = r_rsp_line;
	assign if_done   = r_if_done;

	assign of_pop    = r_of_pop;

	assign sp_we     = r_sp_we;
	assign sp_waddr  = {r_sp_plane, r_sp_line};
	assign sp_wdata  = r_rsp_line;
	assign pg_full   = r_pg_full;
	assign pg_none   = r_pg_none;

	assign j_ready   = !r_j_pend && !r_j_fly;
	assign j_done    = r_j_done;
	assign j_data    = r_j_data;
	assign j_error   = r_j_error;

	wire no_fly = (r_plan_fly == {PLAN_FLY_W{1'b0}}) &&
	              (r_wgt_fly == {WGT_FLY_W{1'b0}}) &&
	              (r_in_fly == {IN_FLY_W{1'b0}}) &&
	              (r_out_fly == {OUT_FLY_W{1'b0}}) &&
	              !r_j_fly && !r_j_pend && !r_hold &&
	              !r_out_buf_v && !r_of_pop &&
	              !r_sp_we && !r_wf_push && !r_wf_drop &&
	              !r_if_push && !r_if_drop;
	assign idle      = no_fly && !out_want;
	assign err       = r_err;
	assign err_range = r_err_range;

	wire unused_ok = &{1'b0,
		plan_addr_co, plan_rem_bo, plan_rec_bo, plan_fly_co, pg_iss_co, pg_fill_co,
		wgt_addr_co, wgt_rem_bo, wgt_rec_bo, wgt_fly_co,
		in_addr_co, in_rem_bo, in_rec_bo, in_fly_co,
		out_addr_co, out_rem_bo, out_fly_co
	};
endmodule

`default_nettype wire
