/*
 * Lumiere GPU
 * Copyright (C) 2026 Awe Morris
 *
 * SPDX-License-Identifier: Zlib
 */

`timescale 1ns / 1ps
`default_nettype none

module tb_ttb_job #(
	parameter USE_AXI         = 0,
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
	parameter SA_TOPBUF       = 25
);
	localparam integer LINE_AW  = TTB_AW - 6;
	localparam integer SA_WLVL  = 16 * SA_C;
	localparam [63:0]  MEM_BASE = 64'h0000_0000_8010_0000;
	localparam integer MEM_SIZE = 1048576; /* 1 MiB */
	localparam [63:0]  MEM_END  = 64'h0000_0000_8020_0000;
	localparam integer Q_MAX    = 1024;

	reg clk = 1'b0;
	always #5 clk = ~clk;

	reg rst_n = 1'b0;

	/* Plusargs */
	string       job_dir;
	string       job_dir2;
	string       in_path;
	string       exp_path;
	string       mask_path;
	string       trace_path;
	string       tok_path;
	reg [63:0]   desc_addr;
	reg [63:0]   desc_addr2;
	integer      cfg_tail_pages;
	integer      cfg_tail_wlines;
	reg          has_job2;
	integer      cfg_lat;
	integer      cfg_rdy_n;
	integer      cfg_rdy_d;
	integer      cfg_rand;
	integer      cfg_seed;
	integer      cfg_lat_min;
	integer      cfg_lat_max;
	integer      cfg_rdy_pct;
	integer      cfg_max_cyc;
	reg          has_trace;
	reg          has_tokens;
	integer      trace_fd;
	integer      tok_fd;

	/* Byte-addressable memory image */
	reg [7:0] mem_data   [0:MEM_SIZE-1];
	reg       mem_valid  [0:MEM_SIZE-1];
	reg [7:0] exp_data   [0:MEM_SIZE-1];
	reg       exp_valid  [0:MEM_SIZE-1];
	reg [7:0] mask_data  [0:MEM_SIZE-1];

	/* Global simulation cycle counter and PRNG */
	integer    sim_cyc   = 0;
	reg [31:0] rng_state = 32'd1;

	function [31:0] rng_next;
		input [31:0] s;
		reg [31:0] x;
		begin
			x = s;
			x = x ^ (x << 13);
			x = x ^ (x >> 17);
			x = x ^ (x << 5);
			rng_next = x;
		end
	endfunction

	/* Load hex image ("@<hex_addr>" followed by hex byte tokens) */
	task load_hex_file;
		input string  fname;
		input integer target; /* 0 = mem, 1 = exp, 2 = mask */
		integer fd;
		integer rc;
		integer cur_off;
		string      tok;
		string      sub;
		reg [63:0]  addr;
		reg [7:0]   bval;
		begin
			fd = $fopen(fname, "r");
			if (fd == 0) begin
				$display("FAIL tb_ttb_job: cannot open %s", fname);
				$fatal(1);
			end
			cur_off = -1;
			while (!$feof(fd)) begin
				rc = $fscanf(fd, "%s", tok);
				if (rc == 1) begin
					if (tok.getc(0) == "@") begin
						sub = tok.substr(1, tok.len() - 1);
						if ($sscanf(sub, "%h", addr) != 1) begin
							$display("FAIL tb_ttb_job: bad @addr token %s in %s", tok, fname);
							$fatal(1);
						end
						if (addr < MEM_BASE || addr >= MEM_END) begin
							$display("FAIL tb_ttb_job: addr 0x%0h out of memory window", addr);
							$fatal(1);
						end
						cur_off = int'(addr - MEM_BASE);
					end else begin
						if (cur_off < 0 || cur_off >= MEM_SIZE) begin
							$display("FAIL tb_ttb_job: byte outside region in %s", fname);
							$fatal(1);
						end
						if ($sscanf(tok, "%h", bval) != 1) begin
							$display("FAIL tb_ttb_job: bad byte token %s in %s", tok, fname);
							$fatal(1);
						end
						if (target == 0) begin
							mem_data[cur_off]  = bval;
							mem_valid[cur_off] = 1'b1;
						end else if (target == 1) begin
							exp_data[cur_off]  = bval;
							exp_valid[cur_off] = 1'b1;
						end else begin
							mask_data[cur_off] = bval;
						end
						cur_off = cur_off + 1;
					end
				end
			end
			$fclose(fd);
		end
	endtask

	/* Parse descriptor address from job.txt */
	task load_job_txt;
		input  string      fname;
		output reg [63:0]  out_desc;
		integer fd;
		integer rc;
		string     line;
		string     key;
		string     val;
		reg [63:0] tmp;
		begin
			out_desc = 64'd0;
			fd = $fopen(fname, "r");
			if (fd == 0) begin
				$display("FAIL tb_ttb_job: cannot open %s", fname);
				$fatal(1);
			end
			while (!$feof(fd)) begin
				rc = $fgets(line, fd);
				if (rc != 0) begin
					if ($sscanf(line, "%s %s", key, val) == 2) begin
						if (key == "descriptor") begin
							if (val.len() > 2 && val.getc(0) == "0" && (val.getc(1) == "x" || val.getc(1) == "X"))
								val = val.substr(2, val.len() - 1);
							if ($sscanf(val, "%h", tmp) == 1)
								out_desc = tmp;
						end
					end
				end
			end
			$fclose(fd);
		end
	endtask

	/* Relocate PLAN and WGT extents and append trailing pages/weight lines */
	task append_trailing_extents;
		input [63:0] d_addr;
		input integer add_pages;
		input integer add_wlines;
		integer doff, toff, k;
		reg [63:0] tbl_addr;
		reg [63:0] p_addr, w_addr;
		reg [31:0] p_bytes, w_bytes;
		reg [63:0] new_p_addr, new_w_addr;
		reg [31:0] new_p_bytes, new_w_bytes;
		integer old_poff, new_poff, old_woff, new_woff;
		begin
			doff = int'(d_addr - MEM_BASE);
			for (k = 0; k < 8; k = k + 1)
				tbl_addr[k*8 +: 8] = mem_data[doff + 32 + k];
			toff = int'(tbl_addr - MEM_BASE);

			/* Slot 0: PLAN, Slot 1: WGT */
			for (k = 0; k < 8; k = k + 1) begin
				p_addr[k*8 +: 8] = mem_data[toff + 0 + k];
				w_addr[k*8 +: 8] = mem_data[toff + 16 + k];
			end
			for (k = 0; k < 4; k = k + 1) begin
				p_bytes[k*8 +: 8] = mem_data[toff + 8 + k];
				w_bytes[k*8 +: 8] = mem_data[toff + 24 + k];
			end

			if (add_pages > 0) begin
				new_p_addr  = MEM_BASE + 64'h0008_0000;
				new_p_bytes = p_bytes + (add_pages * (TTB_PAGE_W * 8));
				old_poff    = int'(p_addr - MEM_BASE);
				new_poff    = int'(new_p_addr - MEM_BASE);
				for (k = 0; k < int'(p_bytes); k = k + 1) begin
					mem_data[new_poff + k]  = mem_data[old_poff + k];
					mem_valid[new_poff + k] = 1'b1;
				end
				for (k = int'(p_bytes); k < int'(new_p_bytes); k = k + 1) begin
					mem_data[new_poff + k]  = 8'hA5 ^ k[7:0];
					mem_valid[new_poff + k] = 1'b1;
				end
				for (k = 0; k < 8; k = k + 1)
					mem_data[toff + 0 + k] = new_p_addr[k*8 +: 8];
				for (k = 0; k < 4; k = k + 1)
					mem_data[toff + 8 + k] = new_p_bytes[k*8 +: 8];
			end

			if (add_wlines > 0) begin
				new_w_addr  = MEM_BASE + 64'h000C_0000;
				new_w_bytes = w_bytes + (add_wlines * 64);
				old_woff    = int'(w_addr - MEM_BASE);
				new_woff    = int'(new_w_addr - MEM_BASE);
				for (k = 0; k < int'(w_bytes); k = k + 1) begin
					mem_data[new_woff + k]  = mem_data[old_woff + k];
					mem_valid[new_woff + k] = 1'b1;
				end
				for (k = int'(w_bytes); k < int'(new_w_bytes); k = k + 1) begin
					mem_data[new_woff + k]  = 8'h5A ^ k[7:0];
					mem_valid[new_woff + k] = 1'b1;
				end
				for (k = 0; k < 8; k = k + 1)
					mem_data[toff + 16 + k] = new_w_addr[k*8 +: 8];
				for (k = 0; k < 4; k = k + 1)
					mem_data[toff + 24 + k] = new_w_bytes[k*8 +: 8];
			end

			/* Mask out modified extent table line from byte compare */
			for (k = 0; k < 64; k = k + 1)
				mask_data[toff + k] = 8'h00;
		end
	endtask

	/* Memory line read/write helpers */
	task mem_read_line;
		input  [LINE_AW-1:0] line_idx;
		output [511:0]       rdata;
		output               err;
		reg [63:0] base_a;
		integer off;
		integer bi;
		begin
			base_a = {{(64-TTB_AW){1'b0}}, line_idx, 6'd0};
			err = 1'b0;
			rdata = 512'd0;
			if (base_a < MEM_BASE || (base_a + 64'd64) > MEM_END) begin
				err = 1'b1;
			end else begin
				off = int'(base_a - MEM_BASE);
				for (bi = 0; bi < 64; bi = bi + 1) begin
					if (!mem_valid[off + bi])
						err = 1'b1;
					else
						rdata[bi*8 +: 8] = mem_data[off + bi];
				end
			end
		end
	endtask

	task mem_write_line;
		input  [LINE_AW-1:0] line_idx;
		input  [511:0]       wdata;
		input  [63:0]        be;
		output               err;
		reg [63:0] base_a;
		integer off;
		integer bi;
		begin
			base_a = {{(64-TTB_AW){1'b0}}, line_idx, 6'd0};
			err = 1'b0;
			if (base_a < MEM_BASE || (base_a + 64'd64) > MEM_END) begin
				err = 1'b1;
			end else begin
				off = int'(base_a - MEM_BASE);
				for (bi = 0; bi < 64; bi = bi + 1) begin
					if (be[bi]) begin
						if (!mem_valid[off + bi])
							err = 1'b1;
						else
							mem_data[off + bi] = wdata[bi*8 +: 8];
					end
				end
			end
		end
	endtask

	/* Trace state */
	reg        trace_active = 1'b0;
	integer    trace_cyc = 0;
	reg        trace_prev_w_only = 1'b0;
	integer    tok_count = 0;
	wire       irq;

	/* =====================================================================
	 * DUT instantiation and interface drivers
	 * ===================================================================== */
	generate
	if (USE_AXI == 0) begin : g_dut
		/* AMB memory port */
		wire               m_valid;
		reg                m_ready;
		wire               m_write;
		wire [LINE_AW-1:0] m_line;
		wire [511:0]       m_wdata;
		wire [63:0]        m_be;
		wire [2:0]         m_tag;
		reg                r_valid;
		reg                r_write;
		reg  [2:0]         r_tag;
		reg  [511:0]       r_data;
		reg                r_error;

		/* Direct 32-bit register bus */
		reg         reg_wr    = 1'b0;
		reg  [11:0] reg_waddr = 12'd0;
		reg  [31:0] reg_wdata = 32'd0;
		reg  [3:0]  reg_wstrb = 4'd0;
		reg         reg_rd    = 1'b0;
		reg  [11:0] reg_raddr = 12'd0;
		wire [31:0] reg_rdata;

		ttb_core #(
			.SA_C            (SA_C),
			.SA_NT           (SA_NT),
			.SA_ACC_W        (SA_ACC_W),
			.TTB_FR          (TTB_FR),
			.SA_MACC         (SA_MACC),
			.SA_NMEM         (SA_NMEM),
			.SA_MEM_AW       (SA_MEM_AW),
			.SA_NGRP         (SA_NGRP),
			.SA_NEXP         (SA_NEXP),
			.SA_NCONST       (SA_NCONST),
			.SA_LF           (SA_LF),
			.SA_LD           (SA_LD),
			.SA_LDIV         (SA_LDIV),
			.SA_LR           (SA_LR),
			.LD_DLY          (LD_DLY),
			.TTB_PAGE_W      (TTB_PAGE_W),
			.TTB_LINE        (TTB_LINE),
			.TTB_AW          (TTB_AW),
			.SA_FIFO_BYTES   (SA_FIFO_BYTES),
			.SA_IFIFO_BYTES  (SA_IFIFO_BYTES),
			.SA_OFIFO_BYTES  (SA_OFIFO_BYTES),
			.SA_REPLAY_BYTES (SA_REPLAY_BYTES),
			.SA_TOPBUF       (SA_TOPBUF),
			.REG_ADDR_BITS   (12)
		) u_core (
			.clk       (clk),
			.rst_n     (rst_n),
			.m_valid   (m_valid),
			.m_ready   (m_ready),
			.m_write   (m_write),
			.m_line    (m_line),
			.m_wdata   (m_wdata),
			.m_be      (m_be),
			.m_tag     (m_tag),
			.r_valid   (r_valid),
			.r_write   (r_write),
			.r_tag     (r_tag),
			.r_data    (r_data),
			.r_error   (r_error),
			.reg_wr    (reg_wr),
			.reg_waddr (reg_waddr),
			.reg_wdata (reg_wdata),
			.reg_wstrb (reg_wstrb),
			.reg_rd    (reg_rd),
			.reg_raddr (reg_raddr),
			.reg_rdata (reg_rdata),
			.irq       (irq)
		);

		/* Pending response queue (preserves per-tag order; writes commit on response cycle) */
		reg               q_v     [0:Q_MAX-1];
		integer           q_due   [0:Q_MAX-1];
		reg               q_write [0:Q_MAX-1];
		reg [2:0]         q_tag   [0:Q_MAX-1];
		reg [LINE_AW-1:0] q_line  [0:Q_MAX-1];
		reg [511:0]       q_data  [0:Q_MAX-1];
		reg [63:0]        q_be    [0:Q_MAX-1];
		reg               q_err   [0:Q_MAX-1];
		integer           tag_last_due [0:7];
		reg               rand_rdy_reg;

		integer qi;
		initial begin
			for (qi = 0; qi < Q_MAX; qi = qi + 1)
				q_v[qi] = 1'b0;
			for (qi = 0; qi < 8; qi = qi + 1)
				tag_last_due[qi] = 0;
			r_valid = 1'b0;
			r_write = 1'b0;
			r_tag   = 3'd0;
			r_data  = 512'd0;
			r_error = 1'b0;
			rand_rdy_reg = 1'b1;
		end

		/* Combinational m_ready: deterministic rate when trace_active (or before), random if cfg_rand */
		wire det_rdy = (cfg_rdy_d <= 0) ? 1'b1 :
		               (trace_active ? (((trace_cyc * cfg_rdy_n) % cfg_rdy_d) < cfg_rdy_n) :
		                (u_core.dma_go ? (((0 * cfg_rdy_n) % cfg_rdy_d) < cfg_rdy_n) : 1'b1));
		always @(*) begin
			if (!rst_n)
				m_ready = 1'b0;
			else if (cfg_rand != 0)
				m_ready = rand_rdy_reg;
			else
				m_ready = det_rdy;
		end

		/* AMB memory model + assertions + trace recorder */
		always @(posedge clk) begin
			if (!rst_n) begin
				for (qi = 0; qi < Q_MAX; qi = qi + 1)
					q_v[qi] <= 1'b0;
				for (qi = 0; qi < 8; qi = qi + 1)
					tag_last_due[qi] <= 0;
				r_valid <= 1'b0;
				trace_active <= 1'b0;
				trace_cyc <= 0;
				trace_prev_w_only <= 1'b0;
				tok_count <= 0;
				rand_rdy_reg <= 1'b1;
			end else begin
				sim_cyc <= sim_cyc + 1;

				/* Random m_ready update for next cycle */
				if (cfg_rand != 0) begin
					rng_state = rng_next(rng_state);
					rand_rdy_reg <= ((rng_state % 100) < cfg_rdy_pct);
				end

				/* Core assertions */
				if (u_core.sync_rst_n) begin
					if (u_core.i_v !== u_core.col_v) begin
						$display("FAIL tb_ttb_job: i_v (%b) != col_v (%b) at cyc %0d", u_core.i_v, u_core.col_v, sim_cyc);
						$fatal(1);
					end
					if (({16'd0, u_core.wf_cnt} + ({16'd0, u_core.u_dma.r_wgt_fly} * 64)) > SA_FIFO_BYTES) begin
						$display("FAIL tb_ttb_job: WF overflow wf_cnt=%0d fly=%0d S=%0d at cyc %0d",
							u_core.wf_cnt, u_core.u_dma.r_wgt_fly, SA_FIFO_BYTES, sim_cyc);
						$fatal(1);
					end
				end

				/* Token counter & optional token dump */
				if (u_core.t_v) begin
					tok_count <= tok_count + 1;
					if (has_tokens)
						$fwrite(tok_fd, "%0d op=%0d g=%0d sh=%0d tile=%0d a=%0d u_op=%0d ld_src=%0d ld_fmt=%0d\n",
							tok_count, u_core.t_op, u_core.t_g, u_core.t_sh, u_core.t_tile,
							u_core.t_a, u_core.t_u_op, u_core.ld_src, u_core.ld_fmt);
				end

				/* Trace recording for closed-loop replay */
				if (has_trace) begin
					if (u_core.dma_go && !trace_active) begin
						$fwrite(trace_fd, "# S=%0d LAT=%0d rdy=%0d/%0d wlvl=%0d wbytes=%0d\n",
							SA_FIFO_BYTES, cfg_lat + 1, cfg_rdy_n, cfg_rdy_d, SA_WLVL,
							u_core.wgt_nline * 64);
						/* Cycle 0: dma_go blocks WGT on AMB, ld_v is 0 */
						$fwrite(trace_fd, "0 B\n");
						$fwrite(trace_fd, "0 N\n");
						trace_active <= 1'b1;
						trace_cyc <= 1;
					end else if (trace_active && !u_core.seq_done) begin
						if (!m_ready || (m_valid && (m_tag != 3'd1)))
							$fwrite(trace_fd, "%0d B\n", trace_cyc);
						if (m_valid && m_ready && !m_write && (m_tag == 3'd1))
							$fwrite(trace_fd, "%0d R\n", trace_cyc);
						if (u_core.wf_push)
							$fwrite(trace_fd, "%0d P\n", trace_cyc);
						if (u_core.ld_v)
							$fwrite(trace_fd, "%0d T %0d\n", trace_cyc, u_core.u_loader.wf_need);
						else if (trace_prev_w_only)
							$fwrite(trace_fd, "%0d W\n", trace_cyc);
						else
							$fwrite(trace_fd, "%0d N\n", trace_cyc);
						trace_cyc <= trace_cyc + 1;
					end else if (trace_active && u_core.seq_done) begin
						trace_active <= 1'b0;
					end
				end else begin
					if (u_core.dma_go && !trace_active) begin
						trace_active <= 1'b1;
						trace_cyc <= 1;
					end else if (trace_active && !u_core.seq_done) begin
						trace_cyc <= trace_cyc + 1;
					end else if (trace_active && u_core.seq_done) begin
						trace_active <= 1'b0;
					end
				end

				/* Track whether current cycle stalled solely on ld_w_ok == 0 */
				trace_prev_w_only <= u_core.u_seq.can_run &&
				                     (u_core.u_seq.phase == u_core.u_seq.PH_PLAN) &&
				                     !u_core.u_seq.plan_done &&
				                     u_core.u_seq.tk_rdy &&
				                     u_core.u_seq.uo_rdy &&
				                     u_core.u_seq.rt_rdy &&
				                     u_core.u_seq.need_w &&
				                     !u_core.u_seq.ld_w_ok &&
				                     (!u_core.u_seq.need_in || u_core.u_seq.ld_in_ok) &&
				                     (!u_core.u_seq.need_out || u_core.u_seq.ld_out_ok);

				/* Accept incoming AMB request */
				if (m_valid && m_ready) begin : acc_req
					integer slot;
					integer lat_use;
					integer due;
					reg [511:0] rd_val;
					reg         acc_err;
					slot = -1;
					for (qi = 0; qi < Q_MAX; qi = qi + 1) begin
						if (slot < 0 && !q_v[qi])
							slot = qi;
					end
					if (slot < 0) begin
						$display("FAIL tb_ttb_job: AMB response queue full");
						$fatal(1);
					end
					if (m_write) begin
						rd_val = m_wdata;
						acc_err = 1'b0;
					end else begin
						mem_read_line(m_line, rd_val, acc_err);
					end
					if (cfg_rand != 0) begin
						rng_state = rng_next(rng_state);
						lat_use = cfg_lat_min + (rng_state % (cfg_lat_max - cfg_lat_min + 1));
						if (lat_use < 1) lat_use = 1;
						due = sim_cyc + lat_use;
						if (due <= tag_last_due[m_tag])
							due = tag_last_due[m_tag] + 1;
					end else begin
						due = sim_cyc + cfg_lat;
					end
					tag_last_due[m_tag] = due;
					q_v[slot]     = 1'b1;
					q_due[slot]   = due;
					q_write[slot] = m_write;
					q_tag[slot]   = m_tag;
					q_line[slot]  = m_line;
					q_data[slot]  = rd_val;
					q_be[slot]    = m_be;
					q_err[slot]   = acc_err;
				end

				/* Deliver at most one due response per cycle (oldest due first; writes commit here) */
				begin : deliv_rsp
					integer best;
					reg wr_commit_err;
					best = -1;
					for (qi = 0; qi < Q_MAX; qi = qi + 1) begin
						if (q_v[qi] && q_due[qi] <= (sim_cyc + 1)) begin
							if (best < 0 || q_due[qi] < q_due[best])
								best = qi;
						end
					end
					if (best >= 0) begin
						if (q_write[best]) begin
							mem_write_line(q_line[best], q_data[best], q_be[best], wr_commit_err);
							r_data  <= 512'd0;
							r_error <= wr_commit_err;
						end else begin
							r_data  <= q_data[best];
							r_error <= q_err[best];
						end
						r_valid <= 1'b1;
						r_write <= q_write[best];
						r_tag   <= q_tag[best];
						q_v[best] = 1'b0;
					end else begin
						r_valid <= 1'b0;
					end
				end
			end
		end

		task reg_write32;
			input [11:0] addr;
			input [31:0] data;
			begin
				@(negedge clk);
				reg_wr    = 1'b1;
				reg_waddr = addr;
				reg_wdata = data;
				reg_wstrb = 4'hF;
				@(posedge clk);
				@(negedge clk);
				reg_wr    = 1'b0;
			end
		endtask

		task reg_read32;
			input  [11:0] addr;
			output [31:0] data;
			begin
				@(negedge clk);
				reg_rd    = 1'b1;
				reg_raddr = addr;
				@(posedge clk);
				@(negedge clk);
				reg_rd    = 1'b0;
				@(posedge clk);
				#1;
				data = reg_rdata;
			end
		endtask

		task test_axil_reset_release;
			begin
				/* Not applicable in direct AMB core mode */
			end
		endtask
	end else begin : g_dut
		/* AXI4 memory master wires */
		wire [0:0]        m_awid;
		wire [TTB_AW-1:0] m_awaddr;
		wire [7:0]        m_awlen;
		wire [2:0]        m_awsize;
		wire [1:0]        m_awburst;
		wire [3:0]        m_awcache;
		wire [2:0]        m_awprot;
		wire              m_awvalid;
		reg               m_awready;
		wire [511:0]      m_wdata;
		wire [63:0]       m_wstrb;
		wire              m_wlast;
		wire              m_wvalid;
		reg               m_wready;
		reg  [0:0]        m_bid;
		reg  [1:0]        m_bresp;
		reg               m_bvalid;
		wire              m_bready;
		wire [0:0]        m_arid;
		wire [TTB_AW-1:0] m_araddr;
		wire [7:0]        m_arlen;
		wire [2:0]        m_arsize;
		wire [1:0]        m_arburst;
		wire [3:0]        m_arcache;
		wire [2:0]        m_arprot;
		wire              m_arvalid;
		reg               m_arready;
		reg  [0:0]        m_rid;
		reg  [511:0]      m_rdata;
		reg  [1:0]        m_rresp;
		reg               m_rlast;
		reg               m_rvalid;
		wire              m_rready;

		/* AXI4-Lite 32-bit register slave wires */
		reg  [15:0] s_axil_awaddr  = 16'd0;
		reg  [2:0]  s_axil_awprot  = 3'd0;
		reg         s_axil_awvalid = 1'b0;
		wire        s_axil_awready;
		reg  [31:0] s_axil_wdata   = 32'd0;
		reg  [3:0]  s_axil_wstrb   = 4'd0;
		reg         s_axil_wvalid  = 1'b0;
		wire        s_axil_wready;
		wire [1:0]  s_axil_bresp;
		wire        s_axil_bvalid;
		reg         s_axil_bready  = 1'b1;
		reg  [15:0] s_axil_araddr  = 16'd0;
		reg  [2:0]  s_axil_arprot  = 3'd0;
		reg         s_axil_arvalid = 1'b0;
		wire        s_axil_arready;
		wire [31:0] s_axil_rdata;
		wire [1:0]  s_axil_rresp;
		wire        s_axil_rvalid;
		reg         s_axil_rready  = 1'b1;

		ttb_axi_wrap #(
			.SA_C            (SA_C),
			.SA_NT           (SA_NT),
			.SA_ACC_W        (SA_ACC_W),
			.TTB_FR          (TTB_FR),
			.SA_MACC         (SA_MACC),
			.SA_NMEM         (SA_NMEM),
			.SA_MEM_AW       (SA_MEM_AW),
			.SA_NGRP         (SA_NGRP),
			.SA_NEXP         (SA_NEXP),
			.SA_NCONST       (SA_NCONST),
			.SA_LF           (SA_LF),
			.SA_LD           (SA_LD),
			.SA_LDIV         (SA_LDIV),
			.SA_LR           (SA_LR),
			.LD_DLY          (LD_DLY),
			.TTB_PAGE_W      (TTB_PAGE_W),
			.TTB_LINE        (TTB_LINE),
			.TTB_AW          (TTB_AW),
			.SA_FIFO_BYTES   (SA_FIFO_BYTES),
			.SA_IFIFO_BYTES  (SA_IFIFO_BYTES),
			.SA_OFIFO_BYTES  (SA_OFIFO_BYTES),
			.SA_REPLAY_BYTES (SA_REPLAY_BYTES),
			.SA_TOPBUF       (SA_TOPBUF),
			.AXI_OUT_LOG2    (4),
			.AXI_ID_W        (1)
		) u_wrap (
			.clk            (clk),
			.rst_n          (rst_n),
			.m_axi_awid     (m_awid),
			.m_axi_awaddr   (m_awaddr),
			.m_axi_awlen    (m_awlen),
			.m_axi_awsize   (m_awsize),
			.m_axi_awburst  (m_awburst),
			.m_axi_awcache  (m_awcache),
			.m_axi_awprot   (m_awprot),
			.m_axi_awvalid  (m_awvalid),
			.m_axi_awready  (m_awready),
			.m_axi_wdata    (m_wdata),
			.m_axi_wstrb    (m_wstrb),
			.m_axi_wlast    (m_wlast),
			.m_axi_wvalid   (m_wvalid),
			.m_axi_wready   (m_wready),
			.m_axi_bid      (m_bid),
			.m_axi_bresp    (m_bresp),
			.m_axi_bvalid   (m_bvalid),
			.m_axi_bready   (m_bready),
			.m_axi_arid     (m_arid),
			.m_axi_araddr   (m_araddr),
			.m_axi_arlen    (m_arlen),
			.m_axi_arsize   (m_arsize),
			.m_axi_arburst  (m_arburst),
			.m_axi_arcache  (m_arcache),
			.m_axi_arprot   (m_arprot),
			.m_axi_arvalid  (m_arvalid),
			.m_axi_arready  (m_arready),
			.m_axi_rid      (m_rid),
			.m_axi_rdata    (m_rdata),
			.m_axi_rresp    (m_rresp),
			.m_axi_rlast    (m_rlast),
			.m_axi_rvalid   (m_rvalid),
			.m_axi_rready   (m_rready),
			.s_axil_awaddr  (s_axil_awaddr),
			.s_axil_awprot  (s_axil_awprot),
			.s_axil_awvalid (s_axil_awvalid),
			.s_axil_awready (s_axil_awready),
			.s_axil_wdata   (s_axil_wdata),
			.s_axil_wstrb   (s_axil_wstrb),
			.s_axil_wvalid  (s_axil_wvalid),
			.s_axil_wready  (s_axil_wready),
			.s_axil_bresp   (s_axil_bresp),
			.s_axil_bvalid  (s_axil_bvalid),
			.s_axil_bready  (s_axil_bready),
			.s_axil_araddr  (s_axil_araddr),
			.s_axil_arprot  (s_axil_arprot),
			.s_axil_arvalid (s_axil_arvalid),
			.s_axil_arready (s_axil_arready),
			.s_axil_rdata   (s_axil_rdata),
			.s_axil_rresp   (s_axil_rresp),
			.s_axil_rvalid  (s_axil_rvalid),
			.s_axil_rready  (s_axil_rready),
			.irq            (irq)
		);

		/* AXI4 512-bit 1-beat slave memory model (separate FIFO queues for R and B) */
		reg         rq_v    [0:Q_MAX-1];
		integer     rq_due  [0:Q_MAX-1];
		reg [0:0]   rq_id   [0:Q_MAX-1];
		reg [511:0] rq_data [0:Q_MAX-1];
		reg [1:0]   rq_resp [0:Q_MAX-1];
		integer     rq_head, rq_tail;
		integer     r_last_due;

		reg               bq_v    [0:Q_MAX-1];
		integer           bq_due  [0:Q_MAX-1];
		reg [0:0]         bq_id   [0:Q_MAX-1];
		reg [LINE_AW-1:0] bq_line [0:Q_MAX-1];
		reg [511:0]       bq_data [0:Q_MAX-1];
		reg [63:0]        bq_strb [0:Q_MAX-1];
		integer           bq_head, bq_tail;
		integer           b_last_due;

		/* Active B response write payload (committed on m_bvalid && m_bready) */
		reg [LINE_AW-1:0] cur_b_line;
		reg [511:0]       cur_b_data;
		reg [63:0]        cur_b_strb;
		reg               cur_b_err;

		/* Write address/data pairing */
		reg               aw_have;
		reg [0:0]         aw_id_q;
		reg [LINE_AW-1:0] aw_line_q;
		reg               w_have;
		reg [511:0]       w_data_q;
		reg [63:0]        w_strb_q;
		reg               rand_ar_rdy, rand_aw_rdy, rand_w_rdy;

		/* AXI/AXI-Lite protocol stability tracking */
		reg               p_rst_n;
		reg               p_aw_v, p_w_v, p_ar_v, p_sb_v, p_sr_v;
		reg [TTB_AW-1:0]  p_aw_addr, p_ar_addr;
		reg [511:0]       p_w_data;
		reg [63:0]        p_w_strb;
		reg [31:0]        p_sr_data;
		integer           axil_wr_seq;

		integer qi;
		initial begin
			for (qi = 0; qi < Q_MAX; qi = qi + 1) begin
				rq_v[qi] = 1'b0;
				bq_v[qi] = 1'b0;
			end
			rq_head = 0; rq_tail = 0; r_last_due = 0;
			bq_head = 0; bq_tail = 0; b_last_due = 0;
			aw_have = 1'b0; w_have = 1'b0;
			m_rvalid = 1'b0; m_bvalid = 1'b0;
			rand_ar_rdy = 1'b1; rand_aw_rdy = 1'b1; rand_w_rdy = 1'b1;
			p_rst_n = 1'b0;
			p_aw_v = 1'b0; p_w_v = 1'b0; p_ar_v = 1'b0; p_sb_v = 1'b0; p_sr_v = 1'b0;
			axil_wr_seq = 0;
		end

		wire det_axi_rdy = (cfg_rdy_d <= 0) ? 1'b1 :
		                   (((sim_cyc * cfg_rdy_n) % cfg_rdy_d) < cfg_rdy_n);

		always @(*) begin
			if (!rst_n) begin
				m_arready = 1'b0;
				m_awready = 1'b0;
				m_wready  = 1'b0;
			end else if (cfg_rand != 0) begin
				m_arready = rand_ar_rdy;
				m_awready = !aw_have && rand_aw_rdy;
				m_wready  = !w_have && rand_w_rdy;
			end else begin
				m_arready = det_axi_rdy;
				m_awready = !aw_have && det_axi_rdy;
				m_wready  = !w_have && det_axi_rdy;
			end
		end

		always @(posedge clk) begin
			if (!rst_n) begin
				for (qi = 0; qi < Q_MAX; qi = qi + 1) begin
					rq_v[qi] <= 1'b0;
					bq_v[qi] <= 1'b0;
				end
				rq_head = 0; rq_tail = 0; r_last_due = 0;
				bq_head = 0; bq_tail = 0; b_last_due = 0;
				aw_have <= 1'b0; w_have <= 1'b0;
				m_rvalid <= 1'b0; m_bvalid <= 1'b0;
				tok_count <= 0;
				rand_ar_rdy <= 1'b1; rand_aw_rdy <= 1'b1; rand_w_rdy <= 1'b1;
				p_rst_n <= 1'b0;
				p_aw_v <= 1'b0; p_w_v <= 1'b0; p_ar_v <= 1'b0; p_sb_v <= 1'b0; p_sr_v <= 1'b0;
			end else begin
				sim_cyc <= sim_cyc + 1;
				p_rst_n <= 1'b1;

				/* AXI4 and AXI4-Lite protocol checks */
				if (p_rst_n) begin
					if (p_aw_v && (!m_awvalid || m_awaddr !== p_aw_addr)) begin
						$display("FAIL tb_ttb_job(axi): m_axi_aw unstable while stalled at cyc %0d", sim_cyc);
						$fatal(1);
					end
					if (p_ar_v && (!m_arvalid || m_araddr !== p_ar_addr)) begin
						$display("FAIL tb_ttb_job(axi): m_axi_ar unstable while stalled at cyc %0d", sim_cyc);
						$fatal(1);
					end
					if (p_w_v && (!m_wvalid || m_wdata !== p_w_data || m_wstrb !== p_w_strb)) begin
						$display("FAIL tb_ttb_job(axi): m_axi_w unstable while stalled at cyc %0d", sim_cyc);
						$fatal(1);
					end
					if (p_sb_v && !s_axil_bvalid) begin
						$display("FAIL tb_ttb_job(axi): s_axil_bvalid dropped while stalled at cyc %0d", sim_cyc);
						$fatal(1);
					end
					if (p_sr_v && (!s_axil_rvalid || s_axil_rdata !== p_sr_data)) begin
						$display("FAIL tb_ttb_job(axi): s_axil_r unstable while stalled at cyc %0d", sim_cyc);
						$fatal(1);
					end
				end
				if (m_awvalid && (m_awlen != 8'd0 || m_awsize != 3'd6 || m_awburst != 2'b01 || m_awaddr[5:0] != 6'd0 || m_awid != 1'b0)) begin
					$display("FAIL tb_ttb_job(axi): bad AW attr len=%0d size=%0d burst=%0d addr=%h id=%b",
						m_awlen, m_awsize, m_awburst, m_awaddr, m_awid);
					$fatal(1);
				end
				if (m_arvalid && (m_arlen != 8'd0 || m_arsize != 3'd6 || m_arburst != 2'b01 || m_araddr[5:0] != 6'd0 || m_arid != 1'b0)) begin
					$display("FAIL tb_ttb_job(axi): bad AR attr len=%0d size=%0d burst=%0d addr=%h id=%b",
						m_arlen, m_arsize, m_arburst, m_araddr, m_arid);
					$fatal(1);
				end
				if (m_wvalid && (!m_wlast || m_wstrb !== 64'hFFFF_FFFF_FFFF_FFFF)) begin
					$display("FAIL tb_ttb_job(axi): bad W attr last=%b strb=%h", m_wlast, m_wstrb);
					$fatal(1);
				end
				if ((s_axil_bvalid && s_axil_bresp != 2'b00) || (s_axil_rvalid && s_axil_rresp != 2'b00)) begin
					$display("FAIL tb_ttb_job(axi): non-OKAY AXIL resp b=%b r=%b", s_axil_bresp, s_axil_rresp);
					$fatal(1);
				end
				p_aw_v    <= m_awvalid && !m_awready;
				p_aw_addr <= m_awaddr;
				p_ar_v    <= m_arvalid && !m_arready;
				p_ar_addr <= m_araddr;
				p_w_v     <= m_wvalid && !m_wready;
				p_w_data  <= m_wdata;
				p_w_strb  <= m_wstrb;
				p_sb_v    <= s_axil_bvalid && !s_axil_bready;
				p_sr_v    <= s_axil_rvalid && !s_axil_rready;
				p_sr_data <= s_axil_rdata;

				if (cfg_rand != 0) begin
					rng_state = rng_next(rng_state);
					rand_ar_rdy <= ((rng_state % 100) < cfg_rdy_pct);
					rng_state = rng_next(rng_state);
					rand_aw_rdy <= ((rng_state % 100) < cfg_rdy_pct);
					rng_state = rng_next(rng_state);
					rand_w_rdy  <= ((rng_state % 100) < cfg_rdy_pct);
				end

				/* Core assertions inside wrapper */
				if (u_wrap.u_core.sync_rst_n) begin
					if (u_wrap.u_core.i_v !== u_wrap.u_core.col_v) begin
						$display("FAIL tb_ttb_job(axi): i_v (%b) != col_v (%b) at cyc %0d",
							u_wrap.u_core.i_v, u_wrap.u_core.col_v, sim_cyc);
						$fatal(1);
					end
					if (({16'd0, u_wrap.u_core.wf_cnt} + ({16'd0, u_wrap.u_core.u_dma.r_wgt_fly} * 64)) > SA_FIFO_BYTES) begin
						$display("FAIL tb_ttb_job(axi): WF overflow at cyc %0d", sim_cyc);
						$fatal(1);
					end
				end

				if (u_wrap.u_core.t_v)
					tok_count <= tok_count + 1;

				/* When irq rises on a normal job, all AXI writes must have completed (B handshake done) */
				if (u_wrap.u_core.sync_rst_n && u_wrap.u_core.ans_valid && (u_wrap.u_core.ans_result == 3'd0)) begin
					if (m_bvalid || (bq_head != bq_tail) || aw_have || w_have || m_awvalid || m_wvalid) begin
						$display("FAIL tb_ttb_job(axi): write still in flight at ans_valid (cyc=%0d)", sim_cyc);
						$fatal(1);
					end
				end

				/* AR channel accept */
				if (m_arvalid && m_arready) begin : acc_ar
					reg [511:0] rd_val;
					reg         rd_err;
					integer     lat_use;
					integer     due;
					mem_read_line(m_araddr[TTB_AW-1:6], rd_val, rd_err);
					if (cfg_rand != 0) begin
						rng_state = rng_next(rng_state);
						lat_use = cfg_lat_min + (rng_state % (cfg_lat_max - cfg_lat_min + 1));
						if (lat_use < 1) lat_use = 1;
						due = sim_cyc + lat_use;
						if (due <= r_last_due) due = r_last_due + 1;
					end else begin
						due = sim_cyc + cfg_lat;
						if (due <= r_last_due) due = r_last_due + 1;
					end
					r_last_due = due;
					rq_v[rq_tail]    = 1'b1;
					rq_due[rq_tail]  = due;
					rq_id[rq_tail]   = m_arid;
					rq_data[rq_tail] = rd_val;
					rq_resp[rq_tail] = rd_err ? 2'b10 : 2'b00;
					rq_tail = (rq_tail + 1) % Q_MAX;
				end

				/* AW & W channel accept and commit */
				begin : acc_aw_w
					reg         cur_aw_v, cur_w_v;
					reg [0:0]   cur_aw_id;
					reg [LINE_AW-1:0] cur_aw_line;
					reg [511:0] cur_w_data;
					reg [63:0]  cur_w_strb;
					reg         wr_err;
					integer     lat_use;
					integer     due;

					cur_aw_v    = aw_have;
					cur_aw_id   = aw_id_q;
					cur_aw_line = aw_line_q;
					cur_w_v     = w_have;
					cur_w_data  = w_data_q;
					cur_w_strb  = w_strb_q;

					if (m_awvalid && m_awready) begin
						cur_aw_v    = 1'b1;
						cur_aw_id   = m_awid;
						cur_aw_line = m_awaddr[TTB_AW-1:6];
					end
					if (m_wvalid && m_wready) begin
						cur_w_v    = 1'b1;
						cur_w_data = m_wdata;
						cur_w_strb = m_wstrb;
					end

					if (cur_aw_v && cur_w_v) begin
						if (cfg_rand != 0) begin
							rng_state = rng_next(rng_state);
							lat_use = cfg_lat_min + (rng_state % (cfg_lat_max - cfg_lat_min + 1));
							if (lat_use < 1) lat_use = 1;
							due = sim_cyc + lat_use;
							if (due <= b_last_due) due = b_last_due + 1;
						end else begin
							due = sim_cyc + cfg_lat;
							if (due <= b_last_due) due = b_last_due + 1;
						end
						b_last_due = due;
						bq_v[bq_tail]    = 1'b1;
						bq_due[bq_tail]  = due;
						bq_id[bq_tail]   = cur_aw_id;
						bq_line[bq_tail] = cur_aw_line;
						bq_data[bq_tail] = cur_w_data;
						bq_strb[bq_tail] = cur_w_strb;
						bq_tail = (bq_tail + 1) % Q_MAX;
						aw_have <= 1'b0;
						w_have  <= 1'b0;
					end else begin
						aw_have   <= cur_aw_v;
						aw_id_q   <= cur_aw_id;
						aw_line_q <= cur_aw_line;
						w_have    <= cur_w_v;
						w_data_q  <= cur_w_data;
						w_strb_q  <= cur_w_strb;
					end
				end

				/* R channel drive */
				if (m_rvalid && m_rready)
					m_rvalid <= 1'b0;
				if ((!m_rvalid || m_rready) && rq_v[rq_head] && (rq_due[rq_head] <= (sim_cyc + 1))) begin
					m_rvalid <= 1'b1;
					m_rid    <= rq_id[rq_head];
					m_rdata  <= rq_data[rq_head];
					m_rresp  <= rq_resp[rq_head];
					m_rlast  <= 1'b1;
					rq_v[rq_head] = 1'b0;
					rq_head = (rq_head + 1) % Q_MAX;
				end

				/* B channel drive: commit write to memory on m_bvalid && m_bready */
				if (m_bvalid && m_bready) begin
					if (!cur_b_err) begin : commit_b_wr
						reg dummy_err;
						mem_write_line(cur_b_line, cur_b_data, cur_b_strb, dummy_err);
					end
					m_bvalid <= 1'b0;
				end
				if ((!m_bvalid || m_bready) && bq_v[bq_head] && (bq_due[bq_head] <= (sim_cyc + 1))) begin : launch_b
					reg [63:0] b_addr;
					integer    b_off, bi;
					reg        b_bad;
					b_addr = {{(64-TTB_AW){1'b0}}, bq_line[bq_head], 6'd0};
					b_bad  = 1'b0;
					if (b_addr < MEM_BASE || (b_addr + 64'd64) > MEM_END) begin
						b_bad = 1'b1;
					end else begin
						b_off = int'(b_addr - MEM_BASE);
						for (bi = 0; bi < 64; bi = bi + 1) begin
							if (bq_strb[bq_head][bi] && !mem_valid[b_off + bi])
								b_bad = 1'b1;
						end
					end
					cur_b_line <= bq_line[bq_head];
					cur_b_data <= bq_data[bq_head];
					cur_b_strb <= bq_strb[bq_head];
					cur_b_err  <= b_bad;
					m_bvalid   <= 1'b1;
					m_bid      <= bq_id[bq_head];
					m_bresp    <= b_bad ? 2'b10 : 2'b00;
					bq_v[bq_head] = 1'b0;
					bq_head = (bq_head + 1) % Q_MAX;
				end
			end
		end

		/* AXI4-Lite 32-bit register write/read tasks with AW/W skew and B/R ready delay */
		task reg_write32;
			input [11:0] addr;
			input [31:0] data;
			integer da, dw, db, mode_sel;
			reg aw_done, w_done;
			begin
				axil_wr_seq = axil_wr_seq + 1;
				if (cfg_rand != 0) begin
					rng_state = rng_next(rng_state);
					mode_sel = rng_state % 3;
					rng_state = rng_next(rng_state);
					da = (mode_sel == 1) ? (1 + (rng_state % 4)) : 0;
					dw = (mode_sel == 2) ? (1 + (rng_state % 4)) : 0;
					rng_state = rng_next(rng_state);
					db = rng_state % 5;
				end else begin
					/* Deterministic mix: simultaneous, W-before-AW, AW-before-W */
					mode_sel = axil_wr_seq % 3;
					da = (mode_sel == 1) ? 2 : 0;
					dw = (mode_sel == 2) ? 2 : 0;
					db = axil_wr_seq % 3;
				end

				aw_done = 1'b0;
				w_done  = 1'b0;
				@(negedge clk);
				s_axil_awprot  = 3'd0;
				s_axil_awvalid = 1'b0;
				s_axil_wvalid  = 1'b0;
				s_axil_bready  = 1'b0;
				while (!aw_done || !w_done) begin
					if (!aw_done && da == 0) begin
						s_axil_awaddr  = {4'd0, addr};
						s_axil_awvalid = 1'b1;
					end
					if (!w_done && dw == 0) begin
						s_axil_wdata  = data;
						s_axil_wstrb  = 4'hF;
						s_axil_wvalid = 1'b1;
					end
					@(posedge clk);
					if (!aw_done && s_axil_awvalid && s_axil_awready) aw_done = 1'b1;
					if (!w_done  && s_axil_wvalid  && s_axil_wready)  w_done  = 1'b1;
					@(negedge clk);
					if (aw_done) s_axil_awvalid = 1'b0;
					if (w_done)  s_axil_wvalid  = 1'b0;
					if (da > 0) da = da - 1;
					if (dw > 0) dw = dw - 1;
				end
				while (db > 0) begin
					@(posedge clk);
					@(negedge clk);
					db = db - 1;
				end
				s_axil_bready = 1'b1;
				begin : wait_b_to
					integer b_wait;
					b_wait = 0;
					@(posedge clk);
					while (!s_axil_bvalid) begin
						b_wait = b_wait + 1;
						if (b_wait > 500) begin
							$display("FAIL tb_ttb_job(axi): timeout waiting for s_axil_bvalid (addr=0x%03x)", addr);
							$fatal(1);
						end
						@(posedge clk);
					end
				end
				@(negedge clk);
				s_axil_bready = 1'b0;
			end
		endtask

		task reg_read32;
			input  [11:0] addr;
			output [31:0] data;
			integer dr;
			begin
				if (cfg_rand != 0) begin
					rng_state = rng_next(rng_state);
					dr = rng_state % 5;
				end else begin
					dr = 1;
				end
				@(negedge clk);
				s_axil_araddr  = {4'd0, addr};
				s_axil_arprot  = 3'd0;
				s_axil_arvalid = 1'b1;
				s_axil_rready  = 1'b0;
				@(posedge clk);
				while (!s_axil_arready)
					@(posedge clk);
				@(negedge clk);
				s_axil_arvalid = 1'b0;
				while (dr > 0) begin
					@(posedge clk);
					@(negedge clk);
					dr = dr - 1;
				end
				s_axil_rready = 1'b1;
				@(posedge clk);
				while (!s_axil_rvalid)
					@(posedge clk);
				data = s_axil_rdata;
				@(negedge clk);
				s_axil_rready = 1'b0;
			end
		endtask

		/* Verify AXI4-Lite reset gating across k = -2..7 relative to rst_n release */
		task test_axil_reset_release;
			integer k, wait_c;
			reg [31:0] rback;
			reg aw_acc, w_acc, b_got, ar_acc, r_got;
			begin
				for (k = -2; k <= 7; k = k + 1) begin
					/* Write test at offset k cycles from rst_n release */
					rst_n = 1'b0;
					s_axil_awvalid = 1'b0;
					s_axil_wvalid  = 1'b0;
					s_axil_bready  = 1'b1;
					s_axil_arvalid = 1'b0;
					s_axil_rready  = 1'b1;
					repeat (4) @(posedge clk);

					if (k < 0) begin
						@(negedge clk);
						s_axil_awaddr  = 16'h0008;
						s_axil_wdata   = 32'h1234_5640;
						s_axil_wstrb   = 4'hF;
						s_axil_awvalid = 1'b1;
						s_axil_wvalid  = 1'b1;
						aw_acc = 1'b0;
						w_acc  = 1'b0;
						b_got  = 1'b0;
						for (wait_c = 0; wait_c < -k; wait_c = wait_c + 1) begin
							@(posedge clk);
							if (s_axil_awready || s_axil_wready) begin
								$display("FAIL tb_ttb_job(rst_wr k=%0d): ready asserted during rst_n=0 (aw=%b w=%b)",
									k, s_axil_awready, s_axil_wready);
								$fatal(1);
							end
						end
						@(negedge clk);
						rst_n = 1'b1;
					end else begin
						@(negedge clk);
						rst_n = 1'b1;
						repeat (k) @(posedge clk);
						@(negedge clk);
						s_axil_awaddr  = 16'h0008;
						s_axil_wdata   = 32'h1234_5640;
						s_axil_wstrb   = 4'hF;
						s_axil_awvalid = 1'b1;
						s_axil_wvalid  = 1'b1;
						aw_acc = 1'b0;
						w_acc  = 1'b0;
						b_got  = 1'b0;
					end

					wait_c = 0;
					while ((!aw_acc || !w_acc || !b_got) && wait_c < 32) begin
						@(posedge clk);
						if (!aw_acc && s_axil_awvalid && s_axil_awready) aw_acc = 1'b1;
						if (!w_acc  && s_axil_wvalid  && s_axil_wready)  w_acc  = 1'b1;
						if (s_axil_bvalid && s_axil_bready)              b_got  = 1'b1;
						@(negedge clk);
						if (aw_acc) s_axil_awvalid = 1'b0;
						if (w_acc)  s_axil_wvalid  = 1'b0;
						wait_c = wait_c + 1;
					end
					if (!aw_acc || !w_acc || !b_got) begin
						$display("FAIL tb_ttb_job(rst_wr k=%0d): missing B response (aw=%b w=%b b=%b)",
							k, aw_acc, w_acc, b_got);
						$fatal(1);
					end
					reg_read32(12'h008, rback);
					if (rback !== 32'h1234_5640) begin
						$display("FAIL tb_ttb_job(rst_wr k=%0d): write lost (JOB_LO=0x%08x)", k, rback);
						$fatal(1);
					end

					/* Read test at offset k cycles from rst_n release */
					rst_n = 1'b0;
					s_axil_arvalid = 1'b0;
					s_axil_rready  = 1'b1;
					repeat (4) @(posedge clk);
					if (k < 0) begin
						@(negedge clk);
						s_axil_araddr  = 16'h0014;
						s_axil_arvalid = 1'b1;
						ar_acc = 1'b0;
						r_got  = 1'b0;
						for (wait_c = 0; wait_c < -k; wait_c = wait_c + 1) begin
							@(posedge clk);
							if (s_axil_arready) begin
								$display("FAIL tb_ttb_job(rst_rd k=%0d): arready asserted during rst_n=0", k);
								$fatal(1);
							end
						end
						@(negedge clk);
						rst_n = 1'b1;
					end else begin
						@(negedge clk);
						rst_n = 1'b1;
						repeat (k) @(posedge clk);
						@(negedge clk);
						s_axil_araddr  = 16'h0014;
						s_axil_arvalid = 1'b1;
						ar_acc = 1'b0;
						r_got  = 1'b0;
					end
					wait_c = 0;
					while ((!ar_acc || !r_got) && wait_c < 32) begin
						@(posedge clk);
						if (!ar_acc && s_axil_arvalid && s_axil_arready) ar_acc = 1'b1;
						if (s_axil_rvalid && s_axil_rready)              r_got  = 1'b1;
						@(negedge clk);
						if (ar_acc) s_axil_arvalid = 1'b0;
						wait_c = wait_c + 1;
					end
					if (!ar_acc || !r_got) begin
						$display("FAIL tb_ttb_job(rst_rd k=%0d): missing R response (ar=%b r=%b)",
							k, ar_acc, r_got);
						$fatal(1);
					end
				end
				$display("PASS tb_ttb_job(axil_reset_release k=-2..7)");
			end
		endtask
	end
	endgenerate

	/* Unified register access wrappers */
	task wr_reg;
		input [11:0] addr;
		input [31:0] data;
		begin
			g_dut.reg_write32(addr, data);
		end
	endtask

	task rd_reg;
		input  [11:0] addr;
		output [31:0] data;
		begin
			g_dut.reg_read32(addr, data);
		end
	endtask

	/* Reset DUT and reload clean mini image into memory */
	task reset_and_reload;
		integer k;
		begin
			for (k = 0; k < MEM_SIZE; k = k + 1) begin
				mem_data[k]  = 8'd0;
				mem_valid[k] = 1'b0;
			end
			load_hex_file(in_path, 0);
			rst_n = 1'b0;
			repeat (8) @(posedge clk);
			rst_n = 1'b1;
			repeat (8) @(posedge clk);
		end
	endtask

	/* Run one error-class job and check {result, fault, irq} */
	task run_err_case;
		input string     cname;
		input [63:0]     d_addr;
		input [2:0]      exp_res;
		input [2:0]      exp_flt;
		reg [31:0] ac, st;
		integer    t0;
		begin
			wr_reg(12'h008, d_addr[31:0]);
			wr_reg(12'h00C, d_addr[63:32]);
			wr_reg(12'h000, 32'h0000_0101);
			ac = 32'd0;
			t0 = sim_cyc;
			while (ac == 32'd0) begin
				rd_reg(12'h01C, ac);
				if ((sim_cyc - t0) > 200000) begin
					$display("FAIL tb_ttb_job(errtest %s): timeout waiting for ANSCNT", cname);
					$fatal(1);
				end
			end
			rd_reg(12'h004, st);
			if (st[3:1] !== exp_res || st[6:4] !== exp_flt || st[16] !== 1'b1 || irq !== 1'b1) begin
				$display("FAIL tb_ttb_job(errtest %s): got res=%0d flt=%0d ans=%b irq=%b, exp res=%0d flt=%0d",
					cname, st[3:1], st[6:4], st[16], irq, exp_res, exp_flt);
				$fatal(1);
			end
		end
	endtask

	/* Error-class suite: descriptor, table, ranges, page magic, read/write bus error, REJ, WNAN */
	task run_err_suite;
		integer doff, toff, poff, woff, ioff, ooff, soff, k, t0;
		reg [63:0] tbl_addr, stat_addr, p_addr, w_addr, i_addr, o_addr;
		reg [31:0] ac, st, v32;
		begin
			/* Extract addresses from clean mini descriptor & extent table */
			reset_and_reload();
			doff = int'(desc_addr - MEM_BASE);
			for (k = 0; k < 8; k = k + 1) begin
				stat_addr[k*8 +: 8] = mem_data[doff + 16 + k];
				tbl_addr[k*8 +: 8]  = mem_data[doff + 32 + k];
			end
			toff = int'(tbl_addr - MEM_BASE);
			for (k = 0; k < 8; k = k + 1) begin
				p_addr[k*8 +: 8] = mem_data[toff + 0  + k];
				w_addr[k*8 +: 8] = mem_data[toff + 16 + k];
				i_addr[k*8 +: 8] = mem_data[toff + 32 + k];
				o_addr[k*8 +: 8] = mem_data[toff + 48 + k];
			end
			poff = int'(p_addr - MEM_BASE);
			woff = int'(w_addr - MEM_BASE);
			ioff = int'(i_addr - MEM_BASE);
			ooff = int'(o_addr - MEM_BASE);
			soff = int'(stat_addr - MEM_BASE);

			/* 1. Bad descriptor magic -> {3, 3} */
			mem_data[doff] = mem_data[doff] ^ 8'hFF;
			run_err_case("bad_desc_magic", desc_addr, 3'd3, 3'd3);

			/* 2. Unaligned descriptor address -> {3, 3} */
			reset_and_reload();
			run_err_case("unaligned_desc_addr", desc_addr | 64'd4, 3'd3, 3'd3);

			/* 3. Unaligned table address -> {3, 3} */
			reset_and_reload();
			mem_data[doff + 32] = mem_data[doff + 32] | 8'h04;
			run_err_case("unaligned_table_addr", desc_addr, 3'd3, 3'd3);

			/* 4. PLAN range short (1 page instead of 5) -> {3, 4} */
			reset_and_reload();
			v32 = 32'd8192;
			for (k = 0; k < 4; k = k + 1) mem_data[toff + 8 + k] = v32[k*8 +: 8];
			run_err_case("plan_range_short", desc_addr, 3'd3, 3'd4);

			/* 5. WGT range short (64 B) -> {3, 4} */
			reset_and_reload();
			v32 = 32'd64;
			for (k = 0; k < 4; k = k + 1) mem_data[toff + 24 + k] = v32[k*8 +: 8];
			run_err_case("wgt_range_short", desc_addr, 3'd3, 3'd4);

			/* 6. IN range short (64 B) -> {3, 4} */
			reset_and_reload();
			v32 = 32'd64;
			for (k = 0; k < 4; k = k + 1) mem_data[toff + 40 + k] = v32[k*8 +: 8];
			run_err_case("in_range_short", desc_addr, 3'd3, 3'd4);

			/* 7. OUT range short (64 B) -> {3, 4} */
			reset_and_reload();
			v32 = 32'd64;
			for (k = 0; k < 4; k = k + 1) mem_data[toff + 56 + k] = v32[k*8 +: 8];
			run_err_case("out_range_short", desc_addr, 3'd3, 3'd4);

			/* 8. Bad page magic (word 0 upper 16 bits, bytes 6..7) -> {3, 5} */
			reset_and_reload();
			mem_data[poff + 6] = mem_data[poff + 6] ^ 8'hFF;
			run_err_case("bad_page_magic", desc_addr, 3'd3, 3'd5);

			/* 9. Read bus error (unmapped weight line) -> {3, 2} */
			reset_and_reload();
			for (k = 0; k < 64; k = k + 1) mem_valid[woff + k] = 1'b0;
			run_err_case("read_bus_err", desc_addr, 3'd3, 3'd2);

			/* 10. Write bus error (unmapped status block) -> {3, 2} */
			reset_and_reload();
			for (k = 0; k < 64; k = k + 1) mem_valid[soff + k] = 1'b0;
			run_err_case("write_bus_err", desc_addr, 3'd3, 3'd2);

			/* 11. START while running sets REJ, plus WNAN sticky on NaN weight */
			reset_and_reload();
			for (k = 4096; k < 7744; k = k + 1) mem_data[woff + k] = 8'hFF;
			wr_reg(12'h008, desc_addr[31:0]);
			wr_reg(12'h00C, desc_addr[63:32]);
			wr_reg(12'h000, 32'h0000_0101);
			/* Issue second START while job is busy */
			wr_reg(12'h000, 32'h0000_0101);
			rd_reg(12'h004, st);
			if (st[17] !== 1'b1) begin
				$display("FAIL tb_ttb_job(errtest rej): expected REJ=1 on START while busy (STATUS=0x%08x)", st);
				$fatal(1);
			end
			/* Clear REJ via W1C */
			wr_reg(12'h004, 32'h0002_0000);
			ac = 32'd0;
			t0 = sim_cyc;
			while (ac == 32'd0) begin
				rd_reg(12'h01C, ac);
				if ((sim_cyc - t0) > 200000) begin
					$display("FAIL tb_ttb_job(errtest wnan): timeout waiting for ANSCNT");
					$fatal(1);
				end
			end
			rd_reg(12'h004, st);
			if (st[3:1] !== 3'd0 || st[6:4] !== 3'd0 || st[17] !== 1'b0 || st[22] !== 1'b1) begin
				$display("FAIL tb_ttb_job(errtest wnan): expected res=0 flt=0 rej=0 wnan=1, got STATUS=0x%08x", st);
				$fatal(1);
			end
			if (mem_data[soff + 12][3] !== 1'b1) begin
				$display("FAIL tb_ttb_job(errtest wnan): status block sticky[3] != 1 (0x%02x)", mem_data[soff + 12]);
				$fatal(1);
			end

			/* Suppress unused warnings on ioff/ooff */
			if (ioff < 0 || ooff < 0) $display("unexpected");
			$display("PASS tb_ttb_job(errtest dut=%0s: 11 error/rej/wnan cases)", (USE_AXI != 0) ? "axi" : "core");
		end
	endtask

	/* Main test sequence */
	integer i;
	integer poll_cyc;
	reg [31:0] rval, stat_val, info0, info1, info9;
	reg [31:0] cyc_lo, cyc_hi, bub_lo, bub_hi, wmin_v, imin_v;
	integer checked_bytes;
	integer mismatch_bytes;
	reg [63:0] first_bad_addr;
	reg [7:0]  first_bad_exp, first_bad_got;

	initial begin
		for (i = 0; i < MEM_SIZE; i = i + 1) begin
			mem_data[i]  = 8'd0;
			mem_valid[i] = 1'b0;
			exp_data[i]  = 8'd0;
			exp_valid[i] = 1'b0;
			mask_data[i] = 8'd0;
		end

		cfg_lat     = 10;
		cfg_rdy_n   = 1;
		cfg_rdy_d   = 1;
		cfg_rand    = 0;
		cfg_seed    = 1;
		cfg_lat_min = 1;
		cfg_lat_max = 60;
		cfg_rdy_pct = 50;
		cfg_max_cyc     = 5000000;
		cfg_tail_pages  = 0;
		cfg_tail_wlines = 0;
		desc_addr       = 64'd0;
		desc_addr2      = 64'd0;
		has_trace       = 1'b0;
		has_tokens      = 1'b0;
		has_job2        = 1'b0;

		if (!$value$plusargs("lat=%d", cfg_lat))         cfg_lat = 10;
		if (!$value$plusargs("rdy_n=%d", cfg_rdy_n))     cfg_rdy_n = 1;
		if (!$value$plusargs("rdy_d=%d", cfg_rdy_d))     cfg_rdy_d = 1;
		if (!$value$plusargs("rand=%d", cfg_rand))       cfg_rand = 0;
		if (!$value$plusargs("seed=%d", cfg_seed))       cfg_seed = 1;
		if (!$value$plusargs("lat_min=%d", cfg_lat_min)) cfg_lat_min = 1;
		if (!$value$plusargs("lat_max=%d", cfg_lat_max)) cfg_lat_max = 60;
		if (!$value$plusargs("rdy_pct=%d", cfg_rdy_pct)) cfg_rdy_pct = 50;
		if (!$value$plusargs("max_cyc=%d", cfg_max_cyc)) cfg_max_cyc = 5000000;
		if (!$value$plusargs("tail_pages=%d", cfg_tail_pages))   cfg_tail_pages = 0;
		if (!$value$plusargs("tail_wlines=%d", cfg_tail_wlines)) cfg_tail_wlines = 0;

		if (cfg_seed == 0) cfg_seed = 1;
		rng_state = cfg_seed;

		if ($value$plusargs("dir=%s", job_dir)) begin
			in_path   = {job_dir, "/in.hex"};
			exp_path  = {job_dir, "/expect.hex"};
			mask_path = {job_dir, "/mask.hex"};
			load_job_txt({job_dir, "/job.txt"}, desc_addr);
		end
		if ($value$plusargs("dir2=%s", job_dir2)) begin
			has_job2 = 1'b1;
			load_job_txt({job_dir2, "/job.txt"}, desc_addr2);
		end
		if ($value$plusargs("in=%s", in_path))         ;
		if ($value$plusargs("expect=%s", exp_path))    ;
		if ($value$plusargs("mask=%s", mask_path))     ;
		if ($value$plusargs("desc=%h", desc_addr))     ;

		if (desc_addr == 64'd0) begin
			$display("FAIL tb_ttb_job: missing +dir=<job_dir> or +desc=<hex>");
			$fatal(1);
		end

		if ($value$plusargs("trace=%s", trace_path)) begin
			trace_fd = $fopen(trace_path, "w");
			if (trace_fd == 0) begin
				$display("FAIL tb_ttb_job: cannot open trace file %0s", trace_path);
				$fatal(1);
			end
			has_trace = 1'b1;
		end

		if ($value$plusargs("tokens=%s", tok_path)) begin
			tok_fd = $fopen(tok_path, "w");
			if (tok_fd == 0) begin
				$display("FAIL tb_ttb_job: cannot open tokens file %0s", tok_path);
				$fatal(1);
			end
			has_tokens = 1'b1;
		end

		load_hex_file(in_path,   0);
		load_hex_file(exp_path,  1);
		load_hex_file(mask_path, 2);
		if (cfg_tail_pages > 0 || cfg_tail_wlines > 0)
			append_trailing_extents(desc_addr, cfg_tail_pages, cfg_tail_wlines);

		/* Optional error-class suite */
		if ($test$plusargs("errtest")) begin
			run_err_suite();
			$finish;
		end

		/* Optional AXI4-Lite reset-release test (k = -2..7) */
		if (USE_AXI != 0 && $test$plusargs("rsttest"))
			g_dut.test_axil_reset_release();

		/* Reset sequence */
		rst_n = 1'b0;
		repeat (8) @(posedge clk);
		rst_n = 1'b1;
		repeat (8) @(posedge clk);

		/* Check TTB_INFO basic configuration */
		wr_reg(12'h010, 32'd0); rd_reg(12'h014, info0);
		wr_reg(12'h010, 32'd1); rd_reg(12'h014, info1);
		wr_reg(12'h010, 32'd9); rd_reg(12'h014, info9);
		if (info0 !== 32'd1 || info1 !== SA_C[31:0] || info9 !== SA_FIFO_BYTES[31:0]) begin
			$display("FAIL tb_ttb_job: TTB_INFO mismatch ver=%0d C=%0d FIFO=%0d", info0, info1, info9);
			$fatal(1);
		end

		/* Program descriptor address and start job with IE_ANS=1 */
		wr_reg(12'h008, desc_addr[31:0]);
		wr_reg(12'h00C, desc_addr[63:32]);
		wr_reg(12'h000, 32'h0000_0101);

		/* Poll TTB_ANSCNT until >= 1 */
		rval = 32'd0;
		poll_cyc = 0;
		while (rval == 32'd0) begin
			rd_reg(12'h01C, rval);
			poll_cyc = poll_cyc + 1;
			if (sim_cyc > cfg_max_cyc) begin
				$display("FAIL tb_ttb_job: timeout at sim_cyc=%0d", sim_cyc);
				$fatal(1);
			end
		end

		/* Check memory immediately upon ANSCNT==1 (before reading INFO counters) */
		checked_bytes  = 0;
		mismatch_bytes = 0;
		first_bad_addr = 64'd0;
		first_bad_exp  = 8'd0;
		first_bad_got  = 8'd0;
		for (i = 0; i < MEM_SIZE; i = i + 1) begin
			if (exp_valid[i] && mask_data[i] == 8'hFF) begin
				checked_bytes = checked_bytes + 1;
				if (mem_data[i] !== exp_data[i]) begin
					if (mismatch_bytes == 0) begin
						first_bad_addr = MEM_BASE + {32'd0, i};
						first_bad_exp  = exp_data[i];
						first_bad_got  = mem_data[i];
					end
					mismatch_bytes = mismatch_bytes + 1;
				end
			end
		end

		/* Check status and IRQ */
		rd_reg(12'h004, stat_val);
		if (stat_val[0] !== 1'b0 || stat_val[3:1] !== 3'd0 || stat_val[6:4] !== 3'd0 || stat_val[16] !== 1'b1) begin
			$display("FAIL tb_ttb_job: bad TTB_STATUS=0x%08x (busy=%b res=%0d fault=%0d ans=%b)",
				stat_val, stat_val[0], stat_val[3:1], stat_val[6:4], stat_val[16]);
			$fatal(1);
		end
		if (irq !== 1'b1) begin
			$display("FAIL tb_ttb_job: expected irq=1 when ANS=1 and IE_ANS=1");
			$fatal(1);
		end

		/* Read performance counters */
		wr_reg(12'h010, 32'd32); rd_reg(12'h014, cyc_lo);
		wr_reg(12'h010, 32'd33); rd_reg(12'h014, cyc_hi);
		wr_reg(12'h010, 32'd34); rd_reg(12'h014, bub_lo);
		wr_reg(12'h010, 32'd35); rd_reg(12'h014, bub_hi);
		wr_reg(12'h010, 32'd36); rd_reg(12'h014, wmin_v);
		wr_reg(12'h010, 32'd37); rd_reg(12'h014, imin_v);

		if (has_trace)  $fclose(trace_fd);
		if (has_tokens) $fclose(tok_fd);

		if (mismatch_bytes != 0) begin
			$display("FAIL tb_ttb_job(dut=%0s,S=%0d): %0d/%0d bytes mismatched (first @0x%08x exp=0x%02x got=0x%02x)",
				(USE_AXI != 0) ? "axi" : "core", SA_FIFO_BYTES, mismatch_bytes, checked_bytes,
				first_bad_addr, first_bad_exp, first_bad_got);
			$fatal(1);
		end

		$display("PASS tb_ttb_job(dut=%0s,S=%0d,lat=%0d,rdy=%0d/%0d,rand=%0d): %0d bytes exact, cycles=%0d bubbles=%0d tokens=%0d wmin=%0d imin=%0d",
			(USE_AXI != 0) ? "axi" : "core", SA_FIFO_BYTES, cfg_lat, cfg_rdy_n, cfg_rdy_d, cfg_rand,
			checked_bytes, {cyc_hi, cyc_lo}, {bub_hi, bub_lo}, tok_count, wmin_v, imin_v);

		/* Optional back-to-back 2nd job without reset */
		if (has_job2) begin
			/* Clear ANS sticky bit via W1C */
			wr_reg(12'h004, 32'h0001_0000);
			/* Reload memory image for job 2 */
			for (i = 0; i < MEM_SIZE; i = i + 1) begin
				mem_data[i]  = 8'd0;
				mem_valid[i] = 1'b0;
				exp_data[i]  = 8'd0;
				exp_valid[i] = 1'b0;
				mask_data[i] = 8'd0;
			end
			load_hex_file({job_dir2, "/in.hex"},     0);
			load_hex_file({job_dir2, "/expect.hex"}, 1);
			load_hex_file({job_dir2, "/mask.hex"},   2);

			/* Start job 2 without resetting DUT */
			wr_reg(12'h008, desc_addr2[31:0]);
			wr_reg(12'h00C, desc_addr2[63:32]);
			wr_reg(12'h000, 32'h0000_0101);

			rval = 32'd0;
			while (rval < 32'd2) begin
				rd_reg(12'h01C, rval);
				if (sim_cyc > cfg_max_cyc) begin
					$display("FAIL tb_ttb_job(job2): timeout at sim_cyc=%0d", sim_cyc);
					$fatal(1);
				end
			end

			rd_reg(12'h004, stat_val);
			if (stat_val[0] !== 1'b0 || stat_val[3:1] !== 3'd0 || stat_val[6:4] !== 3'd0 || stat_val[16] !== 1'b1) begin
				$display("FAIL tb_ttb_job(job2): bad TTB_STATUS=0x%08x", stat_val);
				$fatal(1);
			end

			wr_reg(12'h010, 32'd32); rd_reg(12'h014, cyc_lo);
			wr_reg(12'h010, 32'd33); rd_reg(12'h014, cyc_hi);
			wr_reg(12'h010, 32'd34); rd_reg(12'h014, bub_lo);
			wr_reg(12'h010, 32'd35); rd_reg(12'h014, bub_hi);
			wr_reg(12'h010, 32'd36); rd_reg(12'h014, wmin_v);
			wr_reg(12'h010, 32'd37); rd_reg(12'h014, imin_v);

			checked_bytes  = 0;
			mismatch_bytes = 0;
			for (i = 0; i < MEM_SIZE; i = i + 1) begin
				if (exp_valid[i] && mask_data[i] == 8'hFF) begin
					checked_bytes = checked_bytes + 1;
					if (mem_data[i] !== exp_data[i]) begin
						if (mismatch_bytes == 0) begin
							first_bad_addr = MEM_BASE + {32'd0, i};
							first_bad_exp  = exp_data[i];
							first_bad_got  = mem_data[i];
						end
						mismatch_bytes = mismatch_bytes + 1;
					end
				end
			end

			if (mismatch_bytes != 0) begin
				$display("FAIL tb_ttb_job(job2,dut=%0s): %0d/%0d bytes mismatched (first @0x%08x exp=0x%02x got=0x%02x)",
					(USE_AXI != 0) ? "axi" : "core", mismatch_bytes, checked_bytes,
					first_bad_addr, first_bad_exp, first_bad_got);
				$fatal(1);
			end

			$display("PASS tb_ttb_job(job2,dut=%0s,S=%0d,tail=%0dp/%0dw): %0d bytes exact, cycles=%0d bubbles=%0d wmin=%0d imin=%0d",
				(USE_AXI != 0) ? "axi" : "core", SA_FIFO_BYTES, cfg_tail_pages, cfg_tail_wlines,
				checked_bytes, {cyc_hi, cyc_lo}, {bub_hi, bub_lo}, wmin_v, imin_v);
		end

		$finish;
	end
endmodule

`default_nettype wire
