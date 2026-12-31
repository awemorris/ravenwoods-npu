/*
 * Lumiere GPU
 * Copyright (C) 2026 Awe Morris
 *
 * SPDX-License-Identifier: Zlib
 */

`timescale 1ns / 1ps
`default_nettype none

module tb_ttb_loader #(
	parameter SA_C            = 4,
	parameter TTB_FR          = 4,
	parameter TTB_LINE        = 64,
	parameter SA_FIFO_BYTES   = 512,
	parameter SA_IFIFO_BYTES  = 256,
	parameter SA_OFIFO_BYTES  = 256,
	parameter SA_REPLAY_BYTES = 256,
	parameter SA_TOPBUF       = 18,
	parameter LD_DLY          = 1
);
	localparam integer RW     = $clog2(SA_C);
	localparam integer DATA_W = SA_C * 16;
	localparam integer LINE_W = TTB_LINE * 8;
	localparam integer COL_W  = SA_C * 19;
	localparam integer LAST_BEAT_INT = TTB_FR - 1;
	localparam [1:0]   LAST_BEAT = LAST_BEAT_INT[1:0];

	/* Field LSBs from bit 0 (of_line) up to MSB (rst) */
	localparam integer OF_LINE_LSB       = 0;
	localparam integer OF_CNT_LSB        = OF_LINE_LSB + LINE_W;
	localparam integer IF_CNT_LSB        = OF_CNT_LSB + 16;
	localparam integer WF_CNT_LSB        = IF_CNT_LSB + 16;
	localparam integer LD_RNG_LSB        = WF_CNT_LSB + 16;
	localparam integer LD_ERR_LSB        = LD_RNG_LSB + 1;
	localparam integer LD_OUT_OK_LSB     = LD_ERR_LSB + 1;
	localparam integer LD_IN_OK_LSB      = LD_OUT_OK_LSB + 1;
	localparam integer LD_W_OK_LSB       = LD_IN_OK_LSB + 1;
	localparam integer WNAN_LSB          = LD_W_OK_LSB + 1;
	localparam integer COL_BASE_LSB      = WNAN_LSB + 1;
	localparam integer COL_V_LSB         = COL_BASE_LSB + COL_W;
	localparam integer OF_POP_LSB        = COL_V_LSB + 1;
	localparam integer IF_DONE_LSB       = OF_POP_LSB + 1;
	localparam integer IF_LINE_LSB       = IF_DONE_LSB + 1;
	localparam integer IF_PUSH_LSB       = IF_LINE_LSB + LINE_W;
	localparam integer WF_DONE_LSB       = IF_PUSH_LSB + 1;
	localparam integer WF_LINE_LSB       = WF_DONE_LSB + 1;
	localparam integer WF_PUSH_LSB       = WF_LINE_LSB + LINE_W;
	localparam integer IN_DATA_LSB       = WF_PUSH_LSB + 1;
	localparam integer IN_KIND_LSB       = IN_DATA_LSB + DATA_W;
	localparam integer IN_V_LSB          = IN_KIND_LSB + 2;
	localparam integer LD_STORE_LSB      = IN_V_LSB + 1;
	localparam integer LD_CA_LSB         = LD_STORE_LSB + 1;
	localparam integer LD_IO_LSB         = LD_CA_LSB + 10;
	localparam integer LD_TKEY_FIRST_LSB = LD_IO_LSB + 2;
	localparam integer LD_TKEY_SEL_LSB   = LD_TKEY_FIRST_LSB + 1;
	localparam integer LD_VMAX_CLR_LSB   = LD_TKEY_SEL_LSB + RW;
	localparam integer LD_E_DST_LSB      = LD_VMAX_CLR_LSB + 1;
	localparam integer LD_E_POP_LSB      = LD_E_DST_LSB + 1;
	localparam integer LD_W0_POP_LSB     = LD_E_POP_LSB + 1;
	localparam integer LD_REWIND_LSB     = LD_W0_POP_LSB + 1;
	localparam integer LD_LAST_LSB       = LD_REWIND_LSB + 1;
	localparam integer LD_FIRST_LSB      = LD_LAST_LSB + 1;
	localparam integer LD_FMT_LSB        = LD_FIRST_LSB + 1;
	localparam integer LD_SRC_LSB        = LD_FMT_LSB + 3;
	localparam integer LD_V_LSB          = LD_SRC_LSB + 3;
	localparam integer FLUSH_LSB         = LD_V_LSB + 1;
	localparam integer BEAT_LSB          = FLUSH_LSB + 1;
	localparam integer RST_LSB           = BEAT_LSB + 2;
	localparam integer REC_W             = RST_LSB + 1;
	localparam integer MAX_N             = 65536;

	reg                clk_a;
	reg                clk_f;
	reg                rst_n;
	reg [1:0]          beat;
	reg                flush;
	reg                ld_v;
	reg [2:0]          ld_src;
	reg [2:0]          ld_fmt;
	reg                ld_first;
	reg                ld_last;
	reg                ld_rewind;
	reg                ld_w0_pop;
	reg                ld_e_pop;
	reg                ld_e_dst;
	reg                ld_vmax_clr;
	reg [RW-1:0]       ld_tkey_sel;
	reg                ld_tkey_first;
	reg [1:0]          ld_io;
	reg [9:0]          ld_ca;
	reg                ld_store;
	reg                in_v;
	reg [1:0]          in_kind;
	reg [DATA_W-1:0]   in_data;
	reg                wf_push;
	reg [LINE_W-1:0]   wf_line;
	reg                wf_done;
	reg                if_push;
	reg [LINE_W-1:0]   if_line;
	reg                if_done;
	reg                of_pop;

	wire               col_v;
	wire [COL_W-1:0]   col;
	wire               wnan;
	wire               ld_w_ok;
	wire               ld_in_ok;
	wire               ld_out_ok;
	wire               ld_err;
	wire               ld_rng;
	wire [15:0]        wf_cnt;
	wire [15:0]        if_cnt;
	wire [15:0]        of_cnt;
	wire [LINE_W-1:0]  of_line;

	ttb_loader #(
		.SA_C            (SA_C),
		.TTB_FR          (TTB_FR),
		.TTB_LINE        (TTB_LINE),
		.SA_FIFO_BYTES   (SA_FIFO_BYTES),
		.SA_IFIFO_BYTES  (SA_IFIFO_BYTES),
		.SA_OFIFO_BYTES  (SA_OFIFO_BYTES),
		.SA_REPLAY_BYTES (SA_REPLAY_BYTES),
		.SA_TOPBUF       (SA_TOPBUF),
		.LD_DLY          (LD_DLY)
	) dut (
		.clk_a         (clk_a),
		.clk_f         (clk_f),
		.rst_n         (rst_n),
		.beat          (beat),
		.flush         (flush),
		.ld_v          (ld_v),
		.ld_src        (ld_src),
		.ld_fmt        (ld_fmt),
		.ld_first      (ld_first),
		.ld_last       (ld_last),
		.ld_rewind     (ld_rewind),
		.ld_w0_pop     (ld_w0_pop),
		.ld_e_pop      (ld_e_pop),
		.ld_e_dst      (ld_e_dst),
		.ld_vmax_clr   (ld_vmax_clr),
		.ld_tkey_sel   (ld_tkey_sel),
		.ld_tkey_first (ld_tkey_first),
		.ld_io         (ld_io),
		.ld_ca         (ld_ca),
		.ld_store      (ld_store),
		.in_v          (in_v),
		.in_kind       (in_kind),
		.in_data       (in_data),
		.wf_push       (wf_push),
		.wf_line       (wf_line),
		.wf_done       (wf_done),
		.if_push       (if_push),
		.if_line       (if_line),
		.if_done       (if_done),
		.of_pop        (of_pop),
		.col_v         (col_v),
		.col           (col),
		.wnan          (wnan),
		.ld_w_ok       (ld_w_ok),
		.ld_in_ok      (ld_in_ok),
		.ld_out_ok     (ld_out_ok),
		.ld_err        (ld_err),
		.ld_rng        (ld_rng),
		.wf_cnt        (wf_cnt),
		.if_cnt        (if_cnt),
		.of_cnt        (of_cnt),
		.of_line       (of_line)
	);

	reg [REC_W-1:0] mem [0:MAX_N-1];
	reg [1023:0]    vec_path;
	reg [255:0]     hdr_name;
	integer fd, rc, n_rec, n_err, i, j;

	reg               rec_rst;
	reg               exp_col_v;
	reg [COL_W-1:0]   exp_col;
	reg               exp_wnan;
	reg               exp_ld_w_ok;
	reg               exp_ld_in_ok;
	reg               exp_ld_out_ok;
	reg               exp_ld_err;
	reg               exp_ld_rng;
	reg [15:0]        exp_wf_cnt;
	reg [15:0]        exp_if_cnt;
	reg [15:0]        exp_of_cnt;
	reg [LINE_W-1:0]  exp_of_line;
	reg               mismatch;

	initial begin
		if (!$value$plusargs("vec=%s", vec_path)) begin
			$display("FAIL tb_ttb_loader: missing +vec=<path>");
			$fatal(1);
		end
		fd = $fopen(vec_path, "r");
		if (fd == 0) begin
			$display("FAIL tb_ttb_loader: cannot open %0s", vec_path);
			$fatal(1);
		end
		rc = $fscanf(fd, "// %s %d", hdr_name, n_rec);
		$fclose(fd);
		if (rc != 2 || n_rec <= 0 || n_rec > MAX_N) begin
			$display("FAIL tb_ttb_loader: invalid header in %0s (rc=%0d n_rec=%0d)", vec_path, rc, n_rec);
			$fatal(1);
		end

		$readmemh(vec_path, mem, 0, n_rec - 1);

		clk_a         = 1'b0;
		clk_f         = 1'b0;
		rst_n         = 1'b0;
		beat          = 2'd0;
		flush         = 1'b0;
		ld_v          = 1'b0;
		ld_src        = 3'd0;
		ld_fmt        = 3'd0;
		ld_first      = 1'b0;
		ld_last       = 1'b0;
		ld_rewind     = 1'b0;
		ld_w0_pop     = 1'b0;
		ld_e_pop      = 1'b0;
		ld_e_dst      = 1'b0;
		ld_vmax_clr   = 1'b0;
		ld_tkey_sel   = {RW{1'b0}};
		ld_tkey_first = 1'b0;
		ld_io         = 2'd0;
		ld_ca         = 10'd0;
		ld_store      = 1'b0;
		in_v          = 1'b0;
		in_kind       = 2'd0;
		in_data       = {DATA_W{1'b0}};
		wf_push       = 1'b0;
		wf_line       = {LINE_W{1'b0}};
		wf_done       = 1'b0;
		if_push       = 1'b0;
		if_line       = {LINE_W{1'b0}};
		if_done       = 1'b0;
		of_pop        = 1'b0;

		repeat (2) begin
			#5; clk_f = 1'b1; clk_a = 1'b1;
			#5; clk_f = 1'b0; clk_a = 1'b0;
		end
		#1;
		rst_n = 1'b1;

		n_err = 0;
		for (i = 0; i < n_rec; i = i + 1) begin
			rec_rst       = mem[i][RST_LSB];
			beat          = mem[i][BEAT_LSB +: 2];
			flush         = mem[i][FLUSH_LSB];
			ld_v          = mem[i][LD_V_LSB];
			ld_src        = mem[i][LD_SRC_LSB +: 3];
			ld_fmt        = mem[i][LD_FMT_LSB +: 3];
			ld_first      = mem[i][LD_FIRST_LSB];
			ld_last       = mem[i][LD_LAST_LSB];
			ld_rewind     = mem[i][LD_REWIND_LSB];
			ld_w0_pop     = mem[i][LD_W0_POP_LSB];
			ld_e_pop      = mem[i][LD_E_POP_LSB];
			ld_e_dst      = mem[i][LD_E_DST_LSB];
			ld_vmax_clr   = mem[i][LD_VMAX_CLR_LSB];
			ld_tkey_sel   = mem[i][LD_TKEY_SEL_LSB +: RW];
			ld_tkey_first = mem[i][LD_TKEY_FIRST_LSB];
			ld_io         = mem[i][LD_IO_LSB +: 2];
			ld_ca         = mem[i][LD_CA_LSB +: 10];
			ld_store      = mem[i][LD_STORE_LSB];
			in_v          = mem[i][IN_V_LSB];
			in_kind       = mem[i][IN_KIND_LSB +: 2];
			in_data       = mem[i][IN_DATA_LSB +: DATA_W];
			wf_push       = mem[i][WF_PUSH_LSB];
			wf_line       = mem[i][WF_LINE_LSB +: LINE_W];
			wf_done       = mem[i][WF_DONE_LSB];
			if_push       = mem[i][IF_PUSH_LSB];
			if_line       = mem[i][IF_LINE_LSB +: LINE_W];
			if_done       = mem[i][IF_DONE_LSB];
			of_pop        = mem[i][OF_POP_LSB];

			rst_n = !rec_rst;

			#1;
			if (!rec_rst && !flush) begin
				exp_col_v     = mem[i][COL_V_LSB];
				for (j = 0; j < SA_C; j = j + 1)
					exp_col[19*j +: 19] = mem[i][COL_BASE_LSB + (SA_C - 1 - j)*19 +: 19];
				exp_wnan      = mem[i][WNAN_LSB];
				exp_ld_w_ok   = mem[i][LD_W_OK_LSB];
				exp_ld_in_ok  = mem[i][LD_IN_OK_LSB];
				exp_ld_out_ok = mem[i][LD_OUT_OK_LSB];
				exp_ld_err    = mem[i][LD_ERR_LSB];
				exp_ld_rng    = mem[i][LD_RNG_LSB];
				exp_wf_cnt    = mem[i][WF_CNT_LSB +: 16];
				exp_if_cnt    = mem[i][IF_CNT_LSB +: 16];
				exp_of_cnt    = mem[i][OF_CNT_LSB +: 16];
				exp_of_line   = mem[i][OF_LINE_LSB +: LINE_W];

				mismatch = 1'b0;
				if (exp_ld_err || exp_ld_rng) begin
					if (ld_err !== exp_ld_err || ld_rng !== exp_ld_rng)
						mismatch = 1'b1;
				end else begin
					if (col_v !== exp_col_v ||
					    (exp_col_v && (col !== exp_col || wnan !== exp_wnan)) ||
					    ld_w_ok !== exp_ld_w_ok ||
					    ld_in_ok !== exp_ld_in_ok ||
					    ld_out_ok !== exp_ld_out_ok ||
					    ld_err !== exp_ld_err ||
					    ld_rng !== exp_ld_rng ||
					    wf_cnt !== exp_wf_cnt ||
					    if_cnt !== exp_if_cnt ||
					    of_cnt !== exp_of_cnt ||
					    of_line !== exp_of_line)
						mismatch = 1'b1;
				end

				if (mismatch) begin
					if (n_err < 10) begin
						$display("FAIL tb_ttb_loader(C=%0d,FR=%0d,L=%0d,DL=%0d) rec=%0d beat=%0d:",
							SA_C, TTB_FR, TTB_LINE, LD_DLY, i, beat);
						$display("  err=%0b(exp %0b) rng=%0b(exp %0b) ok={%0b,%0b,%0b}(exp {%0b,%0b,%0b})",
							ld_err, exp_ld_err, ld_rng, exp_ld_rng,
							ld_w_ok, ld_in_ok, ld_out_ok, exp_ld_w_ok, exp_ld_in_ok, exp_ld_out_ok);
						$display("  cnt={wf:%0d,if:%0d,of:%0d}(exp {%0d,%0d,%0d}) col_v=%0b(exp %0b) wnan=%0b(exp %0b)",
							wf_cnt, if_cnt, of_cnt, exp_wf_cnt, exp_if_cnt, exp_of_cnt,
							col_v, exp_col_v, wnan, exp_wnan);
						if (exp_col_v && col !== exp_col)
							$display("  col=%0x exp=%0x", col, exp_col);
						if (of_line !== exp_of_line)
							$display("  of_line=%0x exp=%0x", of_line, exp_of_line);
					end
					n_err = n_err + 1;
				end
			end

			#4;
			clk_f = 1'b1;
			if (beat == LAST_BEAT)
				clk_a = 1'b1;
			#5;
			clk_f = 1'b0;
			clk_a = 1'b0;
		end

		if (n_err != 0) begin
			$display("FAIL tb_ttb_loader(C=%0d,FR=%0d,L=%0d,DL=%0d): %0d errors in %0d records",
				SA_C, TTB_FR, TTB_LINE, LD_DLY, n_err, n_rec);
			$fatal(1);
		end
		$display("PASS tb_ttb_loader(C=%0d,FR=%0d,L=%0d,DL=%0d): %0d records",
			SA_C, TTB_FR, TTB_LINE, LD_DLY, n_rec);
		$finish;
	end
endmodule

`default_nettype wire
