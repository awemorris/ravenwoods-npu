/*
 * Lumiere GPU
 * Copyright (C) 2026 Awe Morris
 *
 * SPDX-License-Identifier: Zlib
 */

`timescale 1ns / 1ps
`default_nettype none

module tb_ttb_tile_mem #(
	parameter SA_C      = 4,
	parameter TTB_FR    = 4,
	parameter SA_MACC   = 2,
	parameter SA_NMEM   = 2,
	parameter SA_MEM_AW = 4,
	parameter SA_NEXP   = 5
);
	localparam WORD_W = SA_C * 16;
	localparam EW     = (SA_NEXP <= 1) ? 1 : $clog2(SA_NEXP);
	localparam NLANE  = (TTB_FR == 1) ? 1 : 2;
	localparam NRQ    = 2 + NLANE;
	localparam NER    = 1 + NLANE;
	localparam DEPTH  = (1 << SA_MEM_AW);

	reg clk_f;
	reg clk_a;
	reg rst_n;
	reg [1:0] beat;
	reg adv;
	reg [NRQ-1:0] rq_v;
	reg [NRQ-1:0] rq_we;
	reg [NRQ*2-1:0] rq_m;
	reg [NRQ*2-1:0] rq_s;
	reg [NRQ*SA_MEM_AW-1:0] rq_a;
	reg [NRQ*WORD_W-1:0] rq_d;
	reg [NRQ*SA_C-1:0] rq_mask;
	wire [SA_NMEM*SA_MACC*WORD_W-1:0] q;
	reg [NER*EW-1:0] ex_ra;
	wire [NER*SA_C*5-1:0] ex_rd;
	reg ex_wv;
	reg [EW-1:0] ex_wa;
	reg [SA_C-1:0] ex_wen;
	reg [SA_C-1:0] ex_wclr;
	reg [SA_C*5-1:0] ex_wd;
	reg clr_all;

	ttb_tile_mem #(
		.SA_C(SA_C),
		.TTB_FR(TTB_FR),
		.SA_MACC(SA_MACC),
		.SA_NMEM(SA_NMEM),
		.SA_MEM_AW(SA_MEM_AW),
		.SA_NEXP(SA_NEXP)
	) dut (
		.clk_a   (clk_a),
		.clk_f   (clk_f),
		.rst_n   (rst_n),
		.beat    (beat),
		.adv     (adv),
		.rq_ok   (1'b1),
		.rq_v    (rq_v),
		.rq_we   (rq_we),
		.rq_m    (rq_m),
		.rq_s    (rq_s),
		.rq_a    (rq_a),
		.rq_d    (rq_d),
		.rq_mask (rq_mask),
		.q       (q),
		.ex_ra   (ex_ra),
		.ex_rd   (ex_rd),
		.ex_wv   (ex_wv),
		.ex_wa   (ex_wa),
		.ex_wen  (ex_wen),
		.ex_wclr (ex_wclr),
		.ex_wd   (ex_wd),
		.clr_all (clr_all)
	);

	integer n_err;
	integer k;

	/* Assert SRAM ena == 0 and re == 0 on all clk_f edges outside capture beats */
	wire is_cap_beat;
	genvar gm_a, gs_a;
	generate
		if (SA_MACC == 1) begin : g_cap1
			localparam integer LB_I = TTB_FR - 1;
			assign is_cap_beat = (beat == LB_I[1:0]);
		end else begin : g_capm
			localparam integer CB_I = TTB_FR - 2;
			localparam integer ST_I = TTB_FR / SA_MACC;
			wire [SA_MACC-1:0] cap_hit;
			for (gs_a = 0; gs_a < SA_MACC; gs_a = gs_a + 1) begin : g_ch
				localparam integer B_I = (CB_I + gs_a * ST_I) % TTB_FR;
				assign cap_hit[gs_a] = (beat == B_I[1:0]);
			end
			assign is_cap_beat = |cap_hit;
		end

		for (gm_a = 0; gm_a < SA_NMEM; gm_a = gm_a + 1) begin : g_sram_assert
			always @(posedge clk_f) begin
				if (rst_n && !is_cap_beat) begin
					if (dut.g_mem[gm_a].u_bram.ena !== 1'b0 ||
					    dut.g_mem[gm_a].u_bram.re !== 1'b0) begin
						$display("FAIL SRAM_EN_ASSERT tb_ttb_tile_mem(FR=%0d,MACC=%0d) macro=%0d beat=%0d ena=%0b re=%0b",
							TTB_FR, SA_MACC, gm_a, beat,
							dut.g_mem[gm_a].u_bram.ena, dut.g_mem[gm_a].u_bram.re);
						$fatal(1);
					end
				end
			end
		end
	endgenerate

	/* Step one full array cycle (TTB_FR fast cycles, with clk_a rising on last beat) */
	task run_acyc;
		integer b;
		begin
			for (b = 0; b < TTB_FR; b = b + 1) begin
				beat = b[1:0];
				#5;
				clk_f = 1'b1;
				if (b == TTB_FR - 1)
					clk_a = 1'b1;
				#5;
				clk_f = 1'b0;
				clk_a = 1'b0;
			end
		end
	endtask

	initial begin
		n_err = 0;
		clk_f = 1'b0;
		clk_a = 1'b0;
		rst_n = 1'b0;
		beat = 2'd0;
		adv = 1'b0;
		rq_v = {NRQ{1'b0}};
		rq_we = {NRQ{1'b0}};
		rq_m = {(NRQ*2){1'b0}};
		rq_s = {(NRQ*2){1'b0}};
		rq_a = {(NRQ*SA_MEM_AW){1'b0}};
		rq_d = {(NRQ*WORD_W){1'b0}};
		rq_mask = {(NRQ*SA_C){1'b0}};
		ex_ra = {(NER*EW){1'b0}};
		ex_wv = 1'b0;
		ex_wa = {EW{1'b0}};
		ex_wen = {SA_C{1'b0}};
		ex_wclr = {SA_C{1'b0}};
		ex_wd = {(SA_C*5){1'b0}};
		clr_all = 1'b0;

		run_acyc();
		rst_n = 1'b1;

		/* 1. Write non-zero to macro 0 addr 3 and macro 1 addr DEPTH-1, plus exp table */
		adv = 1'b1;
		rq_v[0] = 1'b1; rq_we[0] = 1'b1; rq_m[0 +: 2] = 2'd0; rq_s[0 +: 2] = 2'd0;
		rq_a[0 +: SA_MEM_AW] = 4'd3; rq_d[0 +: WORD_W] = 64'h1111_2222_3333_4444; rq_mask[0 +: SA_C] = 4'hF;
		rq_v[1] = 1'b1; rq_we[1] = 1'b1; rq_m[2 +: 2] = 2'd1; rq_s[2 +: 2] = (SA_MACC > 1) ? 2'd1 : 2'd0;
		rq_a[SA_MEM_AW +: SA_MEM_AW] = DEPTH - 1; rq_d[WORD_W +: WORD_W] = 64'hAAAA_BBBB_CCCC_DDDD; rq_mask[SA_C +: SA_C] = 4'hF;
		ex_wv = 1'b1; ex_wa = 3'd2; ex_wen = 4'hF; ex_wclr = 4'hF; ex_wd = {5'd20, 5'd15, 5'd10, 5'd5};
		run_acyc();

		/* 2. Read back both macros in the next token, check exp_rd too */
		rq_v = {NRQ{1'b0}}; rq_we = {NRQ{1'b0}}; ex_wv = 1'b0;
		rq_v[0] = 1'b1; rq_m[0 +: 2] = 2'd0; rq_s[0 +: 2] = 2'd0; rq_a[0 +: SA_MEM_AW] = 4'd3;
		rq_v[1] = 1'b1; rq_m[2 +: 2] = 2'd1; rq_s[2 +: 2] = (SA_MACC > 1) ? 2'd1 : 2'd0; rq_a[SA_MEM_AW +: SA_MEM_AW] = DEPTH - 1;
		ex_ra[0 +: EW] = 3'd2;
		#1;
		if (ex_rd[0 +: SA_C*5] !== {5'd20, 5'd15, 5'd10, 5'd5}) begin
			$display("FAIL tb_ttb_tile_mem: exp_rd mismatch %x", ex_rd[0 +: SA_C*5]);
			n_err = n_err + 1;
		end
		run_acyc();

		/* Bubble cycle: q must become ready by end of this cycle */
		adv = 1'b0; rq_v = {NRQ{1'b0}};
		run_acyc();
		if (q[0 +: WORD_W] !== 64'h1111_2222_3333_4444) begin
			$display("FAIL tb_ttb_tile_mem: q(0,0) got %x", q[0 +: WORD_W]);
			n_err = n_err + 1;
		end
		if (q[(1*SA_MACC + ((SA_MACC > 1) ? 1 : 0))*WORD_W +: WORD_W] !== 64'hAAAA_BBBB_CCCC_DDDD) begin
			$display("FAIL tb_ttb_tile_mem: q(1,s) got %x",
				q[(1*SA_MACC + ((SA_MACC > 1) ? 1 : 0))*WORD_W +: WORD_W]);
			n_err = n_err + 1;
		end

		/* 3. CLR(all) sweep: 1 CLR token + DEPTH NOP tokens (with a bubble in the middle) */
		adv = 1'b1; clr_all = 1'b1;
		run_acyc();
		clr_all = 1'b0;
		for (k = 0; k < DEPTH; k = k + 1) begin
			if (k == 5) begin
				adv = 1'b0;
				run_acyc();
				adv = 1'b1;
			end
			run_acyc();
		end

		/* 4. Read back addr 3, DEPTH-1, and exp 2 -> must be 0 and all 1s */
		rq_v[0] = 1'b1; rq_we[0] = 1'b0; rq_m[0 +: 2] = 2'd0; rq_s[0 +: 2] = 2'd0; rq_a[0 +: SA_MEM_AW] = 4'd3;
		rq_v[1] = 1'b1; rq_we[1] = 1'b0; rq_m[2 +: 2] = 2'd1; rq_s[2 +: 2] = 2'd0; rq_a[SA_MEM_AW +: SA_MEM_AW] = DEPTH - 1;
		ex_ra[0 +: EW] = 3'd2;
		#1;
		if (ex_rd[0 +: SA_C*5] !== {SA_C{5'd1}}) begin
			$display("FAIL tb_ttb_tile_mem: exp_rd after clr_all = %x", ex_rd[0 +: SA_C*5]);
			n_err = n_err + 1;
		end
		run_acyc();
		rq_v = {NRQ{1'b0}};
		run_acyc();
		if (q[0 +: WORD_W] !== 64'd0 || q[(1*SA_MACC)*WORD_W +: WORD_W] !== 64'd0) begin
			$display("FAIL tb_ttb_tile_mem: SRAM not cleared q0=%x q1=%x",
				q[0 +: WORD_W], q[(1*SA_MACC)*WORD_W +: WORD_W]);
			n_err = n_err + 1;
		end

		if (n_err != 0) begin
			$display("FAIL tb_ttb_tile_mem(FR=%0d,MACC=%0d): %0d errors", TTB_FR, SA_MACC, n_err);
			$fatal(1);
		end
		$display("PASS tb_ttb_tile_mem(FR=%0d,MACC=%0d)", TTB_FR, SA_MACC);
		$finish;
	end
endmodule

`default_nettype wire
