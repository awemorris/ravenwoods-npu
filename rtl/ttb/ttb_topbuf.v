/*
 * Lumiere GPU
 * Copyright (C) 2026 Awe Morris
 *
 * SPDX-License-Identifier: Zlib
 */

/*
 * ttb_topbuf: top-of-array per-lane return FIFO and STORE bypass.
 *
 * Non-STORE words arriving on beat < SA_NLANE enter that lane's FIFO (depth
 * SA_TOPBUF). STORE words do not enter any FIFO; on beat == SA_NLANE - 1 they
 * are emitted on store_v/store_data on the following cycle regardless of FIFO
 * occupancy. Pops (pop_w0, pop_e) take effect on beat == TTB_FR - 1.
 * All outputs are register outputs.
 */

`timescale 1ns / 1ps
`default_nettype none

module ttb_topbuf #(
	parameter SA_C = 4,
	parameter TTB_FR = 4,
	parameter SA_TOPBUF = 18
) (
	input wire clk,
	input wire rst_n,
	input wire [1:0] beat,
	input wire clr,
	input wire in_v,
	input wire [1:0] in_kind,
	input wire [SA_C*16-1:0] in_data,
	input wire pop_w0,
	input wire pop_e,
	output wire [((TTB_FR == 1) ? 1 : 2)-1:0] head_v,
	output wire [((TTB_FR == 1) ? 1 : 2)*2-1:0] head_kind,
	output wire [((TTB_FR == 1) ? 1 : 2)*SA_C*16-1:0] head_data,
	output wire store_v,
	output wire [SA_C*16-1:0] store_data,
	output wire err
);
	localparam SA_NLANE = (TTB_FR == 1) ? 1 : 2;
	localparam DATA_W = SA_C * 16;
	localparam [1:0] K_DATA  = 2'd0;
	localparam [1:0] K_EXP   = 2'd1;
	localparam [1:0] K_STORE = 2'd2;
	localparam integer LAST_BEAT_INT = TTB_FR - 1;
	localparam [1:0] LAST_BEAT = LAST_BEAT_INT[1:0];
	localparam integer LE_INT = SA_NLANE - 1;
	localparam [1:0] LE_BEAT = LE_INT[1:0];
	localparam integer PTR_W = (SA_TOPBUF <= 2) ? 1 : $clog2(SA_TOPBUF);
	localparam integer CNT_W = $clog2(SA_TOPBUF + 1);
	localparam integer MAX_PTR_INT = SA_TOPBUF - 1;
	localparam [PTR_W-1:0] MAX_PTR = MAX_PTR_INT[PTR_W-1:0];
	localparam [CNT_W-1:0] DEPTH_CNT = SA_TOPBUF[CNT_W-1:0];

	generate
		if ((SA_C != 4 && SA_C != 8 && SA_C != 16) ||
		    (TTB_FR != 1 && TTB_FR != 2 && TTB_FR != 4) ||
		    (SA_TOPBUF < 2)) begin : g_bad_param
			ttb_invalid_topbuf_param u_invalid_topbuf_param();
		end
	endgenerate

	reg [SA_NLANE-1:0] r_head_v;
	reg [1:0] r_head_k [0:SA_NLANE-1];
	reg [DATA_W-1:0] r_head_d [0:SA_NLANE-1];
	reg [CNT_W-1:0] r_cnt [0:SA_NLANE-1];
	reg [PTR_W-1:0] r_rd [0:SA_NLANE-1];
	reg [PTR_W-1:0] r_wr [0:SA_NLANE-1];

	reg r_store_v;
	reg [DATA_W-1:0] r_store_d;
	reg r_err;

	/* STORE handling (never enters FIFO; independent of FIFO fullness) */
	wire is_store = in_v && (in_kind == K_STORE);
	wire store_ok = is_store && (beat == LE_BEAT);
	wire err_store = is_store && (beat != LE_BEAT);

	/* Pop handling (on beat == TTB_FR - 1 only, using pre-edge state) */
	wire at_last_beat = (beat == LAST_BEAT);
	wire pop0_ok = at_last_beat && pop_w0 && r_head_v[0] && (r_head_k[0] == K_DATA);
	wire err_pop0 = at_last_beat && pop_w0 && !pop0_ok;
	wire pope_blocked = (SA_NLANE == 1) && pop0_ok;
	wire pope_ok = at_last_beat && pop_e && r_head_v[LE_INT] && (r_head_k[LE_INT] == K_EXP) && !pope_blocked;
	wire err_pope = at_last_beat && pop_e && !pope_ok;

	wire [SA_NLANE-1:0] do_pop;
	generate
		if (SA_NLANE == 1) begin : g_pop1
			assign do_pop[0] = pop0_ok || pope_ok;
		end else begin : g_pop2
			assign do_pop[0] = pop0_ok;
			assign do_pop[1] = pope_ok;
		end
	endgenerate

	/* Push handling (non-STORE words, checked against pre-edge occupancy) */
	wire is_push_req = in_v && (in_kind != K_STORE);
	wire [SA_NLANE-1:0] push_sel;
	wire [SA_NLANE-1:0] do_push;
	wire [SA_NLANE-1:0] push_full_err;
	genvar gl;
	generate
		for (gl = 0; gl < SA_NLANE; gl = gl + 1) begin : g_lane_fifo
			localparam [1:0] LANE_ID = gl[1:0];
			assign push_sel[gl] = is_push_req && (beat == LANE_ID);
			assign push_full_err[gl] = push_sel[gl] && (r_cnt[gl] >= DEPTH_CNT);
			assign do_push[gl] = push_sel[gl] && (r_cnt[gl] < DEPTH_CNT);

			reg [1:0] q_k [0:SA_TOPBUF-1];
			reg [DATA_W-1:0] q_d [0:SA_TOPBUF-1];

			wire [PTR_W-1:0] rd_inc;
			wire rd_inc_co;
			am_add #(
				.W(PTR_W)
			) u_rd_inc (
				.a  (r_rd[gl]),
				.b  ({PTR_W{1'b0}}),
				.ci (1'b1),
				.s  (rd_inc),
				.co (rd_inc_co)
			);

			wire [PTR_W-1:0] wr_inc;
			wire wr_inc_co;
			am_add #(
				.W(PTR_W)
			) u_wr_inc (
				.a  (r_wr[gl]),
				.b  ({PTR_W{1'b0}}),
				.ci (1'b1),
				.s  (wr_inc),
				.co (wr_inc_co)
			);

			wire [CNT_W-1:0] cnt_next;
			wire cnt_next_co;
			am_addsub #(
				.W(CNT_W)
			) u_cnt_addsub (
				.a   (r_cnt[gl]),
				.b   ({{(CNT_W-1){1'b0}}, 1'b1}),
				.sub (do_pop[gl]),
				.s   (cnt_next),
				.co  (cnt_next_co)
			);

			wire [PTR_W-1:0] next_rd = (r_rd[gl] == MAX_PTR) ? {PTR_W{1'b0}} : rd_inc;
			wire [PTR_W-1:0] next_wr = (r_wr[gl] == MAX_PTR) ? {PTR_W{1'b0}} : wr_inc;

			always @(posedge clk or negedge rst_n) begin
				if (!rst_n) begin
					r_head_v[gl] <= 1'b0;
					r_cnt[gl]    <= {CNT_W{1'b0}};
					r_rd[gl]     <= {PTR_W{1'b0}};
					r_wr[gl]     <= {PTR_W{1'b0}};
				end else if (clr) begin
					r_head_v[gl] <= 1'b0;
					r_cnt[gl]    <= {CNT_W{1'b0}};
					r_rd[gl]     <= {PTR_W{1'b0}};
					r_wr[gl]     <= {PTR_W{1'b0}};
				end else begin
					case ({do_pop[gl], do_push[gl]})
						2'b01: begin
							r_wr[gl]     <= next_wr;
							r_cnt[gl]    <= cnt_next;
							r_head_v[gl] <= 1'b1;
						end
						2'b10: begin
							r_rd[gl]     <= next_rd;
							r_cnt[gl]    <= cnt_next;
							r_head_v[gl] <= (r_cnt[gl] > {{(CNT_W-1){1'b0}}, 1'b1});
						end
						2'b11: begin
							r_rd[gl]     <= next_rd;
							r_wr[gl]     <= next_wr;
							r_head_v[gl] <= 1'b1;
						end
						default: begin
						end
					endcase
				end
			end

			always @(posedge clk) begin
				if (!clr) begin
					if (do_push[gl]) begin
						q_k[r_wr[gl]] <= in_kind;
						q_d[r_wr[gl]] <= in_data;
					end
					case ({do_pop[gl], do_push[gl]})
						2'b01: begin
							if (r_cnt[gl] == {CNT_W{1'b0}}) begin
								r_head_k[gl] <= in_kind;
								r_head_d[gl] <= in_data;
							end
						end
						2'b10: begin
							if (r_cnt[gl] > {{(CNT_W-1){1'b0}}, 1'b1}) begin
								r_head_k[gl] <= q_k[next_rd];
								r_head_d[gl] <= q_d[next_rd];
							end
						end
						2'b11: begin
							if (r_cnt[gl] == {{(CNT_W-1){1'b0}}, 1'b1}) begin
								r_head_k[gl] <= in_kind;
								r_head_d[gl] <= in_data;
							end else begin
								r_head_k[gl] <= q_k[next_rd];
								r_head_d[gl] <= q_d[next_rd];
							end
						end
						default: begin
						end
					endcase
				end
			end

			assign head_v[gl]                    = r_head_v[gl];
			assign head_kind[2*gl +: 2]          = r_head_k[gl];
			assign head_data[DATA_W*gl +: DATA_W] = r_head_d[gl];

			wire unused_ok = &{1'b0, rd_inc_co, wr_inc_co, cnt_next_co};
		end
	endgenerate

	wire err_push_beat = is_push_req && (beat >= SA_NLANE[1:0]);
	wire err_push = err_push_beat || (|push_full_err);
	wire err_w = err_store || err_pop0 || err_pope || err_push;

	always @(posedge clk or negedge rst_n) begin
		if (!rst_n) begin
			r_store_v <= 1'b0;
			r_err     <= 1'b0;
		end else if (clr) begin
			r_store_v <= 1'b0;
			r_err     <= 1'b0;
		end else begin
			r_store_v <= store_ok;
			r_err     <= err_w;
		end
	end

	always @(posedge clk) begin
		if (!clr && store_ok)
			r_store_d <= in_data;
	end

	assign store_v    = r_store_v;
	assign store_data = r_store_d;
	assign err        = r_err;
endmodule

`default_nettype wire
