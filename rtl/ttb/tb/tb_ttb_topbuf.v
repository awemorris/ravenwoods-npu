/*
 * Lumiere GPU
 * Copyright (C) 2026 Awe Morris
 *
 * SPDX-License-Identifier: Zlib
 */

`timescale 1ns / 1ps
`default_nettype none

module tb_ttb_topbuf #(
	parameter SA_C = 4,
	parameter TTB_FR = 1,
	parameter SA_TOPBUF = 18,
	parameter BEAT_SHIFT = 0
);
	localparam SA_NLANE = (TTB_FR == 1) ? 1 : 2;
	localparam DATA_W = SA_C * 16;
	localparam WORD_W = 3 + DATA_W;
	/* fields from MSB: rst[1] beat[2] clr[1] in[WORD_W] pop_w0[1] pop_e[1] head0..head(NL-1)[WORD_W] store_v[1] store_data[DATA_W] err[1] */
	localparam REC_W = 1 + 2 + 1 + WORD_W + 2 + SA_NLANE * WORD_W + 1 + DATA_W + 1;
	localparam MAX_N = 65536;

	localparam ERR_LSB    = 0;
	localparam STORED_LSB = 1;
	localparam STOREV_LSB = STORED_LSB + DATA_W;
	localparam HEAD_BASE  = STOREV_LSB + 1;
	localparam POPE_LSB   = HEAD_BASE + SA_NLANE * WORD_W;
	localparam POPW0_LSB  = POPE_LSB + 1;
	localparam IN_LSB     = POPW0_LSB + 1;
	localparam CLR_LSB    = IN_LSB + WORD_W;
	localparam BEAT_LSB   = CLR_LSB + 1;
	localparam RST_LSB    = BEAT_LSB + 2;

	localparam [1:0] K_DATA  = 2'd0;
	localparam [1:0] K_EXP   = 2'd1;
	localparam [1:0] K_STORE = 2'd2;
	localparam integer LE = SA_NLANE - 1;

	reg clk;
	reg rst_n;
	reg [1:0] beat;
	reg clr;
	reg in_v;
	reg [1:0] in_kind;
	reg [DATA_W-1:0] in_data;
	reg pop_w0;
	reg pop_e;
	wire [SA_NLANE-1:0] head_v;
	wire [SA_NLANE*2-1:0] head_kind;
	wire [SA_NLANE*DATA_W-1:0] head_data;
	wire store_v;
	wire [DATA_W-1:0] store_data;
	wire err;

	ttb_topbuf #(
		.SA_C(SA_C),
		.TTB_FR(TTB_FR),
		.SA_TOPBUF(SA_TOPBUF)
	) dut (
		.clk        (clk),
		.rst_n      (rst_n),
		.beat       (beat),
		.clr        (clr),
		.in_v       (in_v),
		.in_kind    (in_kind),
		.in_data    (in_data),
		.pop_w0     (pop_w0),
		.pop_e      (pop_e),
		.head_v     (head_v),
		.head_kind  (head_kind),
		.head_data  (head_data),
		.store_v    (store_v),
		.store_data (store_data),
		.err        (err)
	);

	initial clk = 1'b0;
	always #5 clk = ~clk;

	reg [REC_W-1:0] mem [0:MAX_N-1];
	reg [1023:0] vec_path;
	reg [255:0] hdr_name;
	integer fd, rc, n_rec, n_err, i, l, b_tmp, k;
	reg rec_rst;
	reg exp_hv, exp_sv, exp_err;
	reg [1:0] exp_hk;
	reg [DATA_W-1:0] exp_hd, exp_sd;
	reg [DATA_W-1:0] sentinel;

	initial begin
		if (!$value$plusargs("vec=%s", vec_path)) begin
			$display("FAIL tb_ttb_topbuf: missing +vec=<path>");
			$fatal(1);
		end
		fd = $fopen(vec_path, "r");
		if (fd == 0) begin
			$display("FAIL tb_ttb_topbuf: cannot open %0s", vec_path);
			$fatal(1);
		end
		rc = $fscanf(fd, "// %s %d", hdr_name, n_rec);
		$fclose(fd);
		if (rc != 2 || n_rec <= 0 || n_rec > MAX_N) begin
			$display("FAIL tb_ttb_topbuf: invalid header in %0s (rc=%0d n_rec=%0d)", vec_path, rc, n_rec);
			$fatal(1);
		end

		$readmemh(vec_path, mem, 0, n_rec - 1);

		rst_n = 1'b0;
		beat = 2'd0;
		clr = 1'b0;
		in_v = 1'b0;
		in_kind = 2'd0;
		in_data = {DATA_W{1'b0}};
		pop_w0 = 1'b0;
		pop_e = 1'b0;
		repeat (2) @(posedge clk);
		#1;
		rst_n = 1'b1;

		n_err = 0;
		for (i = 0; i < n_rec; i = i + 1) begin
			@(negedge clk);
			rec_rst = mem[i][RST_LSB];
			b_tmp = ({30'd0, mem[i][BEAT_LSB +: 2]} + BEAT_SHIFT) % TTB_FR;
			beat    = b_tmp[1:0];
			clr     = mem[i][CLR_LSB];
			in_v    = mem[i][IN_LSB + DATA_W + 2];
			in_kind = mem[i][IN_LSB + DATA_W +: 2];
			in_data = mem[i][IN_LSB +: DATA_W];
			pop_w0  = mem[i][POPW0_LSB];
			pop_e   = mem[i][POPE_LSB];

			if (rec_rst) begin
				rst_n = 1'b0;
			end else begin
				rst_n = 1'b1;

				exp_sv  = mem[i][STOREV_LSB];
				exp_sd  = mem[i][STORED_LSB +: DATA_W];
				exp_err = mem[i][ERR_LSB];

				#1;
				for (l = 0; l < SA_NLANE; l = l + 1) begin
					exp_hv = mem[i][HEAD_BASE + (SA_NLANE - 1 - l) * WORD_W + DATA_W + 2];
					exp_hk = mem[i][HEAD_BASE + (SA_NLANE - 1 - l) * WORD_W + DATA_W +: 2];
					exp_hd = mem[i][HEAD_BASE + (SA_NLANE - 1 - l) * WORD_W +: DATA_W];
					if (head_v[l] !== exp_hv ||
					    (exp_hv && (head_kind[2*l +: 2] !== exp_hk || head_data[DATA_W*l +: DATA_W] !== exp_hd))) begin
						if (n_err < 10)
							$display("FAIL tb_ttb_topbuf(C=%0d,FR=%0d,D=%0d) cyc=%0d head%0d={%0b,%0d,%0x} exp={%0b,%0d,%0x}",
								SA_C, TTB_FR, SA_TOPBUF, i, l,
								head_v[l], head_kind[2*l +: 2], head_data[DATA_W*l +: DATA_W],
								exp_hv, exp_hk, exp_hd);
						n_err = n_err + 1;
					end
				end
				if (store_v !== exp_sv || (exp_sv && store_data !== exp_sd) || err !== exp_err) begin
					if (n_err < 10)
						$display("FAIL tb_ttb_topbuf(C=%0d,FR=%0d,D=%0d) cyc=%0d store={%0b,%0x} exp={%0b,%0x} err=%0b exp=%0b",
							SA_C, TTB_FR, SA_TOPBUF, i,
							store_v, store_data, exp_sv, exp_sd, err, exp_err);
					n_err = n_err + 1;
				end
			end

			@(posedge clk);
		end
		rst_n = 1'b1;

		/* Directed check: STORE arriving on beat == SA_NLANE - 1 when FIFO is completely full */
		if (BEAT_SHIFT == 0) begin
			@(negedge clk);
			beat = 2'd0; clr = 1'b1; in_v = 1'b0; pop_w0 = 1'b0; pop_e = 1'b0;
			@(posedge clk);
			@(negedge clk);
			clr = 1'b0;

			/* Fill lane LE to SA_TOPBUF exponent words */
			for (k = 0; k < SA_TOPBUF; k = k + 1) begin
				beat = LE[1:0];
				in_v = 1'b1;
				in_kind = K_EXP;
				in_data = {{(DATA_W-16){1'b0}}, 16'hA000 + k[15:0]};
				@(posedge clk);
				#1;
				if (err !== 1'b0) begin
					$display("FAIL tb_ttb_topbuf full-store fill err at k=%0d", k);
					n_err = n_err + 1;
				end
				@(negedge clk);
			end

			/* Send STORE on beat == LE while lane LE FIFO is 100% full */
			sentinel = {{(DATA_W-16){1'b0}}, 16'h5A5A};
			beat = LE[1:0];
			in_v = 1'b1;
			in_kind = K_STORE;
			in_data = sentinel;
			@(posedge clk);
			#1;
			if (store_v !== 1'b1 || store_data !== sentinel || err !== 1'b0) begin
				$display("FAIL tb_ttb_topbuf(C=%0d,FR=%0d,D=%0d) STORE on full FIFO: store_v=%0b store_data=%0x err=%0b",
					SA_C, TTB_FR, SA_TOPBUF, store_v, store_data, err);
				n_err = n_err + 1;
			end

			/* Verify all SA_TOPBUF queued words remain intact and drain cleanly */
			for (k = 0; k < SA_TOPBUF; k = k + 1) begin
				@(negedge clk);
				in_v = 1'b0;
				b_tmp = TTB_FR - 1;
				beat = b_tmp[1:0];
				pop_w0 = 1'b0;
				pop_e = 1'b1;
				#1;
				if (head_v[LE] !== 1'b1 || head_kind[2*LE +: 2] !== K_EXP ||
				    head_data[DATA_W*LE +: DATA_W] !== {{(DATA_W-16){1'b0}}, 16'hA000 + k[15:0]}) begin
					$display("FAIL tb_ttb_topbuf full-store drain mismatch at k=%0d", k);
					n_err = n_err + 1;
				end
				@(posedge clk);
				#1;
				if (err !== 1'b0) begin
					$display("FAIL tb_ttb_topbuf full-store drain err at k=%0d", k);
					n_err = n_err + 1;
				end
			end
			if (head_v[LE] !== 1'b0) begin
				$display("FAIL tb_ttb_topbuf full-store FIFO not empty after drain");
				n_err = n_err + 1;
			end
		end

		if (n_err != 0) begin
			$display("FAIL tb_ttb_topbuf(C=%0d,FR=%0d,D=%0d): %0d errors in %0d records",
				SA_C, TTB_FR, SA_TOPBUF, n_err, n_rec);
			$fatal(1);
		end
		$display("PASS tb_ttb_topbuf(C=%0d,FR=%0d,D=%0d): %0d records (+ full-FIFO STORE check)",
			SA_C, TTB_FR, SA_TOPBUF, n_rec);
		$finish;
	end
endmodule

`default_nettype wire
