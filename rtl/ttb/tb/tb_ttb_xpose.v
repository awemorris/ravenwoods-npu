/*
 * Lumiere GPU
 * Copyright (C) 2026 Awe Morris
 *
 * SPDX-License-Identifier: Zlib
 */

`timescale 1ns / 1ps
`default_nettype none

module tb_ttb_xpose #(
	parameter SA_C = 4
);
	localparam integer RW = $clog2(SA_C);
	localparam integer DATA_W = SA_C * 16;
	/* fields from MSB: rst[1] clr[1] v[1] ld[1] d[DATA_W] first[1] sel[RW] qc[1] q[DATA_W] full[1] tv[1] */
	localparam integer REC_W = 1 + 1 + 1 + 1 + DATA_W + 1 + RW + 1 + DATA_W + 1 + 1;
	localparam integer MAX_N = 65536;

	localparam integer TV_LSB    = 0;
	localparam integer FULL_LSB  = 1;
	localparam integer Q_LSB     = 2;
	localparam integer QC_LSB    = Q_LSB + DATA_W;
	localparam integer SEL_LSB   = QC_LSB + 1;
	localparam integer FIRST_LSB = SEL_LSB + RW;
	localparam integer D_LSB     = FIRST_LSB + 1;
	localparam integer LD_LSB    = D_LSB + DATA_W;
	localparam integer V_LSB     = LD_LSB + 1;
	localparam integer CLR_LSB   = V_LSB + 1;
	localparam integer RST_LSB   = CLR_LSB + 1;

	reg clk;
	reg rst_n;
	reg clr;
	reg v;
	reg ld;
	reg [DATA_W-1:0] d;
	reg first;
	reg [RW-1:0] sel;
	wire [DATA_W-1:0] q;
	wire full;
	wire tv;

	ttb_xpose #(
		.SA_C(SA_C)
	) dut (
		.clk   (clk),
		.rst_n (rst_n),
		.clr   (clr),
		.v     (v),
		.ld    (ld),
		.d     (d),
		.first (first),
		.sel   (sel),
		.q     (q),
		.full  (full),
		.tv    (tv)
	);

	initial clk = 1'b0;
	always #5 clk = ~clk;

	reg [REC_W-1:0] mem [0:MAX_N-1];
	reg [1023:0] vec_path;
	reg [255:0] hdr_name;
	integer fd, rc, n_rec, n_err, i;
	reg rec_rst, exp_qc, exp_full, exp_tv;
	reg [DATA_W-1:0] exp_q;

	initial begin
		if (!$value$plusargs("vec=%s", vec_path)) begin
			$display("FAIL tb_ttb_xpose: missing +vec=<path>");
			$fatal(1);
		end
		fd = $fopen(vec_path, "r");
		if (fd == 0) begin
			$display("FAIL tb_ttb_xpose: cannot open %0s", vec_path);
			$fatal(1);
		end
		rc = $fscanf(fd, "// %s %d", hdr_name, n_rec);
		$fclose(fd);
		if (rc != 2 || n_rec <= 0 || n_rec > MAX_N) begin
			$display("FAIL tb_ttb_xpose: invalid header in %0s (rc=%0d n_rec=%0d)", vec_path, rc, n_rec);
			$fatal(1);
		end

		$readmemh(vec_path, mem, 0, n_rec - 1);

		rst_n = 1'b0;
		clr   = 1'b0;
		v     = 1'b0;
		ld    = 1'b0;
		d     = {DATA_W{1'b0}};
		first = 1'b0;
		sel   = {RW{1'b0}};
		repeat (2) @(posedge clk);
		#1;
		rst_n = 1'b1;

		n_err = 0;
		for (i = 0; i < n_rec; i = i + 1) begin
			@(negedge clk);
			rec_rst = mem[i][RST_LSB];
			clr     = mem[i][CLR_LSB];
			v       = mem[i][V_LSB];
			ld      = mem[i][LD_LSB];
			d       = mem[i][D_LSB +: DATA_W];
			first   = mem[i][FIRST_LSB];
			sel     = mem[i][SEL_LSB +: RW];

			if (rec_rst) begin
				rst_n = 1'b0;
			end else begin
				rst_n    = 1'b1;
				exp_qc   = mem[i][QC_LSB];
				exp_q    = mem[i][Q_LSB +: DATA_W];
				exp_full = mem[i][FULL_LSB];
				exp_tv   = mem[i][TV_LSB];

				#1;
				if (full !== exp_full || tv !== exp_tv || (exp_qc && q !== exp_q)) begin
					if (n_err < 10)
						$display("FAIL tb_ttb_xpose(C=%0d) cyc=%0d full=%0b(exp %0b) tv=%0b(exp %0b) qc=%0b q=%0x(exp %0x)",
							SA_C, i, full, exp_full, tv, exp_tv, exp_qc, q, exp_q);
					n_err = n_err + 1;
				end
			end

			@(posedge clk);
		end

		if (n_err != 0) begin
			$display("FAIL tb_ttb_xpose(C=%0d): %0d errors in %0d records", SA_C, n_err, n_rec);
			$fatal(1);
		end
		$display("PASS tb_ttb_xpose(C=%0d): %0d records", SA_C, n_rec);
		$finish;
	end
endmodule

`default_nettype wire
