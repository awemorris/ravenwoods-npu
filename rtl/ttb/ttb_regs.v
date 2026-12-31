/*
 * Lumiere GPU
 * Copyright (C) 2026 Awe Morris
 *
 * SPDX-License-Identifier: Zlib
 */

/*
 * ttb_regs: register file for the 32-bit register bus.
 * Register offset = index * 4. Read data is registered one cycle after reg_rd.
 */

`timescale 1ns / 1ps
`default_nettype none

module ttb_regs #(
	parameter ADDR_BITS       = 12,
	parameter SA_C            = 8,
	parameter SA_NT           = 1,
	parameter SA_ACC_W        = 61,
	parameter SA_NMEM         = 3,
	parameter SA_MEM_AW       = 12,
	parameter SA_NGRP         = 4,
	parameter SA_NEXP         = 64,
	parameter SA_FIFO_BYTES   = 1024,
	parameter SA_IFIFO_BYTES  = 512,
	parameter SA_OFIFO_BYTES  = 512,
	parameter SA_REPLAY_BYTES = 16384,
	parameter SA_TOPBUF       = 25,
	parameter SA_LF           = 3,
	parameter SA_LD           = 16,
	parameter SA_LDIV         = 192,
	parameter SA_LR           = 4,
	parameter SA_LM           = 2,
	parameter SA_LACC         = 4,
	parameter TTB_FR          = 1,
	parameter SA_MACC         = 1,
	parameter TTB_PAGE_W      = 1024,
	parameter SA_NCONST       = 64,
	parameter TTB_LINE        = 64,
	parameter TTB_AW          = 36
) (
	input  wire                 clk,
	input  wire                 rst_n,

	/* Register bus */
	input  wire                 reg_wr,
	input  wire [ADDR_BITS-1:0] reg_waddr,
	input  wire [31:0]          reg_wdata,
	input  wire [3:0]           reg_wstrb,
	input  wire                 reg_rd,
	input  wire [ADDR_BITS-1:0] reg_raddr,
	output reg  [31:0]          reg_rdata,

	/* Job controller interface */
	output reg                  job_req,
	output wire [63:0]          job_addr,
	input  wire                 job_busy,
	input  wire                 ans_valid,
	input  wire [2:0]           ans_result,
	input  wire [2:0]           ans_fault,
	input  wire [3:0]           sticky_ev,

	input  wire [63:0]          info_cycles,
	input  wire [63:0]          info_bubbles,
	input  wire [15:0]          info_wmin,
	input  wire [15:0]          info_imin,
	input  wire [63:0]          info_plan_pos,
	input  wire [63:0]          info_sat_pos,
	input  wire [63:0]          info_fault_addr,

	output wire                 irq
);
	localparam integer REG_IDX_W = ADDR_BITS - 2;
	localparam integer SA_NU     = 1;
	localparam integer SA_NLANE  = (TTB_FR == 1) ? 1 : 2;
	localparam integer TTB_HAS_RQ = 0;
	localparam integer SA_WLVL   = 16 * SA_C;
	localparam integer SA_ILVL   = 8 * SA_C;

	localparam [REG_IDX_W-1:0] R_CTRL     = {{(REG_IDX_W-3){1'b0}}, 3'd0};
	localparam [REG_IDX_W-1:0] R_STATUS   = {{(REG_IDX_W-3){1'b0}}, 3'd1};
	localparam [REG_IDX_W-1:0] R_JOB_LO   = {{(REG_IDX_W-3){1'b0}}, 3'd2};
	localparam [REG_IDX_W-1:0] R_JOB_HI   = {{(REG_IDX_W-3){1'b0}}, 3'd3};
	localparam [REG_IDX_W-1:0] R_INFO_SEL = {{(REG_IDX_W-3){1'b0}}, 3'd4};
	localparam [REG_IDX_W-1:0] R_INFO     = {{(REG_IDX_W-3){1'b0}}, 3'd5};
	localparam [REG_IDX_W-1:0] R_ANSCNT   = {{(REG_IDX_W-3){1'b0}}, 3'd7};

	reg        r_ie_ans;
	reg [2:0]  r_result;
	reg [2:0]  r_fault;
	reg        r_ans;
	reg        r_rej;
	reg        r_sat;
	reg        r_nan;
	reg        r_zsum;
	reg        r_wnan;
	reg [63:0] r_job_addr;
	reg [7:0]  r_info_sel;
	reg [31:0] r_anscnt;

	wire [31:0] anscnt_inc;
	wire        anscnt_co;
	am_add #(.W(32)) u_anscnt_inc (
		.a(r_anscnt), .b(32'd1), .ci(1'b0), .s(anscnt_inc), .co(anscnt_co)
	);

	wire [REG_IDX_W-1:0] w_idx = reg_waddr[ADDR_BITS-1:2];
	wire [REG_IDX_W-1:0] r_idx = reg_raddr[ADDR_BITS-1:2];

	wire wr_ctrl     = reg_wr && (w_idx == R_CTRL);
	wire wr_status   = reg_wr && (w_idx == R_STATUS);
	wire wr_job_lo   = reg_wr && (w_idx == R_JOB_LO);
	wire wr_job_hi   = reg_wr && (w_idx == R_JOB_HI);
	wire wr_info_sel = reg_wr && (w_idx == R_INFO_SEL);

	wire start_pulse = wr_ctrl && reg_wstrb[0] && reg_wdata[0];

	reg [31:0] info_val;
	always @(*) begin
		case (r_info_sel)
		8'd0:  info_val = 32'd1;
		8'd1:  info_val = SA_C[31:0];
		8'd2:  info_val = SA_NT[31:0];
		8'd3:  info_val = SA_NU[31:0];
		8'd4:  info_val = SA_ACC_W[31:0];
		8'd5:  info_val = SA_NMEM[31:0];
		8'd6:  info_val = SA_MEM_AW[31:0];
		8'd7:  info_val = SA_NGRP[31:0];
		8'd8:  info_val = SA_NEXP[31:0];
		8'd9:  info_val = SA_FIFO_BYTES[31:0];
		8'd10: info_val = SA_IFIFO_BYTES[31:0];
		8'd11: info_val = SA_OFIFO_BYTES[31:0];
		8'd12: info_val = SA_REPLAY_BYTES[31:0];
		8'd13: info_val = SA_TOPBUF[31:0];
		8'd14: info_val = SA_LF[31:0];
		8'd15: info_val = SA_LD[31:0];
		8'd16: info_val = SA_LDIV[31:0];
		8'd17: info_val = SA_LR[31:0];
		8'd18: info_val = SA_LM[31:0];
		8'd19: info_val = SA_LACC[31:0];
		8'd20: info_val = TTB_FR[31:0];
		8'd21: info_val = SA_MACC[31:0];
		8'd22: info_val = SA_NLANE[31:0];
		8'd23: info_val = TTB_PAGE_W[31:0];
		8'd24: info_val = SA_NCONST[31:0];
		8'd25: info_val = TTB_LINE[31:0];
		8'd26: info_val = TTB_HAS_RQ[31:0];
		8'd27: info_val = TTB_AW[31:0];
		8'd28: info_val = SA_WLVL[31:0];
		8'd29: info_val = SA_ILVL[31:0];
		8'd32: info_val = info_cycles[31:0];
		8'd33: info_val = info_cycles[63:32];
		8'd34: info_val = info_bubbles[31:0];
		8'd35: info_val = info_bubbles[63:32];
		8'd36: info_val = {16'd0, info_wmin};
		8'd37: info_val = {16'd0, info_imin};
		8'd38: info_val = info_plan_pos[31:0];
		8'd39: info_val = info_plan_pos[63:32];
		8'd40: info_val = info_sat_pos[31:0];
		8'd41: info_val = info_sat_pos[63:32];
		8'd42: info_val = info_fault_addr[31:0];
		8'd43: info_val = info_fault_addr[63:32];
		default: info_val = 32'd0;
		endcase
	end

	wire [31:0] status_word = {
		9'd0,
		r_wnan,
		r_zsum,
		r_nan,
		r_sat,
		1'b0,
		r_rej,
		r_ans,
		9'd0,
		r_fault,
		r_result,
		job_busy
	};

	always @(posedge clk or negedge rst_n) begin
		if (!rst_n) begin
			r_ie_ans   <= 1'b0;
			r_result   <= 3'd0;
			r_fault    <= 3'd0;
			r_ans      <= 1'b0;
			r_rej      <= 1'b0;
			r_sat      <= 1'b0;
			r_nan      <= 1'b0;
			r_zsum     <= 1'b0;
			r_wnan     <= 1'b0;
			r_job_addr <= 64'd0;
			r_info_sel <= 8'd0;
			r_anscnt   <= 32'd0;
			job_req    <= 1'b0;
			reg_rdata  <= 32'd0;
		end else begin
			job_req <= 1'b0;

			/* W1C clears on TTB_STATUS */
			if (wr_status && reg_wstrb[2]) begin
				if (reg_wdata[16]) r_ans  <= 1'b0;
				if (reg_wdata[17]) r_rej  <= 1'b0;
				if (reg_wdata[19]) r_sat  <= 1'b0;
				if (reg_wdata[20]) r_nan  <= 1'b0;
				if (reg_wdata[21]) r_zsum <= 1'b0;
				if (reg_wdata[22]) r_wnan <= 1'b0;
			end

			/* TTB_CTRL writes */
			if (wr_ctrl && reg_wstrb[1])
				r_ie_ans <= reg_wdata[8];

			if (start_pulse) begin
				if (!job_busy && !job_req)
					job_req <= 1'b1;
				else
					r_rej <= 1'b1;
			end

			/* Job address and info selector */
			if (wr_job_lo) begin
				if (reg_wstrb[0]) r_job_addr[7:0]   <= reg_wdata[7:0];
				if (reg_wstrb[1]) r_job_addr[15:8]  <= reg_wdata[15:8];
				if (reg_wstrb[2]) r_job_addr[23:16] <= reg_wdata[23:16];
				if (reg_wstrb[3]) r_job_addr[31:24] <= reg_wdata[31:24];
			end
			if (wr_job_hi) begin
				if (reg_wstrb[0]) r_job_addr[39:32] <= reg_wdata[7:0];
				if (reg_wstrb[1]) r_job_addr[47:40] <= reg_wdata[15:8];
				if (reg_wstrb[2]) r_job_addr[55:48] <= reg_wdata[23:16];
				if (reg_wstrb[3]) r_job_addr[63:56] <= reg_wdata[31:24];
			end
			if (wr_info_sel && reg_wstrb[0])
				r_info_sel <= reg_wdata[7:0];

			/* Events from job controller (set wins over W1C) */
			if (sticky_ev[0]) r_sat  <= 1'b1;
			if (sticky_ev[1]) r_nan  <= 1'b1;
			if (sticky_ev[2]) r_zsum <= 1'b1;
			if (sticky_ev[3]) r_wnan <= 1'b1;

			if (ans_valid) begin
				r_ans    <= 1'b1;
				r_result <= ans_result;
				r_fault  <= ans_fault;
				r_anscnt <= anscnt_inc;
			end

			/* Registered read path */
			if (reg_rd) begin
				case (r_idx)
				R_CTRL:     reg_rdata <= {23'd0, r_ie_ans, 8'd0};
				R_STATUS:   reg_rdata <= status_word;
				R_JOB_LO:   reg_rdata <= r_job_addr[31:0];
				R_JOB_HI:   reg_rdata <= r_job_addr[63:32];
				R_INFO_SEL: reg_rdata <= {24'd0, r_info_sel};
				R_INFO:     reg_rdata <= info_val;
				R_ANSCNT:   reg_rdata <= r_anscnt;
				default:    reg_rdata <= 32'd0;
				endcase
			end
		end
	end

	assign job_addr = r_job_addr;
	assign irq      = r_ans && r_ie_ans;

	wire unused_ok = &{1'b0, anscnt_co, reg_waddr[1:0], reg_raddr[1:0]};
endmodule

`default_nettype wire
