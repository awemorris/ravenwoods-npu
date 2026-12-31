/*
 * Lumiere GPU
 * Copyright (C) 2026 Awe Morris
 *
 * SPDX-License-Identifier: Zlib
 */

/*
 * ttb_lane: per-tile read-return lane stage.
 *
 * Injects words from per-lane entry registers onto the downward pipeline
 * on matching beat (beat == lane), forwards downward and upward words
 * across TTB_FR fast-clock stages, and flags entry/downward collisions or
 * unconsumed entry overwrites on err.
 */

`timescale 1ns / 1ps
`default_nettype none

module ttb_lane #(
	parameter SA_C = 4,
	parameter TTB_FR = 4
) (
	input wire clk,
	input wire rst_n,
	input wire [1:0] beat,
	input wire [((TTB_FR == 1) ? 1 : 2)-1:0] ent_load,
	input wire [((TTB_FR == 1) ? 1 : 2)*2-1:0] ent_kind,
	input wire [((TTB_FR == 1) ? 1 : 2)*SA_C*16-1:0] ent_data,
	input wire dn_i_v,
	input wire [1:0] dn_i_kind,
	input wire [SA_C*16-1:0] dn_i_data,
	output wire dn_o_v,
	output wire [1:0] dn_o_kind,
	output wire [SA_C*16-1:0] dn_o_data,
	input wire up_i_v,
	input wire [1:0] up_i_kind,
	input wire [SA_C*16-1:0] up_i_data,
	output wire up_o_v,
	output wire [1:0] up_o_kind,
	output wire [SA_C*16-1:0] up_o_data,
	output wire err
);
	localparam SA_NLANE = (TTB_FR == 1) ? 1 : 2;
	localparam DATA_W = SA_C * 16;

	generate
		if ((SA_C != 4 && SA_C != 8 && SA_C != 16) ||
		    (TTB_FR != 1 && TTB_FR != 2 && TTB_FR != 4)) begin : g_bad_param
			ttb_invalid_lane_param u_invalid_lane_param();
		end
	endgenerate

	reg [SA_NLANE-1:0] ent_v;
	reg [1:0] ent_k [0:SA_NLANE-1];
	reg [DATA_W-1:0] ent_d [0:SA_NLANE-1];

	reg [TTB_FR-1:0] dn_v;
	reg [1:0] dn_k [0:TTB_FR-1];
	reg [DATA_W-1:0] dn_d [0:TTB_FR-1];

	reg [TTB_FR-1:0] up_v;
	reg [1:0] up_k [0:TTB_FR-1];
	reg [DATA_W-1:0] up_d [0:TTB_FR-1];

	reg r_err;

	wire [SA_NLANE-1:0] put_hit;
	wire [SA_NLANE-1:0] err_ovw;
	genvar gl;
	generate
		for (gl = 0; gl < SA_NLANE; gl = gl + 1) begin : g_lane_hit
			localparam [1:0] LANE_ID = gl[1:0];
			assign put_hit[gl] = ent_v[gl] && (beat == LANE_ID);
			assign err_ovw[gl] = ent_load[gl] && ent_v[gl] && !put_hit[gl];
		end
	endgenerate

	wire put_any = |put_hit;
	wire [1:0] put_k;
	wire [DATA_W-1:0] put_d;
	generate
		if (SA_NLANE == 1) begin : g_put1
			assign put_k = ent_k[0];
			assign put_d = ent_d[0];
		end else begin : g_put2
			assign put_k = put_hit[1] ? ent_k[1] : ent_k[0];
			assign put_d = put_hit[1] ? ent_d[1] : ent_d[0];
		end
	endgenerate

	wire first_v = put_any ? 1'b1 : dn_i_v;
	wire [1:0] first_k = put_any ? put_k : dn_i_kind;
	wire [DATA_W-1:0] first_d = put_any ? put_d : dn_i_data;
	wire err_w = (put_any && dn_i_v) || (|err_ovw);

	integer i;

	always @(posedge clk or negedge rst_n) begin
		if (!rst_n) begin
			ent_v <= {SA_NLANE{1'b0}};
			dn_v  <= {TTB_FR{1'b0}};
			up_v  <= {TTB_FR{1'b0}};
			r_err <= 1'b0;
		end else begin
			for (i = 0; i < SA_NLANE; i = i + 1) begin
				if (ent_load[i])
					ent_v[i] <= 1'b1;
				else if (put_hit[i])
					ent_v[i] <= 1'b0;
			end

			dn_v[0] <= first_v;
			up_v[0] <= up_i_v;
			for (i = 1; i < TTB_FR; i = i + 1) begin
				dn_v[i] <= dn_v[i-1];
				up_v[i] <= up_v[i-1];
			end

			r_err <= err_w;
		end
	end

	always @(posedge clk) begin
		for (i = 0; i < SA_NLANE; i = i + 1) begin
			if (ent_load[i]) begin
				ent_k[i] <= ent_kind[2*i +: 2];
				ent_d[i] <= ent_data[DATA_W*i +: DATA_W];
			end
		end

		dn_k[0] <= first_k;
		dn_d[0] <= first_d;
		up_k[0] <= up_i_kind;
		up_d[0] <= up_i_data;
		for (i = 1; i < TTB_FR; i = i + 1) begin
			dn_k[i] <= dn_k[i-1];
			dn_d[i] <= dn_d[i-1];
			up_k[i] <= up_k[i-1];
			up_d[i] <= up_d[i-1];
		end
	end

	assign dn_o_v    = dn_v[TTB_FR-1];
	assign dn_o_kind = dn_k[TTB_FR-1];
	assign dn_o_data = dn_d[TTB_FR-1];
	assign up_o_v    = up_v[TTB_FR-1];
	assign up_o_kind = up_k[TTB_FR-1];
	assign up_o_data = up_d[TTB_FR-1];
	assign err       = r_err;
endmodule

`default_nettype wire
