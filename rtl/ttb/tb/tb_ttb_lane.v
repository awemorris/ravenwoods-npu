/*
 * Lumiere GPU
 * Copyright (C) 2026 Awe Morris
 *
 * SPDX-License-Identifier: Zlib
 */

`timescale 1ns / 1ps
`default_nettype none

module tb_ttb_lane #(
	parameter SA_C = 4,
	parameter TTB_FR = 1,
	parameter BEAT_SHIFT = 0
);
	localparam SA_NLANE = (TTB_FR == 1) ? 1 : 2;
	localparam DATA_W = SA_C * 16;
	localparam WORD_W = 3 + DATA_W;
	localparam REC_W = 1 + 2 + (SA_NLANE + 4) * WORD_W + 1;
	localparam MAX_N = 65536;

	/* Field LSBs in packed record (MSB-first):
	 * rst[1], beat[2], ent0..ent(NL-1), dn_i, up_i, dn_o, up_o, err[1] */
	localparam ERR_LSB  = 0;
	localparam UPO_LSB  = 1;
	localparam DNO_LSB  = UPO_LSB + WORD_W;
	localparam UPI_LSB  = DNO_LSB + WORD_W;
	localparam DNI_LSB  = UPI_LSB + WORD_W;
	localparam ENT_BASE = DNI_LSB + WORD_W;
	localparam BEAT_LSB = ENT_BASE + SA_NLANE * WORD_W;
	localparam RST_LSB  = BEAT_LSB + 2;

	reg clk;
	reg rst_n;
	reg [1:0] beat;
	reg [SA_NLANE-1:0] ent_load;
	reg [SA_NLANE*2-1:0] ent_kind;
	reg [SA_NLANE*DATA_W-1:0] ent_data;
	reg dn_i_v;
	reg [1:0] dn_i_kind;
	reg [DATA_W-1:0] dn_i_data;
	wire dn_o_v;
	wire [1:0] dn_o_kind;
	wire [DATA_W-1:0] dn_o_data;
	reg up_i_v;
	reg [1:0] up_i_kind;
	reg [DATA_W-1:0] up_i_data;
	wire up_o_v;
	wire [1:0] up_o_kind;
	wire [DATA_W-1:0] up_o_data;
	wire err;

	ttb_lane #(
		.SA_C(SA_C),
		.TTB_FR(TTB_FR)
	) dut (
		.clk       (clk),
		.rst_n     (rst_n),
		.beat      (beat),
		.ent_load  (ent_load),
		.ent_kind  (ent_kind),
		.ent_data  (ent_data),
		.dn_i_v    (dn_i_v),
		.dn_i_kind (dn_i_kind),
		.dn_i_data (dn_i_data),
		.dn_o_v    (dn_o_v),
		.dn_o_kind (dn_o_kind),
		.dn_o_data (dn_o_data),
		.up_i_v    (up_i_v),
		.up_i_kind (up_i_kind),
		.up_i_data (up_i_data),
		.up_o_v    (up_o_v),
		.up_o_kind (up_o_kind),
		.up_o_data (up_o_data),
		.err       (err)
	);

	initial clk = 1'b0;
	always #5 clk = ~clk;

	reg [REC_W-1:0] mem [0:MAX_N-1];
	reg [1023:0] vec_path;
	reg [255:0] hdr_name;
	integer fd, rc, n_rec, n_err, i, l;
	integer b_tmp;
	reg rec_rst;
	reg exp_dno_v, exp_upo_v, exp_err;
	reg [1:0] exp_dno_k, exp_upo_k;
	reg [DATA_W-1:0] exp_dno_d, exp_upo_d;

	initial begin
		if (!$value$plusargs("vec=%s", vec_path)) begin
			$display("FAIL tb_ttb_lane: missing +vec=<path>");
			$fatal(1);
		end
		fd = $fopen(vec_path, "r");
		if (fd == 0) begin
			$display("FAIL tb_ttb_lane: cannot open %0s", vec_path);
			$fatal(1);
		end
		rc = $fscanf(fd, "// %s %d", hdr_name, n_rec);
		$fclose(fd);
		if (rc != 2 || n_rec <= 0 || n_rec > MAX_N) begin
			$display("FAIL tb_ttb_lane: invalid header in %0s (rc=%0d n_rec=%0d)", vec_path, rc, n_rec);
			$fatal(1);
		end

		$readmemh(vec_path, mem, 0, n_rec - 1);

		rst_n = 1'b0;
		beat = 2'd0;
		ent_load = {SA_NLANE{1'b0}};
		ent_kind = {(SA_NLANE*2){1'b0}};
		ent_data = {(SA_NLANE*DATA_W){1'b0}};
		dn_i_v = 1'b0;
		dn_i_kind = 2'd0;
		dn_i_data = {DATA_W{1'b0}};
		up_i_v = 1'b0;
		up_i_kind = 2'd0;
		up_i_data = {DATA_W{1'b0}};
		repeat (2) @(posedge clk);
		#1;
		rst_n = 1'b1;

		n_err = 0;
		for (i = 0; i < n_rec; i = i + 1) begin
			@(negedge clk);
			rec_rst = mem[i][RST_LSB];
			b_tmp = ({30'd0, mem[i][BEAT_LSB +: 2]} + BEAT_SHIFT) % TTB_FR;
			beat = b_tmp[1:0];
			for (l = 0; l < SA_NLANE; l = l + 1) begin
				ent_load[l]                  = mem[i][ENT_BASE + (SA_NLANE - 1 - l) * WORD_W + DATA_W + 2];
				ent_kind[2*l +: 2]           = mem[i][ENT_BASE + (SA_NLANE - 1 - l) * WORD_W + DATA_W +: 2];
				ent_data[DATA_W*l +: DATA_W] = mem[i][ENT_BASE + (SA_NLANE - 1 - l) * WORD_W +: DATA_W];
			end
			dn_i_v    = mem[i][DNI_LSB + DATA_W + 2];
			dn_i_kind = mem[i][DNI_LSB + DATA_W +: 2];
			dn_i_data = mem[i][DNI_LSB +: DATA_W];
			up_i_v    = mem[i][UPI_LSB + DATA_W + 2];
			up_i_kind = mem[i][UPI_LSB + DATA_W +: 2];
			up_i_data = mem[i][UPI_LSB +: DATA_W];

			if (rec_rst) begin
				rst_n = 1'b0;
			end else begin
				rst_n = 1'b1;

				exp_dno_v = mem[i][DNO_LSB + DATA_W + 2];
				exp_dno_k = mem[i][DNO_LSB + DATA_W +: 2];
				exp_dno_d = mem[i][DNO_LSB +: DATA_W];
				exp_upo_v = mem[i][UPO_LSB + DATA_W + 2];
				exp_upo_k = mem[i][UPO_LSB + DATA_W +: 2];
				exp_upo_d = mem[i][UPO_LSB +: DATA_W];
				exp_err   = mem[i][ERR_LSB];

				#1;
				if (dn_o_v !== exp_dno_v ||
				    (exp_dno_v && (dn_o_kind !== exp_dno_k || dn_o_data !== exp_dno_d)) ||
				    up_o_v !== exp_upo_v ||
				    (exp_upo_v && (up_o_kind !== exp_upo_k || up_o_data !== exp_upo_d)) ||
				    err !== exp_err) begin
					if (n_err < 10)
						$display("FAIL tb_ttb_lane(C=%0d,FR=%0d) cyc=%0d dno={%0b,%0d,%0x} exp={%0b,%0d,%0x} upo={%0b,%0d,%0x} exp={%0b,%0d,%0x} err=%0b exp=%0b",
							SA_C, TTB_FR, i,
							dn_o_v, dn_o_kind, dn_o_data, exp_dno_v, exp_dno_k, exp_dno_d,
							up_o_v, up_o_kind, up_o_data, exp_upo_v, exp_upo_k, exp_upo_d,
							err, exp_err);
					n_err = n_err + 1;
				end
			end

			@(posedge clk);
		end

		if (n_err != 0) begin
			$display("FAIL tb_ttb_lane(C=%0d,FR=%0d): %0d errors in %0d records", SA_C, TTB_FR, n_err, n_rec);
			$fatal(1);
		end
		$display("PASS tb_ttb_lane(C=%0d,FR=%0d): %0d records", SA_C, TTB_FR, n_rec);
		$finish;
	end
endmodule

`default_nettype wire
