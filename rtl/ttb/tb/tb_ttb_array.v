/*
 * Lumiere GPU
 * Copyright (C) 2026 Awe Morris
 *
 * SPDX-License-Identifier: Zlib
 */

`timescale 1ns / 1ps
`default_nettype none

module tb_ttb_array #(
	parameter SA_NT      = 2,
	parameter SA_C       = 4,
	parameter SA_ACC_W   = 61,
	parameter TTB_FR     = 1,
	parameter SA_MACC    = 1,
	parameter SA_NMEM    = 3,
	parameter SA_MEM_AW  = 6,
	parameter SA_NEXP    = 8,
	parameter BEAT_SHIFT = 0
);
	localparam integer SA_NLANE = (TTB_FR == 1) ? 1 : 2;
	localparam integer CW       = $clog2(SA_C);
	localparam integer IW       = 2 * CW;
	localparam integer UW       = 2 + IW;
	localparam integer EW       = (SA_NEXP <= 1) ? 1 : $clog2(SA_NEXP);
	localparam integer DATA_W   = SA_C * 16;
	localparam integer WORD_W   = 3 + DATA_W;
	localparam integer RT_W     = 16 + SA_MEM_AW;
	localparam integer UX_W     = 1 + SA_ACC_W + 18;
	localparam integer BUS_W    = 1 + 3 + 6 + 4 + 1 + 8 + 2 + 2 + 2 + SA_MEM_AW +
	                              1 + EW + 1 + SA_C*19 +
	                              1 + 2 + 2 + SA_MEM_AW + EW + UW + SA_NLANE*RT_W;
	localparam integer REC_W    = 2 + BUS_W + WORD_W + SA_NT*UX_W + 1 + 4;
	localparam integer MAX_N    = 131072;

	/* Field LSBs from LSB up */
	localparam integer STATO_LSB = 0;
	localparam integer ERRO_LSB  = STATO_LSB + 4;
	localparam integer UX_BASE   = ERRO_LSB + 1;
	localparam integer UPO_LSB   = UX_BASE + SA_NT * UX_W;
	localparam integer IBUS_LSB  = UPO_LSB + WORD_W;
	localparam integer BEAT_LSB  = IBUS_LSB + BUS_W;

	/* Bus internal LSBs */
	localparam integer B_RT_BASE = 0;
	localparam integer B_U_LSB   = B_RT_BASE + SA_NLANE * RT_W;
	localparam integer B_FDN_LSB = B_U_LSB + UW;
	localparam integer B_FDA_LSB = B_FDN_LSB + EW;
	localparam integer B_FDS_LSB = B_FDA_LSB + SA_MEM_AW;
	localparam integer B_FDM_LSB = B_FDS_LSB + 2;
	localparam integer B_FDV_LSB = B_FDM_LSB + 2;
	localparam integer B_COL_LSB = B_FDV_LSB + 1;
	localparam integer B_ECL_LSB = B_COL_LSB + SA_C * 19;
	localparam integer B_EN_LSB  = B_ECL_LSB + 1;
	localparam integer B_EV_LSB  = B_EN_LSB + EW;
	localparam integer B_A_LSB   = B_EV_LSB + 1;
	localparam integer B_S_LSB   = B_A_LSB + SA_MEM_AW;
	localparam integer B_M_LSB   = B_S_LSB + 2;
	localparam integer B_X_LSB   = B_M_LSB + 2;
	localparam integer B_TIL_LSB = B_X_LSB + 2;
	localparam integer B_CEX_LSB = B_TIL_LSB + 8;
	localparam integer B_SH_LSB  = B_CEX_LSB + 1;
	localparam integer B_G_LSB   = B_SH_LSB + 4;
	localparam integer B_OP_LSB  = B_G_LSB + 6;
	localparam integer B_V_LSB   = B_OP_LSB + 3;

	reg clk_a;
	reg clk_f;
	reg rst_n;
	reg [1:0] beat;
	reg [BUS_W-1:0] ibus;

	wire up_o_v;
	wire [1:0] up_o_kind;
	wire [DATA_W-1:0] up_o_data;
	wire t_err_o;
	wire [3:0] t_stat_o;
	wire [SA_NT-1:0] ux_v;
	wire [SA_NT*SA_ACC_W-1:0] ux_s;
	wire [SA_NT*18-1:0] ux_e;

	wire [SA_NLANE-1:0]           i_rt_v;
	wire [SA_NLANE*8-1:0]         i_rt_tile;
	wire [SA_NLANE*2-1:0]         i_rt_kind;
	wire [SA_NLANE-1:0]           i_rt_exp;
	wire [SA_NLANE*2-1:0]         i_rt_m;
	wire [SA_NLANE*2-1:0]         i_rt_s;
	wire [SA_NLANE*SA_MEM_AW-1:0] i_rt_a;

	genvar gl;
	generate
		for (gl = 0; gl < SA_NLANE; gl = gl + 1) begin : g_rt_map
			localparam integer OFF = (SA_NLANE - 1 - gl) * RT_W;
			assign i_rt_a[gl*SA_MEM_AW +: SA_MEM_AW] = ibus[OFF +: SA_MEM_AW];
			assign i_rt_s[gl*2 +: 2]                 = ibus[OFF + SA_MEM_AW +: 2];
			assign i_rt_m[gl*2 +: 2]                 = ibus[OFF + SA_MEM_AW + 2 +: 2];
			assign i_rt_exp[gl]                      = ibus[OFF + SA_MEM_AW + 4];
			assign i_rt_kind[gl*2 +: 2]              = ibus[OFF + SA_MEM_AW + 5 +: 2];
			assign i_rt_tile[gl*8 +: 8]              = ibus[OFF + SA_MEM_AW + 7 +: 8];
			assign i_rt_v[gl]                        = ibus[OFF + SA_MEM_AW + 15];
		end
	endgenerate

	ttb_array #(
		.SA_NT(SA_NT),
		.SA_C(SA_C),
		.SA_ACC_W(SA_ACC_W),
		.TTB_FR(TTB_FR),
		.SA_MACC(SA_MACC),
		.SA_NMEM(SA_NMEM),
		.SA_MEM_AW(SA_MEM_AW),
		.SA_NEXP(SA_NEXP)
	) dut (
		.clk_a     (clk_a),
		.clk_f     (clk_f),
		.rst_n     (rst_n),
		.beat      (beat),
		.ntok      (32'd0),
		.i_v       (ibus[B_V_LSB]),
		.i_op      (ibus[B_OP_LSB +: 3]),
		.i_g       (ibus[B_G_LSB +: 6]),
		.i_sh      (ibus[B_SH_LSB +: 4]),
		.i_cexp    (ibus[B_CEX_LSB]),
		.i_tile    (ibus[B_TIL_LSB +: 8]),
		.i_x       (ibus[B_X_LSB +: 2]),
		.i_m       (ibus[B_M_LSB +: 2]),
		.i_s       (ibus[B_S_LSB +: 2]),
		.i_a       (ibus[B_A_LSB +: SA_MEM_AW]),
		.i_ev      (ibus[B_EV_LSB]),
		.i_en      (ibus[B_EN_LSB +: EW]),
		.i_eclr    (ibus[B_ECL_LSB]),
		.i_col     (ibus[B_COL_LSB +: SA_C*19]),
		.i_fd_v    (ibus[B_FDV_LSB]),
		.i_fd_m    (ibus[B_FDM_LSB +: 2]),
		.i_fd_s    (ibus[B_FDS_LSB +: 2]),
		.i_fd_a    (ibus[B_FDA_LSB +: SA_MEM_AW]),
		.i_fd_n    (ibus[B_FDN_LSB +: EW]),
		.i_u       (ibus[B_U_LSB +: UW]),
		.i_rt_v    (i_rt_v),
		.i_rt_tile (i_rt_tile),
		.i_rt_kind (i_rt_kind),
		.i_rt_exp  (i_rt_exp),
		.i_rt_m    (i_rt_m),
		.i_rt_s    (i_rt_s),
		.i_rt_a    (i_rt_a),
		.i_u_op    (4'd0),
		.i_u_fl    (4'd0),
		.i_u_grp   (6'd0),
		.i_ra_v    (1'b0),
		.i_ra_m    (2'd0),
		.i_ra_s    (2'd0),
		.i_ra_a    ({SA_MEM_AW{1'b0}}),
		.i_rb_v    (1'b0),
		.i_rb_m    (2'd0),
		.i_rb_s    (2'd0),
		.i_rb_a    ({SA_MEM_AW{1'b0}}),
		.i_w_v     (1'b0),
		.i_w_m     (2'd0),
		.i_w_s     (2'd0),
		.i_w_a     ({SA_MEM_AW{1'b0}}),
		.i_u_ev    (1'b0),
		.i_u_en    ({EW{1'b0}}),
		.i_u_eclr  (1'b0),
		.i_c0      (8'd0),
		.i_c1      (8'd0),
		.i_c2      (8'd0),
		.i_c3      (8'd0),
		.i_key     (16'd0),
		.up_o_v    (up_o_v),
		.up_o_kind (up_o_kind),
		.up_o_data (up_o_data),
		.t_err_o   (t_err_o),
		.t_stat_o  (t_stat_o),
		.ux_v      (ux_v),
		.ux_s      (ux_s),
		.ux_e      (ux_e)
	);

	reg [REC_W-1:0] mem [0:MAX_N-1];

	/* Assert SRAM ena == 0 and re == 0 on all clk_f edges outside capture beats */
	wire is_cap_beat;
	genvar gt_a, gm_a, gs_a;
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

		for (gt_a = 0; gt_a < SA_NT; gt_a = gt_a + 1) begin : g_tile_assert
			for (gm_a = 0; gm_a < SA_NMEM; gm_a = gm_a + 1) begin : g_sram_assert
				always @(posedge clk_f) begin
					if (rst_n && !is_cap_beat) begin
						if (dut.g_tile[gt_a].u_tile.u_mem.g_mem[gm_a].u_bram.ena !== 1'b0 ||
						    dut.g_tile[gt_a].u_tile.u_mem.g_mem[gm_a].u_bram.re !== 1'b0) begin
							$display("FAIL SRAM_EN_ASSERT tb_ttb_array(C=%0d,NT=%0d,FR=%0d,M=%0d) tile=%0d macro=%0d beat=%0d ena=%0b re=%0b",
								SA_C, SA_NT, TTB_FR, SA_MACC, gt_a, gm_a, beat,
								dut.g_tile[gt_a].u_tile.u_mem.g_mem[gm_a].u_bram.ena,
								dut.g_tile[gt_a].u_tile.u_mem.g_mem[gm_a].u_bram.re);
							$fatal(1);
						end
					end
				end
			end
		end
	endgenerate
	reg [1023:0] vec_path;
	reg [255:0] hdr_name;
	integer fd, rc, n_rec, n_err, i, g, b_raw, b_tmp, ubase;
	reg exp_upo_v, exp_ux_v, exp_err;
	reg [1:0] exp_upo_k;
	reg [DATA_W-1:0] exp_upo_d;
	reg [SA_ACC_W-1:0] exp_ux_s;
	reg [17:0] exp_ux_e;
	reg [3:0] exp_stat;

	initial begin
		if (!$value$plusargs("vec=%s", vec_path)) begin
			$display("FAIL tb_ttb_array: missing +vec=<path>");
			$fatal(1);
		end
		fd = $fopen(vec_path, "r");
		if (fd == 0) begin
			$display("FAIL tb_ttb_array: cannot open %0s", vec_path);
			$fatal(1);
		end
		rc = $fscanf(fd, "// %s %d", hdr_name, n_rec);
		$fclose(fd);
		if (rc != 2 || n_rec <= 0 || n_rec > MAX_N) begin
			$display("FAIL tb_ttb_array: invalid header in %0s (rc=%0d n_rec=%0d)", vec_path, rc, n_rec);
			$fatal(1);
		end

		$readmemh(vec_path, mem, 0, n_rec - 1);

		clk_a = 1'b0;
		clk_f = 1'b0;
		rst_n = 1'b0;
		beat  = 2'd0;
		ibus  = {BUS_W{1'b0}};

		repeat (2) begin
			#5; clk_f = 1'b1; clk_a = 1'b1;
			#5; clk_f = 1'b0; clk_a = 1'b0;
		end
		#1;
		rst_n = 1'b1;

		n_err = 0;
		for (i = 0; i < n_rec; i = i + 1) begin
			b_raw = {30'd0, mem[i][BEAT_LSB +: 2]};
			b_tmp = (b_raw + BEAT_SHIFT) % TTB_FR;
			beat  = b_tmp[1:0];
			ibus  = mem[i][IBUS_LSB +: BUS_W];

			exp_upo_v = mem[i][UPO_LSB + DATA_W + 2];
			exp_upo_k = mem[i][UPO_LSB + DATA_W +: 2];
			exp_upo_d = mem[i][UPO_LSB +: DATA_W];
			exp_err   = mem[i][ERRO_LSB];
			exp_stat  = mem[i][STATO_LSB +: 4];

			#1;
			if (up_o_v !== exp_upo_v ||
			    (exp_upo_v && (up_o_kind !== exp_upo_k || up_o_data !== exp_upo_d)) ||
			    t_err_o !== exp_err ||
			    t_stat_o !== exp_stat) begin
				if (n_err < 10)
					$display("FAIL tb_ttb_array(C=%0d,NT=%0d,FR=%0d,M=%0d) cyc=%0d upo={%0b,%0d,%0x}(exp {%0b,%0d,%0x}) err=%0b(exp %0b) stat=%0x(exp %0x)",
						SA_C, SA_NT, TTB_FR, SA_MACC, i,
						up_o_v, up_o_kind, up_o_data, exp_upo_v, exp_upo_k, exp_upo_d,
						t_err_o, exp_err, t_stat_o, exp_stat);
				n_err = n_err + 1;
			end

			for (g = 0; g < SA_NT; g = g + 1) begin
				ubase    = UX_BASE + (SA_NT - 1 - g) * UX_W;
				exp_ux_v = mem[i][ubase + SA_ACC_W + 18];
				exp_ux_s = mem[i][ubase + 18 +: SA_ACC_W];
				exp_ux_e = mem[i][ubase +: 18];
				if (ux_v[g] !== exp_ux_v ||
				    (exp_ux_v && (ux_s[g*SA_ACC_W +: SA_ACC_W] !== exp_ux_s || ux_e[g*18 +: 18] !== exp_ux_e))) begin
					if (n_err < 10)
						$display("FAIL tb_ttb_array(C=%0d,NT=%0d,FR=%0d,M=%0d) cyc=%0d tile=%0d ux={%0b,%0x,%0x}(exp {%0b,%0x,%0x})",
							SA_C, SA_NT, TTB_FR, SA_MACC, i, g,
							ux_v[g], ux_s[g*SA_ACC_W +: SA_ACC_W], ux_e[g*18 +: 18],
							exp_ux_v, exp_ux_s, exp_ux_e);
					n_err = n_err + 1;
				end
			end

			#4;
			clk_f = 1'b1;
			if (b_raw == TTB_FR - 1)
				clk_a = 1'b1;
			#5;
			clk_f = 1'b0;
			clk_a = 1'b0;
		end

		if (n_err != 0) begin
			$display("FAIL tb_ttb_array(C=%0d,NT=%0d,FR=%0d,M=%0d): %0d errors in %0d records",
				SA_C, SA_NT, TTB_FR, SA_MACC, n_err, n_rec);
			$fatal(1);
		end
		$display("PASS tb_ttb_array(C=%0d,NT=%0d,FR=%0d,M=%0d): %0d records",
			SA_C, SA_NT, TTB_FR, SA_MACC, n_rec);
		$finish;
	end
endmodule

`default_nettype wire
