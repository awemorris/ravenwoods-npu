/*
 * Lumiere GPU
 * Copyright (C) 2026 Awe Morris
 *
 * SPDX-License-Identifier: Zlib
 */

/*
 * tb_ttb_lib_fp: verify rtl/lib floating-point modules against TTB binary32
 * and FP16 conversion vectors:
 *   - am_fp_add (LAT = 0, with i_sub)
 *   - am_fp_mul (LAT = 0)
 *   - am_fp_h2f (DENORM = 1)
 *   - am_fp_div (sequential i_start -> o_done)
 */

`timescale 1ns / 1ps
`default_nettype none

module tb_ttb_lib_fp;
	localparam MAX_N = 1100000;

	reg clk;
	reg rst_n;
	initial clk = 1'b0;
	always #5 clk = ~clk;

	/* am_fp_add (LAT = 0) */
	reg [31:0] add_a, add_b;
	reg add_sub;
	wire add_ov;
	wire [31:0] add_r;

	am_fp_add #(
		.LAT(0)
	) u_add (
		.clk     (clk),
		.rst_n   (rst_n),
		.i_valid (1'b1),
		.i_a     (add_a),
		.i_b     (add_b),
		.i_sub   (add_sub),
		.o_valid (add_ov),
		.o_r     (add_r)
	);

	/* am_fp_mul (LAT = 0) */
	reg [31:0] mul_a, mul_b;
	wire mul_ov;
	wire [31:0] mul_r;

	am_fp_mul #(
		.LAT(0)
	) u_mul (
		.clk     (clk),
		.rst_n   (rst_n),
		.i_valid (1'b1),
		.i_a     (mul_a),
		.i_b     (mul_b),
		.o_valid (mul_ov),
		.o_r     (mul_r)
	);

	/* am_fp_h2f (DENORM = 1) */
	reg [15:0] h2f_h;
	wire [31:0] h2f_f;

	am_fp_h2f #(
		.DENORM(1),
		.LAT(0)
	) u_h2f (
		.h (h2f_h),
		.f (h2f_f)
	);

	/* am_fp_div (sequential) */
	reg div_start;
	reg [31:0] div_a, div_b;
	wire div_busy;
	wire div_done;
	wire [31:0] div_r;

	am_fp_div u_div (
		.clk     (clk),
		.rst_n   (rst_n),
		.i_start (div_start),
		.i_a     (div_a),
		.i_b     (div_b),
		.busy    (div_busy),
		.o_done  (div_done),
		.o_r     (div_r)
	);

	reg [96:0] mem97 [0:MAX_N-1];
	reg [95:0] mem96 [0:MAX_N-1];
	reg [47:0] mem48 [0:MAX_N-1];

	reg [1023:0] vec_dir;
	reg [1023:0] fmul_path;
	reg [1023:0] path;
	reg [255:0] hdr_name;
	integer fd, rc, n_rec, i, n_err, total_err, cyc;

	task open_and_count;
		input [1023:0] p;
		output integer cnt;
		begin
			fd = $fopen(p, "r");
			if (fd == 0) begin
				$display("FAIL tb_ttb_lib_fp: cannot open %0s", p);
				$fatal(1);
			end
			rc = $fscanf(fd, "// %s %d", hdr_name, cnt);
			$fclose(fd);
			if (rc != 2 || cnt <= 0 || cnt > MAX_N) begin
				$display("FAIL tb_ttb_lib_fp: invalid header in %0s (rc=%0d cnt=%0d)", p, rc, cnt);
				$fatal(1);
			end
		end
	endtask

	initial begin
		if (!$value$plusargs("vecdir=%s", vec_dir)) begin
			$display("FAIL tb_ttb_lib_fp: missing +vecdir=<dir>");
			$fatal(1);
		end

		rst_n = 1'b0;
		add_a = 32'd0;
		add_b = 32'd0;
		add_sub = 1'b0;
		mul_a = 32'd0;
		mul_b = 32'd0;
		h2f_h = 16'd0;
		div_start = 1'b0;
		div_a = 32'd0;
		div_b = 32'd0;
		repeat (2) @(posedge clk);
		#1;
		rst_n = 1'b1;

		total_err = 0;

		/* 1. am_fp_h2f (DENORM = 1) */
		$sformat(path, "%0s/h2f.hex", vec_dir);
		open_and_count(path, n_rec);
		$readmemh(path, mem48, 0, n_rec - 1);
		n_err = 0;
		for (i = 0; i < n_rec; i = i + 1) begin
			h2f_h = mem48[i][47:32];
			#1;
			if (h2f_f !== mem48[i][31:0]) begin
				if (n_err < 10)
					$display("FAIL am_fp_h2f rec=%0d h=%04x got=%08x exp=%08x",
						i, h2f_h, h2f_f, mem48[i][31:0]);
				n_err = n_err + 1;
			end
		end
		if (n_err != 0)
			$display("FAIL am_fp_h2f: %0d errors in %0d records", n_err, n_rec);
		else
			$display("PASS am_fp_h2f: %0d records", n_rec);
		total_err = total_err + n_err;

		/* 2. am_fp_add (LAT = 0, with i_sub) */
		$sformat(path, "%0s/fadd.hex", vec_dir);
		open_and_count(path, n_rec);
		$readmemh(path, mem97, 0, n_rec - 1);
		n_err = 0;
		for (i = 0; i < n_rec; i = i + 1) begin
			add_a   = mem97[i][96:65];
			add_b   = mem97[i][64:33];
			add_sub = mem97[i][32];
			#1;
			if (!add_ov || add_r !== mem97[i][31:0]) begin
				if (n_err < 10)
					$display("FAIL am_fp_add rec=%0d a=%08x b=%08x sub=%0b got=%08x(v=%0b) exp=%08x",
						i, add_a, add_b, add_sub, add_r, add_ov, mem97[i][31:0]);
				n_err = n_err + 1;
			end
		end
		if (n_err != 0)
			$display("FAIL am_fp_add: %0d errors in %0d records", n_err, n_rec);
		else
			$display("PASS am_fp_add: %0d records", n_rec);
		total_err = total_err + n_err;

		/* 3. am_fp_mul (LAT = 0) */
		if (!$value$plusargs("fmul=%s", fmul_path))
			$sformat(fmul_path, "%0s/fmul.hex", vec_dir);
		open_and_count(fmul_path, n_rec);
		$readmemh(fmul_path, mem96, 0, n_rec - 1);
		n_err = 0;
		for (i = 0; i < n_rec; i = i + 1) begin
			mul_a = mem96[i][95:64];
			mul_b = mem96[i][63:32];
			#1;
			if (!mul_ov || mul_r !== mem96[i][31:0]) begin
				if (n_err < 10)
					$display("FAIL am_fp_mul rec=%0d a=%08x b=%08x got=%08x(v=%0b) exp=%08x",
						i, mul_a, mul_b, mul_r, mul_ov, mem96[i][31:0]);
				n_err = n_err + 1;
			end
		end
		if (n_err != 0)
			$display("FAIL am_fp_mul: %0d errors in %0d records", n_err, n_rec);
		else
			$display("PASS am_fp_mul: %0d records", n_rec);
		total_err = total_err + n_err;

		/* 4. am_fp_div (sequential) */
		$sformat(path, "%0s/fdiv.hex", vec_dir);
		open_and_count(path, n_rec);
		$readmemh(path, mem96, 0, n_rec - 1);
		n_err = 0;
		for (i = 0; i < n_rec; i = i + 1) begin
			while (div_busy) @(posedge clk);
			@(negedge clk);
			div_a     = mem96[i][95:64];
			div_b     = mem96[i][63:32];
			div_start = 1'b1;
			@(posedge clk);
			@(negedge clk);
			div_start = 1'b0;
			cyc = 0;
			while (!div_done && cyc < 64) begin
				@(posedge clk);
				#1;
				cyc = cyc + 1;
			end
			if (!div_done || div_r !== mem96[i][31:0]) begin
				if (n_err < 10)
					$display("FAIL am_fp_div rec=%0d a=%08x b=%08x done=%0b got=%08x exp=%08x",
						i, div_a, div_b, div_done, div_r, mem96[i][31:0]);
				n_err = n_err + 1;
			end
		end
		if (n_err != 0)
			$display("FAIL am_fp_div: %0d errors in %0d records", n_err, n_rec);
		else
			$display("PASS am_fp_div: %0d records", n_rec);
		total_err = total_err + n_err;

		if (total_err != 0) begin
			$display("FAIL tb_ttb_lib_fp: total_err=%0d", total_err);
			$fatal(1);
		end
		$display("PASS tb_ttb_lib_fp: all 4 modules verified");
		$finish;
	end
endmodule

`default_nettype wire
