/*
 * Lumiere GPU
 * Copyright (C) 2026 Awe Morris
 *
 * SPDX-License-Identifier: Zlib
 */

`timescale 1ns / 1ps
`default_nettype none

module tb_ttb_divsqrt;
	/* fields from MSB: mode[1] f1[1] a[32] b[32] c[32] d[32] e[32] r0[32] r1[32] z[1] */
	localparam integer REC_W = 1 + 1 + 32*5 + 32*2 + 1;
	localparam integer MAX_N = 65536;

	reg        clk;
	reg        rst_n;
	reg        start;
	reg        mode;
	reg        f1;
	reg [31:0] a, b, c, d, e;
	wire       busy;
	wire       done;
	wire [31:0] r0, r1;
	wire       z;

	ttb_divsqrt dut (
		.clk   (clk),
		.rst_n (rst_n),
		.start (start),
		.mode  (mode),
		.f1    (f1),
		.a     (a),
		.b     (b),
		.c     (c),
		.d     (d),
		.e     (e),
		.busy  (busy),
		.done  (done),
		.r0    (r0),
		.r1    (r1),
		.z     (z)
	);

	initial clk = 1'b0;
	always #5 clk = ~clk;

	reg [REC_W-1:0] mem [0:MAX_N-1];
	reg [1023:0] vec_path;
	reg [255:0] hdr_name;
	integer fd, rc, n_rec, i, lat, max_lat, gap;
	reg [31:0] n_err;
	reg [31:0] exp_r0, exp_r1, hold_r0, hold_r1;
	reg        exp_z, hold_z;

	initial begin
		if (!$value$plusargs("vec=%s", vec_path)) begin
			$display("FAIL tb_ttb_divsqrt: missing +vec=<path>");
			$fatal(1);
		end
		fd = $fopen(vec_path, "r");
		if (fd == 0) begin
			$display("FAIL tb_ttb_divsqrt: cannot open %0s", vec_path);
			$fatal(1);
		end
		rc = $fscanf(fd, "// %s %d", hdr_name, n_rec);
		$fclose(fd);
		if (rc != 2 || n_rec <= 0 || n_rec > MAX_N) begin
			$display("FAIL tb_ttb_divsqrt: invalid header in %0s", vec_path);
			$fatal(1);
		end
		$readmemh(vec_path, mem, 0, n_rec - 1);

		rst_n = 1'b0;
		start = 1'b0; mode = 1'b0; f1 = 1'b0;
		a = 32'd0; b = 32'd0; c = 32'd0; d = 32'd0; e = 32'd0;
		repeat (2) @(posedge clk);
		#1;
		rst_n = 1'b1;

		/* Mid-flight reset check */
		@(negedge clk);
		start = 1'b1; mode = 1'b0; f1 = 1'b1;
		a = 32'h3F800000; b = 32'h40000000; c = 32'h40800000; d = 32'h3A83126F; e = 32'h00000000;
		@(posedge clk);
		@(negedge clk);
		start = 1'b0;
		repeat (5) @(posedge clk);
		#1;
		if (busy !== 1'b1) begin
			$display("FAIL tb_ttb_divsqrt: busy not 1 during mid-flight");
			$fatal(1);
		end
		rst_n = 1'b0;
		@(posedge clk);
		#1;
		if (busy !== 1'b0 || done !== 1'b0) begin
			$display("FAIL tb_ttb_divsqrt: busy/done not 0 after reset");
			$fatal(1);
		end
		rst_n = 1'b1;
		repeat (3) @(posedge clk);

		/* Run all vector records with mixed gaps: 0 (back-to-back on done), 1, and 3 (hold check) */
		n_err = 32'd0;
		max_lat = 0;
		for (i = 0; i < n_rec; i = i + 1) begin
			@(negedge clk);
			if (busy !== 1'b0) begin
				$display("FAIL tb_ttb_divsqrt: busy=1 before start at i=%0d", i);
				$fatal(1);
			end
			mode   = mem[i][226];
			f1     = mem[i][225];
			a      = mem[i][224:193];
			b      = mem[i][192:161];
			c      = mem[i][160:129];
			d      = mem[i][128:97];
			e      = mem[i][96:65];
			exp_r0 = mem[i][64:33];
			exp_r1 = mem[i][32:1];
			exp_z  = mem[i][0];
			start  = 1'b1;
			@(posedge clk);

			lat = 1;
			@(negedge clk);
			start = 1'b0;
			while (!done && lat <= dut.LATENCY_MAX + 5) begin
				if (busy !== 1'b1) begin
					$display("FAIL tb_ttb_divsqrt: busy=0 before done at i=%0d lat=%0d", i, lat);
					$fatal(1);
				end
				@(posedge clk);
				lat = lat + 1;
				@(negedge clk);
			end

			if (!done || lat > dut.LATENCY_MAX) begin
				$display("FAIL tb_ttb_divsqrt: timeout or lat=%0d > LATENCY_MAX=%0d at i=%0d",
					lat, dut.LATENCY_MAX, i);
				$fatal(1);
			end
			if (busy !== 1'b0) begin
				$display("FAIL tb_ttb_divsqrt: busy=1 on done cycle at i=%0d", i);
				$fatal(1);
			end
			if (lat > max_lat)
				max_lat = lat;

			if (r0 !== exp_r0 || r1 !== exp_r1 || z !== exp_z) begin
				$display("FAIL tb_ttb_divsqrt i=%0d mode=%0b f1=%0b got={%08x,%08x,%0b} exp={%08x,%08x,%0b}",
					i, mode, f1, r0, r1, z, exp_r0, exp_r1, exp_z);
				n_err = n_err + 32'd1;
				if (n_err >= 32'd10)
					$fatal(1);
			end

			hold_r0 = r0;
			hold_r1 = r1;
			hold_z  = z;

			/* Test gap=0 (launch on done cycle), gap=1, gap=3 (check result held & done=0) */
			gap = (i % 3 == 0) ? 0 : ((i % 3 == 1) ? 1 : 3);
			if (gap > 0) begin
				while (gap > 0) begin
					@(posedge clk);
					#1;
					if (done !== 1'b0 || r0 !== hold_r0 || r1 !== hold_r1 || z !== hold_z) begin
						$display("FAIL tb_ttb_divsqrt: output not held or extra done at i=%0d", i);
						$fatal(1);
					end
					gap = gap - 1;
				end
			end
		end

		if (n_err != 32'd0) begin
			$display("FAIL tb_ttb_divsqrt: %0d errors in %0d records", n_err, n_rec);
			$fatal(1);
		end
		$display("PASS tb_ttb_divsqrt: %0d records (max_lat=%0d <= LATENCY_MAX=%0d)",
			n_rec, max_lat, dut.LATENCY_MAX);
		$finish;
	end
endmodule

`default_nettype wire
