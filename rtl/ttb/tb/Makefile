# TTB Stage 1 verification suite

ROOT := $(abspath $(CURDIR)/../../..)
RTL  := $(ROOT)/rtl/ttb
LIB  := $(ROOT)/rtl/lib/lib-v003-ultrascale+
WORK := $(ROOT)/build/ttb-tb

N_RECORDS ?= 100000
N_RECORDS3 ?= 30000
N_GROUPS2 ?= 30
N_TOKENS4 ?= 6000
N_TOKENS5 ?= 4000
VEC1 ?= $(WORK)/vec-seed1
VEC2 ?= $(WORK)/vec-seed2
VEC2_1 ?= $(WORK)/vec2-seed1
VEC2_2 ?= $(WORK)/vec2-seed2
VEC3_1 ?= $(WORK)/vec3-seed1
VEC3_2 ?= $(WORK)/vec3-seed2
VEC4_1 ?= $(WORK)/vec4-seed1
VEC4_2 ?= $(WORK)/vec4-seed2
VEC4_FLOW ?= $(WORK)/vec4-flow
VEC5_1 ?= $(WORK)/vec5-seed1
VEC5_2 ?= $(WORK)/vec5-seed2
VEC5B ?= $(WORK)/vec5b
VEC7 ?= $(WORK)/vec7
DUT ?= core
SA_FIFO_BYTES ?= 1024
LAT ?= 10
RDY_N ?= 1
RDY_D ?= 1

VERILATOR ?= verilator
PYTHON3   ?= python3
VFLAGS    := --binary -j 1
LIB_Y     := -y $(LIB)/arith -y $(LIB)/fp -y $(LIB)/mem -y $(LIB)/bus
LIB_SRCS  := $(wildcard $(LIB)/arith/*.v $(LIB)/fp/*.v $(LIB)/mem/*.v $(LIB)/bus/*.v)
LIB_VLT   := $(WORK)/lib.vlt

FMUL1 ?= $(VEC1)/fmul.hex
FMUL2 ?= $(VEC2)/fmul.hex

ACC_WS := 48 61 80
SA_CS  := 4 8 16
TTB_FRS := 1 2 4

.PHONY: all vecs vecs2 vecs3 vecs4 vecs5 vecs5b vecs7 lint lint2 lint3 lint4 lint5 lint5b lint6 lint7 unit2 test test2 test3 test4 test5 test5b test6 test7 negcheck negcheck2 negcheck3 negcheck4 clean

all: lint lint2 lint3 lint4 lint5 lint5b lint6 lint7 unit2 test test2 test3 test4 test5 test5b test6 test7

define CHECK_INVALID
	@OUT=$$($(1) 2>&1) && { echo "FAIL: accepted $(2)"; exit 1; } || echo "$$OUT" | grep -q 'ttb_invalid_' || { echo "FAIL: rejected $(2) without ttb_invalid_"; echo "$$OUT"; exit 1; }
endef

$(LIB_VLT):
	@mkdir -p $(WORK)
	@printf '`verilator_config\nlint_off -file "*rtl/lib/*"\n' > $@

$(WORK)/vec-seed1/.done: ttb_vec.py
	@mkdir -p $(WORK)/vec-seed1
	$(PYTHON3) ttb_vec.py --out $(WORK)/vec-seed1 --seed 1 --n $(N_RECORDS)
	@touch $@

$(WORK)/vec-seed2/.done: ttb_vec.py
	@mkdir -p $(WORK)/vec-seed2
	$(PYTHON3) ttb_vec.py --out $(WORK)/vec-seed2 --seed 2 --n $(N_RECORDS)
	@touch $@

vecs: $(WORK)/vec-seed1/.done $(WORK)/vec-seed2/.done

$(WORK)/vec3-seed1/.done: ttb_vec3.py ttb_vec.py
	@mkdir -p $(WORK)/vec3-seed1
	$(PYTHON3) ttb_vec3.py --out $(WORK)/vec3-seed1 --seed 1 --n $(N_RECORDS3)
	@touch $@

$(WORK)/vec3-seed2/.done: ttb_vec3.py ttb_vec.py
	@mkdir -p $(WORK)/vec3-seed2
	$(PYTHON3) ttb_vec3.py --out $(WORK)/vec3-seed2 --seed 2 --n $(N_RECORDS3)
	@touch $@

vecs3: $(WORK)/vec3-seed1/.done $(WORK)/vec3-seed2/.done

$(WORK)/vec2-seed%/.done: ttb_vec2.py ttb_vec.py ttb_vec3.py
	@mkdir -p $(@D)
	$(PYTHON3) ttb_vec2.py --out $(@D) --seed $* --groups $(N_GROUPS2)
	@touch $@

vecs2: $(WORK)/vec2-seed1/.done $(WORK)/vec2-seed2/.done

$(WORK)/vec4-seed%/.done: ttb_vec4.py ttb_vec.py ttb_vec2.py ttb_vec3.py
	@mkdir -p $(@D)
	$(PYTHON3) ttb_vec4.py --out $(@D) --seed $* --n $(N_TOKENS4)
	@touch $@

# The recorded sets of one tile in an array are kept packed.
$(WORK)/vec4-flow/.done: $(wildcard flow/*)
	@mkdir -p $(@D)
	@for F in a b c; do \
		xz -dc flow/flow_$$F.hex.xz > $(@D)/flow_$$F.hex && cp flow/flow_$$F.vh $(@D)/ || exit 1; \
	done
	@touch $@

vecs4: $(WORK)/vec4-seed1/.done $(WORK)/vec4-seed2/.done $(WORK)/vec4-flow/.done

$(WORK)/vec5-seed%/.done: ttb_vec5.py ttb_vec.py ttb_vec3.py
	@mkdir -p $(@D)
	$(PYTHON3) ttb_vec5.py --out $(@D) --seed $* --n $(N_TOKENS5)
	@touch $@

$(WORK)/vec5-extra-seed%/.done: ttb_vec5.py ttb_vec.py ttb_vec3.py
	@mkdir -p $(@D)
	$(PYTHON3) ttb_vec5.py --out $(@D) --seed $* --n $(N_TOKENS5) --only extra
	@touch $@

vecs5: $(WORK)/vec5-seed1/.done $(WORK)/vec5-seed2/.done

lint: $(LIB_VLT)
	$(VERILATOR) --lint-only -Wall $(RTL)/ttb_hsplit.v
	$(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) $(RTL)/ttb_wfmt.v
	@for W in $(ACC_WS); do \
		$(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -GSA_ACC_W=$$W $(RTL)/ttb_pe.v || exit 1; \
	done
	$(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) $(RTL)/ttb_f2h16.v
	@for W in $(ACC_WS); do \
		$(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -GSA_ACC_W=$$W $(RTL)/ttb_acc2f.v || exit 1; \
	done
	@for W in 47 81; do \
		OUT=$$($(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -GSA_ACC_W=$$W $(RTL)/ttb_pe.v 2>&1) && { echo "FAIL: ttb_pe accepted SA_ACC_W=$$W"; exit 1; } || echo "$$OUT" | grep -q 'ttb_invalid_' || { echo "FAIL: ttb_pe SA_ACC_W=$$W missing ttb_invalid_"; exit 1; }; \
		OUT=$$($(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -GSA_ACC_W=$$W $(RTL)/ttb_acc2f.v 2>&1) && { echo "FAIL: ttb_acc2f accepted SA_ACC_W=$$W"; exit 1; } || echo "$$OUT" | grep -q 'ttb_invalid_' || { echo "FAIL: ttb_acc2f SA_ACC_W=$$W missing ttb_invalid_"; exit 1; }; \
	done
	@echo "PASS lint (0 warnings; SA_ACC_W=47 and 81 rejected with ttb_invalid_)"

lint3: $(LIB_VLT)
	@for C in $(SA_CS); do \
		D=$$((2 * C + 10)); \
		for FR in $(TTB_FRS); do \
			$(VERILATOR) --lint-only -Wall -GSA_C=$$C -GTTB_FR=$$FR $(RTL)/ttb_lane.v || exit 1; \
			$(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -GSA_C=$$C -GTTB_FR=$$FR -GSA_TOPBUF=$$D $(RTL)/ttb_topbuf.v || exit 1; \
		done; \
	done
	$(call CHECK_INVALID,$(VERILATOR) --lint-only -Wall -GSA_C=2 -GTTB_FR=1 $(RTL)/ttb_lane.v,ttb_lane SA_C=2)
	$(call CHECK_INVALID,$(VERILATOR) --lint-only -Wall -GSA_C=4 -GTTB_FR=3 $(RTL)/ttb_lane.v,ttb_lane TTB_FR=3)
	$(call CHECK_INVALID,$(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -GSA_C=2 -GTTB_FR=1 -GSA_TOPBUF=18 $(RTL)/ttb_topbuf.v,ttb_topbuf SA_C=2)
	$(call CHECK_INVALID,$(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -GSA_C=4 -GTTB_FR=3 -GSA_TOPBUF=18 $(RTL)/ttb_topbuf.v,ttb_topbuf TTB_FR=3)
	$(call CHECK_INVALID,$(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -GSA_C=4 -GTTB_FR=1 -GSA_TOPBUF=1 $(RTL)/ttb_topbuf.v,ttb_topbuf SA_TOPBUF=1)
	@echo "PASS lint3 (0 warnings; invalid SA_C/TTB_FR/SA_TOPBUF rejected with ttb_invalid_)"

STAGE2_RTL := $(RTL)/ttb_feed.v $(RTL)/ttb_tile_mem.v $(RTL)/ttb_drain.v $(RTL)/ttb_tile.v $(RTL)/ttb_array.v

lint2: $(LIB_VLT) $(LIB_SRCS) $(STAGE2_RTL)
	$(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -y $(RTL) $(RTL)/ttb_feed.v
	$(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -y $(RTL) $(RTL)/ttb_tile_mem.v
	$(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -y $(RTL) $(RTL)/ttb_drain.v
	$(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -y $(RTL) $(RTL)/ttb_tile.v
	$(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -y $(RTL) $(RTL)/ttb_array.v
	$(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -y $(RTL) -GSA_C=8 -GSA_NMEM=3 -GSA_MACC=1 $(RTL)/ttb_feed.v
	@for CFG in "1 1 3" "2 1 3" "2 2 2" "4 1 3" "4 2 2" "4 4 2"; do \
		set -- $$CFG; \
		$(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -y $(RTL) -GSA_C=4 -GTTB_FR=$$1 -GSA_MACC=$$2 -GSA_NMEM=$$3 -GSA_MEM_AW=6 -GSA_NEXP=8 $(RTL)/ttb_tile_mem.v || exit 1; \
	done
	@for W in $(ACC_WS); do \
		$(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -y $(RTL) -GSA_C=4 -GSA_ACC_W=$$W $(RTL)/ttb_drain.v || exit 1; \
		$(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -y $(RTL) -GSA_C=4 -GSA_ACC_W=$$W -GTTB_FR=4 -GSA_MACC=2 -GSA_NMEM=2 -GSA_MEM_AW=6 -GSA_NEXP=8 $(RTL)/ttb_tile.v || exit 1; \
	done
	$(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -y $(RTL) -GSA_C=4 -GSA_ACC_W=61 -GTTB_FR=4 -GSA_MACC=2 -GSA_NMEM=2 -GSA_MEM_AW=6 -GSA_NEXP=5 $(RTL)/ttb_tile.v
	@for NT in 1 2 3; do \
		$(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -y $(RTL) -GSA_NT=$$NT -GSA_C=4 -GSA_ACC_W=61 -GTTB_FR=2 -GSA_MACC=2 -GSA_NMEM=2 -GSA_MEM_AW=6 -GSA_NEXP=8 $(RTL)/ttb_array.v || exit 1; \
	done
	$(call CHECK_INVALID,$(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -y $(RTL) -GSA_NMEM=2 -GSA_MACC=1 $(RTL)/ttb_feed.v,ttb_feed SA_MACC*SA_NMEM=2)
	$(call CHECK_INVALID,$(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -y $(RTL) -GTTB_FR=2 -GSA_MACC=4 -GSA_NMEM=2 $(RTL)/ttb_tile_mem.v,ttb_tile_mem MACC=4 FR=2)
	$(call CHECK_INVALID,$(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -y $(RTL) -GSA_MEM_AW=2 -GSA_NEXP=5 $(RTL)/ttb_tile_mem.v,ttb_tile_mem EW>SA_MEM_AW)
	$(call CHECK_INVALID,$(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -y $(RTL) -GSA_C=4 -GSA_ACC_W=47 $(RTL)/ttb_drain.v,ttb_drain SA_ACC_W=47)
	$(call CHECK_INVALID,$(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -y $(RTL) -GSA_C=2 $(RTL)/ttb_tile.v,ttb_tile SA_C=2)
	$(call CHECK_INVALID,$(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -y $(RTL) -GSA_NT=0 $(RTL)/ttb_array.v,ttb_array SA_NT=0)
	$(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -y $(RTL) -GSA_MEM_AW=1 -GSA_NEXP=2 $(RTL)/ttb_tile_mem.v
	$(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -y $(RTL) -GSA_MEM_AW=1 -GSA_NEXP=2 $(RTL)/ttb_tile.v
	$(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -y $(RTL) -GSA_MEM_AW=1 -GSA_NEXP=2 $(RTL)/ttb_array.v
	$(call CHECK_INVALID,$(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -y $(RTL) -GSA_MEM_AW=0 -GSA_NEXP=1 $(RTL)/ttb_tile_mem.v,ttb_tile_mem SA_MEM_AW=0)
	$(call CHECK_INVALID,$(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -y $(RTL) -GSA_MEM_AW=0 -GSA_NEXP=1 $(RTL)/ttb_tile.v,ttb_tile SA_MEM_AW=0)
	$(call CHECK_INVALID,$(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -y $(RTL) -GSA_MEM_AW=0 -GSA_NEXP=1 $(RTL)/ttb_array.v,ttb_array SA_MEM_AW=0)
	$(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -y $(RTL) -GSA_NT=255 -GSA_MEM_AW=20 -GSA_NGRP=64 -GSA_NEXP=1024 -GSA_LF=3 $(RTL)/ttb_tile.v
	$(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -y $(RTL) -GSA_NT=3 -GSA_MEM_AW=20 -GSA_NGRP=64 -GSA_NEXP=1024 -GSA_LF=3 $(RTL)/ttb_array.v
	$(call CHECK_INVALID,$(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -y $(RTL) -GSA_LF=2 $(RTL)/ttb_feed.v,ttb_feed SA_LF=2)
	$(call CHECK_INVALID,$(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -y $(RTL) -GSA_LF=4 $(RTL)/ttb_feed.v,ttb_feed SA_LF=4)
	@for BAD in "-GSA_MEM_AW=21" "-GSA_NGRP=65" "-GSA_MEM_AW=15 -GSA_NEXP=1025" "-GSA_LF=2" "-GSA_LF=4"; do \
		OUT=$$($(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -y $(RTL) $$BAD $(RTL)/ttb_tile.v 2>&1) && { echo "FAIL: ttb_tile accepted $$BAD"; exit 1; } || echo "$$OUT" | grep -q 'ttb_invalid_' || { echo "FAIL: ttb_tile $$BAD missing ttb_invalid_"; exit 1; }; \
		OUT=$$($(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -y $(RTL) $$BAD $(RTL)/ttb_array.v 2>&1) && { echo "FAIL: ttb_array accepted $$BAD"; exit 1; } || echo "$$OUT" | grep -q 'ttb_invalid_' || { echo "FAIL: ttb_array $$BAD missing ttb_invalid_"; exit 1; }; \
	done
	$(call CHECK_INVALID,$(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -y $(RTL) -GSA_NT=256 $(RTL)/ttb_array.v,ttb_array SA_NT=256)
	@echo "PASS lint2 (0 warnings, 0 arith-lint errors; boundary & ttb_invalid_ checks verified)"

unit2: $(LIB_VLT) $(LIB_SRCS) $(STAGE2_RTL) tb_ttb_feed.v tb_ttb_tile_mem.v tb_ttb_drain.v
	@mkdir -p $(WORK)
	$(VERILATOR) $(VFLAGS) $(LIB_VLT) $(LIB_Y) -y $(RTL) --Mdir $(WORK)/obj_feed --top-module tb_ttb_feed $(RTL)/ttb_feed.v tb_ttb_feed.v
	$(WORK)/obj_feed/Vtb_ttb_feed
	@for CFG in "1 1 3" "2 2 2" "4 2 2" "4 4 2"; do \
		set -- $$CFG; \
		$(VERILATOR) $(VFLAGS) $(LIB_VLT) $(LIB_Y) -y $(RTL) -GTTB_FR=$$1 -GSA_MACC=$$2 -GSA_NMEM=$$3 --Mdir $(WORK)/obj_mem_fr$$1_m$$2 --top-module tb_ttb_tile_mem $(RTL)/ttb_tile_mem.v tb_ttb_tile_mem.v || exit 1; \
		$(WORK)/obj_mem_fr$$1_m$$2/Vtb_ttb_tile_mem || exit 1; \
	done
	$(VERILATOR) $(VFLAGS) $(LIB_VLT) $(LIB_Y) -y $(RTL) --Mdir $(WORK)/obj_drain --top-module tb_ttb_drain $(RTL)/ttb_drain.v tb_ttb_drain.v
	$(WORK)/obj_drain/Vtb_ttb_drain
	@echo "PASS unit2 (tb_ttb_feed, tb_ttb_tile_mem x4, tb_ttb_drain)"

$(WORK)/obj_hsplit/Vtb_ttb_hsplit: $(RTL)/ttb_hsplit.v tb_ttb_hsplit.v
	@mkdir -p $(WORK)
	$(VERILATOR) $(VFLAGS) --Mdir $(WORK)/obj_hsplit --top-module tb_ttb_hsplit $^

$(WORK)/obj_wfmt/Vtb_ttb_wfmt: $(RTL)/ttb_wfmt.v tb_ttb_wfmt.v $(LIB_VLT) $(LIB_SRCS)
	@mkdir -p $(WORK)
	$(VERILATOR) $(VFLAGS) $(LIB_VLT) $(LIB_Y) --Mdir $(WORK)/obj_wfmt --top-module tb_ttb_wfmt $(RTL)/ttb_wfmt.v tb_ttb_wfmt.v

$(WORK)/obj_pe_w%/Vtb_ttb_pe: $(RTL)/ttb_pe.v tb_ttb_pe.v $(LIB_VLT) $(LIB_SRCS)
	@mkdir -p $(WORK)
	$(VERILATOR) $(VFLAGS) $(LIB_VLT) $(LIB_Y) -GSA_ACC_W=$* --Mdir $(WORK)/obj_pe_w$* --top-module tb_ttb_pe $(RTL)/ttb_pe.v tb_ttb_pe.v

$(WORK)/obj_f2h16/Vtb_ttb_f2h16: $(RTL)/ttb_f2h16.v tb_ttb_f2h16.v $(LIB_VLT) $(LIB_SRCS)
	@mkdir -p $(WORK)
	$(VERILATOR) $(VFLAGS) $(LIB_VLT) $(LIB_Y) --Mdir $(WORK)/obj_f2h16 --top-module tb_ttb_f2h16 $(RTL)/ttb_f2h16.v tb_ttb_f2h16.v

$(WORK)/obj_acc2f_w%/Vtb_ttb_acc2f: $(RTL)/ttb_acc2f.v tb_ttb_acc2f.v $(LIB_VLT) $(LIB_SRCS)
	@mkdir -p $(WORK)
	$(VERILATOR) $(VFLAGS) $(LIB_VLT) $(LIB_Y) -GSA_ACC_W=$* --Mdir $(WORK)/obj_acc2f_w$* --top-module tb_ttb_acc2f $(RTL)/ttb_acc2f.v tb_ttb_acc2f.v

$(WORK)/obj_lib_fp/Vtb_ttb_lib_fp: tb_ttb_lib_fp.v $(LIB_VLT) $(LIB_SRCS)
	@mkdir -p $(WORK)
	$(VERILATOR) $(VFLAGS) $(LIB_VLT) $(LIB_Y) --Mdir $(WORK)/obj_lib_fp --top-module tb_ttb_lib_fp tb_ttb_lib_fp.v

BINS := \
	$(WORK)/obj_hsplit/Vtb_ttb_hsplit \
	$(WORK)/obj_wfmt/Vtb_ttb_wfmt \
	$(WORK)/obj_pe_w48/Vtb_ttb_pe \
	$(WORK)/obj_pe_w61/Vtb_ttb_pe \
	$(WORK)/obj_pe_w80/Vtb_ttb_pe \
	$(WORK)/obj_f2h16/Vtb_ttb_f2h16 \
	$(WORK)/obj_acc2f_w48/Vtb_ttb_acc2f \
	$(WORK)/obj_acc2f_w61/Vtb_ttb_acc2f \
	$(WORK)/obj_acc2f_w80/Vtb_ttb_acc2f \
	$(WORK)/obj_lib_fp/Vtb_ttb_lib_fp

test: $(BINS)
	@if [ "$(VEC1)" = "$(WORK)/vec-seed1" ] && [ ! -f "$(WORK)/vec-seed1/.done" ]; then $(MAKE) vecs; fi
	$(WORK)/obj_hsplit/Vtb_ttb_hsplit +vec=$(VEC1)/hsplit.hex
	$(WORK)/obj_hsplit/Vtb_ttb_hsplit +vec=$(VEC2)/hsplit.hex
	$(WORK)/obj_wfmt/Vtb_ttb_wfmt +vec=$(VEC1)/wfmt.hex
	$(WORK)/obj_wfmt/Vtb_ttb_wfmt +vec=$(VEC2)/wfmt.hex
	@for W in $(ACC_WS); do \
		$(WORK)/obj_pe_w$$W/Vtb_ttb_pe +vec=$(VEC1)/pe_w$$W.hex +bubble=0 || exit 1; \
		$(WORK)/obj_pe_w$$W/Vtb_ttb_pe +vec=$(VEC2)/pe_w$$W.hex +bubble=0 || exit 1; \
		$(WORK)/obj_pe_w$$W/Vtb_ttb_pe +vec=$(VEC1)/pe_w$$W.hex +bubble=20 +seed=11 || exit 1; \
		$(WORK)/obj_pe_w$$W/Vtb_ttb_pe +vec=$(VEC1)/pe_w$$W.hex +bubble=50 +seed=22 || exit 1; \
		$(WORK)/obj_pe_w$$W/Vtb_ttb_pe +vec=$(VEC2)/pe_w$$W.hex +bubble=80 +seed=33 || exit 1; \
	done
	$(WORK)/obj_f2h16/Vtb_ttb_f2h16 +vec=$(VEC1)/f2h16.hex
	$(WORK)/obj_f2h16/Vtb_ttb_f2h16 +vec=$(VEC2)/f2h16.hex
	@for W in $(ACC_WS); do \
		$(WORK)/obj_acc2f_w$$W/Vtb_ttb_acc2f +vec=$(VEC1)/acc2f_w$$W.hex +bubble=0 || exit 1; \
		$(WORK)/obj_acc2f_w$$W/Vtb_ttb_acc2f +vec=$(VEC2)/acc2f_w$$W.hex +bubble=0 || exit 1; \
		$(WORK)/obj_acc2f_w$$W/Vtb_ttb_acc2f +vec=$(VEC1)/acc2f_w$$W.hex +bubble=20 +seed=11 || exit 1; \
		$(WORK)/obj_acc2f_w$$W/Vtb_ttb_acc2f +vec=$(VEC1)/acc2f_w$$W.hex +bubble=50 +seed=22 || exit 1; \
		$(WORK)/obj_acc2f_w$$W/Vtb_ttb_acc2f +vec=$(VEC2)/acc2f_w$$W.hex +bubble=80 +seed=33 || exit 1; \
	done
	$(WORK)/obj_lib_fp/Vtb_ttb_lib_fp +vecdir=$(VEC1) +fmul=$(FMUL1)
	$(WORK)/obj_lib_fp/Vtb_ttb_lib_fp +vecdir=$(VEC2) +fmul=$(FMUL2)

test3: $(LIB_VLT) $(LIB_SRCS)
	@if [ "$(VEC3_1)" = "$(WORK)/vec3-seed1" ] && [ ! -f "$(WORK)/vec3-seed1/.done" ]; then $(MAKE) vecs3; fi
	@for C in $(SA_CS); do \
		D=$$((2 * C + 10)); \
		for FR in $(TTB_FRS); do \
			if [ ! -x "$(WORK)/obj_lane_c$${C}_fr$${FR}/Vtb_ttb_lane" ] || [ "$(RTL)/ttb_lane.v" -nt "$(WORK)/obj_lane_c$${C}_fr$${FR}/Vtb_ttb_lane" ] || [ "tb_ttb_lane.v" -nt "$(WORK)/obj_lane_c$${C}_fr$${FR}/Vtb_ttb_lane" ]; then \
				mkdir -p $(WORK); \
				$(VERILATOR) $(VFLAGS) -GSA_C=$$C -GTTB_FR=$$FR --Mdir $(WORK)/obj_lane_c$${C}_fr$${FR} --top-module tb_ttb_lane $(RTL)/ttb_lane.v tb_ttb_lane.v || exit 1; \
			fi; \
			$(WORK)/obj_lane_c$${C}_fr$${FR}/Vtb_ttb_lane +vec=$(VEC3_1)/lane_c$${C}_fr$${FR}.hex || exit 1; \
			$(WORK)/obj_lane_c$${C}_fr$${FR}/Vtb_ttb_lane +vec=$(VEC3_2)/lane_c$${C}_fr$${FR}.hex || exit 1; \
			REBUILD_TB=0; \
			if [ ! -x "$(WORK)/obj_topbuf_c$${C}_fr$${FR}/Vtb_ttb_topbuf" ] || [ "$(RTL)/ttb_topbuf.v" -nt "$(WORK)/obj_topbuf_c$${C}_fr$${FR}/Vtb_ttb_topbuf" ] || [ "tb_ttb_topbuf.v" -nt "$(WORK)/obj_topbuf_c$${C}_fr$${FR}/Vtb_ttb_topbuf" ]; then \
				REBUILD_TB=1; \
			else \
				for LF in $(LIB_SRCS); do \
					if [ "$$LF" -nt "$(WORK)/obj_topbuf_c$${C}_fr$${FR}/Vtb_ttb_topbuf" ]; then REBUILD_TB=1; break; fi; \
				done; \
			fi; \
			if [ "$$REBUILD_TB" = "1" ]; then \
				mkdir -p $(WORK); \
				$(VERILATOR) $(VFLAGS) $(LIB_VLT) $(LIB_Y) -GSA_C=$$C -GTTB_FR=$$FR -GSA_TOPBUF=$$D --Mdir $(WORK)/obj_topbuf_c$${C}_fr$${FR} --top-module tb_ttb_topbuf $(RTL)/ttb_topbuf.v tb_ttb_topbuf.v || exit 1; \
			fi; \
			$(WORK)/obj_topbuf_c$${C}_fr$${FR}/Vtb_ttb_topbuf +vec=$(VEC3_1)/topbuf_c$${C}_fr$${FR}_d$${D}.hex || exit 1; \
			$(WORK)/obj_topbuf_c$${C}_fr$${FR}/Vtb_ttb_topbuf +vec=$(VEC3_2)/topbuf_c$${C}_fr$${FR}_d$${D}.hex || exit 1; \
		done; \
	done

negcheck: $(WORK)/obj_hsplit/Vtb_ttb_hsplit $(LIB_VLT) $(LIB_SRCS)
	@if [ "$(VEC1)" = "$(WORK)/vec-seed1" ] && [ ! -f "$(WORK)/vec-seed1/.done" ]; then $(MAKE) vecs; fi
	$(PYTHON3) -c 'import sys; lines=open(sys.argv[1]).readlines(); idx=next(i for i,l in enumerate(lines) if not l.startswith("//")); v=int(lines[idx].strip(),16)^1; w=len(lines[idx].strip()); lines[idx]=("%0*x\n"%(w,v)); open(sys.argv[2],"w").writelines(lines)' $(VEC1)/hsplit.hex $(WORK)/hsplit_flip1.hex
	@if $(WORK)/obj_hsplit/Vtb_ttb_hsplit +vec=$(WORK)/hsplit_flip1.hex >/dev/null 2>&1; then \
		echo "FAIL: 1-bit flipped vector unexpectedly passed"; exit 1; \
	else \
		echo "PASS negcheck (1-bit flipped expected vector failed as expected)"; \
	fi
	$(VERILATOR) $(VFLAGS) $(LIB_VLT) $(LIB_Y) -GSA_ACC_W=61 -GLAT_SHIFT=1 --Mdir $(WORK)/obj_acc2f_neg --top-module tb_ttb_acc2f $(RTL)/ttb_acc2f.v tb_ttb_acc2f.v
	@if $(WORK)/obj_acc2f_neg/Vtb_ttb_acc2f +vec=$(VEC1)/acc2f_w61.hex +bubble=0 >/dev/null 2>&1; then \
		echo "FAIL: 1-cycle shifted latency TB unexpectedly passed"; exit 1; \
	else \
		echo "PASS negcheck (1-cycle shifted latency TB failed as expected)"; \
	fi
	$(VERILATOR) $(VFLAGS) $(LIB_VLT) $(LIB_Y) -GSA_ACC_W=61 -GLAT_SHIFT=1 --Mdir $(WORK)/obj_pe_neg --top-module tb_ttb_pe $(RTL)/ttb_pe.v tb_ttb_pe.v
	@if $(WORK)/obj_pe_neg/Vtb_ttb_pe +vec=$(VEC1)/pe_w61.hex +bubble=0 >/dev/null 2>&1; then \
		echo "FAIL: PE 1-cycle shifted latency TB unexpectedly passed"; exit 1; \
	else \
		echo "PASS negcheck (PE 1-cycle shifted latency TB failed as expected)"; \
	fi

negcheck3: $(LIB_VLT) $(LIB_SRCS)
	@if [ "$(VEC3_1)" = "$(WORK)/vec3-seed1" ] && [ ! -f "$(WORK)/vec3-seed1/.done" ]; then $(MAKE) vecs3; fi
	@mkdir -p $(WORK)/neg3
	$(VERILATOR) $(VFLAGS) -GSA_C=4 -GTTB_FR=2 --Mdir $(WORK)/neg3/obj_lane_c4_fr2 --top-module tb_ttb_lane $(RTL)/ttb_lane.v tb_ttb_lane.v
	$(VERILATOR) $(VFLAGS) $(LIB_VLT) $(LIB_Y) -GSA_C=4 -GTTB_FR=2 -GSA_TOPBUF=18 --Mdir $(WORK)/neg3/obj_topbuf_c4_fr2 --top-module tb_ttb_topbuf $(RTL)/ttb_topbuf.v tb_ttb_topbuf.v
	$(PYTHON3) -c 'import sys; lines=open(sys.argv[1]).readlines(); idx=next(i for i,l in enumerate(lines) if not l.startswith("//")); v=int(lines[idx].strip(),16)^1; w=len(lines[idx].strip()); lines[idx]=("%0*x\n"%(w,v)); open(sys.argv[2],"w").writelines(lines)' $(VEC3_1)/lane_c4_fr2.hex $(WORK)/neg3/lane_c4_fr2_flip1.hex
	@if $(WORK)/neg3/obj_lane_c4_fr2/Vtb_ttb_lane +vec=$(WORK)/neg3/lane_c4_fr2_flip1.hex >/dev/null 2>&1; then \
		echo "FAIL: lane 1-bit flipped vector unexpectedly passed"; exit 1; \
	else \
		echo "PASS negcheck3 (lane 1-bit flipped vector failed as expected)"; \
	fi
	$(PYTHON3) -c 'import sys; lines=open(sys.argv[1]).readlines(); idx=next(i for i,l in enumerate(lines) if not l.startswith("//")); v=int(lines[idx].strip(),16)^1; w=len(lines[idx].strip()); lines[idx]=("%0*x\n"%(w,v)); open(sys.argv[2],"w").writelines(lines)' $(VEC3_1)/topbuf_c4_fr2_d18.hex $(WORK)/neg3/topbuf_c4_fr2_flip1.hex
	@if $(WORK)/neg3/obj_topbuf_c4_fr2/Vtb_ttb_topbuf +vec=$(WORK)/neg3/topbuf_c4_fr2_flip1.hex >/dev/null 2>&1; then \
		echo "FAIL: topbuf 1-bit flipped vector unexpectedly passed"; exit 1; \
	else \
		echo "PASS negcheck3 (topbuf 1-bit flipped vector failed as expected)"; \
	fi
	$(VERILATOR) $(VFLAGS) -GSA_C=4 -GTTB_FR=2 -GBEAT_SHIFT=1 --Mdir $(WORK)/neg3/obj_lane_neg --top-module tb_ttb_lane $(RTL)/ttb_lane.v tb_ttb_lane.v
	@if $(WORK)/neg3/obj_lane_neg/Vtb_ttb_lane +vec=$(VEC3_1)/lane_c4_fr2.hex >/dev/null 2>&1; then \
		echo "FAIL: lane 1-beat shifted TB unexpectedly passed"; exit 1; \
	else \
		echo "PASS negcheck3 (lane 1-beat shifted TB failed as expected)"; \
	fi
	$(VERILATOR) $(VFLAGS) $(LIB_VLT) $(LIB_Y) -GSA_C=4 -GTTB_FR=2 -GSA_TOPBUF=18 -GBEAT_SHIFT=1 --Mdir $(WORK)/neg3/obj_topbuf_neg --top-module tb_ttb_topbuf $(RTL)/ttb_topbuf.v tb_ttb_topbuf.v
	@if $(WORK)/neg3/obj_topbuf_neg/Vtb_ttb_topbuf +vec=$(VEC3_1)/topbuf_c4_fr2_d18.hex >/dev/null 2>&1; then \
		echo "FAIL: topbuf 1-beat shifted TB unexpectedly passed"; exit 1; \
	else \
		echo "PASS negcheck3 (topbuf 1-beat shifted TB failed as expected)"; \
	fi

TILE_CFGS := \
	4:1:1:3:61:8:tile_c4_fr1_m1_w61 \
	4:2:1:3:61:8:tile_c4_fr2_m1_w61 \
	4:2:2:2:61:8:tile_c4_fr2_m2_w61 \
	4:4:1:3:61:8:tile_c4_fr4_m1_w61 \
	4:4:2:2:48:8:tile_c4_fr4_m2_w48 \
	4:4:2:2:61:8:tile_c4_fr4_m2_w61 \
	4:4:2:2:61:5:tile_c4_fr4_m2_w61_n5 \
	4:4:2:2:80:8:tile_c4_fr4_m2_w80 \
	4:4:4:2:61:8:tile_c4_fr4_m4_w61 \
	8:1:1:3:61:8:tile_c8_fr1_m1_w61 \
	8:2:1:3:61:8:tile_c8_fr2_m1_w61 \
	8:2:2:2:61:8:tile_c8_fr2_m2_w61 \
	8:4:1:3:61:8:tile_c8_fr4_m1_w61 \
	8:4:2:2:61:8:tile_c8_fr4_m2_w61 \
	8:4:4:2:61:8:tile_c8_fr4_m4_w61 \
	16:4:2:2:61:8:tile_c16_fr4_m2_w61

ARRAY_CFGS := \
	4:1:1:1:3:array_c4_t1_fr1_m1 \
	4:1:2:1:3:array_c4_t1_fr2_m1 \
	4:1:2:2:2:array_c4_t1_fr2_m2 \
	4:1:4:1:3:array_c4_t1_fr4_m1 \
	4:1:4:2:2:array_c4_t1_fr4_m2 \
	4:1:4:4:2:array_c4_t1_fr4_m4 \
	4:2:1:1:3:array_c4_t2_fr1_m1 \
	4:2:2:1:3:array_c4_t2_fr2_m1 \
	4:2:2:2:2:array_c4_t2_fr2_m2 \
	4:2:4:1:3:array_c4_t2_fr4_m1 \
	4:2:4:2:2:array_c4_t2_fr4_m2 \
	4:2:4:4:2:array_c4_t2_fr4_m4 \
	4:3:1:1:3:array_c4_t3_fr1_m1 \
	4:3:2:1:3:array_c4_t3_fr2_m1 \
	4:3:2:2:2:array_c4_t3_fr2_m2 \
	4:3:4:1:3:array_c4_t3_fr4_m1 \
	4:3:4:2:2:array_c4_t3_fr4_m2 \
	4:3:4:4:2:array_c4_t3_fr4_m4 \
	8:1:1:1:3:array_c8_t1_fr1_m1 \
	8:1:2:1:3:array_c8_t1_fr2_m1 \
	8:1:2:2:2:array_c8_t1_fr2_m2 \
	8:1:4:1:3:array_c8_t1_fr4_m1 \
	8:1:4:2:2:array_c8_t1_fr4_m2 \
	8:1:4:4:2:array_c8_t1_fr4_m4 \
	8:2:1:1:3:array_c8_t2_fr1_m1 \
	8:2:2:1:3:array_c8_t2_fr2_m1 \
	8:2:2:2:2:array_c8_t2_fr2_m2 \
	8:2:4:1:3:array_c8_t2_fr4_m1 \
	8:2:4:2:2:array_c8_t2_fr4_m2 \
	8:2:4:4:2:array_c8_t2_fr4_m4 \
	8:3:1:1:3:array_c8_t3_fr1_m1 \
	8:3:2:1:3:array_c8_t3_fr2_m1 \
	8:3:2:2:2:array_c8_t3_fr2_m2 \
	8:3:4:1:3:array_c8_t3_fr4_m1 \
	8:3:4:2:2:array_c8_t3_fr4_m2 \
	8:3:4:4:2:array_c8_t3_fr4_m4 \
	16:2:4:2:2:array_c16_t2_fr4_m2

test2: $(LIB_VLT) $(LIB_SRCS) $(STAGE2_RTL) tb_ttb_tile.v tb_ttb_array.v
	@if [ "$(VEC2_1)" = "$(WORK)/vec2-seed1" ]; then $(MAKE) vecs2; fi
	@for ITEM in $(TILE_CFGS); do \
		set -- $$(echo "$$ITEM" | tr : ' '); \
		C=$$1; FR=$$2; M=$$3; NMEM=$$4; W=$$5; NEXP=$$6; NAME=$$7; \
		BIN="$(WORK)/obj_$${NAME}/Vtb_ttb_tile"; \
		REBUILD=0; \
		if [ ! -x "$$BIN" ]; then REBUILD=1; else \
			for DEP in $(STAGE2_RTL) $(RTL)/ttb_hsplit.v $(RTL)/ttb_pe.v $(RTL)/ttb_lane.v tb_ttb_tile.v $(LIB_SRCS); do \
				if [ "$$DEP" -nt "$$BIN" ]; then REBUILD=1; break; fi; \
			done; \
		fi; \
		if [ "$$REBUILD" = "1" ]; then \
			mkdir -p $(WORK); \
			$(VERILATOR) $(VFLAGS) $(LIB_VLT) $(LIB_Y) -y $(RTL) \
				-GSA_C=$$C -GSA_ACC_W=$$W -GTTB_FR=$$FR -GSA_MACC=$$M -GSA_NMEM=$$NMEM -GSA_MEM_AW=6 -GSA_NEXP=$$NEXP \
				--Mdir $(WORK)/obj_$${NAME} --top-module tb_ttb_tile $(RTL)/ttb_tile.v tb_ttb_tile.v || exit 1; \
		fi; \
		$$BIN +vec=$(VEC2_1)/$${NAME}.hex || exit 1; \
		$$BIN +vec=$(VEC2_2)/$${NAME}.hex || exit 1; \
	done
	@for ITEM in $(ARRAY_CFGS); do \
		set -- $$(echo "$$ITEM" | tr : ' '); \
		C=$$1; NT=$$2; FR=$$3; M=$$4; NMEM=$$5; NAME=$$6; \
		BIN="$(WORK)/obj_$${NAME}/Vtb_ttb_array"; \
		REBUILD=0; \
		if [ ! -x "$$BIN" ]; then REBUILD=1; else \
			for DEP in $(STAGE2_RTL) $(RTL)/ttb_hsplit.v $(RTL)/ttb_pe.v $(RTL)/ttb_lane.v tb_ttb_array.v $(LIB_SRCS); do \
				if [ "$$DEP" -nt "$$BIN" ]; then REBUILD=1; break; fi; \
			done; \
		fi; \
		if [ "$$REBUILD" = "1" ]; then \
			mkdir -p $(WORK); \
			$(VERILATOR) $(VFLAGS) $(LIB_VLT) $(LIB_Y) -y $(RTL) \
				-GSA_NT=$$NT -GSA_C=$$C -GSA_ACC_W=61 -GTTB_FR=$$FR -GSA_MACC=$$M -GSA_NMEM=$$NMEM -GSA_MEM_AW=6 -GSA_NEXP=8 \
				--Mdir $(WORK)/obj_$${NAME} --top-module tb_ttb_array $(RTL)/ttb_array.v tb_ttb_array.v || exit 1; \
		fi; \
		$$BIN +vec=$(VEC2_1)/$${NAME}.hex || exit 1; \
		$$BIN +vec=$(VEC2_2)/$${NAME}.hex || exit 1; \
	done

negcheck2: $(LIB_VLT) $(LIB_SRCS) $(STAGE2_RTL) tb_ttb_tile.v tb_ttb_array.v
	@if [ "$(VEC2_1)" = "$(WORK)/vec2-seed1" ]; then $(MAKE) vecs2; fi
	@mkdir -p $(WORK)/neg2
	$(VERILATOR) $(VFLAGS) $(LIB_VLT) $(LIB_Y) -y $(RTL) -GSA_C=4 -GSA_ACC_W=61 -GTTB_FR=4 -GSA_MACC=2 -GSA_NMEM=2 -GSA_MEM_AW=6 -GSA_NEXP=8 --Mdir $(WORK)/neg2/obj_tile_base --top-module tb_ttb_tile $(RTL)/ttb_tile.v tb_ttb_tile.v
	$(PYTHON3) -c 'import sys; lines=open(sys.argv[1]).readlines(); idx=next(i for i,l in enumerate(lines) if not l.startswith("//")); v=int(lines[idx].strip(),16)^1; w=len(lines[idx].strip()); lines[idx]=("%0*x\n"%(w,v)); open(sys.argv[2],"w").writelines(lines)' $(VEC2_1)/tile_c4_fr4_m2_w61.hex $(WORK)/neg2/tile_flip1.hex
	@if $(WORK)/neg2/obj_tile_base/Vtb_ttb_tile +vec=$(WORK)/neg2/tile_flip1.hex >/dev/null 2>&1; then \
		echo "FAIL: tile 1-bit flipped vector unexpectedly passed"; exit 1; \
	else \
		echo "PASS negcheck2 (tile 1-bit flipped vector failed as expected)"; \
	fi
	$(VERILATOR) $(VFLAGS) $(LIB_VLT) $(LIB_Y) -y $(RTL) -GSA_C=4 -GSA_ACC_W=61 -GTTB_FR=4 -GSA_MACC=2 -GSA_NMEM=2 -GSA_MEM_AW=6 -GSA_NEXP=8 -GBEAT_SHIFT=1 --Mdir $(WORK)/neg2/obj_tile_bshift --top-module tb_ttb_tile $(RTL)/ttb_tile.v tb_ttb_tile.v
	@if $(WORK)/neg2/obj_tile_bshift/Vtb_ttb_tile +vec=$(VEC2_1)/tile_c4_fr4_m2_w61.hex >/dev/null 2>&1; then \
		echo "FAIL: tile 1-beat shifted TB unexpectedly passed"; exit 1; \
	else \
		echo "PASS negcheck2 (tile 1-beat shifted TB failed as expected)"; \
	fi
	$(VERILATOR) $(VFLAGS) $(LIB_VLT) $(LIB_Y) -y $(RTL) -GSA_NT=2 -GSA_C=4 -GSA_ACC_W=61 -GTTB_FR=2 -GSA_MACC=2 -GSA_NMEM=2 -GSA_MEM_AW=6 -GSA_NEXP=8 -GBEAT_SHIFT=1 --Mdir $(WORK)/neg2/obj_array_bshift --top-module tb_ttb_array $(RTL)/ttb_array.v tb_ttb_array.v
	@if $(WORK)/neg2/obj_array_bshift/Vtb_ttb_array +vec=$(VEC2_1)/array_c4_t2_fr2_m2.hex >/dev/null 2>&1; then \
		echo "FAIL: array 1-beat shifted TB unexpectedly passed"; exit 1; \
	else \
		echo "PASS negcheck2 (array 1-beat shifted TB failed as expected)"; \
	fi
	@mkdir -p $(ROOT)/build/tmp && MUTDIR=$$(mktemp -d $(ROOT)/build/tmp/mut_XXXXXX) && \
	sed 's/\.adv[[:space:]]*(r_v)/.adv(1'\''b1)/g' $(RTL)/ttb_tile.v > $$MUTDIR/ttb_tile.v && \
	$(VERILATOR) $(VFLAGS) $(LIB_VLT) $(LIB_Y) -y $(RTL) -GSA_C=4 -GSA_ACC_W=61 -GTTB_FR=4 -GSA_MACC=2 -GSA_NMEM=2 -GSA_MEM_AW=6 -GSA_NEXP=8 --Mdir $$MUTDIR/obj_nobubble --top-module tb_ttb_tile $$MUTDIR/ttb_tile.v tb_ttb_tile.v && \
	if $$MUTDIR/obj_nobubble/Vtb_ttb_tile +vec=$(VEC2_1)/tile_c4_fr4_m2_w61.hex >/dev/null 2>&1; then \
		echo "FAIL: tile without bubble stall unexpectedly passed"; exit 1; \
	else \
		echo "PASS negcheck2 (tile without bubble stall failed as expected)"; \
	fi && \
	sed 's/f3_v <= f2_v;/f3_v <= f1_v;/g' $(RTL)/ttb_feed.v > $$MUTDIR/ttb_feed.v && \
	$(VERILATOR) $(VFLAGS) $(LIB_VLT) $(LIB_Y) -y $$MUTDIR -y $(RTL) -GSA_C=4 -GSA_ACC_W=61 -GTTB_FR=4 -GSA_MACC=2 -GSA_NMEM=2 -GSA_MEM_AW=6 -GSA_NEXP=8 --Mdir $$MUTDIR/obj_feedshift --top-module tb_ttb_tile $(RTL)/ttb_tile.v $$MUTDIR/ttb_feed.v tb_ttb_tile.v && \
	if $$MUTDIR/obj_feedshift/Vtb_ttb_tile +vec=$(VEC2_1)/tile_c4_fr4_m2_w61.hex >/dev/null 2>&1; then \
		echo "FAIL: tile with shifted feed latency unexpectedly passed"; exit 1; \
	else \
		echo "PASS negcheck2 (tile with shifted feed latency failed as expected)"; \
	fi

STAGE4_RTL := $(RTL)/ttb_divsqrt.v $(RTL)/ttb_fsplit.v $(RTL)/ttb_unit.v $(RTL)/ttb_tile.v $(RTL)/ttb_array.v

lint4: $(LIB_VLT) $(LIB_SRCS) $(STAGE4_RTL)
	$(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -y $(RTL) $(RTL)/ttb_divsqrt.v
	$(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -y $(RTL) $(RTL)/ttb_unit.v
	$(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -y $(RTL) -GSA_LD=15 -GSA_LDIV=143 $(RTL)/ttb_unit.v
	$(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -y $(RTL) -GSA_LD=20 -GSA_LDIV=200 $(RTL)/ttb_unit.v
	$(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -y $(RTL) $(RTL)/ttb_tile.v
	$(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -y $(RTL) $(RTL)/ttb_array.v
	@for BAD in "-GSA_LD=14" "-GSA_LD=256" "-GSA_LDIV=142" "-GSA_LDIV=256" "-GSA_NCONST=257" "-GSA_NGRP=65" "-GSA_NT=256"; do \
		OUT=$$($(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -y $(RTL) $$BAD $(RTL)/ttb_unit.v 2>&1) && { echo "FAIL: ttb_unit accepted $$BAD"; exit 1; } || echo "$$OUT" | grep -q 'ttb_invalid_' || { echo "FAIL: ttb_unit $$BAD missing ttb_invalid_"; exit 1; }; \
	done
	@for BAD in "-GSA_LD=14" "-GSA_LD=256" "-GSA_LDIV=142" "-GSA_LDIV=256" "-GSA_NCONST=257" "-GSA_NT=256"; do \
		OUT=$$($(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -y $(RTL) $$BAD $(RTL)/ttb_tile.v 2>&1) && { echo "FAIL: ttb_tile accepted $$BAD"; exit 1; } || echo "$$OUT" | grep -q 'ttb_invalid_' || { echo "FAIL: ttb_tile $$BAD missing ttb_invalid_"; exit 1; }; \
	done
	@echo "PASS lint4 (0 warnings, 0 arith-lint errors; SA_LD/SA_LDIV/SA_NCONST/SA_NT checks verified)"

UNIT4_CFGS := \
	4:1:3:16:192:unit_c4_m1 \
	4:2:2:16:192:unit_c4_m2 \
	4:2:2:20:200:unit_c4_m2_ld20_200 \
	4:4:2:16:192:unit_c4_m4 \
	8:1:3:16:192:unit_c8_m1 \
	8:2:2:16:192:unit_c8_m2 \
	16:2:2:16:192:unit_c16_m2

TILE4_CFGS := \
	4:1:1:3:5:16:192:tile4_c4_fr1_m1_n5 \
	4:2:1:3:8:16:192:tile4_c4_fr2_m1 \
	4:2:2:2:8:16:192:tile4_c4_fr2_m2 \
	4:4:1:3:8:16:192:tile4_c4_fr4_m1 \
	4:4:2:2:8:16:192:tile4_c4_fr4_m2 \
	4:4:2:2:8:20:200:tile4_c4_fr4_m2_ld20_200 \
	4:4:4:2:8:16:192:tile4_c4_fr4_m4 \
	8:1:1:3:8:16:192:tile4_c8_fr1_m1 \
	8:4:2:2:8:16:192:tile4_c8_fr4_m2

FLOW4_CFGS := \
	4:4:2:2:2:1:flow_a \
	4:2:1:3:3:2:flow_b \
	8:4:2:2:2:0:flow_c

test4: $(LIB_VLT) $(LIB_SRCS) $(STAGE4_RTL) tb_ttb_divsqrt.v tb_ttb_unit.v tb_ttb_tile4.v
	@if [ "$(VEC4_1)" = "$(WORK)/vec4-seed1" ]; then $(MAKE) vecs4; fi
	@mkdir -p $(WORK)
	$(VERILATOR) $(VFLAGS) --timing $(LIB_VLT) $(LIB_Y) -y $(RTL) --Mdir $(WORK)/obj_divsqrt --top-module tb_ttb_divsqrt $(RTL)/ttb_divsqrt.v tb_ttb_divsqrt.v
	$(WORK)/obj_divsqrt/Vtb_ttb_divsqrt +vec=$(VEC4_1)/divsqrt.hex
	$(WORK)/obj_divsqrt/Vtb_ttb_divsqrt +vec=$(VEC4_2)/divsqrt.hex
	@for ITEM in $(UNIT4_CFGS); do \
		set -- $$(echo "$$ITEM" | tr : ' '); \
		C=$$1; M=$$2; NMEM=$$3; LD=$$4; LDIV=$$5; NAME=$$6; \
		$(VERILATOR) $(VFLAGS) --timing $(LIB_VLT) $(LIB_Y) -y $(RTL) \
			-GSA_C=$$C -GSA_MACC=$$M -GSA_NMEM=$$NMEM -GSA_LD=$$LD -GSA_LDIV=$$LDIV \
			--Mdir $(WORK)/obj_$${NAME} --top-module tb_ttb_unit tb_ttb_unit.v || exit 1; \
		N1=$$(awk '/_N =/{gsub(/;/,"",$$4); print $$4; exit}' $(VEC4_1)/$${NAME}.vh); \
		N2=$$(awk '/_N =/{gsub(/;/,"",$$4); print $$4; exit}' $(VEC4_2)/$${NAME}.vh); \
		$(WORK)/obj_$${NAME}/Vtb_ttb_unit +VEC=$(VEC4_1)/$${NAME}.hex +N=$$N1 || exit 1; \
		$(WORK)/obj_$${NAME}/Vtb_ttb_unit +VEC=$(VEC4_2)/$${NAME}.hex +N=$$N2 || exit 1; \
	done
	@for ITEM in $(TILE4_CFGS); do \
		set -- $$(echo "$$ITEM" | tr : ' '); \
		C=$$1; FR=$$2; M=$$3; NMEM=$$4; NEXP=$$5; LD=$$6; LDIV=$$7; NAME=$$8; \
		$(VERILATOR) $(VFLAGS) --timing $(LIB_VLT) $(LIB_Y) -y $(RTL) \
			-GSA_C=$$C -GSA_NT=3 -GTTB_FR=$$FR -GSA_MACC=$$M -GSA_NMEM=$$NMEM -GSA_MEM_AW=6 \
			-GSA_NGRP=4 -GSA_NEXP=$$NEXP -GSA_NCONST=32 -GSA_LD=$$LD -GSA_LDIV=$$LDIV -GTILE_ID=1 \
			--Mdir $(WORK)/obj_$${NAME} --top-module tb_ttb_tile4 tb_ttb_tile4.v || exit 1; \
		N1=$$(awk '/_N =/{gsub(/;/,"",$$4); print $$4; exit}' $(VEC4_1)/$${NAME}.vh); \
		N2=$$(awk '/_N =/{gsub(/;/,"",$$4); print $$4; exit}' $(VEC4_2)/$${NAME}.vh); \
		$(WORK)/obj_$${NAME}/Vtb_ttb_tile4 +vec=$(VEC4_1)/$${NAME}.hex +n=$$N1 || exit 1; \
		$(WORK)/obj_$${NAME}/Vtb_ttb_tile4 +vec=$(VEC4_2)/$${NAME}.hex +n=$$N2 || exit 1; \
	done
	@for ITEM in $(FLOW4_CFGS); do \
		set -- $$(echo "$$ITEM" | tr : ' '); \
		C=$$1; FR=$$2; M=$$3; NMEM=$$4; NT=$$5; TID=$$6; NAME=$$7; \
		$(VERILATOR) $(VFLAGS) --timing $(LIB_VLT) $(LIB_Y) -y $(RTL) \
			-GSA_C=$$C -GSA_NT=$$NT -GTTB_FR=$$FR -GSA_MACC=$$M -GSA_NMEM=$$NMEM -GSA_MEM_AW=12 \
			-GSA_NGRP=8 -GSA_NEXP=64 -GSA_NCONST=64 -GSA_LD=16 -GSA_LDIV=192 -GTILE_ID=$$TID \
			--Mdir $(WORK)/obj_$${NAME} --top-module tb_ttb_tile4 tb_ttb_tile4.v || exit 1; \
		NF=$$(awk '/_N =/{gsub(/;/,"",$$4); print $$4; exit}' $(VEC4_FLOW)/$${NAME}.vh); \
		$(WORK)/obj_$${NAME}/Vtb_ttb_tile4 +vec=$(VEC4_FLOW)/$${NAME}.hex +n=$$NF || exit 1; \
	done

negcheck4: $(LIB_VLT) $(LIB_SRCS) $(STAGE4_RTL) tb_ttb_unit.v
	@if [ "$(VEC4_1)" = "$(WORK)/vec4-seed1" ]; then $(MAKE) vecs4; fi
	@mkdir -p $(ROOT)/build/tmp && MUTDIR=$$(mktemp -d $(ROOT)/build/tmp/mut4_XXXXXX) && \
	N1=$$(awk '/_N =/{gsub(/;/,"",$$4); print $$4; exit}' $(VEC4_1)/unit_c4_m2.vh) && \
	for KIND in rd_shift kill_wr rot_early no_tok; do \
		mkdir -p $$MUTDIR/$$KIND/rtl $$MUTDIR/$$KIND/obj; \
		cp $(RTL)/ttb_unit.v $$MUTDIR/$$KIND/rtl/ttb_unit.v; \
		case $$KIND in \
			rd_shift)  $(PYTHON3) -c 'import sys; p=sys.argv[1]; s=open(p).read(); open(p,"w").write(s.replace("s3_qa_lo <= s2_qa_lo;", "s3_qa_lo <= q_ra1;"))' $$MUTDIR/$$KIND/rtl/ttb_unit.v ;; \
			kill_wr)   $(PYTHON3) -c 'import sys; p=sys.argv[1]; s=open(p).read(); open(p,"w").write(s.replace("\t\t\t\tw1_v  <= 1'\''b0;\n\t\t\t\tw2_v  <= 1'\''b0;", "\t\t\t\tw1_v  <= w1_v_nxt;\n\t\t\t\tw2_v  <= w2_v_nxt;"))' $$MUTDIR/$$KIND/rtl/ttb_unit.v ;; \
			rot_early) $(PYTHON3) -c 'import sys; p=sys.argv[1]; s=open(p).read(); open(p,"w").write(s.replace("(d_op == OP_ROUND);", "(d_op == OP_ROUND) || (d_op == OP_ROT);"))' $$MUTDIR/$$KIND/rtl/ttb_unit.v ;; \
			no_tok)    $(PYTHON3) -c 'import sys; p=sys.argv[1]; s=open(p).read(); open(p,"w").write(s.replace("wire s0_no_tok = (tok_num >= ntok);", "wire s0_no_tok = 1'\''b0;"))' $$MUTDIR/$$KIND/rtl/ttb_unit.v ;; \
		esac; \
		$(VERILATOR) $(VFLAGS) --timing $(LIB_VLT) $(LIB_Y) -y $$MUTDIR/$$KIND/rtl -y $(RTL) \
			-GSA_C=4 -GSA_MACC=2 -GSA_NMEM=2 -GSA_LD=16 -GSA_LDIV=192 \
			--Mdir $$MUTDIR/$$KIND/obj --top-module tb_ttb_unit tb_ttb_unit.v >/dev/null || exit 1; \
		if $$MUTDIR/$$KIND/obj/Vtb_ttb_unit +VEC=$(VEC4_1)/unit_c4_m2.hex +N=$$N1 >/dev/null 2>&1; then \
			echo "FAIL negcheck4: $$KIND unexpectedly passed"; exit 1; \
		else \
			echo "PASS negcheck4 ($$KIND failed as expected)"; \
		fi; \
	done

STAGE5_RTL := $(RTL)/ttb_xpose.v $(RTL)/ttb_loader.v

LOADER5_CFGS := \
	4:1:64:1:512:256:256:256:18:loader_c4_fr1_l64_dl1 \
	4:2:32:1:512:256:256:256:18:loader_c4_fr2_l32_dl1 \
	4:2:64:1:448:192:320:192:18:loader_c4_fr2_l64_dl1_alt \
	4:4:64:1:512:256:256:256:18:loader_c4_fr4_l64_dl1 \
	4:4:64:2:512:256:256:256:18:loader_c4_fr4_l64_dl2 \
	8:1:32:1:512:256:256:512:26:loader_c8_fr1_l32_dl1 \
	8:2:64:2:512:256:256:512:26:loader_c8_fr2_l64_dl2 \
	8:4:64:1:512:256:256:512:26:loader_c8_fr4_l64_dl1 \
	16:4:64:1:512:256:256:1024:42:loader_c16_fr4_l64_dl1 \
	8:1:64:1:1024:512:512:16384:25:loader_c8_fr1_l64_dl1_path \
	16:4:32:1:512:256:256:1024:42:loader_c16_fr4_l32_dl1

lint5: $(LIB_VLT) $(LIB_SRCS) $(STAGE5_RTL)
	@for C in $(SA_CS); do \
		$(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -GSA_C=$$C $(RTL)/ttb_xpose.v || exit 1; \
	done
	$(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -y $(RTL) $(RTL)/ttb_loader.v
	@for ITEM in $(LOADER5_CFGS); do \
		set -- $$(echo "$$ITEM" | tr : ' '); \
		C=$$1; FR=$$2; L=$$3; DL=$$4; WF=$$5; IF=$$6; OF=$$7; REP=$$8; TB=$$9; \
		$(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -y $(RTL) \
			-GSA_C=$$C -GTTB_FR=$$FR -GTTB_LINE=$$L -GLD_DLY=$$DL \
			-GSA_FIFO_BYTES=$$WF -GSA_IFIFO_BYTES=$$IF -GSA_OFIFO_BYTES=$$OF \
			-GSA_REPLAY_BYTES=$$REP -GSA_TOPBUF=$$TB $(RTL)/ttb_loader.v || exit 1; \
	done
	$(call CHECK_INVALID,$(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -GSA_C=2 $(RTL)/ttb_xpose.v,ttb_xpose SA_C=2)
	$(call CHECK_INVALID,$(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -GSA_C=32 $(RTL)/ttb_xpose.v,ttb_xpose SA_C=32)
	@for BAD in "-GSA_C=2" "-GTTB_FR=3" "-GTTB_LINE=16" "-GSA_FIFO_BYTES=128" "-GSA_FIFO_BYTES=200" "-GSA_IFIFO_BYTES=128" "-GSA_OFIFO_BYTES=128" "-GSA_REPLAY_BYTES=20" "-GSA_TOPBUF=1" "-GLD_DLY=0"; do \
		OUT=$$($(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -y $(RTL) $$BAD $(RTL)/ttb_loader.v 2>&1) && { echo "FAIL: ttb_loader accepted $$BAD"; exit 1; } || echo "$$OUT" | grep -q 'ttb_invalid_' || { echo "FAIL: ttb_loader $$BAD missing ttb_invalid_"; exit 1; }; \
	done
	@echo "PASS lint5 (0 warnings, 0 arith-lint errors; invalid parameter checks verified)"

test5: $(LIB_VLT) $(LIB_SRCS) $(STAGE5_RTL) tb_ttb_xpose.v tb_ttb_loader.v
	@if [ "$(VEC5_1)" = "$(WORK)/vec5-seed1" ] && [ ! -f "$(WORK)/vec5-seed1/.done" ]; then $(MAKE) vecs5; fi
	@mkdir -p $(WORK)
	@for C in $(SA_CS); do \
		BIN="$(WORK)/obj_xpose_c$${C}/Vtb_ttb_xpose"; \
		REBUILD=0; \
		if [ ! -x "$$BIN" ]; then REBUILD=1; else \
			for DEP in $(RTL)/ttb_xpose.v tb_ttb_xpose.v $(LIB_SRCS); do \
				if [ "$$DEP" -nt "$$BIN" ]; then REBUILD=1; break; fi; \
			done; \
		fi; \
		if [ "$$REBUILD" = "1" ]; then \
			$(VERILATOR) $(VFLAGS) $(LIB_VLT) $(LIB_Y) -GSA_C=$$C --Mdir $(WORK)/obj_xpose_c$${C} --top-module tb_ttb_xpose $(RTL)/ttb_xpose.v tb_ttb_xpose.v || exit 1; \
		fi; \
		$$BIN +vec=$(VEC5_1)/xpose_c$${C}.hex || exit 1; \
		$$BIN +vec=$(VEC5_2)/xpose_c$${C}.hex || exit 1; \
	done
	@for ITEM in $(LOADER5_CFGS); do \
		set -- $$(echo "$$ITEM" | tr : ' '); \
		C=$$1; FR=$$2; L=$$3; DL=$$4; WF=$$5; IF=$$6; OF=$$7; REP=$$8; TB=$$9; NAME=$${10}; \
		V1="$(VEC5_1)/$${NAME}.hex"; \
		V2="$(VEC5_2)/$${NAME}.hex"; \
		if [ ! -f "$$V1" ] || [ ! -f "$$V2" ]; then \
			if [ ! -f "$(WORK)/vec5-extra-seed1/.done" ] || [ ! -f "$(WORK)/vec5-extra-seed2/.done" ]; then \
				$(MAKE) $(WORK)/vec5-extra-seed1/.done $(WORK)/vec5-extra-seed2/.done || exit 1; \
			fi; \
			V1="$(WORK)/vec5-extra-seed1/$${NAME}.hex"; \
			V2="$(WORK)/vec5-extra-seed2/$${NAME}.hex"; \
		fi; \
		BIN="$(WORK)/obj_$${NAME}/Vtb_ttb_loader"; \
		REBUILD=0; \
		if [ ! -x "$$BIN" ]; then REBUILD=1; else \
			for DEP in $(STAGE5_RTL) $(RTL)/ttb_hsplit.v $(RTL)/ttb_wfmt.v $(RTL)/ttb_topbuf.v tb_ttb_loader.v $(LIB_SRCS); do \
				if [ "$$DEP" -nt "$$BIN" ]; then REBUILD=1; break; fi; \
			done; \
		fi; \
		if [ "$$REBUILD" = "1" ]; then \
			$(VERILATOR) $(VFLAGS) $(LIB_VLT) $(LIB_Y) -y $(RTL) \
				-GSA_C=$$C -GTTB_FR=$$FR -GTTB_LINE=$$L -GLD_DLY=$$DL \
				-GSA_FIFO_BYTES=$$WF -GSA_IFIFO_BYTES=$$IF -GSA_OFIFO_BYTES=$$OF \
				-GSA_REPLAY_BYTES=$$REP -GSA_TOPBUF=$$TB \
				--Mdir $(WORK)/obj_$${NAME} --top-module tb_ttb_loader $(RTL)/ttb_loader.v tb_ttb_loader.v || exit 1; \
		fi; \
		$$BIN +vec=$$V1 || exit 1; \
		$$BIN +vec=$$V2 || exit 1; \
	done

$(WORK)/vec5b/.done: $(ROOT)/model/path.py
	@mkdir -p $(WORK)/vec5b
	PYTHONPATH=$(ROOT)/model:$(CURDIR) $(PYTHON3) $(ROOT)/model/path.py seq $(WORK)/vec5b
	@touch $@

vecs5b: $(WORK)/vec5b/.done

SEQ5B_CFGS := \
	8:1:1024:mini \
	8:1:1024:llm \
	8:1:1024:path \
	4:1:1024:mini4 \
	8:1:256:f32 \
	8:1:256:i8 \
	4:2:256:llm4t2

lint5b: $(LIB_VLT) $(LIB_SRCS) $(RTL)/ttb_seq.v
	@for CFG in "8 1 1024" "4 1 1024" "8 1 256" "4 2 256"; do \
		set -- $$CFG; \
		$(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -y $(RTL) \
			-GSA_C=$$1 -GSA_NT=$$2 -GTTB_PAGE_W=$$3 $(RTL)/ttb_seq.v || exit 1; \
	done
	$(call CHECK_INVALID,$(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -y $(RTL) -GTTB_FR=2 $(RTL)/ttb_seq.v,ttb_seq TTB_FR=2)
	$(call CHECK_INVALID,$(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -y $(RTL) -GTTB_FR=4 $(RTL)/ttb_seq.v,ttb_seq TTB_FR=4)
	$(call CHECK_INVALID,$(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -y $(RTL) -GSA_C=2 $(RTL)/ttb_seq.v,ttb_seq SA_C=2)
	$(call CHECK_INVALID,$(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -y $(RTL) -GSA_NT=0 $(RTL)/ttb_seq.v,ttb_seq SA_NT=0)
	$(call CHECK_INVALID,$(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -y $(RTL) -GSA_MACC=2 $(RTL)/ttb_seq.v,ttb_seq SA_MACC=2)
	@echo "PASS lint5b (0 warnings, 0 arith-lint errors; invalid params rejected with ttb_invalid_)"

test5b: $(LIB_VLT) $(LIB_SRCS) $(RTL)/ttb_seq.v tb_ttb_seq.v ttb_vec5b.py
	@if [ "$(VEC5B)" = "$(WORK)/vec5b" ] && [ ! -f "$(WORK)/vec5b/.done" ]; then $(MAKE) vecs5b; fi
	@mkdir -p $(WORK) $(WORK)/vec5b-rand
	@for SHAPE in "8 1 1024" "4 1 1024" "8 1 256" "4 2 256"; do \
		set -- $$SHAPE; \
		C=$$1; NT=$$2; PW=$$3; \
		$(VERILATOR) $(VFLAGS) $(LIB_VLT) $(LIB_Y) -y $(RTL) \
			-GSA_C=$$C -GSA_NT=$$NT -GTTB_PAGE_W=$$PW \
			--Mdir $(WORK)/obj_seq_c$${C}_t$${NT}_p$${PW} --top-module tb_ttb_seq \
			$(RTL)/ttb_seq.v tb_ttb_seq.v || exit 1; \
	done
	$(WORK)/obj_seq_c8_t1_p1024/Vtb_ttb_seq +errtest=1
	@for ITEM in $(SEQ5B_CFGS); do \
		set -- $$(echo "$$ITEM" | tr : ' '); \
		C=$$1; NT=$$2; PW=$$3; NAME=$$4; \
		BIN=$(WORK)/obj_seq_c$${C}_t$${NT}_p$${PW}/Vtb_ttb_seq; \
		NP=$$(awk '/^pages /{print $$2; exit}' $(VEC5B)/seq_$${NAME}.txt); \
		NTOK=$$(awk '/_N =/{gsub(/;/,"",$$4); print $$4; exit}' $(VEC5B)/seq_$${NAME}.vh); \
		RERUN=0; if [ "$$NAME" = "mini" ]; then RERUN=1; fi; \
		$$BIN +name=$$NAME +seq=$(VEC5B)/seq_$${NAME}.hex +mask=$(VEC5B)/mask_$${NAME}.hex +pages=$(VEC5B)/pages_$${NAME}.hex +npages=$$NP +ntok=$$NTOK +okzero=0 +pgdelay=0 +seed=1 +rerun=$$RERUN || exit 1; \
		$$BIN +name=$$NAME +seq=$(VEC5B)/seq_$${NAME}.hex +mask=$(VEC5B)/mask_$${NAME}.hex +pages=$(VEC5B)/pages_$${NAME}.hex +npages=$$NP +ntok=$$NTOK +okzero=30 +pgdelay=120 +seed=11 || exit 1; \
		$$BIN +name=$$NAME +seq=$(VEC5B)/seq_$${NAME}.hex +mask=$(VEC5B)/mask_$${NAME}.hex +pages=$(VEC5B)/pages_$${NAME}.hex +npages=$$NP +ntok=$$NTOK +okzero=70 +pgdelay=250 +seed=22 || exit 1; \
	done
	@for RITEM in "8:1:256:rand1:101:3:all" "8:1:256:rand_tail:102:3:tail" "8:1:256:rand_tail0:103:3:tail0" "4:2:256:rand_t2:104:4:all" "4:2:256:rand_t2_tail:105:3:tail"; do \
		set -- $$(echo "$$RITEM" | tr : ' '); \
		C=$$1; NT=$$2; PW=$$3; RNAME=$$4; RSEED=$$5; RNPG=$$6; RMODE=$$7; \
		$(PYTHON3) ttb_vec5b.py --out $(WORK)/vec5b-rand --name $$RNAME --seed $$RSEED --c $$C --nt $$NT --pw $$PW --npg $$RNPG --mode $$RMODE || exit 1; \
		BIN=$(WORK)/obj_seq_c$${C}_t$${NT}_p$${PW}/Vtb_ttb_seq; \
		NP=$$(awk '/^pages /{print $$2; exit}' $(WORK)/vec5b-rand/seq_$${RNAME}.txt); \
		EN=$$(awk '/^ntok /{print $$2; exit}' $(WORK)/vec5b-rand/seq_$${RNAME}.txt); \
		NTOK=$$(awk '/_N =/{gsub(/;/,"",$$4); print $$4; exit}' $(WORK)/vec5b-rand/seq_$${RNAME}.vh); \
		$$BIN +name=$$RNAME +seq=$(WORK)/vec5b-rand/seq_$${RNAME}.hex +mask=$(WORK)/vec5b-rand/mask_$${RNAME}.hex +pages=$(WORK)/vec5b-rand/pages_$${RNAME}.hex +npages=$$NP +ntok=$$NTOK +exp_ntok=$$EN +okzero=0 +pgdelay=0 +seed=1 +rerun=1 || exit 1; \
		$$BIN +name=$$RNAME +seq=$(WORK)/vec5b-rand/seq_$${RNAME}.hex +mask=$(WORK)/vec5b-rand/mask_$${RNAME}.hex +pages=$(WORK)/vec5b-rand/pages_$${RNAME}.hex +npages=$$NP +ntok=$$NTOK +exp_ntok=$$EN +okzero=50 +pgdelay=80 +seed=33 || exit 1; \
	done
	@echo "PASS test5b (all 7 seq sets x 3 ok modes + errtest + 5 random/tail/rerun plans)"

lint6: $(LIB_VLT) $(LIB_SRCS) $(RTL)/ttb_dma.v
	$(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -y $(RTL) $(RTL)/ttb_dma.v
	$(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -y $(RTL) -GTTB_AW=40 -GTTB_PAGE_W=256 -GSA_FIFO_BYTES=32768 $(RTL)/ttb_dma.v
	$(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -y $(RTL) -GTTB_PAGE_W=16 -GSA_FIFO_BYTES=64 -GSA_IFIFO_BYTES=64 $(RTL)/ttb_dma.v
	$(call CHECK_INVALID,$(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -y $(RTL) -GTTB_AW=6 $(RTL)/ttb_dma.v,ttb_dma TTB_AW=6)
	$(call CHECK_INVALID,$(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -y $(RTL) -GTTB_LINE=32 $(RTL)/ttb_dma.v,ttb_dma TTB_LINE=32)
	$(call CHECK_INVALID,$(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -y $(RTL) -GTTB_PAGE_W=12 $(RTL)/ttb_dma.v,ttb_dma TTB_PAGE_W=12)
	$(call CHECK_INVALID,$(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -y $(RTL) -GSA_FIFO_BYTES=100 $(RTL)/ttb_dma.v,ttb_dma SA_FIFO_BYTES=100)
	$(call CHECK_INVALID,$(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -y $(RTL) -GSA_FIFO_BYTES=65536 $(RTL)/ttb_dma.v,ttb_dma SA_FIFO_BYTES=65536)
	$(call CHECK_INVALID,$(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -y $(RTL) -GSA_IFIFO_BYTES=32 $(RTL)/ttb_dma.v,ttb_dma SA_IFIFO_BYTES=32)
	@echo "PASS lint6 (0 warnings, 0 arith-lint errors; invalid params rejected with ttb_invalid_)"

test6: $(LIB_VLT) $(LIB_SRCS) $(RTL)/ttb_dma.v tb_ttb_dma.v
	@mkdir -p $(WORK)
	$(VERILATOR) $(VFLAGS) --timing $(LIB_VLT) $(LIB_Y) -y $(RTL) --Mdir $(WORK)/obj_dma --top-module tb_ttb_dma $(RTL)/ttb_dma.v tb_ttb_dma.v
	$(WORK)/obj_dma/Vtb_ttb_dma

STAGE7_RTL := $(RTL)/ttb_job.v $(RTL)/ttb_regs.v $(RTL)/ttb_core.v $(RTL)/ttb_axi_wrap.v

$(WORK)/vec7/.done: $(ROOT)/model/path.py
	@mkdir -p $(WORK)/vec7
	PYTHONPATH=$(ROOT)/model:$(CURDIR) $(PYTHON3) $(ROOT)/model/path.py images $(WORK)/vec7
	@touch $@

vecs7: $(WORK)/vec7/.done

lint7: $(LIB_VLT) $(LIB_SRCS) $(STAGE7_RTL)
	$(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -y $(RTL) $(RTL)/ttb_job.v
	$(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -y $(RTL) $(RTL)/ttb_regs.v
	@for S in 1024 4096 32768; do \
		$(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -y $(RTL) -GSA_FIFO_BYTES=$$S $(RTL)/ttb_core.v || exit 1; \
		$(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -y $(RTL) -GSA_FIFO_BYTES=$$S $(RTL)/ttb_axi_wrap.v || exit 1; \
	done
	$(call CHECK_INVALID,$(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -y $(RTL) -GSA_LR=3 $(RTL)/ttb_core.v,ttb_core SA_LR=3)
	$(call CHECK_INVALID,$(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -y $(RTL) -GTTB_FR=2 $(RTL)/ttb_core.v,ttb_core TTB_FR=2)
	$(call CHECK_INVALID,$(VERILATOR) --lint-only -Wall $(LIB_VLT) $(LIB_Y) -y $(RTL) -GSA_FIFO_BYTES=65536 $(RTL)/ttb_core.v,ttb_core SA_FIFO_BYTES=65536)
	@echo "PASS lint7 (0 warnings, 0 arith-lint errors; invalid params rejected with ttb_invalid_)"

USE_AXI := $(if $(filter axi,$(DUT)),1,0)
JOB_BIN := $(WORK)/obj_job_$(DUT)_s$(SA_FIFO_BYTES)/Vtb_ttb_job

$(JOB_BIN): $(LIB_VLT) $(LIB_SRCS) $(wildcard $(RTL)/*.v) tb_ttb_job.v
	@mkdir -p $(WORK)
	$(VERILATOR) $(VFLAGS) --timing $(LIB_VLT) $(LIB_Y) -y $(RTL) \
		-GUSE_AXI=$(USE_AXI) -GSA_FIFO_BYTES=$(SA_FIFO_BYTES) \
		--Mdir $(@D) --top-module tb_ttb_job tb_ttb_job.v

test7: $(JOB_BIN)
	@if [ "$(VEC7)" = "$(WORK)/vec7" ] && [ ! -f "$(WORK)/vec7/.done" ]; then $(MAKE) vecs7; fi
	$(JOB_BIN) +dir=$(VEC7)/mini +lat=$(LAT) +rdy_n=$(RDY_N) +rdy_d=$(RDY_D) $(if $(filter axi,$(DUT)),+rsttest,)
	$(JOB_BIN) +dir=$(VEC7)/llm  +lat=$(LAT) +rdy_n=$(RDY_N) +rdy_d=$(RDY_D)
	$(JOB_BIN) +dir=$(VEC7)/path +lat=$(LAT) +rdy_n=$(RDY_N) +rdy_d=$(RDY_D)
	$(JOB_BIN) +dir=$(VEC7)/mini +dir2=$(VEC7)/llm +tail_pages=4 +tail_wlines=60 +lat=$(LAT) +rdy_n=$(RDY_N) +rdy_d=$(RDY_D)
	$(JOB_BIN) +dir=$(VEC7)/mini +errtest +lat=$(LAT)
	@if [ "$(DUT)" = "axi" ]; then $(JOB_BIN) +dir=$(VEC7)/path +rand=1 +seed=7 +lat_min=1 +lat_max=300 +rdy_pct=30; fi
	@echo "PASS test7 (dut=$(DUT) SA_FIFO_BYTES=$(SA_FIFO_BYTES) lat=$(LAT) rdy=$(RDY_N)/$(RDY_D): mini, llm, path, back-to-back, errtest)"

clean:
	rm -rf $(WORK)
