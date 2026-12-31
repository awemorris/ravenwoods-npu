/*
 * Lumiere GPU
 * Copyright (C) 2026 Awe Morris
 *
 * SPDX-License-Identifier: Zlib
 */

`timescale 1ns / 1ps
`default_nettype none

module tb_ttb_wfmt;
	localparam MAX_N = 1100000;

	reg [2:0] fmt;
	reg [31:0] raw;
	reg [15:0] cmax;
	reg [7:0] z;
	wire sign;
	wire [11:0] sig;
	wire [5:0] sh;
	wire flag;

	ttb_wfmt dut (
		.fmt  (fmt),
		.raw  (raw),
		.cmax (cmax),
		.z    (z),
		.sign (sign),
		.sig  (sig),
		.sh   (sh),
		.flag (flag)
	);

	/* fields from MSB: fmt[3] raw[32] cmax[16] z[8] sign[1] sig[12] sh[6] flag[1] = 79 bits */
	reg [78:0] mem [0:MAX_N-1];
	reg [1023:0] vec_path;
	reg [255:0] hdr_name;
	integer fd;
	integer n_rec;
	integer n_err;
	integer i;
	integer rc;

	initial begin
		if (!$value$plusargs("vec=%s", vec_path)) begin
			$display("FAIL tb_ttb_wfmt: missing +vec=<path>");
			$fatal(1);
		end
		fd = $fopen(vec_path, "r");
		if (fd == 0) begin
			$display("FAIL tb_ttb_wfmt: cannot open %0s", vec_path);
			$fatal(1);
		end
		rc = $fscanf(fd, "// %s %d", hdr_name, n_rec);
		$fclose(fd);
		if (rc != 2 || n_rec <= 0 || n_rec > MAX_N) begin
			$display("FAIL tb_ttb_wfmt: invalid header in %0s (rc=%0d n_rec=%0d)", vec_path, rc, n_rec);
			$fatal(1);
		end

		$readmemh(vec_path, mem, 0, n_rec - 1);

		n_err = 0;
		fmt = 3'd0;
		raw = 32'd0;
		cmax = 16'd0;
		z = 8'd0;
		#1;

		for (i = 0; i < n_rec; i = i + 1) begin
			fmt  = mem[i][78:76];
			raw  = mem[i][75:44];
			cmax = mem[i][43:28];
			z    = mem[i][27:20];
			#1;
			if ({sign, sig, sh, flag} !== mem[i][19:0]) begin
				if (n_err < 10)
					$display("FAIL tb_ttb_wfmt rec=%0d fmt=%0d raw=%08x cmax=%04x z=%02x got={%0b,%03x,%02d,%0b} exp={%0b,%03x,%02d,%0b}",
						i, fmt, raw, cmax, z, sign, sig, sh, flag,
						mem[i][19], mem[i][18:7], mem[i][6:1], mem[i][0]);
				n_err = n_err + 1;
			end
		end

		if (n_err != 0) begin
			$display("FAIL tb_ttb_wfmt: %0d errors in %0d records", n_err, n_rec);
			$fatal(1);
		end
		$display("PASS tb_ttb_wfmt: %0d records", n_rec);
		$finish;
	end
endmodule

`default_nettype wire
