/*
 * Lumiere GPU
 * Copyright (C) 2026 Awe Morris
 *
 * SPDX-License-Identifier: Zlib
 */

`timescale 1ns / 1ps
`default_nettype none

module tb_ttb_dma;
	localparam integer TTB_AW         = 36;
	localparam integer LINE_AW        = TTB_AW - 6;
	localparam integer TTB_LINE       = 64;
	localparam integer TTB_PAGE_W     = 128; /* 16 lines per page */
	localparam integer PAGE_LINES     = TTB_PAGE_W / 8;
	localparam integer SP_LINE_W      = $clog2(PAGE_LINES);
	localparam integer SA_FIFO_BYTES  = 1024;
	localparam integer SA_IFIFO_BYTES = 512;
	localparam integer SA_OFIFO_BYTES = 512;

	localparam [2:0] TAG_PLAN = 3'd0;
	localparam [2:0] TAG_WGT  = 3'd1;
	localparam [2:0] TAG_IN   = 3'd2;
	localparam [2:0] TAG_OUT  = 3'd3;
	localparam [2:0] TAG_JOB  = 3'd4;

	localparam integer MEM_LINES = 2048;
	localparam integer MAX_Q     = 512;

	reg clk;
	reg rst_n;

	wire m_valid;
	reg  m_ready;
	wire m_write;
	wire [LINE_AW-1:0] m_line;
	wire [511:0] m_wdata;
	wire [63:0] m_be;
	wire [2:0] m_tag;

	reg  r_valid;
	reg  r_write;
	reg  [2:0] r_tag;
	reg  [511:0] r_data;
	reg  r_error;

	wire wf_push;
	wire [511:0] wf_line;
	wire wf_done;
	reg  [15:0] wf_cnt;

	wire if_push;
	wire [511:0] if_line;
	wire if_done;
	reg  [15:0] if_cnt;

	wire of_pop;
	reg  [511:0] of_line;
	reg  [15:0] of_cnt;

	wire sp_we;
	wire [SP_LINE_W:0] sp_waddr;
	wire [511:0] sp_wdata;
	wire [1:0] pg_full;
	wire pg_none;
	reg  [1:0] pg_free;

	reg  j_valid;
	wire j_ready;
	reg  j_write;
	reg  [LINE_AW-1:0] j_line;
	reg  [511:0] j_wdata;
	wire j_done;
	wire [511:0] j_data;
	wire j_error;

	reg  go;
	reg  [LINE_AW-1:0] plan_line;
	reg  [25:0] plan_nline;
	reg  [LINE_AW-1:0] wgt_line;
	reg  [25:0] wgt_nline;
	reg  [LINE_AW-1:0] in_line;
	reg  [25:0] in_nline;
	reg  [LINE_AW-1:0] out_line;
	reg  [25:0] out_nline;

	reg  end_read;
	reg  end_out;
	wire idle;
	wire err;
	wire err_range;

	ttb_dma #(
		.TTB_AW        (TTB_AW),
		.TTB_LINE      (TTB_LINE),
		.TTB_PAGE_W    (TTB_PAGE_W),
		.SA_FIFO_BYTES (SA_FIFO_BYTES),
		.SA_IFIFO_BYTES(SA_IFIFO_BYTES)
	) dut (
		.clk        (clk),
		.rst_n      (rst_n),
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
		.pg_free    (pg_free),
		.j_valid    (j_valid),
		.j_ready    (j_ready),
		.j_write    (j_write),
		.j_line     (j_line),
		.j_wdata    (j_wdata),
		.j_done     (j_done),
		.j_data     (j_data),
		.j_error    (j_error),
		.go         (go),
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
		.idle       (idle),
		.err        (err),
		.err_range  (err_range)
	);

	initial clk = 1'b0;
	always #5 clk = ~clk;

	/* Backing memory (64-byte lines) */
	reg [511:0] mem [0:MEM_LINES-1];

	/* Scratchpad 2-plane model */
	reg [511:0] sp_mem [0:1][0:PAGE_LINES-1];

	/* Byte FIFOs for WGT, IN, OUT */
	reg [7:0] wf_buf [0:SA_FIFO_BYTES-1];
	integer wf_rd, wf_wr;

	reg [7:0] if_buf [0:SA_IFIFO_BYTES-1];
	integer if_rd, if_wr;

	reg [7:0] of_buf [0:SA_OFIFO_BYTES-1];
	integer of_rd, of_wr;

	/* Per-tag in-order AMB response queues (5 tags: 0..4) */
	reg         rq_write [0:4][0:MAX_Q-1];
	reg [511:0] rq_data  [0:4][0:MAX_Q-1];
	reg         rq_err   [0:4][0:MAX_Q-1];
	integer     rq_due   [0:4][0:MAX_Q-1];
	integer     rq_head  [0:4];
	integer     rq_tail  [0:4];
	integer     rq_cnt   [0:4];

	/* PRNG (xorshift32) */
	reg [31:0] rng;
	function [31:0] next_rng;
		input [31:0] s;
		reg [31:0] x;
		begin
			x = s;
			x = x ^ (x << 13);
			x = x ^ (x >> 17);
			x = x ^ (x << 5);
			next_rng = x;
		end
	endfunction

	integer cyc;
	integer fail_cnt;

	/* AMB hold stability checker */
	reg prev_hold_check;
	reg prev_m_write;
	reg [LINE_AW-1:0] prev_m_line;
	reg [511:0] prev_m_wdata;
	reg [63:0] prev_m_be;
	reg [2:0] prev_m_tag;

	/* Error injection for memory model */
	reg inject_r_err;
	integer ready_pct;
	integer lat_min;
	integer lat_max;

	task clear_queues;
		integer t;
		begin
			for (t = 0; t < 5; t = t + 1) begin
				rq_head[t] = 0;
				rq_tail[t] = 0;
				rq_cnt[t]  = 0;
			end
			r_valid = 1'b0;
			r_write = 1'b0;
			r_tag   = 3'd0;
			r_data  = 512'd0;
			r_error = 1'b0;
		end
	endtask

	task clear_fifos;
		begin
			wf_rd  = 0;
			wf_wr  = 0;
			wf_cnt = 16'd0;
			if_rd  = 0;
			if_wr  = 0;
			if_cnt = 16'd0;
			of_rd  = 0;
			of_wr  = 0;
			of_cnt = 16'd0;
			of_line = 512'd0;
		end
	endtask

	task update_of_line;
		integer b, idx;
		begin
			of_line = 512'd0;
			for (b = 0; b < 64; b = b + 1) begin
				if (b < of_cnt) begin
					idx = (of_rd + b) % SA_OFIFO_BYTES;
					of_line[8*b +: 8] = of_buf[idx];
				end
			end
		end
	endtask

	task do_reset;
		begin
			rst_n = 1'b0;
			m_ready = 1'b1;
			go = 1'b0;
			plan_line = 0;
			plan_nline = 0;
			wgt_line = 0;
			wgt_nline = 0;
			in_line = 0;
			in_nline = 0;
			out_line = 0;
			out_nline = 0;
			end_read = 1'b0;
			end_out = 1'b0;
			pg_free = 2'b00;
			j_valid = 1'b0;
			j_write = 1'b0;
			j_line = 0;
			j_wdata = 512'd0;
			inject_r_err = 1'b0;
			prev_hold_check = 1'b0;
			clear_queues();
			clear_fifos();
			repeat (3) @(posedge clk);
			#1;
			rst_n = 1'b1;
			@(posedge clk);
			#1;
		end
	endtask

	/* Deterministic byte pattern for a given stream and byte index */
	function [7:0] pat_byte;
		input [7:0] tag;
		input integer idx;
		begin
			pat_byte = (tag ^ idx[7:0] ^ idx[15:8] ^ 8'hA5);
		end
	endfunction

	task fill_mem_stream;
		input integer base_line;
		input integer nlines;
		input [7:0] tag;
		integer l, b;
		begin
			for (l = 0; l < nlines; l = l + 1) begin
				for (b = 0; b < 64; b = b + 1) begin
					mem[base_line + l][8*b +: 8] = pat_byte(tag, l * 64 + b);
				end
			end
		end
	endtask

	/* Step 1 cycle: check assertions, service AMB/FIFOs/scratchpad at posedge */
	task step_cycle;
		input integer wgt_pop_bytes;
		input integer in_pop_bytes;
		input integer out_push_bytes;
		input [7:0] out_tag;
		inout integer out_push_idx;
		inout integer wgt_chk_idx;
		inout integer in_chk_idx;
		input [7:0] wgt_tag;
		input [7:0] in_tag;
		integer b, t, pick, lat, due_t, prev_due, pop_n;
		reg [7:0] got_b, exp_b;
		reg [LINE_AW-1:0] acc_line;
		reg acc_wr;
		reg [511:0] acc_wd;
		reg [63:0] acc_be;
		reg [2:0] acc_tg;
		reg acc_fire;
		reg do_wf_push, do_if_push, do_of_pop, do_sp_we;
		reg [1:0] cap_pg_free;
		reg [511:0] cap_wf_line, cap_if_line, cap_sp_wdata;
		reg [SP_LINE_W:0] cap_sp_waddr;
		begin
			/* Let combinational DUT outputs settle after any TB input updates */
			#1;
			/* Pre-edge protocol & invariant checks */
			if (prev_hold_check) begin
				if (!m_valid || (m_write !== prev_m_write) || (m_line !== prev_m_line) ||
				    (prev_m_write && (m_wdata !== prev_m_wdata)) || (m_be !== prev_m_be) || (m_tag !== prev_m_tag)) begin
					$display("FAIL cyc=%0d: AMB m_* changed while stalled", cyc);
					fail_cnt = fail_cnt + 1;
				end
				if (prev_m_write && (prev_m_tag == 3'd4) && (dut.r_j_wdata !== prev_m_wdata)) begin
					$display("FAIL cyc=%0d: r_j_wdata changed while held", cyc);
					fail_cnt = fail_cnt + 1;
				end
				if (prev_m_write && (prev_m_tag == 3'd3) && (dut.r_out_buf_d !== prev_m_wdata)) begin
					$display("FAIL cyc=%0d: r_out_buf_d changed while held", cyc);
					fail_cnt = fail_cnt + 1;
				end
			end
			if (m_valid && m_write && (m_be !== 64'hFFFF_FFFF_FFFF_FFFF)) begin
				$display("FAIL cyc=%0d: m_be != all-1s on write (%h)", cyc, m_be);
				fail_cnt = fail_cnt + 1;
			end
			if ({16'd0, wf_cnt} + 64 * {27'd0, dut.r_wgt_fly} > SA_FIFO_BYTES) begin
				$display("FAIL cyc=%0d: WGT FIFO invariant violated: wf_cnt=%0d wf_fly=%0d max=%0d",
					cyc, wf_cnt, dut.r_wgt_fly, SA_FIFO_BYTES);
				fail_cnt = fail_cnt + 1;
			end
			if ({16'd0, if_cnt} + 64 * {28'd0, dut.r_in_fly} > SA_IFIFO_BYTES) begin
				$display("FAIL cyc=%0d: IN FIFO invariant violated: if_cnt=%0d if_fly=%0d max=%0d",
					cyc, if_cnt, dut.r_in_fly, SA_IFIFO_BYTES);
				fail_cnt = fail_cnt + 1;
			end

			/* Capture pre-edge signals */
			acc_fire = m_valid && m_ready;
			acc_wr   = m_write;
			acc_line = m_line;
			acc_wd   = m_wdata;
			acc_be   = m_be;
			acc_tg   = m_tag;

			if (m_valid && !m_ready) begin
				prev_hold_check = 1'b1;
				prev_m_write    = m_write;
				prev_m_line     = m_line;
				prev_m_wdata    = m_wdata;
				prev_m_be       = m_be;
				prev_m_tag      = m_tag;
			end else begin
				prev_hold_check = 1'b0;
			end

			do_wf_push   = wf_push;
			cap_wf_line  = wf_line;
			do_if_push   = if_push;
			cap_if_line  = if_line;
			do_of_pop    = of_pop;
			do_sp_we     = sp_we;
			cap_pg_free  = pg_free;
			cap_sp_waddr = sp_waddr;
			cap_sp_wdata = sp_wdata;

			@(posedge clk);
			#1;
			cyc = cyc + 1;

			/* Cycle-exact check: pg_full[p] must clear on the very next cycle after pg_free[p] */
			if (cap_pg_free[0] && (pg_full[0] !== 1'b0)) begin
				$display("FAIL cyc=%0d: pg_full[0] did not clear on next cycle after pg_free[0]", cyc);
				fail_cnt = fail_cnt + 1;
			end
			if (cap_pg_free[1] && (pg_full[1] !== 1'b0)) begin
				$display("FAIL cyc=%0d: pg_full[1] did not clear on next cycle after pg_free[1]", cyc);
				fail_cnt = fail_cnt + 1;
			end

			/* 1. Scratchpad write */
			if (do_sp_we) begin
				sp_mem[cap_sp_waddr[SP_LINE_W]][cap_sp_waddr[SP_LINE_W-1:0]] = cap_sp_wdata;
			end

			/* 2. WGT FIFO pop (token) and push (DMA) */
			if (wgt_pop_bytes > 0) begin
				for (b = 0; b < wgt_pop_bytes; b = b + 1) begin
					got_b = wf_buf[wf_rd];
					exp_b = pat_byte(wgt_tag, wgt_chk_idx);
					if (got_b !== exp_b) begin
						$display("FAIL cyc=%0d: WGT byte %0d got %02x exp %02x", cyc, wgt_chk_idx, got_b, exp_b);
						fail_cnt = fail_cnt + 1;
					end
					wf_rd = (wf_rd + 1) % SA_FIFO_BYTES;
					wgt_chk_idx = wgt_chk_idx + 1;
				end
				wf_cnt = wf_cnt - wgt_pop_bytes[15:0];
			end
			if (do_wf_push) begin
				if ({16'd0, wf_cnt} + 64 > SA_FIFO_BYTES) begin
					$display("FAIL cyc=%0d: WGT FIFO OVERFLOW on wf_push! wf_cnt=%0d", cyc, wf_cnt);
					fail_cnt = fail_cnt + 1;
				end else begin
					for (b = 0; b < 64; b = b + 1) begin
						wf_buf[wf_wr] = cap_wf_line[8*b +: 8];
						wf_wr = (wf_wr + 1) % SA_FIFO_BYTES;
					end
					wf_cnt = wf_cnt + 16'd64;
				end
			end

			/* 3. IN FIFO pop (token) and push (DMA) */
			if (in_pop_bytes > 0) begin
				for (b = 0; b < in_pop_bytes; b = b + 1) begin
					got_b = if_buf[if_rd];
					exp_b = pat_byte(in_tag, in_chk_idx);
					if (got_b !== exp_b) begin
						$display("FAIL cyc=%0d: IN byte %0d got %02x exp %02x", cyc, in_chk_idx, got_b, exp_b);
						fail_cnt = fail_cnt + 1;
					end
					if_rd = (if_rd + 1) % SA_IFIFO_BYTES;
					in_chk_idx = in_chk_idx + 1;
				end
				if_cnt = if_cnt - in_pop_bytes[15:0];
			end
			if (do_if_push) begin
				if ({16'd0, if_cnt} + 64 > SA_IFIFO_BYTES) begin
					$display("FAIL cyc=%0d: IN FIFO OVERFLOW on if_push! if_cnt=%0d", cyc, if_cnt);
					fail_cnt = fail_cnt + 1;
				end else begin
					for (b = 0; b < 64; b = b + 1) begin
						if_buf[if_wr] = cap_if_line[8*b +: 8];
						if_wr = (if_wr + 1) % SA_IFIFO_BYTES;
					end
					if_cnt = if_cnt + 16'd64;
				end
			end

			/* 4. OUT FIFO pop (DMA) and push (STORE) */
			if (do_of_pop) begin
				pop_n = (of_cnt < 16'd64) ? {16'd0, of_cnt} : 64;
				of_rd = (of_rd + pop_n) % SA_OFIFO_BYTES;
				of_cnt = of_cnt - pop_n[15:0];
			end
			if (out_push_bytes > 0) begin
				for (b = 0; b < out_push_bytes; b = b + 1) begin
					of_buf[of_wr] = pat_byte(out_tag, out_push_idx);
					of_wr = (of_wr + 1) % SA_OFIFO_BYTES;
					out_push_idx = out_push_idx + 1;
				end
				of_cnt = of_cnt + out_push_bytes[15:0];
			end
			update_of_line();

			/* 5. Enqueue accepted AMB request into per-tag ordered queue */
			if (acc_fire) begin
				if (acc_tg > 3'd4) begin
					$display("FAIL cyc=%0d: invalid m_tag=%0d", cyc, acc_tg);
					fail_cnt = fail_cnt + 1;
				end else if (rq_cnt[acc_tg] >= MAX_Q) begin
					$display("FAIL cyc=%0d: response queue overflow tag=%0d", cyc, acc_tg);
					fail_cnt = fail_cnt + 1;
				end else begin
					if (acc_wr) begin
						for (b = 0; b < 64; b = b + 1) begin
							if (acc_be[b])
								mem[acc_line[10:0]][8*b +: 8] = acc_wd[8*b +: 8];
						end
					end
					rng = next_rng(rng);
					if (lat_max > lat_min)
						lat = lat_min + (rng % (lat_max - lat_min + 1));
					else
						lat = lat_min;
					due_t = cyc + lat;
					/* Keep same-tag responses in FIFO order */
					if (rq_cnt[acc_tg] > 0) begin
						prev_due = rq_due[acc_tg][(rq_tail[acc_tg] + MAX_Q - 1) % MAX_Q];
						if (due_t < prev_due)
							due_t = prev_due;
					end
					rq_write[acc_tg][rq_tail[acc_tg]] = acc_wr;
					rq_data[acc_tg][rq_tail[acc_tg]]  = acc_wr ? 512'd0 : mem[acc_line[10:0]];
					rq_err[acc_tg][rq_tail[acc_tg]]   = inject_r_err;
					rq_due[acc_tg][rq_tail[acc_tg]]   = due_t;
					rq_tail[acc_tg] = (rq_tail[acc_tg] + 1) % MAX_Q;
					rq_cnt[acc_tg]  = rq_cnt[acc_tg] + 1;
				end
			end

			/* 6. Drive at most 1 ready AMB response (random tag tie-break for cross-tag OOO) */
			r_valid = 1'b0;
			r_write = 1'b0;
			r_tag   = 3'd0;
			r_data  = 512'd0;
			r_error = 1'b0;
			rng = next_rng(rng);
			pick = -1;
			for (t = 0; t < 5; t = t + 1) begin
				if (pick < 0) begin
					if ((rq_cnt[(t + {29'd0, rng[2:0]}) % 5] > 0) &&
					    (rq_due[(t + {29'd0, rng[2:0]}) % 5][rq_head[(t + {29'd0, rng[2:0]}) % 5]] <= cyc)) begin
						pick = (t + {29'd0, rng[2:0]}) % 5;
					end
				end
			end
			if (pick >= 0) begin
				r_valid = 1'b1;
				r_write = rq_write[pick][rq_head[pick]];
				r_tag   = pick[2:0];
				r_data  = rq_data[pick][rq_head[pick]];
				r_error = rq_err[pick][rq_head[pick]];
				rq_head[pick] = (rq_head[pick] + 1) % MAX_Q;
				rq_cnt[pick]  = rq_cnt[pick] - 1;
			end

			/* 7. Randomize m_ready for next cycle and let DUT comb settle */
			rng = next_rng(rng);
			m_ready = ((rng % 100) < ready_pct);
			#1;
		end
	endtask

	/* Run a full 4-stream (+ optional job port) test */
	task run_4stream_test;
		input [127:0] name;
		input integer n_pages;
		input integer n_wgt_lines;
		input integer n_in_lines;
		input integer n_out_bytes;
		input integer rdy_p;
		input integer lmin;
		input integer lmax;
		input reg with_job_reqs;
		integer n_out_lines;
		integer base_plan, base_wgt, base_in, base_out, base_job;
		integer next_plane, pages_done, pg_wait;
		integer wgt_chk, in_chk, out_pushed;
		integer wgt_pop, in_pop, out_push;
		integer l, b, guard;
		integer job_state, job_ops_done;
		reg [511:0] job_exp;
		reg [7:0] exp_b, got_b;
		begin
			n_out_lines = (n_out_bytes + 63) / 64;
			base_plan = 0;
			base_wgt  = 256;
			base_in   = 768;
			base_out  = 1280;
			base_job  = 1800;

			fill_mem_stream(base_plan, n_pages * PAGE_LINES, 8'h11);
			fill_mem_stream(base_wgt,  n_wgt_lines,          8'h22);
			fill_mem_stream(base_in,   n_in_lines,           8'h33);
			fill_mem_stream(base_job,  8,                    8'h55);
			for (l = 0; l < n_out_lines + 4; l = l + 1)
				mem[base_out + l] = 512'hDEAD_BEEF;

			clear_queues();
			clear_fifos();
			inject_r_err = 1'b0;
			ready_pct = rdy_p;
			lat_min   = lmin;
			lat_max   = lmax;
			end_read  = 1'b0;
			end_out   = 1'b0;
			pg_free   = 2'b00;
			j_valid   = 1'b0;

			/* Launch with go pulse */
			plan_line  = base_plan[LINE_AW-1:0];
			plan_nline = 26'(n_pages * PAGE_LINES);
			wgt_line   = base_wgt[LINE_AW-1:0];
			wgt_nline  = n_wgt_lines[25:0];
			in_line    = base_in[LINE_AW-1:0];
			in_nline   = n_in_lines[25:0];
			out_line   = base_out[LINE_AW-1:0];
			out_nline  = n_out_lines[25:0];
			go = 1'b1;

			wgt_chk    = 0;
			in_chk     = 0;
			out_pushed = 0;
			next_plane = 0;
			pages_done = 0;
			pg_wait    = 0;
			job_state  = 0;
			job_ops_done = 0;
			job_exp    = 512'd0;

			step_cycle(0, 0, 0, 8'h44, out_pushed, wgt_chk, in_chk, 8'h22, 8'h33);
			go = 1'b0;

			/* Zero-length check */
			if (n_pages == 0 && !pg_none) begin
				$display("FAIL %0s: pg_none not 1 for 0-page PLAN", name);
				fail_cnt = fail_cnt + 1;
			end
			if (n_wgt_lines == 0 && !wf_done) begin
				$display("FAIL %0s: wf_done not 1 for 0-line WGT", name);
				fail_cnt = fail_cnt + 1;
			end
			if (n_in_lines == 0 && !if_done) begin
				$display("FAIL %0s: if_done not 1 for 0-line IN", name);
				fail_cnt = fail_cnt + 1;
			end

			guard = 0;
			while ((pages_done < n_pages) ||
			       (wgt_chk < n_wgt_lines * 64) ||
			       (in_chk < n_in_lines * 64) ||
			       (out_pushed < n_out_bytes) ||
			       (with_job_reqs && (job_ops_done < 4))) begin
				guard = guard + 1;
				if (guard > 200000) begin
					$display("FAIL %0s: timeout! pages=%0d/%0d wgt=%0d/%0d in=%0d/%0d out=%0d/%0d job=%0d",
						name, pages_done, n_pages, wgt_chk, n_wgt_lines*64,
						in_chk, n_in_lines*64, out_pushed, n_out_bytes, job_ops_done);
					fail_cnt = fail_cnt + 1;
					$finish;
				end

				/* PLAN consumer: check alternating planes 0, 1, 0, ... */
				pg_free = 2'b00;
				if (pages_done < n_pages) begin
					if (pg_full[next_plane]) begin
						if (pg_wait == 0) begin
							/* Verify entire page in scratchpad */
							for (l = 0; l < PAGE_LINES; l = l + 1) begin
								if (sp_mem[next_plane][l] !== mem[base_plan + pages_done * PAGE_LINES + l]) begin
									$display("FAIL %0s: PLAN page=%0d plane=%0d line=%0d mismatch",
										name, pages_done, next_plane, l);
									fail_cnt = fail_cnt + 1;
								end
							end
							pg_free[next_plane] = 1'b1;
							pages_done = pages_done + 1;
							next_plane = 1 - next_plane;
							rng = next_rng(rng);
							pg_wait = rng % 8;
						end else begin
							pg_wait = pg_wait - 1;
						end
					end
				end

				/* Random WGT consumer (pops 4..32 bytes in multiples of 4) */
				wgt_pop = 0;
				rng = next_rng(rng);
				if ((wf_cnt >= 16'd4) && ((rng % 100) < 40)) begin
					wgt_pop = (({28'd0, rng[5:2]} % 8) + 1) * 4;
					if (wgt_pop > {16'd0, wf_cnt})
						wgt_pop = {16'd0, wf_cnt};
				end

				/* Random IN consumer (pops 8..16 bytes) */
				in_pop = 0;
				rng = next_rng(rng);
				if ((if_cnt >= 16'd8) && ((rng % 100) < 35)) begin
					in_pop = (rng[3] ? 16 : 8);
					if (in_pop > {16'd0, if_cnt})
						in_pop = {16'd0, if_cnt};
				end

				/* Random OUT producer (pushes 1..16 bytes up to n_out_bytes) */
				out_push = 0;
				rng = next_rng(rng);
				if ((out_pushed < n_out_bytes) && ({16'd0, of_cnt} + 16 <= SA_OFIFO_BYTES) && ((rng % 100) < 30)) begin
					out_push = (rng % 16) + 1;
					if (out_pushed + out_push > n_out_bytes)
						out_push = n_out_bytes - out_pushed;
				end

				/* Optional concurrent job control requests (write then read back) */
				j_valid = 1'b0;
				if (with_job_reqs && (job_ops_done < 4)) begin
					if (job_state == 0 && j_ready) begin
						j_valid = 1'b1;
						j_write = 1'b1;
						j_line  = base_job[LINE_AW-1:0] + job_ops_done[LINE_AW-1:0];
						job_exp = {16{32'hCAFE_0000 + job_ops_done}};
						j_wdata = job_exp;
						job_state = 1;
					end else if (job_state == 1 && j_done) begin
						if (j_error) begin
							$display("FAIL %0s: unexpected j_error on write", name);
							fail_cnt = fail_cnt + 1;
						end
						job_state = 2;
					end else if (job_state == 2 && j_ready) begin
						j_valid = 1'b1;
						j_write = 1'b0;
						j_line  = base_job[LINE_AW-1:0] + job_ops_done[LINE_AW-1:0];
						job_state = 3;
					end else if (job_state == 3 && j_done) begin
						if (j_error || (j_data !== job_exp)) begin
							$display("FAIL %0s: job readback mismatch err=%0d", name, j_error);
							fail_cnt = fail_cnt + 1;
						end
						job_ops_done = job_ops_done + 1;
						job_state = 0;
					end
				end

				step_cycle(wgt_pop, in_pop, out_push, 8'h44, out_pushed, wgt_chk, in_chk, 8'h22, 8'h33);
			end

			pg_free = 2'b00;
			j_valid = 1'b0;

			/* End sequence: assert end_read, wait for idle, assert end_out, wait for idle */
			end_read = 1'b1;
			#1;
			guard = 0;
			while (!idle) begin
				guard = guard + 1;
				if (guard > 5000) begin
					$display("FAIL %0s: timeout waiting for idle after end_read", name);
					fail_cnt = fail_cnt + 1;
					$finish;
				end
				step_cycle(0, 0, 0, 8'h44, out_pushed, wgt_chk, in_chk, 8'h22, 8'h33);
			end

			end_out = 1'b1;
			#1;
			guard = 0;
			while (!idle) begin
				guard = guard + 1;
				if (guard > 5000) begin
					$display("FAIL %0s: timeout waiting for idle after end_out", name);
					fail_cnt = fail_cnt + 1;
					$finish;
				end
				step_cycle(0, 0, 0, 8'h44, out_pushed, wgt_chk, in_chk, 8'h22, 8'h33);
			end

			/* Verify done flags and no errors */
			if (!pg_none || !wf_done || !if_done || (of_cnt != 16'd0) || err || err_range) begin
				$display("FAIL %0s: final flags pg_none=%b wf_done=%b if_done=%b of_cnt=%0d err=%b err_range=%b",
					name, pg_none, wf_done, if_done, of_cnt, err, err_range);
				fail_cnt = fail_cnt + 1;
			end

			/* Verify OUT memory bytes (including zero-padded partial last line) */
			for (l = 0; l < n_out_lines; l = l + 1) begin
				for (b = 0; b < 64; b = b + 1) begin
					got_b = mem[base_out + l][8*b +: 8];
					if (l * 64 + b < n_out_bytes)
						exp_b = pat_byte(8'h44, l * 64 + b);
					else
						exp_b = 8'h00;
					if (got_b !== exp_b) begin
						$display("FAIL %0s: OUT line=%0d byte=%0d got %02x exp %02x",
							name, l, b, got_b, exp_b);
						fail_cnt = fail_cnt + 1;
					end
				end
			end

			end_read = 1'b0;
			end_out  = 1'b0;
			$display("PASS %0s (pages=%0d wgt=%0dL in=%0dL out=%0dB)", name, n_pages, n_wgt_lines, n_in_lines, n_out_bytes);
		end
	endtask

	/* Directed cycle-exact WGT free-space counting test */
	task run_wgt_cycle_exact_test;
		integer out_pushed, wgt_chk, in_chk, guard;
		begin
			fill_mem_stream(256, 32, 8'h77);
			clear_queues();
			clear_fifos();
			inject_r_err = 1'b0;
			ready_pct = 100;
			lat_min   = 4;
			lat_max   = 4;
			end_read  = 1'b0;
			end_out   = 1'b0;
			pg_free   = 2'b00;
			j_valid   = 1'b0;

			plan_line  = 0;
			plan_nline = 0;
			wgt_line   = 256;
			wgt_nline  = 32;
			in_line    = 0;
			in_nline   = 0;
			out_line   = 0;
			out_nline  = 0;
			go = 1'b1;

			out_pushed = 0;
			wgt_chk = 0;
			in_chk = 0;
			step_cycle(0, 0, 0, 8'h00, out_pushed, wgt_chk, in_chk, 8'h77, 8'h00);
			go = 1'b0;

			/* Let WGT fill the entire 1024 B FIFO (16 lines) and settle to wf_fly=0 */
			guard = 0;
			while (({16'd0, wf_cnt} < SA_FIFO_BYTES) || (dut.r_wgt_fly != 0)) begin
				guard = guard + 1;
				if (guard > 200) begin
					$display("FAIL wgt_exact: did not fill FIFO (wf_cnt=%0d wf_fly=%0d)", wf_cnt, dut.r_wgt_fly);
					fail_cnt = fail_cnt + 1;
					$finish;
				end
				step_cycle(0, 0, 0, 8'h00, out_pushed, wgt_chk, in_chk, 8'h77, 8'h00);
			end

			/* FIFO is full (1024 B), wf_fly == 0, so m_valid stays 0 */
			if (m_valid) begin
				$display("FAIL wgt_exact: m_valid=1 when FIFO full");
				fail_cnt = fail_cnt + 1;
			end

			/* Pop 60 bytes (60 B free < 64), so m_valid stays 0 */
			step_cycle(60, 0, 0, 8'h00, out_pushed, wgt_chk, in_chk, 8'h77, 8'h00);
			if (m_valid) begin
				$display("FAIL wgt_exact: m_valid=1 when only 60 B free (wf_cnt=%0d)", wf_cnt);
				fail_cnt = fail_cnt + 1;
			end

			/* Pop 4 more bytes (64 B free), so m_valid asserts in the next cycle with 0 added latency */
			step_cycle(4, 0, 0, 8'h00, out_pushed, wgt_chk, in_chk, 8'h77, 8'h00);
			if (!m_valid || m_write || (m_tag !== TAG_WGT)) begin
				$display("FAIL wgt_exact: expected immediate m_valid for WGT when 64 B free (m_valid=%b tag=%0d)",
					m_valid, m_tag);
				fail_cnt = fail_cnt + 1;
			end

			/* Next cycle: request accepted, so wf_fly increments to 1 and m_valid drops to 0 */
			step_cycle(0, 0, 0, 8'h00, out_pushed, wgt_chk, in_chk, 8'h77, 8'h00);
			if (dut.r_wgt_fly !== 1 || m_valid) begin
				$display("FAIL wgt_exact: after accept expected wf_fly=1 m_valid=0, got wf_fly=%0d m_valid=%b",
					dut.r_wgt_fly, m_valid);
				fail_cnt = fail_cnt + 1;
			end

			/* Wait until wf_push asserts, then verify wf_fly drops to 0 on that exact edge */
			guard = 0;
			while (!wf_push) begin
				guard = guard + 1;
				if (guard > 20) begin
					$display("FAIL wgt_exact: wf_push did not arrive");
					fail_cnt = fail_cnt + 1;
					$finish;
				end
				step_cycle(0, 0, 0, 8'h00, out_pushed, wgt_chk, in_chk, 8'h77, 8'h00);
			end
			step_cycle(0, 0, 0, 8'h00, out_pushed, wgt_chk, in_chk, 8'h77, 8'h00);
			if (dut.r_wgt_fly !== 0 || {16'd0, wf_cnt} !== SA_FIFO_BYTES) begin
				$display("FAIL wgt_exact: after wf_push expected wf_fly=0 wf_cnt=%0d, got wf_fly=%0d wf_cnt=%0d",
					SA_FIFO_BYTES, dut.r_wgt_fly, wf_cnt);
				fail_cnt = fail_cnt + 1;
			end

			/* Drain remaining */
			end_read = 1'b1;
			guard = 0;
			while (!idle && guard < 1000) begin
				guard = guard + 1;
				step_cycle(0, 0, 0, 8'h00, out_pushed, wgt_chk, in_chk, 8'h77, 8'h00);
			end
			if (!idle) begin
				$display("FAIL wgt_exact: timeout waiting for idle");
				fail_cnt = fail_cnt + 1;
			end
			end_read = 1'b0;
			$display("PASS wgt_cycle_exact (0-cycle pop-to-m_valid, exact wf_fly +1/-1)");
		end
	endtask

	/* Directed error tests: OUT range overflow and r_error */
	task run_error_tests;
		integer out_pushed, wgt_chk, in_chk, guard;
		begin
			/* 1. OUT range overflow: out_nline = 1, push 128 B */
			clear_queues();
			clear_fifos();
			inject_r_err = 1'b0;
			ready_pct = 100;
			lat_min = 2;
			lat_max = 5;
			end_read = 1'b0;
			end_out  = 1'b0;
			pg_free  = 2'b00;
			j_valid  = 1'b0;

			mem[1281] = 512'h1234_5678_9ABC_DEF0;
			plan_line = 0; plan_nline = 0;
			wgt_line = 0;  wgt_nline = 0;
			in_line = 0;   in_nline = 0;
			out_line = 1280; out_nline = 1;
			go = 1'b1;
			out_pushed = 0; wgt_chk = 0; in_chk = 0;
			step_cycle(0, 0, 0, 8'h66, out_pushed, wgt_chk, in_chk, 8'h00, 8'h00);
			go = 1'b0;

			/* Push 128 B (2 lines) into OUT FIFO */
			repeat (8)
				step_cycle(0, 0, 16, 8'h66, out_pushed, wgt_chk, in_chk, 8'h00, 8'h00);

			guard = 0;
			while (!err_range && guard < 100) begin
				guard = guard + 1;
				step_cycle(0, 0, 0, 8'h66, out_pushed, wgt_chk, in_chk, 8'h00, 8'h00);
			end
			if (!err || !err_range) begin
				$display("FAIL err_range: expected err=1 err_range=1, got err=%b err_range=%b", err, err_range);
				fail_cnt = fail_cnt + 1;
			end
			guard = 0;
			while (!idle && guard < 1000) begin
				guard = guard + 1;
				step_cycle(0, 0, 0, 8'h66, out_pushed, wgt_chk, in_chk, 8'h00, 8'h00);
			end
			if (!idle) begin
				$display("FAIL err_range: timeout waiting for idle");
				fail_cnt = fail_cnt + 1;
			end
			if (mem[1281] !== 512'h1234_5678_9ABC_DEF0) begin
				$display("FAIL err_range: out-of-range memory line 1281 was overwritten!");
				fail_cnt = fail_cnt + 1;
			end
			$display("PASS err_range (detected overflow, no out-of-range write, reached idle)");

			/* 2. Memory r_error on WGT read */
			clear_queues();
			clear_fifos();
			inject_r_err = 1'b1;
			wgt_line = 256; wgt_nline = 4;
			out_nline = 0;
			go = 1'b1;
			step_cycle(0, 0, 0, 8'h66, out_pushed, wgt_chk, in_chk, 8'h00, 8'h00);
			go = 1'b0;

			guard = 0;
			while (!err && guard < 100) begin
				guard = guard + 1;
				step_cycle(0, 0, 0, 8'h66, out_pushed, wgt_chk, in_chk, 8'h00, 8'h00);
			end
			if (!err || err_range) begin
				$display("FAIL r_error: expected err=1 err_range=0, got err=%b err_range=%b", err, err_range);
				fail_cnt = fail_cnt + 1;
			end
			guard = 0;
			while (!idle && guard < 1000) begin
				guard = guard + 1;
				step_cycle(0, 0, 0, 8'h66, out_pushed, wgt_chk, in_chk, 8'h00, 8'h00);
			end
			if (!idle) begin
				$display("FAIL r_error: timeout waiting for idle");
				fail_cnt = fail_cnt + 1;
			end
			inject_r_err = 1'b0;
			$display("PASS r_error (detected bus error, drained in-flight, reached idle)");

			/* 3. Job read j_error */
			clear_queues();
			clear_fifos();
			end_read = 1'b1;
			end_out  = 1'b0;
			plan_nline = 0; wgt_nline = 0; in_nline = 0; out_nline = 0;
			go = 1'b1;
			step_cycle(0, 0, 0, 8'h66, out_pushed, wgt_chk, in_chk, 8'h00, 8'h00);
			go = 1'b0;
			inject_r_err = 1'b1;
			j_valid = 1'b1;
			j_write = 1'b0;
			j_line  = 30'h2A55_0100;
			step_cycle(0, 0, 0, 8'h66, out_pushed, wgt_chk, in_chk, 8'h00, 8'h00);
			j_valid = 1'b0;
			guard = 0;
			while (!j_done && guard < 100) begin
				guard = guard + 1;
				step_cycle(0, 0, 0, 8'h66, out_pushed, wgt_chk, in_chk, 8'h00, 8'h00);
			end
			if (!j_done || !j_error || !err) begin
				$display("FAIL j_error: expected j_done=1 j_error=1 err=1, got %b %b %b", j_done, j_error, err);
				fail_cnt = fail_cnt + 1;
			end
			inject_r_err = 1'b0;
			end_read = 1'b0;
			$display("PASS j_error (detected job bus error)");
		end
	endtask

	/* Directed mid-range end_read and high-bit address test */
	task run_mid_end_and_high_addr_test;
		integer out_pushed, wgt_chk, in_chk, guard, k;
		reg [LINE_AW-1:0] hi_p, hi_w, hi_i, hi_o;
		begin
			clear_queues();
			clear_fifos();
			inject_r_err = 1'b0;
			ready_pct = 80;
			lat_min   = 2;
			lat_max   = 12;
			end_read  = 1'b0;
			end_out   = 1'b0;
			pg_free   = 2'b00;
			j_valid   = 1'b0;

			/* High-bit addresses above lower 12 bits (upper bits of TTB_AW) */
			hi_p = 30'h3A50_0000;
			hi_w = 30'h2B40_0100;
			hi_i = 30'h1C30_0200;
			hi_o = 30'h3D20_0300;
			plan_line  = hi_p; plan_nline = 26'(4 * PAGE_LINES);
			wgt_line   = hi_w; wgt_nline  = 64;
			in_line    = hi_i; in_nline   = 16;
			out_line   = hi_o; out_nline  = 4;
			go = 1'b1;
			out_pushed = 0; wgt_chk = 0; in_chk = 0;
			step_cycle(0, 0, 0, 8'h55, out_pushed, wgt_chk, in_chk, 8'h11, 8'h22);
			go = 1'b0;

			/* Run briefly, then cut off reads mid-range with end_read */
			for (k = 0; k < 25; k = k + 1)
				step_cycle(0, 0, 0, 8'h55, out_pushed, wgt_chk, in_chk, 8'h11, 8'h22);

			end_read = 1'b1;
			guard = 0;
			while (!idle && guard < 1000) begin
				guard = guard + 1;
				step_cycle(0, 0, 0, 8'h55, out_pushed, wgt_chk, in_chk, 8'h11, 8'h22);
			end
			if (!idle || err || err_range) begin
				$display("FAIL mid_end_read: idle=%b err=%b err_range=%b", idle, err, err_range);
				fail_cnt = fail_cnt + 1;
			end

			/* Keep end_read=1 until next go, then start a clean small job */
			repeat (4)
				step_cycle(0, 0, 0, 8'h55, out_pushed, wgt_chk, in_chk, 8'h11, 8'h22);

			clear_fifos();
			plan_line  = 30'h3FFE_0000; plan_nline = 26'(PAGE_LINES);
			wgt_line   = 30'h3FFD_0000; wgt_nline  = 2;
			in_line    = 30'h3FFC_0000; in_nline   = 1;
			out_line   = 30'h3FFB_0000; out_nline  = 1;
			go = 1'b1;
			step_cycle(0, 0, 0, 8'h55, out_pushed, wgt_chk, in_chk, 8'h11, 8'h22);
			go = 1'b0;
			end_read = 1'b0;

			guard = 0;
			while ((!pg_full[0] || !wf_done || !if_done) && guard < 1000) begin
				guard = guard + 1;
				step_cycle(0, 0, 0, 8'h55, out_pushed, wgt_chk, in_chk, 8'h11, 8'h22);
			end
			if (!pg_full[0] || !wf_done || !if_done || err || err_range) begin
				$display("FAIL mid_end_read job2: pg_full=%b wf_done=%b if_done=%b err=%b",
					pg_full, wf_done, if_done, err);
				fail_cnt = fail_cnt + 1;
			end
			end_read = 1'b1;
			guard = 0;
			while (!idle && guard < 1000) begin
				guard = guard + 1;
				step_cycle(0, 0, 0, 8'h55, out_pushed, wgt_chk, in_chk, 8'h11, 8'h22);
			end
			end_read = 1'b0;
			$display("PASS mid_end_read_and_high_addr (mid-range cutoff, high-bit addresses, clean next go)");
		end
	endtask

	/* External shadow monitor verifying flags and legal request issuance every cycle */
	integer sh_fly [0:4];
	integer sh_iss [0:4];
	integer sh_prem, sh_wrem, sh_irem, sh_spn, sh_wpush, sh_ipush;
	integer sh_pn, sh_wn, sh_in;
	reg [LINE_AW-1:0] sh_pbase, sh_wbase, sh_ibase, sh_obase;
	reg [1:0] sh_sfull, sh_salloc;
	reg sh_issp, sh_snone, sh_swdone, sh_sidone;
	reg sh_jp, sh_jf, sh_hv, sh_serr, sh_running;
	reg sh_w_el, sh_i_el, sh_p_el;
	integer sh_k;

	always @(posedge clk) begin : mon
		if (!rst_n) begin
			for (sh_k = 0; sh_k < 5; sh_k = sh_k + 1) begin
				sh_fly[sh_k] = 0;
				sh_iss[sh_k] = 0;
			end
			sh_prem = 0; sh_wrem = 0; sh_irem = 0;
			sh_pn = 0; sh_wn = 0; sh_in = 0;
			sh_spn = 0; sh_wpush = 0; sh_ipush = 0;
			sh_sfull = 2'b00; sh_salloc = 2'b00; sh_issp = 1'b0;
			sh_snone = 1'b0; sh_swdone = 1'b0; sh_sidone = 1'b0;
			sh_jp = 1'b0; sh_jf = 1'b0; sh_hv = 1'b0;
			sh_serr = 1'b0; sh_running = 1'b0;
		end else begin
			sh_w_el = sh_running && !go && !end_read && !sh_serr && (sh_wrem > 0) &&
			          ((SA_FIFO_BYTES - {16'd0, wf_cnt} - 64 * sh_fly[1]) >= 64);
			sh_i_el = sh_running && !go && !end_read && !sh_serr && (sh_irem > 0) &&
			          ((SA_IFIFO_BYTES - {16'd0, if_cnt} - 64 * sh_fly[2]) >= 64);
			sh_p_el = sh_running && !go && !end_read && !sh_serr && (sh_prem > 0) &&
			          (((sh_prem % PAGE_LINES) != 0) || !sh_salloc[sh_issp]);

			if (sh_running) begin
				if (({16'd0, wf_cnt} + 64 * sh_fly[1]) > SA_FIFO_BYTES) begin
					$display("FAIL mon cyc=%0d: WGT shadow overflow", cyc);
					fail_cnt = fail_cnt + 1;
				end
				if (({16'd0, if_cnt} + 64 * sh_fly[2]) > SA_IFIFO_BYTES) begin
					$display("FAIL mon cyc=%0d: IN shadow overflow", cyc);
					fail_cnt = fail_cnt + 1;
				end
				if (pg_full !== sh_sfull) begin
					$display("FAIL mon cyc=%0d: pg_full=%b exp=%b", cyc, pg_full, sh_sfull);
					fail_cnt = fail_cnt + 1;
				end
				if (pg_none !== sh_snone) begin
					$display("FAIL mon cyc=%0d: pg_none=%b exp=%b", cyc, pg_none, sh_snone);
					fail_cnt = fail_cnt + 1;
				end
				if (wf_done !== sh_swdone) begin
					$display("FAIL mon cyc=%0d: wf_done=%b exp=%b", cyc, wf_done, sh_swdone);
					fail_cnt = fail_cnt + 1;
				end
				if (if_done !== sh_sidone) begin
					$display("FAIL mon cyc=%0d: if_done=%b exp=%b", cyc, if_done, sh_sidone);
					fail_cnt = fail_cnt + 1;
				end
				if (!sh_hv && !err_range) begin
					if (sh_jp) begin
						if (!m_valid || m_tag !== TAG_JOB) begin
							$display("FAIL mon cyc=%0d: job request not prioritized", cyc);
							fail_cnt = fail_cnt + 1;
						end
					end else if (sh_p_el) begin
						if (!m_valid || m_tag !== TAG_PLAN) begin
							$display("FAIL mon cyc=%0d: PLAN not issued when eligible", cyc);
							fail_cnt = fail_cnt + 1;
						end
					end else if (m_valid && m_tag === TAG_OUT) begin
						/* OUT prioritized over IN and WGT */
					end else if (sh_i_el) begin
						if (!m_valid || m_tag !== TAG_IN) begin
							$display("FAIL mon cyc=%0d: IN not issued when eligible", cyc);
							fail_cnt = fail_cnt + 1;
						end
					end else if (sh_w_el) begin
						if (!m_valid || m_tag !== TAG_WGT) begin
							$display("FAIL mon cyc=%0d: WGT not issued when eligible", cyc);
							fail_cnt = fail_cnt + 1;
						end
					end else if (m_valid) begin
						$display("FAIL mon cyc=%0d: unexpected m_valid tag=%0d", cyc, m_tag);
						fail_cnt = fail_cnt + 1;
					end
				end
				if (m_valid) begin
					if (m_tag == TAG_PLAN && m_line !== (sh_pbase + sh_iss[0][LINE_AW-1:0])) begin
						$display("FAIL mon cyc=%0d: PLAN addr mismatch got=%h exp=%h", cyc, m_line, sh_pbase + sh_iss[0][LINE_AW-1:0]);
						fail_cnt = fail_cnt + 1;
					end
					if (m_tag == TAG_WGT && m_line !== (sh_wbase + sh_iss[1][LINE_AW-1:0])) begin
						$display("FAIL mon cyc=%0d: WGT addr mismatch got=%h exp=%h", cyc, m_line, sh_wbase + sh_iss[1][LINE_AW-1:0]);
						fail_cnt = fail_cnt + 1;
					end
					if (m_tag == TAG_IN && m_line !== (sh_ibase + sh_iss[2][LINE_AW-1:0])) begin
						$display("FAIL mon cyc=%0d: IN addr mismatch got=%h exp=%h", cyc, m_line, sh_ibase + sh_iss[2][LINE_AW-1:0]);
						fail_cnt = fail_cnt + 1;
					end
					if (m_tag == TAG_OUT && m_line !== (sh_obase + sh_iss[3][LINE_AW-1:0])) begin
						$display("FAIL mon cyc=%0d: OUT addr mismatch got=%h exp=%h", cyc, m_line, sh_obase + sh_iss[3][LINE_AW-1:0]);
						fail_cnt = fail_cnt + 1;
					end
				end
			end

			/* Shadow state updates */
			if (m_valid && m_ready) begin
				sh_fly[m_tag] = sh_fly[m_tag] + 1;
				sh_iss[m_tag] = sh_iss[m_tag] + 1;
				if (m_tag == TAG_JOB) begin sh_jp = 1'b0; sh_jf = 1'b1; end
				if (m_tag == TAG_PLAN) begin
					if ((sh_prem % PAGE_LINES) == 0)
						sh_salloc[sh_issp] = 1'b1;
					sh_prem = sh_prem - 1;
					if ((sh_prem % PAGE_LINES) == 0)
						sh_issp = ~sh_issp;
				end
				if (m_tag == TAG_WGT) sh_wrem = sh_wrem - 1;
				if (m_tag == TAG_IN)  sh_irem = sh_irem - 1;
			end
			sh_hv = m_valid && !m_ready;
			if (r_valid) begin
				if (r_tag == TAG_JOB) begin sh_jf = 1'b0; sh_fly[4] = sh_fly[4] - 1; end
				if (r_tag == TAG_OUT || r_tag == TAG_PLAN) sh_fly[r_tag] = sh_fly[r_tag] - 1;
				if (r_error) begin
					sh_serr = 1'b1;
					if (r_tag == TAG_WGT) sh_fly[1] = sh_fly[1] - 1;
					if (r_tag == TAG_IN)  sh_fly[2] = sh_fly[2] - 1;
				end
			end
			if (j_valid && j_ready) sh_jp = 1'b1;
			if (pg_free[0]) begin sh_sfull[0] = 1'b0; sh_salloc[0] = 1'b0; end
			if (pg_free[1]) begin sh_sfull[1] = 1'b0; sh_salloc[1] = 1'b0; end
			if (sp_we) begin
				sh_spn = sh_spn + 1;
				if ((sh_spn % PAGE_LINES) == 0) begin
					sh_sfull[((sh_spn / PAGE_LINES) - 1) % 2] = 1'b1;
					if (sh_spn == sh_pn) sh_snone = 1'b1;
				end
			end
			if (wf_push) begin
				sh_fly[1] = sh_fly[1] - 1;
				sh_wpush  = sh_wpush + 1;
				if (sh_wpush == sh_wn) sh_swdone = 1'b1;
			end
			if (if_push) begin
				sh_fly[2] = sh_fly[2] - 1;
				sh_ipush  = sh_ipush + 1;
				if (sh_ipush == sh_in) sh_sidone = 1'b1;
			end
			if (go) begin
				sh_running = 1'b1;
				sh_pbase = plan_line; sh_wbase = wgt_line; sh_ibase = in_line; sh_obase = out_line;
				sh_pn = {6'd0, plan_nline}; sh_wn = {6'd0, wgt_nline}; sh_in = {6'd0, in_nline};
				sh_prem = {6'd0, plan_nline}; sh_wrem = {6'd0, wgt_nline}; sh_irem = {6'd0, in_nline};
				for (sh_k = 0; sh_k < 5; sh_k = sh_k + 1) sh_iss[sh_k] = 0;
				sh_spn = 0; sh_wpush = 0; sh_ipush = 0;
				sh_sfull = 2'b00; sh_salloc = 2'b00; sh_issp = 1'b0;
				sh_snone  = (plan_nline == 26'd0);
				sh_swdone = (wgt_nline  == 26'd0);
				sh_sidone = (in_nline   == 26'd0);
				sh_serr = 1'b0;
			end
		end
	end

	integer t_idx, r_pg, r_wl, r_il, r_ob, r_rdy;
	initial begin
		rng = 32'h1357_9BDF;
		cyc = 0;
		fail_cnt = 0;

		do_reset();

		/* Directed tests */
		run_wgt_cycle_exact_test();
		run_4stream_test("exact_1line",     1,  1,  1,   64,  70, 1, 200, 1'b1);
		run_4stream_test("exact_1line_pad", 1,  1,  1,   24,  50, 1, 200, 1'b0);
		run_4stream_test("exact_fifo_1x",   2, 16,  8,  512,  60, 1, 200, 1'b1);
		run_4stream_test("exact_fifo_2x",   3, 32, 16, 1024,  55, 1, 200, 1'b1);
		run_4stream_test("zero_ranges",     0,  0,  0,    0,  80, 1,  20, 1'b1);

		/* Randomized 4-stream tests (1..200 cycle latency, random m_ready, random lengths) */
		for (t_idx = 0; t_idx < 8; t_idx = t_idx + 1) begin
			rng = next_rng(rng); r_pg  = (rng % 4) + 1;
			rng = next_rng(rng); r_wl  = (rng % 48) + 1;
			rng = next_rng(rng); r_il  = (rng % 32) + 1;
			rng = next_rng(rng); r_ob  = (rng % 1500) + 1;
			rng = next_rng(rng); r_rdy = 35 + (rng % 60);
			run_4stream_test("rand_4stream", r_pg, r_wl, r_il, r_ob, r_rdy, 1, 200, 1'b1);
		end

		/* Directed mid-range end_read and high-bit address test */
		run_mid_end_and_high_addr_test();

		/* Error tests */
		run_error_tests();

		if (fail_cnt == 0) begin
			$display("ALL PASS tb_ttb_dma (%0d cycles)", cyc);
		end else begin
			$display("FAIL tb_ttb_dma: %0d error(s)", fail_cnt);
			$fatal(1, "tb_ttb_dma failed");
		end
		$finish;
	end
endmodule

`default_nettype wire
