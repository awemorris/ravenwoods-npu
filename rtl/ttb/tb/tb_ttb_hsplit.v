/*
 * Lumiere GPU
 * Copyright (C) 2026 Awe Morris
 *
 * SPDX-License-Identifier: Zlib
 */

`timescale 1ns / 1ps
`default_nettype none

module tb_ttb_hsplit;
	localparam MAX_N = 1100000;

	reg [15:0] h;
	wire sign;
	wire [10:0] sig;
	wire [4:0] exp;

	ttb_hsplit dut (
		.h    (h),
		.sign (sign),
		.sig  (sig),
		.exp  (exp)
	);

	reg [32:0] mem [0:MAX_N-1];
	reg [1023:0] vec_path;
	reg [255:0] hdr_name;
	integer fd;
	integer n_rec;
	integer n_err;
	integer i;
	integer rc;

	initial begin
		if (!$value$plusargs("vec=%s", vec_path)) begin
			$display("FAIL tb_ttb_hsplit: missing +vec=<path>");
			$fatal(1);
		end
		fd = $fopen(vec_path, "r");
		if (fd == 0) begin
			$display("FAIL tb_ttb_hsplit: cannot open %0s", vec_path);
			$fatal(1);
		end
		rc = $fscanf(fd, "// %s %d", hdr_name, n_rec);
		$fclose(fd);
		if (rc != 2 || n_rec <= 0 || n_rec > MAX_N) begin
			$display("FAIL tb_ttb_hsplit: invalid header in %0s (rc=%0d n_rec=%0d)", vec_path, rc, n_rec);
			$fatal(1);
		end

		$readmemh(vec_path, mem, 0, n_rec - 1);

		n_err = 0;
		h = 16'd0;
		#1;

		for (i = 0; i < n_rec; i = i + 1) begin
			h = mem[i][32:17];
			#1;
			if ({sign, sig, exp} !== mem[i][16:0]) begin
				if (n_err < 10)
					$display("FAIL tb_ttb_hsplit rec=%0d h=%04x got={%0b,%03x,%02x} exp={%0b,%03x,%02x}",
						i, h, sign, sig, exp, mem[i][16], mem[i][15:5], mem[i][4:0]);
				n_err = n_err + 1;
			end
		end

		if (n_err != 0) begin
			$display("FAIL tb_ttb_hsplit: %0d errors in %0d records", n_err, n_rec);
			$fatal(1);
		end
		$display("PASS tb_ttb_hsplit: %0d records", n_rec);
		$finish;
	end
endmodule

`default_nettype wire
