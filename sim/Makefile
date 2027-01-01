# Simulacion del Aleste LX con Verilator (>= 5.0, con --timing)
#   make [ROM=ruta/LX.ROM] [PLUSARGS="..."]
#       carga LX.ROM (por defecto ../lx/build/LX.ROM), arranca la BIOS y vuelca
#       un cuadro en obj/pantalla.ppm (y .png con Python+PIL). Opciones del
#       banco de pruebas (tb_lx.sv):
#         +ms=N          ms que corre tras arrancar la CPU (por defecto 30)
#         +nohalt        no para en el primer HALT
#         +trace_io +nio=N +io_t0=us   traza de E/S
#         +nbus=N +bus_t0=us           traza del bus de la CPU
#         +peek=HEX +peekn=N           memoria al final
#         +type=texto +type_ms=N       teclea ('|' Enter, '~' ESC, '_' espacio);
#                                      tambien +type2/+type2_ms y +type3/+type3_ms
#         +dsk=imagen [+fdc_slow]      disco en la unidad A (+dsk_out=fichero lo guarda al final)
#         +pcm=fichero                 audio de la MS2 (estereo, 16 bits, 48 kHz)
#   make lint
ROOT    := ..
C       := $(ROOT)/rtl/core
H       := $(ROOT)/rtl/hww/src
# LX-GPU de hww: RTL en el submodulo de la BIOS (lx/aleste-xi-bios/deps/lx-gpu-rtl).
# lx_gpu.sv le pasa a la GPU la ruta del cargador (ROM 0-31) relativa a la raiz del
# proyecto: 'run' enlaza lx/ dentro de obj/. Sus modulos
# incluyen "rtl/gpu_fmt_pkg.sv" (no es un paquete): -I con la raiz de lx-gpu-rtl.
G       := $(ROOT)/lx/aleste-xi-bios/deps/lx-gpu-rtl
GPU_SRCS := $(G)/rtl/core_alu.sv $(G)/rtl/core_regfile.sv $(G)/rtl/core_cond.sv \
           $(G)/rtl/core_fetch.sv $(G)/rtl/core_rom.sv $(G)/rtl/ch_addr_gen.sv $(G)/rtl/ch_blender.sv \
           $(G)/rtl/ch_cache.sv $(G)/rtl/ch_pixel_alu.sv $(G)/rtl/ch_top.sv $(G)/rtl/host_if.sv $(G)/rtl/gpu_top.sv
FLAGS   := --binary --timing -j 0 -Wno-fatal -Wno-lint -Wno-style -Wno-TIMESCALEMOD \
           -Wno-MULTIDRIVEN -Wno-UNOPTFLAT -Wno-INITIALDLY \
           --top-module tb_lx -Mdir obj -DALESTE_LX -I$(G) $(DEFS)
SRCS    := $(H)/components/reset/reset_controller.sv \
           $(C)/sdram_wishbone.sv \
           $(C)/mc6845mod.sv \
           $(H)/components/video/hdmi_scaler/dual_port_ram.sv \
           $(H)/components/video/hdmi_scaler/hdmi_scaler.sv \
           $(C)/cpc_colors.sv \
           $(H)/components/video/palette/msx_colors.sv \
           $(C)/color_palette.sv \
           $(H)/components/video/video_buffer/video_buffer.sv \
           $(C)/pixel_pipeline.sv \
           $(C)/memory_arbiter.sv \
           $(H)/systems/aleste_video/wb_arbiter.sv \
           $(H)/systems/aleste_video/address_decoder.sv \
           $(H)/components/cpu/tv80/tv80_core.v \
           $(H)/components/cpu/tv80/tv80_reg.v \
           $(H)/components/cpu/tv80/tv80_alu.v \
           $(H)/components/cpu/tv80/tv80_mcode.v \
           $(C)/z80_system.sv \
           $(H)/components/io/ppi/i8255_wb.sv \
           $(H)/systems/aleste_system/z80_debug.sv \
           $(C)/mmu_legacy.sv \
           $(H)/systems/aleste_system/system_arbiter.sv \
           $(H)/components/interconnect/wishbone/wb_wdt_simple.sv \
           $(C)/tv80lx.v $(C)/mmu_native.sv \
           $(C)/vga_timing.sv $(C)/video_ctrl_vga.sv \
           $(C)/mist_loader.sv $(C)/cpc/UM6845R.v $(C)/cpc/cpc_video.sv $(C)/cpc/kbd_520ex.sv $(C)/cpc/rtc146818.sv $(C)/cpc/magic_sound.sv $(C)/cpc/serial_mouse.sv $(C)/cpc/kempston_mouse.v $(C)/cpc/symbiface_mouse.v $(C)/cpc/multiplay_mouse.v $(C)/cpc/amx_mouse.v $(C)/cpc/tzxplayer.sv $(C)/cpc/u765.sv $(C)/YM2149.sv $(C)/lx/lx_sys.sv $(C)/lx/lx_ms2.sv $(C)/lx/lx_dma.sv $(C)/lx/lx_input.sv $(GPU_SRCS) $(C)/lx/lx_gpu.sv $(C)/dbg_uart.sv $(C)/aleste_lx_core.sv \
           sdram_model.sv

all: run

obj/Vtb_lx: $(SRCS) tb_lx.sv
	verilator $(FLAGS) $(SRCS) tb_lx.sv

run: obj/Vtb_lx
	cp -f $(H)/components/video/palette/*.mem $(C)/*.mem obj/ 2>/dev/null; ln -sfn $(abspath $(ROOT)/lx) obj/lx; cd obj && ./Vtb_lx +rom=$(abspath $(or $(ROM),../lx/build/LX.ROM)) $(PLUSARGS)
	-python3 -c "from PIL import Image; Image.open('obj/pantalla.ppm').save('obj/pantalla.png')" 2>/dev/null

lint:
	verilator --lint-only -Wall -Wno-fatal -DALESTE_LX --top-module aleste_lx_core $(filter-out sdram_model.sv,$(SRCS))

clean:
	rm -rf obj
