/*
 * Lumiere GPU
 * Copyright (C) 2026 Awe Morris
 *
 * SPDX-License-Identifier: Zlib
 */

/*
 * ttb_job: minimal single-job controller for descriptor validation,
 * extent table loading, run monitoring, drain/flush, and status writeback.
 */

`timescale 1ns / 1ps
`default_nettype none

module ttb_job #(
	parameter TTB_AW         = 36,
	parameter TTB_LINE       = 64,
	parameter TTB_PAGE_W     = 1024,
	parameter SA_FIFO_BYTES  = 1024,
	parameter SA_IFIFO_BYTES = 512,
	parameter PLAN_OVERHEAD  = 4321
) (
	input  wire                  clk,
	input  wire                  rst_n,

	/* Register interface */
	input  wire                  req,
	input  wire [63:0]           req_addr,
	output wire                  busy,
	output reg                   ans_valid,
	output reg  [2:0]            ans_result,
	output reg  [2:0]            ans_fault,
	output wire [3:0]            sticky_ev,

	output wire [63:0]           info_cycles,
	output wire [63:0]           info_bubbles,
	output wire [15:0]           info_wmin,
	output wire [15:0]           info_imin,
	output wire [63:0]           info_plan_pos,
	output wire [63:0]           info_sat_pos,
	output wire [63:0]           info_fault_addr,

	/* DMA job memory port */
	output reg                   j_valid,
	input  wire                  j_ready,
	output reg                   j_write,
	output reg  [TTB_AW-7:0]     j_line,
	output reg  [511:0]          j_wdata,
	input  wire                  j_done,
	input  wire [511:0]          j_data,
	input  wire                  j_error,

	/* DMA stream configuration and control */
	output reg                   dma_go,
	output reg  [TTB_AW-7:0]     plan_line,
	output reg  [25:0]           plan_nline,
	output reg  [TTB_AW-7:0]     wgt_line,
	output reg  [25:0]           wgt_nline,
	output reg  [TTB_AW-7:0]     in_line,
	output reg  [25:0]           in_nline,
	output reg  [TTB_AW-7:0]     out_line,
	output reg  [25:0]           out_nline,
	output reg                   end_read,
	output reg                   end_out,
	input  wire                  dma_idle,
	input  wire                  dma_err,
	input  wire                  dma_err_range,

	/* Sequencer control and status */
	output reg                   seq_start,
	output reg                   seq_stop,
	input  wire [31:0]           seq_ntok,
	input  wire                  seq_chk_on,
	input  wire                  seq_done,
	input  wire                  seq_bad,
	input  wire                  seq_short,
	input  wire [47:0]           seq_n_cyc,
	input  wire [47:0]           seq_n_bub,

	/* Loader and array status */
	output wire                  flush,
	input  wire                  ld_err,
	input  wire                  ld_rng,
	input  wire                  wnan,
	input  wire                  t_err_o,
	input  wire [3:0]            t_stat_o,

	/* FIFO occupancy monitoring */
	input  wire [15:0]           wf_cnt,
	input  wire                  wf_done,
	input  wire                  wf_pop_en,
	input  wire [15:0]           if_cnt,
	input  wire                  if_done,
	input  wire                  if_pop_en
);
	localparam integer LINE_AW        = TTB_AW - 6;
	localparam integer PAGE_BYTES     = TTB_PAGE_W * 8;
	localparam integer PAGE_BYTE_LOG2 = $clog2(PAGE_BYTES);
	localparam integer PAGE_POW2_CHK  = (1 << PAGE_BYTE_LOG2);

	generate
		if ((TTB_AW < 16 || TTB_AW > 63) ||
		    (TTB_LINE != 64) ||
		    (TTB_PAGE_W < 16) ||
		    (PAGE_POW2_CHK != PAGE_BYTES)) begin : g_bad_param
			ttb_invalid_job_param u_invalid_job_param();
		end
	endgenerate

	localparam [31:0] DESC_MAGIC = 32'h4A425454;
	localparam [31:0] STAT_MAGIC = 32'h53425454;
	localparam [15:0] DESC_VER   = 16'd1;

	localparam [31:0] ST_READY   = 32'd1;
	localparam [31:0] ST_RUNNING = 32'd2;
	localparam [31:0] ST_DONE    = 32'd3;

	localparam [2:0] RES_OK      = 3'd0;
	localparam [2:0] RES_NOTRDY  = 3'd1;
	localparam [2:0] RES_FAULT   = 3'd3;

	localparam [2:0] FK_NONE     = 3'd0;
	localparam [2:0] FK_BUS      = 3'd2;
	localparam [2:0] FK_DESC     = 3'd3;
	localparam [2:0] FK_RANGE    = 3'd4;
	localparam [2:0] FK_PLAN     = 3'd5;

	localparam [3:0] S_IDLE      = 4'd0;
	localparam [3:0] S_RD_DESC   = 4'd1;
	localparam [3:0] S_WR_RUN    = 4'd2;
	localparam [3:0] S_RD_TBL    = 4'd3;
	localparam [3:0] S_START     = 4'd4;
	localparam [3:0] S_RUN       = 4'd5;
	localparam [3:0] S_WAIT_RD   = 4'd6;
	localparam [3:0] S_WAIT_OUT  = 4'd7;
	localparam [3:0] S_FLUSH     = 4'd8;
	localparam [3:0] S_WR_STAT   = 4'd9;
	localparam [3:0] S_WR_DONE   = 4'd10;
	localparam [3:0] S_HALT_ERR  = 4'd11;

	reg [3:0]          r_state;
	reg [63:0]         r_desc_addr;
	reg [511:0]        r_desc_line;
	reg [LINE_AW-1:0]  r_status_line;
	reg [LINE_AW-1:0]  r_table_line;
	reg                r_has_plan;
	reg                r_has_wgt;
	reg                r_has_in;
	reg                r_has_out;
	reg [3:0]          r_flush_sh;

	reg [3:0]          r_sticky;
	reg [63:0]         r_cycles;
	reg [63:0]         r_bubbles;
	reg [15:0]         r_wmin;
	reg [15:0]         r_imin;
	reg [63:0]         r_plan_pos;
	reg [63:0]         r_sat_pos;
	reg [63:0]         r_fault_addr;

	/* Descriptor field decode from j_data */
	wire [31:0] d_magic       = j_data[31:0];
	wire [15:0] d_ver         = j_data[47:32];
	wire [31:0] d_state       = j_data[95:64];
	wire [63:0] d_status_addr = j_data[191:128];
	wire [63:0] d_table_addr  = j_data[319:256];
	wire [15:0] d_n_plan      = j_data[335:320];
	wire [15:0] d_n_wgt       = j_data[351:336];
	wire [15:0] d_n_in        = j_data[367:352];
	wire [15:0] d_n_out       = j_data[383:368];

	wire d_bad_magic = (d_magic != DESC_MAGIC) || (d_ver != DESC_VER);
	wire d_not_ready = (d_state != ST_READY);
	wire d_bad_addrs = (d_status_addr[5:0] != 6'd0) ||
	                   (|d_status_addr[63:TTB_AW]) ||
	                   (d_table_addr[5:0] != 6'd0) ||
	                   (|d_table_addr[63:TTB_AW]);
	wire d_bad_nrows = (d_n_plan > 16'd1) || (d_n_wgt > 16'd1) ||
	                   (d_n_in > 16'd1) || (d_n_out > 16'd1) ||
	                   (d_n_plan == 16'd0);

	/* Extent table row unpack from j_data (4 slots of 128 bits) */
	wire [127:0] slot0 = j_data[127:0];
	wire [127:0] slot1 = j_data[255:128];
	wire [127:0] slot2 = j_data[383:256];
	wire [127:0] slot3 = j_data[511:384];

	wire [1:0] idx_w = {1'b0, r_has_plan};
	wire [1:0] idx_i = (r_has_plan && r_has_wgt) ? 2'd2 :
	                   (r_has_plan || r_has_wgt) ? 2'd1 : 2'd0;
	wire [1:0] idx_o = (r_has_plan && r_has_wgt && r_has_in) ? 2'd3 :
	                   ((r_has_plan && r_has_wgt) ||
	                    (r_has_plan && r_has_in) ||
	                    (r_has_wgt && r_has_in)) ? 2'd2 :
	                   (r_has_plan || r_has_wgt || r_has_in) ? 2'd1 : 2'd0;

	wire [127:0] row_p = slot0;
	wire [127:0] row_w = (idx_w == 2'd0) ? slot0 : slot1;
	wire [127:0] row_i = (idx_i == 2'd0) ? slot0 :
	                     (idx_i == 2'd1) ? slot1 : slot2;
	wire [127:0] row_o = (idx_o == 2'd0) ? slot0 :
	                     (idx_o == 2'd1) ? slot1 :
	                     (idx_o == 2'd2) ? slot2 : slot3;

	wire [63:0] rp_addr  = row_p[63:0];
	wire [31:0] rp_bytes = row_p[95:64];
	wire [7:0]  rp_kind  = row_p[103:96];

	wire [63:0] rw_addr  = row_w[63:0];
	wire [31:0] rw_bytes = row_w[95:64];
	wire [7:0]  rw_kind  = row_w[103:96];

	wire [63:0] ri_addr  = row_i[63:0];
	wire [31:0] ri_bytes = row_i[95:64];
	wire [7:0]  ri_kind  = row_i[103:96];

	wire [63:0] ro_addr  = row_o[63:0];
	wire [31:0] ro_bytes = row_o[95:64];
	wire [7:0]  ro_kind  = row_o[103:96];

	wire rp_bad = r_has_plan && ((rp_kind != 8'd0) ||
	                             (rp_addr[5:0] != 6'd0) ||
	                             (|rp_addr[63:TTB_AW]) ||
	                             (rp_bytes[PAGE_BYTE_LOG2-1:0] != {PAGE_BYTE_LOG2{1'b0}}) ||
	                             (rp_bytes == 32'd0));
	wire rw_bad = r_has_wgt && ((rw_kind != 8'd1) ||
	                            (rw_addr[5:0] != 6'd0) ||
	                            (|rw_addr[63:TTB_AW]) ||
	                            (rw_bytes[5:0] != 6'd0));
	wire ri_bad = r_has_in && ((ri_kind != 8'd2) ||
	                           (ri_addr[5:0] != 6'd0) ||
	                           (|ri_addr[63:TTB_AW]) ||
	                           (ri_bytes[5:0] != 6'd0));
	wire ro_bad = r_has_out && ((ro_kind != 8'd3) ||
	                            (ro_addr[5:0] != 6'd0) ||
	                            (|ro_addr[63:TTB_AW]) ||
	                            (ro_bytes[5:0] != 6'd0));
	wire tbl_bad = rp_bad || rw_bad || ri_bad || ro_bad;

	/* Plan position: (seq_n_cyc - seq_n_bub) - (PLAN_OVERHEAD + 1) */
	localparam integer PLAN_POS_SUB_INT = PLAN_OVERHEAD + 1;
	localparam [47:0]  PLAN_POS_SUB     = {16'd0, PLAN_POS_SUB_INT[31:0]};

	wire [47:0] tot_toks;
	wire        tot_toks_bo;
	am_sub #(.W(48)) u_tot_toks (
		.a(seq_n_cyc), .b(seq_n_bub), .bi(1'b0), .d(tot_toks), .bo(tot_toks_bo)
	);

	wire [47:0] plan_pos_calc;
	wire        plan_pos_bo;
	am_sub #(.W(48)) u_plan_pos (
		.a(tot_toks), .b(PLAN_POS_SUB), .bi(1'b0), .d(plan_pos_calc), .bo(plan_pos_bo)
	);

	/* Status block builder */
	wire [511:0] stat_block = {
		64'd0,
		64'd0,
		r_plan_pos,
		64'd0,
		r_bubbles,
		r_cycles,
		{28'd0, r_sticky},
		32'd0,
		32'd0,
		STAT_MAGIC
	};

	wire in_run = (r_state == S_RUN);
	wire [3:0] cur_sticky_ev = in_run ? {wnan, seq_chk_on ? t_stat_o[2:0] : 3'b000} : 4'b0000;

	wire err_plan_now  = seq_bad || ld_err || (seq_chk_on && t_err_o);
	wire err_range_now = seq_short || ld_rng || dma_err_range;
	wire err_bus_now   = dma_err;

	wire req_bad_addr = (req_addr[5:0] != 6'd0) || (|req_addr[63:TTB_AW]);

	always @(posedge clk or negedge rst_n) begin
		if (!rst_n) begin
			r_state       <= S_IDLE;
			r_desc_addr   <= 64'd0;
			r_status_line <= {LINE_AW{1'b0}};
			r_table_line  <= {LINE_AW{1'b0}};
			r_has_plan    <= 1'b0;
			r_has_wgt     <= 1'b0;
			r_has_in      <= 1'b0;
			r_has_out     <= 1'b0;
			r_flush_sh    <= 4'b0000;

			r_sticky      <= 4'b0000;
			r_cycles      <= 64'd0;
			r_bubbles     <= 64'd0;
			r_wmin        <= SA_FIFO_BYTES[15:0];
			r_imin        <= SA_IFIFO_BYTES[15:0];
			r_plan_pos    <= 64'd0;
			r_sat_pos     <= 64'd0;
			r_fault_addr  <= 64'd0;

			ans_valid     <= 1'b0;
			ans_result    <= RES_OK;
			ans_fault     <= FK_NONE;

			j_valid       <= 1'b0;
			j_write       <= 1'b0;
			j_line        <= {LINE_AW{1'b0}};

			dma_go        <= 1'b0;
			plan_line     <= {LINE_AW{1'b0}};
			plan_nline    <= 26'd0;
			wgt_line      <= {LINE_AW{1'b0}};
			wgt_nline     <= 26'd0;
			in_line       <= {LINE_AW{1'b0}};
			in_nline      <= 26'd0;
			out_line      <= {LINE_AW{1'b0}};
			out_nline     <= 26'd0;
			end_read      <= 1'b0;
			end_out       <= 1'b0;

			seq_start     <= 1'b0;
			seq_stop      <= 1'b0;
		end else begin
			ans_valid <= 1'b0;
			dma_go    <= 1'b0;
			seq_start <= 1'b0;

			if (j_valid && j_ready)
				j_valid <= 1'b0;

			case (r_state)
			S_IDLE: begin
				end_out <= 1'b0;
				if (req) begin
					r_desc_addr  <= req_addr;
					r_sticky     <= 4'b0000;
					r_cycles     <= 64'd0;
					r_bubbles    <= 64'd0;
					r_wmin       <= SA_FIFO_BYTES[15:0];
					r_imin       <= SA_IFIFO_BYTES[15:0];
					r_plan_pos   <= 64'd0;
					r_sat_pos    <= 64'd0;
					r_fault_addr <= 64'd0;
					if (req_bad_addr) begin
						ans_valid  <= 1'b1;
						ans_result <= RES_FAULT;
						ans_fault  <= FK_DESC;
						seq_stop   <= 1'b1;
						end_read   <= 1'b1;
						r_state    <= S_HALT_ERR;
					end else begin
						j_valid <= 1'b1;
						j_write <= 1'b0;
						j_line  <= req_addr[TTB_AW-1:6];
						r_state <= S_RD_DESC;
					end
				end
			end

			S_RD_DESC: begin
				if (j_done) begin
					if (j_error) begin
						ans_valid    <= 1'b1;
						ans_result   <= RES_FAULT;
						ans_fault    <= FK_BUS;
						r_fault_addr <= {r_desc_addr[63:6], 6'd0};
						seq_stop     <= 1'b1;
						end_read     <= 1'b1;
						r_state      <= S_HALT_ERR;
					end else if (d_bad_magic) begin
						ans_valid  <= 1'b1;
						ans_result <= RES_FAULT;
						ans_fault  <= FK_DESC;
						seq_stop   <= 1'b1;
						end_read   <= 1'b1;
						r_state    <= S_HALT_ERR;
					end else if (d_not_ready) begin
						ans_valid  <= 1'b1;
						ans_result <= RES_NOTRDY;
						ans_fault  <= FK_NONE;
						r_state    <= S_IDLE;
					end else if (d_bad_addrs) begin
						ans_valid  <= 1'b1;
						ans_result <= RES_FAULT;
						ans_fault  <= FK_DESC;
						seq_stop   <= 1'b1;
						end_read   <= 1'b1;
						r_state    <= S_HALT_ERR;
					end else if (d_bad_nrows) begin
						ans_valid  <= 1'b1;
						ans_result <= RES_FAULT;
						ans_fault  <= FK_RANGE;
						seq_stop   <= 1'b1;
						end_read   <= 1'b1;
						r_state    <= S_HALT_ERR;
					end else begin
						r_status_line <= d_status_addr[TTB_AW-1:6];
						r_table_line  <= d_table_addr[TTB_AW-1:6];
						r_has_plan    <= d_n_plan[0];
						r_has_wgt     <= d_n_wgt[0];
						r_has_in      <= d_n_in[0];
						r_has_out     <= d_n_out[0];
						j_valid       <= 1'b1;
						j_write       <= 1'b1;
						j_line        <= r_desc_addr[TTB_AW-1:6];
						r_state       <= S_WR_RUN;
					end
				end
			end

			S_WR_RUN: begin
				if (j_done) begin
					if (j_error) begin
						ans_valid    <= 1'b1;
						ans_result   <= RES_FAULT;
						ans_fault    <= FK_BUS;
						r_fault_addr <= {r_desc_addr[63:6], 6'd0};
						seq_stop     <= 1'b1;
						end_read     <= 1'b1;
						r_state      <= S_HALT_ERR;
					end else begin
						j_valid <= 1'b1;
						j_write <= 1'b0;
						j_line  <= r_table_line;
						r_state <= S_RD_TBL;
					end
				end
			end

			S_RD_TBL: begin
				if (j_done) begin
					if (j_error) begin
						ans_valid    <= 1'b1;
						ans_result   <= RES_FAULT;
						ans_fault    <= FK_BUS;
						r_fault_addr <= {{(64-TTB_AW){1'b0}}, r_table_line, 6'd0};
						seq_stop     <= 1'b1;
						end_read     <= 1'b1;
						r_state      <= S_HALT_ERR;
					end else if (tbl_bad) begin
						ans_valid  <= 1'b1;
						ans_result <= RES_FAULT;
						ans_fault  <= FK_RANGE;
						seq_stop   <= 1'b1;
						end_read   <= 1'b1;
						r_state    <= S_HALT_ERR;
					end else begin
						plan_line  <= r_has_plan ? rp_addr[TTB_AW-1:6] : {LINE_AW{1'b0}};
						plan_nline <= r_has_plan ? rp_bytes[31:6]      : 26'd0;
						wgt_line   <= r_has_wgt  ? rw_addr[TTB_AW-1:6] : {LINE_AW{1'b0}};
						wgt_nline  <= r_has_wgt  ? rw_bytes[31:6]      : 26'd0;
						in_line    <= r_has_in   ? ri_addr[TTB_AW-1:6] : {LINE_AW{1'b0}};
						in_nline   <= r_has_in   ? ri_bytes[31:6]      : 26'd0;
						out_line   <= r_has_out  ? ro_addr[TTB_AW-1:6] : {LINE_AW{1'b0}};
						out_nline  <= r_has_out  ? ro_bytes[31:6]      : 26'd0;
						r_state    <= S_START;
					end
				end
			end

			S_START: begin
				dma_go    <= 1'b1;
				seq_start <= 1'b1;
				r_state   <= S_RUN;
			end

			S_RUN: begin
				if (dma_go) begin
					/* Hold end_read=1 during go cycle, release on the next cycle; ignore stale done/err */
					end_read <= 1'b0;
				end else begin
					r_sticky <= r_sticky | cur_sticky_ev;
					if (!wf_done && wf_pop_en && (wf_cnt < r_wmin))
						r_wmin <= wf_cnt;
					if (!if_done && if_pop_en && (if_cnt < r_imin))
						r_imin <= if_cnt;

					if (err_plan_now) begin
						ans_valid  <= 1'b1;
						ans_result <= RES_FAULT;
						ans_fault  <= FK_PLAN;
						seq_stop   <= 1'b1;
						end_read   <= 1'b1;
						r_state    <= S_HALT_ERR;
					end else if (err_range_now) begin
						ans_valid  <= 1'b1;
						ans_result <= RES_FAULT;
						ans_fault  <= FK_RANGE;
						seq_stop   <= 1'b1;
						end_read   <= 1'b1;
						r_state    <= S_HALT_ERR;
					end else if (err_bus_now) begin
						ans_valid  <= 1'b1;
						ans_result <= RES_FAULT;
						ans_fault  <= FK_BUS;
						seq_stop   <= 1'b1;
						end_read   <= 1'b1;
						r_state    <= S_HALT_ERR;
					end else if (seq_done) begin
						r_cycles   <= {16'd0, seq_n_cyc};
						r_bubbles  <= {16'd0, seq_n_bub};
						r_plan_pos <= plan_pos_bo ? 64'd0 : {16'd0, plan_pos_calc};
						end_read   <= 1'b1;
						r_state    <= S_WAIT_RD;
					end
				end
			end

			S_WAIT_RD: begin
				if (ld_err) begin
					ans_valid  <= 1'b1;
					ans_result <= RES_FAULT;
					ans_fault  <= FK_PLAN;
					seq_stop   <= 1'b1;
					r_state    <= S_HALT_ERR;
				end else if (ld_rng || dma_err_range) begin
					ans_valid  <= 1'b1;
					ans_result <= RES_FAULT;
					ans_fault  <= FK_RANGE;
					seq_stop   <= 1'b1;
					r_state    <= S_HALT_ERR;
				end else if (dma_err) begin
					ans_valid  <= 1'b1;
					ans_result <= RES_FAULT;
					ans_fault  <= FK_BUS;
					seq_stop   <= 1'b1;
					r_state    <= S_HALT_ERR;
				end else if (dma_idle) begin
					end_out <= 1'b1;
					r_state <= S_WAIT_OUT;
				end
			end

			S_WAIT_OUT: begin
				if (dma_err_range) begin
					ans_valid  <= 1'b1;
					ans_result <= RES_FAULT;
					ans_fault  <= FK_RANGE;
					seq_stop   <= 1'b1;
					end_out    <= 1'b0;
					r_state    <= S_HALT_ERR;
				end else if (dma_err) begin
					ans_valid  <= 1'b1;
					ans_result <= RES_FAULT;
					ans_fault  <= FK_BUS;
					seq_stop   <= 1'b1;
					end_out    <= 1'b0;
					r_state    <= S_HALT_ERR;
				end else if (dma_idle) begin
					end_out    <= 1'b0;
					r_flush_sh <= 4'b1111;
					r_state    <= S_FLUSH;
				end
			end

			S_FLUSH: begin
				r_flush_sh <= {r_flush_sh[2:0], 1'b0};
				if (r_flush_sh == 4'b1000) begin
					j_valid <= 1'b1;
					j_write <= 1'b1;
					j_line  <= r_status_line;
					r_state <= S_WR_STAT;
				end
			end

			S_WR_STAT: begin
				if (j_done) begin
					if (j_error) begin
						ans_valid    <= 1'b1;
						ans_result   <= RES_FAULT;
						ans_fault    <= FK_BUS;
						r_fault_addr <= {{(64-TTB_AW){1'b0}}, r_status_line, 6'd0};
						seq_stop     <= 1'b1;
						end_read     <= 1'b1;
						r_state      <= S_HALT_ERR;
					end else begin
						j_valid <= 1'b1;
						j_write <= 1'b1;
						j_line  <= r_desc_addr[TTB_AW-1:6];
						r_state <= S_WR_DONE;
					end
				end
			end

			S_WR_DONE: begin
				if (j_done) begin
					if (j_error) begin
						ans_valid    <= 1'b1;
						ans_result   <= RES_FAULT;
						ans_fault    <= FK_BUS;
						r_fault_addr <= {r_desc_addr[63:6], 6'd0};
						seq_stop     <= 1'b1;
						end_read     <= 1'b1;
						r_state      <= S_HALT_ERR;
					end else begin
						ans_valid  <= 1'b1;
						ans_result <= RES_OK;
						ans_fault  <= FK_NONE;
						r_state    <= S_IDLE;
					end
				end
			end

			S_HALT_ERR: begin
				seq_stop <= 1'b1;
				end_read <= 1'b1;
			end

			default: r_state <= S_IDLE;
			endcase
		end
	end

	/* Data registers without reset */
	always @(posedge clk) begin
		if ((r_state == S_RD_DESC) && j_done && !j_error &&
		    !d_bad_magic && !d_not_ready && !d_bad_addrs && !d_bad_nrows) begin
			r_desc_line <= j_data;
			j_wdata     <= {j_data[511:96], ST_RUNNING, j_data[63:0]};
		end else if ((r_state == S_FLUSH) && (r_flush_sh == 4'b1000)) begin
			j_wdata     <= stat_block;
		end else if ((r_state == S_WR_STAT) && j_done && !j_error) begin
			j_wdata     <= {r_desc_line[511:96], ST_DONE, r_desc_line[63:0]};
		end
	end

	assign busy            = (r_state != S_IDLE) && (r_state != S_HALT_ERR);
	assign flush           = r_flush_sh[3];
	assign sticky_ev       = cur_sticky_ev;
	assign info_cycles     = r_cycles;
	assign info_bubbles    = r_bubbles;
	assign info_wmin       = r_wmin;
	assign info_imin       = r_imin;
	assign info_plan_pos   = r_plan_pos;
	assign info_sat_pos    = r_sat_pos;
	assign info_fault_addr = r_fault_addr;

	wire unused_ok = &{1'b0, tot_toks_bo, seq_ntok, t_stat_o[3],
		r_desc_addr[5:0], r_desc_line[95:64],
		j_data[63:48], j_data[127:96], j_data[255:192], j_data[511:384],
		row_p[127:104], row_w[127:104], row_i[127:104], row_o[127:104]};
endmodule

`default_nettype wire
