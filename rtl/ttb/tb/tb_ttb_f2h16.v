/*
 * Lumiere GPU
 * Copyright (C) 2026 Awe Morris
 *
 * SPDX-License-Identifier: Zlib
 */

`timescale 1ns / 1ps
`default_nettype none

module tb_ttb_f2h16;
	localparam MAX_N = 1100000;

	reg [31:0] f;
	reg pass_neginf;
	wire [15:0] h;
	wire sat;
	wire nan;

	ttb_f2h16 dut (
		.f           (f),
		.pass_neginf (pass_neginf),
		.h           (h),
		.sat         (sat),
		.nan         (nan)
	);

	/* fields from MSB: f[32] pass[1] h[16] sat[1] nan[1] = 51 bits */
	reg [50:0] mem [0:MAX_N-1];
	reg [1023:0] vec_path;
	reg [255:0] hdr_name;
	integer fd;
	integer n_rec;
	integer n_err;
	integer i;
	integer rc;

	initial begin
		if (!$value$plusargs("vec=%s", vec_path)) begin
			$display("FAIL tb_ttb_f2h16: missing +vec=<path>");
			$fatal(1);
		end
		fd = $fopen(vec_path, "r");
		if (fd == 0) begin
			$display("FAIL tb_ttb_f2h16: cannot open %0s", vec_path);
			$fatal(1);
		end
		rc = $fscanf(fd, "// %s %d", hdr_name, n_rec);
		$fclose(fd);
		if (rc != 2 || n_rec <= 0 || n_rec > MAX_N) begin
			$display("FAIL tb_ttb_f2h16: invalid header in %0s (rc=%0d n_rec=%0d)", vec_path, rc, n_rec);
			$fatal(1);
		end

		$readmemh(vec_path, mem, 0, n_rec - 1);

		n_err = 0;
		f = 32'd0;
		pass_neginf = 1'b0;
		#1;

		for (i = 0; i < n_rec; i = i + 1) begin
			f           = mem[i][50:19];
			pass_neginf = mem[i][18];
			#1;
			if ({h, sat, nan} !== mem[i][17:0]) begin
				if (n_err < 10)
					$display("FAIL tb_ttb_f2h16 rec=%0d f=%08x pass=%0b got={%04x,%0b,%0b} exp={%04x,%0b,%0b}",
						i, f, pass_neginf, h, sat, nan,
						mem[i][17:2], mem[i][1], mem[i][0]);
				n_err = n_err + 1;
			end
		end

		if (n_err != 0) begin
			$display("FAIL tb_ttb_f2h16: %0d errors in %0d records", n_err, n_rec);
			$fatal(1);
		end
		$display("PASS tb_ttb_f2h16: %0d records", n_rec);
		$finish;
	end
endmodule

`default_nettype wire
