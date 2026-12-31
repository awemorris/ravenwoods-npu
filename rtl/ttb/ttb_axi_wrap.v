/*
 * Lumiere GPU
 * Copyright (C) 2026 Awe Morris
 *
 * SPDX-License-Identifier: Zlib
 */

/*
 * ttb_axi_wrap: single-clock AXI4/AXI4-Lite wrapper around ttb_core.
 * Memory master: AXI4 512-bit, 1-beat burst, 36-bit address, 1-bit ID.
 * Register slave: AXI4-Lite 32-bit, 16-bit address window.
 */

`timescale 1ns / 1ps
`default_nettype none

module ttb_axi_wrap #(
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
	parameter AXI_OUT_LOG2    = 4,
	parameter AXI_ID_W        = 1
) (
	input  wire                clk,
	input  wire                rst_n,

	/* AXI4 memory master (512-bit, 1 beat per 64-byte line) */
	output wire [AXI_ID_W-1:0] m_axi_awid,
	output wire [TTB_AW-1:0]   m_axi_awaddr,
	output wire [7:0]          m_axi_awlen,
	output wire [2:0]          m_axi_awsize,
	output wire [1:0]          m_axi_awburst,
	output wire [3:0]          m_axi_awcache,
	output wire [2:0]          m_axi_awprot,
	output wire                m_axi_awvalid,
	input  wire                m_axi_awready,
	output wire [511:0]        m_axi_wdata,
	output wire [63:0]         m_axi_wstrb,
	output wire                m_axi_wlast,
	output wire                m_axi_wvalid,
	input  wire                m_axi_wready,
	input  wire [AXI_ID_W-1:0] m_axi_bid,
	input  wire [1:0]          m_axi_bresp,
	input  wire                m_axi_bvalid,
	output wire                m_axi_bready,
	output wire [AXI_ID_W-1:0] m_axi_arid,
	output wire [TTB_AW-1:0]   m_axi_araddr,
	output wire [7:0]          m_axi_arlen,
	output wire [2:0]          m_axi_arsize,
	output wire [1:0]          m_axi_arburst,
	output wire [3:0]          m_axi_arcache,
	output wire [2:0]          m_axi_arprot,
	output wire                m_axi_arvalid,
	input  wire                m_axi_arready,
	input  wire [AXI_ID_W-1:0] m_axi_rid,
	input  wire [511:0]        m_axi_rdata,
	input  wire [1:0]          m_axi_rresp,
	input  wire                m_axi_rlast,
	input  wire                m_axi_rvalid,
	output wire                m_axi_rready,

	/* AXI4-Lite 32-bit register slave (16-bit address window) */
	input  wire [15:0]         s_axil_awaddr,
	input  wire [2:0]          s_axil_awprot,
	input  wire                s_axil_awvalid,
	output wire                s_axil_awready,
	input  wire [31:0]         s_axil_wdata,
	input  wire [3:0]          s_axil_wstrb,
	input  wire                s_axil_wvalid,
	output wire                s_axil_wready,
	output wire [1:0]          s_axil_bresp,
	output wire                s_axil_bvalid,
	input  wire                s_axil_bready,
	input  wire [15:0]         s_axil_araddr,
	input  wire [2:0]          s_axil_arprot,
	input  wire                s_axil_arvalid,
	output wire                s_axil_arready,
	output wire [31:0]         s_axil_rdata,
	output wire [1:0]          s_axil_rresp,
	output wire                s_axil_rvalid,
	input  wire                s_axil_rready,

	output wire                irq
);
	/* Synchronized active-low reset */
	reg [1:0] r_rst_sync;
	always @(posedge clk or negedge rst_n) begin
		if (!rst_n)
			r_rst_sync <= 2'b00;
		else
			r_rst_sync <= {r_rst_sync[0], 1'b1};
	end
	wire sync_rst_n = r_rst_sync[1];

	/* AMB between ttb_core and am_axi_master */
	wire              amb_valid;
	wire              amb_ready;
	wire              amb_write;
	wire [TTB_AW-7:0] amb_line;
	wire [511:0]      amb_wdata;
	wire [63:0]       amb_be;
	wire [2:0]        amb_tag;
	wire              amb_rvalid;
	wire              amb_rwrite;
	wire [2:0]        amb_rtag;
	wire [511:0]      amb_rdata;
	wire              amb_rerror;
	wire              axi_idle;

	/* AXI4-Lite enable register: asserts only after core reset synchronizer releases */
	reg [1:0] r_axil_en;
	always @(posedge clk or negedge sync_rst_n) begin
		if (!sync_rst_n)
			r_axil_en <= 2'b00;
		else
			r_axil_en <= {r_axil_en[0], 1'b1};
	end
	wire axil_en = r_axil_en[1];

	/* AXI4-Lite 32-bit slave to 32-bit register bus bridge */
	reg         r_aw_have;
	reg  [15:0] r_aw_addr;
	reg         r_w_have;
	reg  [31:0] r_w_data;
	reg  [3:0]  r_w_strb;
	reg         r_bvalid;

	reg         r_reg_wr;
	reg  [11:0] r_reg_waddr;
	reg  [31:0] r_reg_wdata;
	reg  [3:0]  r_reg_wstrb;

	wire aw_ready_i = axil_en && !r_aw_have && !r_bvalid;
	wire w_ready_i  = axil_en && !r_w_have && !r_bvalid;
	wire aw_fire    = s_axil_awvalid && aw_ready_i;
	wire w_fire     = s_axil_wvalid && w_ready_i;

	wire        wr_both     = (r_aw_have || aw_fire) && (r_w_have || w_fire);
	wire [15:0] wr_addr_eff = r_aw_have ? r_aw_addr : s_axil_awaddr;
	wire [31:0] wr_data_eff = r_w_have  ? r_w_data  : s_axil_wdata;
	wire [3:0]  wr_strb_eff = r_w_have  ? r_w_strb  : s_axil_wstrb;
	wire        wr_in_range = (wr_addr_eff[15:12] == 4'd0);

	assign s_axil_awready = aw_ready_i;
	assign s_axil_wready  = w_ready_i;
	assign s_axil_bresp   = 2'b00;
	assign s_axil_bvalid  = r_bvalid;

	always @(posedge clk or negedge sync_rst_n) begin
		if (!sync_rst_n) begin
			r_aw_have <= 1'b0;
			r_w_have  <= 1'b0;
			r_bvalid  <= 1'b0;
			r_reg_wr  <= 1'b0;
		end else begin
			r_reg_wr <= 1'b0;
			if (r_bvalid && s_axil_bready)
				r_bvalid <= 1'b0;

			if (wr_both) begin
				r_aw_have <= 1'b0;
				r_w_have  <= 1'b0;
				r_bvalid  <= 1'b1;
				r_reg_wr  <= wr_in_range;
			end else begin
				if (aw_fire)
					r_aw_have <= 1'b1;
				if (w_fire)
					r_w_have <= 1'b1;
			end
		end
	end

	always @(posedge clk) begin
		if (aw_fire)
			r_aw_addr <= s_axil_awaddr;
		if (w_fire) begin
			r_w_data <= s_axil_wdata;
			r_w_strb <= s_axil_wstrb;
		end
		if (wr_both) begin
			r_reg_waddr <= wr_addr_eff[11:0];
			r_reg_wdata <= wr_data_eff;
			r_reg_wstrb <= wr_strb_eff;
		end
	end

	/* AXI4-Lite read channel */
	localparam [1:0] RD_IDLE    = 2'd0;
	localparam [1:0] RD_WAIT    = 2'd1;
	localparam [1:0] RD_CAPTURE = 2'd2;
	localparam [1:0] RD_RESP    = 2'd3;

	reg  [1:0]  r_rd_st;
	reg         r_rd_in_range;
	reg         r_reg_rd;
	reg  [11:0] r_reg_raddr;
	reg  [31:0] r_axil_rdata;
	wire [31:0] reg_rdata;

	wire ar_ready_i = axil_en && (r_rd_st == RD_IDLE);
	wire ar_fire    = s_axil_arvalid && ar_ready_i;

	assign s_axil_arready = ar_ready_i;
	assign s_axil_rdata   = r_axil_rdata;
	assign s_axil_rresp   = 2'b00;
	assign s_axil_rvalid  = (r_rd_st == RD_RESP);

	always @(posedge clk or negedge sync_rst_n) begin
		if (!sync_rst_n) begin
			r_rd_st       <= RD_IDLE;
			r_rd_in_range <= 1'b0;
			r_reg_rd      <= 1'b0;
		end else begin
			r_reg_rd <= 1'b0;
			case (r_rd_st)
			RD_IDLE: begin
				if (ar_fire) begin
					r_rd_in_range <= (s_axil_araddr[15:12] == 4'd0);
					r_reg_rd      <= (s_axil_araddr[15:12] == 4'd0);
					r_rd_st       <= RD_WAIT;
				end
			end
			RD_WAIT: begin
				r_rd_st <= RD_CAPTURE;
			end
			RD_CAPTURE: begin
				r_rd_st <= RD_RESP;
			end
			RD_RESP: begin
				if (s_axil_rready)
					r_rd_st <= RD_IDLE;
			end
			default: r_rd_st <= RD_IDLE;
			endcase
		end
	end

	always @(posedge clk) begin
		if (ar_fire)
			r_reg_raddr <= s_axil_araddr[11:0];
		if (r_rd_st == RD_CAPTURE)
			r_axil_rdata <= r_rd_in_range ? reg_rdata : 32'd0;
	end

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
		.rst_n     (sync_rst_n),
		.m_valid   (amb_valid),
		.m_ready   (amb_ready),
		.m_write   (amb_write),
		.m_line    (amb_line),
		.m_wdata   (amb_wdata),
		.m_be      (amb_be),
		.m_tag     (amb_tag),
		.r_valid   (amb_rvalid),
		.r_write   (amb_rwrite),
		.r_tag     (amb_rtag),
		.r_data    (amb_rdata),
		.r_error   (amb_rerror),
		.reg_wr    (r_reg_wr),
		.reg_waddr (r_reg_waddr),
		.reg_wdata (r_reg_wdata),
		.reg_wstrb (r_reg_wstrb),
		.reg_rd    (r_reg_rd),
		.reg_raddr (r_reg_raddr),
		.reg_rdata (reg_rdata),
		.irq       (irq)
	);

	am_axi_master #(
		.ADDR_W           (TTB_AW),
		.LINE_BYTES       (TTB_LINE),
		.LINE_SHIFT       (6),
		.DATA_W           (512),
		.UW               (3),
		.OUTSTANDING_LOG2 (AXI_OUT_LOG2),
		.NID              (1),
		.ID_W             (AXI_ID_W),
		.KEY_W            (1)
	) u_axi_master (
		.clk       (clk),
		.rst_n     (sync_rst_n),
		.halt      (1'b0),
		.idle      (axi_idle),
		.req_valid (amb_valid),
		.req_ready (amb_ready),
		.req_write (amb_write),
		.req_line  (amb_line),
		.req_be    (amb_be),
		.req_wdata (amb_wdata),
		.req_user  (amb_tag),
		.req_id    ({AXI_ID_W{1'b0}}),
		.req_key   (1'b0),
		.rsp_valid (amb_rvalid),
		.rsp_write (amb_rwrite),
		.rsp_user  (amb_rtag),
		.rsp_rdata (amb_rdata),
		.rsp_error (amb_rerror),
		.m_awid    (m_axi_awid),
		.m_awaddr  (m_axi_awaddr),
		.m_awlen   (m_axi_awlen),
		.m_awsize  (m_axi_awsize),
		.m_awburst (m_axi_awburst),
		.m_awcache (m_axi_awcache),
		.m_awprot  (m_axi_awprot),
		.m_awvalid (m_axi_awvalid),
		.m_awready (m_axi_awready),
		.m_wdata   (m_axi_wdata),
		.m_wstrb   (m_axi_wstrb),
		.m_wlast   (m_axi_wlast),
		.m_wvalid  (m_axi_wvalid),
		.m_wready  (m_axi_wready),
		.m_bid     (m_axi_bid),
		.m_bresp   (m_axi_bresp),
		.m_bvalid  (m_axi_bvalid),
		.m_bready  (m_axi_bready),
		.m_arid    (m_axi_arid),
		.m_araddr  (m_axi_araddr),
		.m_arlen   (m_axi_arlen),
		.m_arsize  (m_axi_arsize),
		.m_arburst (m_axi_arburst),
		.m_arcache (m_axi_arcache),
		.m_arprot  (m_axi_arprot),
		.m_arvalid (m_axi_arvalid),
		.m_arready (m_axi_arready),
		.m_rid     (m_axi_rid),
		.m_rdata   (m_axi_rdata),
		.m_rresp   (m_axi_rresp),
		.m_rlast   (m_axi_rlast),
		.m_rvalid  (m_axi_rvalid),
		.m_rready  (m_axi_rready)
	);

	wire unused_ok = &{1'b0, axi_idle, s_axil_awprot, s_axil_arprot};
endmodule

`default_nettype wire
