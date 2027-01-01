// ============================================================================
// tb_lx.sv - Banco de pruebas del modo Aleste LX: la BIOS LX (aleste-xi-bios)
// (basado en tb_fase2.sv)
//
// aleste_core + modelo de SDRAM. Carga la ROM (+rom=FICHERO) por el indice 0
// como lo haria el firmware MiST, deja correr la CPU y comprueba:
//   - que la CPU no arranca hasta tener la ROM entera
//   - los resultados que la ROM de diagnostico deja en RESULTS (C03F10):
//     +0 = A5 al terminar, +1..+4 = Z80, MMU, RAM, MMIO (1 = OK)
//   - que el contador de la ROM avanza (la CPU sigue viva)
//   - errores de protocolo/tiempos de la SDRAM
// y vuelca un cuadro de la salida VGA a obj/pantalla.ppm.
// ============================================================================
`timescale 1ns/1ps

module tb_lx;

    logic clk_system = 0, clk_bus = 0, clk_pixel = 0, pll_locked = 0;
    // Salida de depuracion (puerto E4h): receptor 115200 8N1, a obj/uart.txt
    logic dbg_txd;
    int   uart_f, uart_n = 0, uart_bad = 0;
    initial begin
        logic [7:0] c;
        uart_f = $fopen("uart.txt", "wb");
        #1us;
        forever begin
            @(negedge dbg_txd);
            #13.02us;                      // centro del primer bit de datos
            for (int i = 0; i < 8; i++) begin c[i] = dbg_txd; #8.68us; end
            if (!dbg_txd) uart_bad++;      // la parada tiene que ser 1
            $fwrite(uart_f, "%c", c); $fflush(uart_f);
            uart_n++;
        end
    end
    final $display("== UART: %0d caracteres, %0d con mala parada", uart_n, uart_bad);

    logic clk_vid = 0;                     // video del modo CPC (80 MHz)
    always #6.25 clk_vid = ~clk_vid;
    always #4.6296 clk_system = ~clk_system;
    // Reloj de captura de las lecturas (SDRAM_DQ_CLK): clk_system retrasado 1,5 ns
    wire clk_dq;
    assign #1.5 clk_dq = clk_system;
    always @(posedge clk_system) clk_bus <= ~clk_bus;
    logic [1:0] div4 = 0;
    always @(posedge clk_system) begin
        div4 <= div4 + 1;
        if (div4 == 2'd1 || div4 == 2'd3) clk_pixel <= ~clk_pixel;
    end
    initial #200 pll_locked = 1;

    logic        ioctl_download = 0, ioctl_wr = 0;
    logic [7:0]  ioctl_index = 0, ioctl_dout = 0;
    logic [26:0] ioctl_addr = 0;

    wire [15:0] dq_ctrl, dq_sdram;
    wire        dq_ctrl_oe, dq_sdram_oe;
    wire [12:0] sd_a;
    wire [1:0]  sd_ba, sd_dqm;
    wire        sd_ncs, sd_nras, sd_ncas, sd_nwe, sd_cke;
    wire [11:0] rgb;
    wire        hs, vs, hb, vb;
    wire        busy, overflow, timeout, refreshing, cpu_running, cpu_halted;

    // ---- Reset del menu: +rst_ms=N lo pulsa 1 ms a los N ms
    logic user_rst = 1'b0;
    initial begin
        int r_ms;
        if ($value$plusargs("rst_ms=%d", r_ms)) begin
            #(r_ms * 1ms);
            $display("[%0t] reset del menu", $time);
            @(posedge clk_bus) user_rst = 1'b1;
            #1ms;
            @(posedge clk_bus) user_rst = 1'b0;
        end
    end

    // ---- Teclado: +type=TEXTO escribe a partir de +type_ms (por defecto 120 ms)
    //      ('|' = Enter, '~' = ESC, '_' = espacio; teclado de EE. UU., minusculas)
    logic       k_strobe = 0, k_pressed = 0;
    logic [7:0] k_code = 0;
    function automatic logic [7:0] ps2(byte c);
        case (c)
            "a": return 8'h1C; "b": return 8'h32; "c": return 8'h21; "d": return 8'h23; "e": return 8'h24;
            "f": return 8'h2B; "g": return 8'h34; "h": return 8'h33; "i": return 8'h43; "j": return 8'h3B;
            "k": return 8'h42; "l": return 8'h4B; "m": return 8'h3A; "n": return 8'h31; "o": return 8'h44;
            "p": return 8'h4D; "q": return 8'h15; "r": return 8'h2D; "s": return 8'h1B; "t": return 8'h2C;
            "u": return 8'h3C; "v": return 8'h2A; "w": return 8'h1D; "x": return 8'h22; "y": return 8'h35;
            "z": return 8'h1A; "0": return 8'h45; "1": return 8'h16; "2": return 8'h1E; "3": return 8'h26;
            "4": return 8'h25; "5": return 8'h2E; "6": return 8'h36; "7": return 8'h3D; "8": return 8'h3E;
            "9": return 8'h46; " ": return 8'h29; "_": return 8'h29; ".": return 8'h49; "=": return 8'h55; ",": return 8'h41; "/": return 8'h4A; "-": return 8'h4E; "|": return 8'h5A; "~": return 8'h76;
            default: return 8'h00;
        endcase
    endfunction
    task automatic key_ev(logic [7:0] code, logic pressed);
        @(posedge clk_bus); k_code <= code; k_pressed <= pressed; k_strobe <= 1;
        @(posedge clk_bus); k_strobe <= 0;
    endtask
    task automatic type_text(string txt);
        foreach (txt[i]) begin
            if (txt[i] == ":") begin                 // Mayus + ; (teclado de EE. UU.)
                key_ev(8'h12, 1); #1ms;
                key_ev(8'h4C, 1); #3ms; key_ev(8'h4C, 0); #1ms;
                key_ev(8'h12, 0); #2ms;
            end else begin
                key_ev(ps2(txt[i]), 1); #3ms;
                key_ev(ps2(txt[i]), 0); #3ms;
            end
        end
        $display("   tecleado \"%s\" a los %0.1f ms", txt, $realtime / 1.0e6);
    endtask
    // +type=texto +type_ms=N, y otras dos tandas: +type2/+type2_ms, +type3/+type3_ms
    initial begin
        string txt; int t_ms;
        if ($value$plusargs("type=%s", txt)) begin
            if (!$value$plusargs("type_ms=%d", t_ms)) t_ms = 120;
            #(t_ms * 1ms);
            type_text(txt);
        end
    end
    initial begin
        string txt; int t_ms;
        if ($value$plusargs("type2=%s", txt) && $value$plusargs("type2_ms=%d", t_ms)) begin
            #(t_ms * 1ms);
            type_text(txt);
        end
    end
    initial begin
        string txt; int t_ms;
        if ($value$plusargs("type3=%s", txt) && $value$plusargs("type3_ms=%d", t_ms)) begin
            #(t_ms * 1ms);
            type_text(txt);
        end
    end

    // ---- Disquetera: +dsk=IMAGEN se monta en la unidad A (como el OSD) en
    //      cuanto arranca la CPU; +fdc_slow usa los tiempos reales del disco
    logic [2:0]  img_mounted = 0;
    logic [31:0] img_size = 0;
    logic [31:0] sd_lba;
    logic [2:0]  sd_rd, sd_wr;
    logic        sd_ack = 0, sd_buff_wr = 0;
    logic [8:0]  sd_buff_addr = 0;
    logic [7:0]  sd_buff_dout = 0, sd_buff_din;
    int          n_wsect = 0;
    string       dsk_name;
    logic        fdc_fast = 1;
    logic [7:0]  dsk [0:(1<<20)-1];
    logic [7:0]  dskb [0:(1<<20)-1];   // unidad B (+dskb=)
    int          n_sect = 0;
    initial if ($test$plusargs("fdc_slow")) fdc_fast = 0;
    always @(posedge clk_bus) begin
        if (sd_rd[1:0] != 0 && !sd_ack) begin
            automatic logic sel_b = sd_rd[1];      // la unidad, fija para todo el sector
            n_sect++;
            repeat (20) @(posedge clk_bus);
            sd_ack <= 1;
            for (int i = 0; i < 512; i++) begin
                @(posedge clk_bus);
                sd_buff_addr <= 9'(i);
                sd_buff_dout <= sel_b ? dskb[sd_lba * 512 + i] : dsk[sd_lba * 512 + i];
                sd_buff_wr   <= 1;
                @(posedge clk_bus);
                sd_buff_wr   <= 0;
            end
            @(posedge clk_bus);
            sd_ack <= 0;
        end
        // escritura: el core da el sector por sd_buff_din segun sd_buff_addr
        if (sd_wr[1:0] != 0 && !sd_ack) begin
            automatic logic selw_b = sd_wr[1];
            n_wsect++;
            repeat (20) @(posedge clk_bus);
            sd_ack <= 1;
            for (int i = 0; i < 512; i++) begin
                @(posedge clk_bus);
                sd_buff_addr <= 9'(i);
                @(posedge clk_bus);
                @(posedge clk_bus);
                if (selw_b) dskb[sd_lba * 512 + i] = sd_buff_din;
                else          dsk[sd_lba * 512 + i] = sd_buff_din;
            end
            @(posedge clk_bus);
            sd_ack <= 0;
        end
    end
    initial begin
        string df; int dfd, dn;
        if ($value$plusargs("dskb=%s", df)) begin
            dfd = $fopen(df, "rb");
            if (dfd == 0) begin $display("No encuentro la imagen %s", df); $finish; end
            dn = $fread(dskb, dfd);
            $fclose(dfd);
            wait (cpu_running);
            repeat (200) @(posedge clk_bus);
            img_size <= dn; img_mounted <= 3'b010;
            repeat (50) @(posedge clk_bus);
            img_mounted <= 3'b000;
            $display("   disco %s (%0d bytes) en la unidad B", df, dn);
        end
    end
    initial begin
        string df; int dfd, dn;
        if ($value$plusargs("dsk=%s", df)) begin
            dsk_name = df;
            dfd = $fopen(df, "rb");
            if (dfd == 0) begin $display("No encuentro la imagen %s", df); $finish; end
            dn = $fread(dsk, dfd);
            $fclose(dfd);
            wait (cpu_running);
            @(posedge clk_bus);
            img_size <= dn; img_mounted <= 3'b001;
            repeat (50) @(posedge clk_bus);
            img_mounted <= 3'b000;
            $display("   disco %s (%0d bytes) en la unidad A", df, dn);
        end
    end

    // Disco 3 veces mas rapido que el real (rotacion y 32 us por byte del
    // 765), para no simular segundos de carga; -DFDC_REAL para el real.
`ifdef FDC_REAL
    aleste_lx_core dut (
`else
    aleste_lx_core #(.FDC_CYCLES(20'd1286)) dut (
`endif
`ifdef SDRAM_DQ_CLK
        .sdram_dq_clk(clk_dq),
`endif
        .clk_system, .clk_bus, .clk_pixel, .pll_locked, .clk_vid,
        .user_reset(user_rst), .boot_mode(2'd0), .dbg_txd(dbg_txd),
        .key_strobe(k_strobe), .key_pressed(k_pressed), .key_extended(1'b0), .key_code(k_code),
        .fdc_fast(fdc_fast), .fdc_one_drive(1'b0),
        .mist_rtc(64'h40_01_26_11_02_21_05_30),   // lunes 2-11-2026 21:05:30 (BCD)
        .img_mounted(img_mounted), .img_wp(1'b0), .img_size(img_size),
        .sd_lba(sd_lba), .sd_rd(sd_rd), .sd_wr(sd_wr), .sd_ack(sd_ack),
        .sd_buff_addr(sd_buff_addr), .sd_buff_dout(sd_buff_dout), .sd_buff_din(sd_buff_din),
        .sd_buff_wr(sd_buff_wr),
        .ioctl_download, .ioctl_index, .ioctl_wr, .ioctl_addr, .ioctl_dout,
        .sdram_dq_i(dq_sdram_oe ? dq_sdram : dq_ctrl),
        .sdram_dq_o(dq_ctrl), .sdram_dq_oe(dq_ctrl_oe),
        .sdram_a(sd_a), .sdram_ba(sd_ba), .sdram_dqm(sd_dqm),
        .sdram_ncs(sd_ncs), .sdram_nras(sd_nras), .sdram_ncas(sd_ncas),
        .sdram_nwe(sd_nwe), .sdram_cke(sd_cke),
        .vga_rgb(rgb), .vga_hs(hs), .vga_vs(vs), .vga_hblank(hb), .vga_vblank(vb),
        .loader_busy(busy), .loader_overflow(overflow), .loader_timeout(timeout),
        .sdram_refreshing(refreshing), .cpu_running(cpu_running), .cpu_halted(cpu_halted)
    );

    // ---------------- Comprobacion de lecturas de SDRAM -----------------------
    // Cada palabra que el controlador entrega (ack0 = direccion, ack1 = la
    // siguiente de la rafaga, col ^ 1) se compara con el modelo.
    int rd_bad = 0, rd_n = 0, wr_n = 0;
    // video: datos que no llegan antes del siguiente stb_sync (se veria basura)
    int v_under = 0, v_lat = 0, v_lat_max = 0;
    always @(posedge dut.clk_pixel) begin
        if ((dut.video_controller.vbuf.stb_sync1_i || dut.video_controller.vbuf.stb_sync2_i) &&
            (dut.video_controller.vbuf.vmem_state == 2'b01 || dut.video_controller.vbuf.vmem_state == 2'b10) &&
            $time > 64'd250_000_000) begin
            v_under++;
            if (v_under <= 10) $display("!! VIDEO sin datos a tiempo t=%0t estado=%0d arb=%0d sd=%0d", $time, dut.video_controller.vbuf.vmem_state, dut.video_controller.mem_arbiter.current_state, dut.sdram_ctrl.state);
        end
    end
    int b_other = 0, b_ref = 0, b_idle = 0, b_rd = 0, nlong = 0;
    always @(posedge dut.clk_system) begin
        if (dut.video_controller.vbuf.vmem_req_o && !dut.video_controller.vbuf.vmem_ack1_i) begin
            if (v_lat == 0) begin b_other = 0; b_ref = 0; b_idle = 0; b_rd = 0; end
            if (dut.video_controller.mem_arbiter.current_state != 2'd1) b_other++;
            else if (dut.sdram_ctrl.state == 3'd5) b_ref++;
            else if (dut.sdram_ctrl.state == 3'd2) b_idle++;
            else b_rd++;
        end else if (v_lat > 24 && $time > 64'd250_000_000) begin
            nlong++;
            if (nlong <= 12) $display("!! VIDEO lenta %0d ciclos: otro maestro %0d, refresco %0d, IDLE (PRE/ACT/esperas) %0d, lectura %0d",
                                      v_lat, b_other, b_ref, b_idle, b_rd);
        end
    end
    always @(posedge dut.clk_system) begin
        if ($time < 64'd250_000_000) v_lat <= 0;
        else if (dut.video_controller.vbuf.vmem_req_o && !dut.video_controller.vbuf.vmem_ack1_i) v_lat <= v_lat + 1;
        else begin if (v_lat > v_lat_max) v_lat_max <= v_lat; v_lat <= 0; end
    end
    int vlog_fd = 0;
    initial if ($test$plusargs("vlog")) vlog_fd = $fopen("vram_wr.log", "w");
    // memoria "esperada": lo que el controlador acepto escribir (en ack1)
    logic [15:0] shadow [int unsigned];
    always @(posedge dut.clk_system) begin
        if (dut.sdram_ctrl.wb_ack0_o || dut.sdram_ctrl.wb_ack1_o) begin
            if (dut.sdram_ctrl.wb_we_i && dut.sdram_ctrl.wb_ack1_o) begin
                int unsigned k = dut.sdram_ctrl.wb_adr_i;
                logic [15:0] w = shadow.exists(k) ? shadow[k] : (sdram.mem.exists(k) ? sdram.mem[k] : 16'h0000);
                if (dut.sdram_ctrl.wb_sel_i[0]) w[7:0]  = dut.sdram_ctrl.wb_dat_i[7:0];
                if (dut.sdram_ctrl.wb_sel_i[1]) w[15:8] = dut.sdram_ctrl.wb_dat_i[15:8];
                shadow[k] = w;
                wr_n++;
                if (vlog_fd != 0 && dut.video_controller.mem_arbiter.saved_addr[23:14] == 10'h310)
                    $fdisplay(vlog_fd, "%0t W st=%0d a=%06h d=%04h s=%b", $time,
                              dut.video_controller.mem_arbiter.current_state,
                              dut.video_controller.mem_arbiter.saved_addr, dut.sdram_ctrl.wb_dat_i, dut.sdram_ctrl.wb_sel_i);
            end
            if (!dut.sdram_ctrl.wb_we_i) begin
                int unsigned k = dut.sdram_ctrl.wb_adr_i ^ (dut.sdram_ctrl.wb_ack1_o ? 1 : 0);
                rd_n++;
                if (sdram.mem.exists(k) && sdram.mem[k] !== dut.sdram_ctrl.wb_dat_o) begin
                    rd_bad++;
                    if (rd_bad <= 20)
                        $display("!! LECTURA MAL t=%0t ack%0d adr=%06h leido=%04h memoria=%04h arb=%0d",
                                 $time, dut.sdram_ctrl.wb_ack1_o, dut.sdram_ctrl.wb_adr_i,
                                 dut.sdram_ctrl.wb_dat_o, sdram.mem[k], dut.video_controller.mem_arbiter.current_state);
                end
            end
        end
    end

    sdram_model sdram (
        .clk(~clk_system), .cke(sd_cke), .ncs(sd_ncs), .nras(sd_nras), .ncas(sd_ncas),
        .nwe(sd_nwe), .ba(sd_ba), .a(sd_a), .dqm(sd_dqm),
        .dq_in(dq_ctrl), .dq_in_oe(dq_ctrl_oe),
        .dq_out(dq_sdram), .dq_out_oe(dq_sdram_oe)
    );

    // Byte del bus -> palabra del modelo (reparto de memory_arbiter + sdram_wishbone)
    function automatic logic [7:0] peek(input logic [23:0] a);
        int unsigned k = (int'(a[17:16]) << 22) | (int'({1'b0, a[23:18], a[15:10]}) << 9) | int'(a[9:1]);
        logic [15:0] w = sdram.mem.exists(k) ? sdram.mem[k] : 16'h0000;
        return a[0] ? w[15:8] : w[7:0];
    endfunction

    task automatic download(input logic [5:0] index, input logic [7:0] data[], input int gap);
        @(posedge clk_bus);
        ioctl_index    <= {2'b00, index};
        ioctl_download <= 1;
        repeat (4) @(posedge clk_bus);
        for (int i = 0; i < data.size(); i++) begin
            ioctl_addr <= 27'(i);
            ioctl_dout <= data[i];
            ioctl_wr   <= 1;
            @(posedge clk_bus);
            ioctl_wr   <= 0;
            repeat (gap - 1) @(posedge clk_bus);
        end
        repeat (4) @(posedge clk_bus);
        ioctl_download <= 0;
        @(posedge clk_bus);
    endtask

    // ---------------- La CPU no debe arrancar antes de tiempo ----------------
    bit loading = 0, early_start = 0;
    always @(posedge clk_bus) if (loading && cpu_running) early_start = 1;

    // ---------------- Latencia maxima de los accesos de la CPU --------------
    int lat = 0, max_lat = 0, n_err = 0;
    always @(posedge clk_bus) begin
        if (dut.z80_cyc && dut.z80_stb) begin
            lat++;
            if (dut.z80_ack || dut.z80_err) begin
                if (lat > max_lat) max_lat = lat;
                if (dut.z80_err) begin n_err++; if (n_err <= 8) $display("   [%0t] error de bus %s %06h (Z80 %04h)", $time, dut.z80_we ? "W" : "R", dut.z80_adr, dut.z80_sys.z80_a); end
                lat = 0;
            end
        end else lat = 0;
    end

    // ---------------- Traza de E/S de la CPU (+trace_io) ---------------------
    bit trace_io = 0;
    initial trace_io = $test$plusargs("trace_io");
    int n_io = 0, max_io = 400, io_t0_us = 0;
    initial void'($value$plusargs("io_t0=%d", io_t0_us));
    initial void'($value$plusargs("nio=%d", max_io));
    always @(posedge clk_bus)
        if (trace_io && dut.z80_cyc && dut.z80_stb && (dut.z80_ack || dut.z80_err)
            && dut.z80_adr[23:16] == 8'hFF && n_io < max_io && $realtime >= io_t0_us * 1000.0 && !(dut.z80_adr[7:0] == 8'h45 || dut.z80_adr[7:0] == 8'h46)) begin
            n_io++;
            $display("   [%0.3f ms] E/S %s %06h = %02h%s", $realtime/1.0e6, dut.z80_we ? "OUT" : "IN ", dut.z80_adr,
                     dut.z80_we ? dut.z80_dat_out : dut.z80_dat_in, dut.z80_err ? "  (error de bus)" : "");
        end

    // Traza de instrucciones (+pc_t0 / +pc_t1 en us, +npc = maximo): cada M1
    // con su direccion logica y el modo (S supervisor, U usuario)
    int pc_t0 = -1, pc_t1 = -1, n_pc = 0, max_pc = 4000;
    logic m1_prev = 1'b1;
    initial begin void'($value$plusargs("pc_t0=%d", pc_t0)); void'($value$plusargs("pc_t1=%d", pc_t1));
                  void'($value$plusargs("npc=%d", max_pc)); end
    always @(posedge clk_bus) begin
        m1_prev <= dut.z80_sys.z80_m1_n | dut.z80_sys.z80_mreq_n;
        if (pc_t0 >= 0 && $realtime >= pc_t0 * 1000.0 && $realtime < pc_t1 * 1000.0 && n_pc < max_pc
            && m1_prev && !(dut.z80_sys.z80_m1_n | dut.z80_sys.z80_mreq_n)) begin
            n_pc++;
            $display("   [%0.4f ms] M1 %04h %s", $realtime/1.0e6, dut.z80_sys.z80_a,
                     dut.z80_sys.mmu_native_inst.supervisor_mode ? "S" : "U");
        end
    end
    // Estadistica de ciclos de 54 MHz (+stat_t0 / +stat_t1 en us)
    int st0 = -1, st1 = -1;
    longint c_tot = 0, c_wait = 0, c_acc = 0, c_cke = 0, c_mmu = 0;
    initial begin void'($value$plusargs("stat_t0=%d", st0)); void'($value$plusargs("stat_t1=%d", st1)); end
    always @(posedge clk_bus) if (st0 >= 0 && $realtime >= st0 * 1000.0 && $realtime < st1 * 1000.0) begin
        c_tot++;
        if (dut.z80_cyc && dut.z80_stb) c_wait++;
        if (dut.z80_cyc && dut.z80_stb && dut.z80_ack) c_acc++;
        if (dut.z80_sys.z80_cke) c_cke++;
        if (!dut.z80_sys.z80_wait_n) c_mmu++;
    end
    final if (st0 >= 0) $display("== Stat: %0d ciclos, bus ocupado %0d, accesos %0d, cke %0d, wait_n=0 %0d",
                                  c_tot, c_wait, c_acc, c_cke, c_mmu);

    // Audio de la Magic Sound 2: minimo, maximo y cambios de signo
    int a_min = 0, a_max = 0, a_flips = 0;
    logic a_neg = 0;
    always @(posedge clk_bus) begin
        if (dut.ms2_out_l < a_min) a_min = dut.ms2_out_l;
        if (dut.ms2_out_l > a_max) a_max = dut.ms2_out_l;
        if (dut.ms2_out_l != 0 && (dut.ms2_out_l < 0) != a_neg) begin a_neg = dut.ms2_out_l < 0; a_flips++; end
    end

    // Audio de la MS2 a un fichero (+pcm=FICHERO): estereo, 16 bits con signo,
    // little endian, una muestra por tick de 48 kHz de la MS2
    int pcm_fd = 0;
    initial begin
        string pf;
        if ($value$plusargs("pcm=%s", pf)) pcm_fd = $fopen(pf, "wb");
    end
    always @(posedge clk_bus)
        if (pcm_fd != 0 && dut.lx_sound2.tick) begin
            $fwrite(pcm_fd, "%c%c%c%c", dut.ms2_out_l[7:0], dut.ms2_out_l[15:8],
                                        dut.ms2_out_r[7:0], dut.ms2_out_r[15:8]);
        end
    final if (pcm_fd != 0) $fclose(pcm_fd);

    // Salida del mezclador: extremos de la suma de 18 bits y muestras saturadas
    int mix_min = 0, mix_max = 0, out_min = 0, out_max = 0, n_sat = 0;
    always @(posedge clk_bus) begin
        if (dut.sum_l < mix_min) mix_min = dut.sum_l;
        if (dut.sum_l > mix_max) mix_max = dut.sum_l;
        if ($signed(dut.audio_l) < out_min) out_min = $signed(dut.audio_l);
        if ($signed(dut.audio_l) > out_max) out_max = $signed(dut.audio_l);
        if (dut.sum_l > 32767 || dut.sum_l < -32768) n_sat++;
    end
    final $display("== Audio izq.: suma %0d..%0d, salida %0d..%0d, %0d ciclos saturados",
                   mix_min, mix_max, out_min, out_max, n_sat);

    // Muestras de la MS2 que llegan tarde: en un tick quedan lecturas del anterior
    int ms2_late = 0, ms2_ticks = 0;
    always @(posedge clk_bus) if (dut.lx_sound2.tick && dut.lx_sound2.g_ctrl[0]) begin
        ms2_ticks++;
        if (dut.lx_sound2.todo != 0) ms2_late++;
    end

    // Interrupciones atendidas en modo legacy (520EX/CPC)
    int legacy_ints = 0;
    always @(posedge clk_bus) if (dut.int_ack && !dut.cfg_native) legacy_ints++;
    int legacy_reqs = 0;
    logic cpc_int_q = 0;
    always @(posedge clk_bus) begin
        cpc_int_q <= dut.cpc_int;
        if (dut.cpc_int && !cpc_int_q && !dut.cfg_native) legacy_reqs++;
    end

    // Primeros accesos de la CPU al bus (+nbus=N)
    int n_bus = 0, max_bus = 0;
    int bus_t0_us = 0;
    initial void'($value$plusargs("nbus=%d", max_bus));
    initial void'($value$plusargs("bus_t0=%d", bus_t0_us));
    always @(posedge clk_bus)
        if ($realtime >= bus_t0_us * 1000.0 && dut.z80_cyc && dut.z80_stb && (dut.z80_ack || dut.z80_err) && n_bus < max_bus) begin
            n_bus++;
            $display("   bus %s %06h = %02h  (Z80 %04h)", dut.z80_we ? "W" : "R", dut.z80_adr,
                     dut.z80_we ? dut.z80_dat_out : dut.z80_dat_in, dut.z80_sys.z80_a);
        end

    // Lo que el Z80 recoge en los ciclos de lectura de E/S (+trace_io)
    logic iorq_d = 1;
    int n_cpu = 0;
    always @(posedge clk_bus) begin
        iorq_d <= dut.z80_sys.z80_iorq_n;
        if (trace_io && dut.z80_sys.z80_cke && !dut.z80_sys.z80_iorq_n && !dut.z80_sys.z80_rd_n && n_cpu < 400) begin
            n_cpu++;
            if (0)
            $display("   [%0t] IORQ rd A=%04h wait_n=%b di=%02h dat_in_reg=%02h st=%0d tstate=%b mmu_acc=%b",
                     $time, dut.z80_sys.z80_a, dut.z80_sys.z80_wait_n, dut.z80_sys.z80_di,
                     dut.z80_sys.wbm_dat_in_reg, dut.z80_sys.wbm_state, dut.z80_sys.z80_inst.tstate,
                     dut.z80_sys.native_mmu_access);
        end
    end

    int win = 0;
    always @(posedge clk_bus) begin
        if (trace_io && dut.z80_sys.z80_cke) begin
            if (!dut.z80_sys.z80_iorq_n && !dut.z80_sys.z80_rd_n && dut.z80_sys.z80_a[7:0] == 8'h01) win = 6;
            if (win > 0) begin
                win--;
                $display("   cen: mc=%b ts=%b iorq_n=%b rd_n=%b wait_n=%b di=%02h di_reg=%02h A=%02h",
                         dut.z80_sys.z80_inst.mcycle, dut.z80_sys.z80_inst.tstate, dut.z80_sys.z80_iorq_n,
                         dut.z80_sys.z80_rd_n, dut.z80_sys.z80_wait_n, dut.z80_sys.z80_di,
                         dut.z80_sys.z80_inst.di_reg, dut.z80_sys.z80_inst.i_tv80_core.ACC);
            end
        end
    end

    // Accesos de la CPU por segundo durante el volcado (bucle principal)
    longint n_acc = 0;
    realtime t_acc0;
    always @(posedge clk_bus) if (dump_req && !dumped && dut.z80_cyc && dut.z80_stb && dut.z80_ack) n_acc++;

    // ---------------- Volcado de un cuadro --------------------------------
    int frame_no = 0;
    bit dump_req = 0, dumping = 0, dumped = 0;
    int fd_img, px_x = 0, px_y = 0;
    logic vs_d = 1, hb_d = 1;
    always @(posedge clk_pixel) begin
        vs_d <= vs;
        hb_d <= hb;
        if (vs_d && !vs) begin
            frame_no++;
            if (dumping) begin dumping = 0; dumped = 1; $fclose(fd_img); end
            if (dump_req && !dumped && !dumping) begin
                fd_img = $fopen("pantalla.ppm", "wb");
                $fwrite(fd_img, "P6\n720 480\n255\n");
                dumping = 1;
            end
        end
        if (dumping && !hb && !vb)
            $fwrite(fd_img, "%c%c%c", {rgb[11:8], rgb[11:8]}, {rgb[7:4], rgb[7:4]}, {rgb[3:0], rgb[3:0]});
    end

    logic [7:0] fbuf [0:(1<<18)-1];
    int fails = 0;

    initial begin
        string romf;
        logic [7:0] rom[];
        int n, fd, ms;

        if (!$value$plusargs("rom=%s", romf)) romf = "LX.ROM";
        if (!$value$plusargs("ms=%d", ms)) ms = 30;
        fd = $fopen(romf, "rb");
        if (fd == 0) begin $display("No encuentro la ROM %s", romf); $finish; end
        n = $fread(fbuf, fd);
        $fclose(fd);
        rom = new[n];
        foreach (rom[i]) rom[i] = fbuf[i];

        wait (pll_locked);
        #210us;
        $display("== Cargando %s (%0d bytes) por el indice 0", romf, n);
        download(6'd0, rom, 18);
        wait (cpu_running);
        $display("   la CPU arranca a los %0.2f ms", $realtime / 1.0e6);
        begin   // +mod=FICHERO: por el indice 1 a la RAM 000000, como "Load MOD" del OSD
            string modf; logic [7:0] md[]; int mn, mfd;
            if ($value$plusargs("mod=%s", modf)) begin
                mfd = $fopen(modf, "rb");
                mn = $fread(fbuf, mfd);
                $fclose(mfd);
                md = new[mn];
                foreach (md[i]) md[i] = fbuf[i];
                download(6'd1, md, 18);
                $display("   MOD %s (%0d bytes) cargado en 000000 a los %0.2f ms", modf, mn, $realtime / 1.0e6);
            end
        end

        fork
            begin if ($test$plusargs("nohalt")) wait (0); wait (cpu_halted); $display("== HALT a los %0.2f ms", $realtime / 1.0e6); #2ms; end
            begin #(ms * 1ms); $display("== Sin HALT tras %0d ms", ms); end
        join_any
        disable fork;
        $display("== Variables de la ROM (3F10..): magic=%02h  temporizador=%0d  vblank=%0d  otras=%0d",
                 peek(24'hC03F10), {peek(24'hC03F13), peek(24'hC03F12)},
                 {peek(24'hC03F15), peek(24'hC03F14)}, {peek(24'hC03F17), peek(24'hC03F16)});
        $display("== Disco: %0d sectores leidos y %0d escritos en la SD", n_sect, n_wsect);
        // +dsk_out=FICHERO guarda la imagen tal como ha quedado
        begin
            string dof; int fo;
            if ($value$plusargs("dsk_out=%s", dof)) begin
                fo = $fopen(dof, "wb");
                for (int i = 0; i < 737280; i++) $fwrite(fo, "%c", dsk[i]);
                $fclose(fo);
                $display("   imagen del disco guardada en %s", dof);
            end
        end
        $display("== Interrupciones en modo legacy: %0d pedidas, %0d atendidas", legacy_reqs, legacy_ints);
        $display("== MS2: %0d ticks, %0d con lecturas atrasadas", ms2_ticks, ms2_late);
        $display("== MS2: salida izquierda de %0d a %0d, %0d cambios de signo", a_min, a_max, a_flips);
        begin
            int pa, pn;
            if ($value$plusargs("peek=%h", pa)) begin
                if (!$value$plusargs("peekn=%d", pn)) pn = 64;
                for (int r = 0; r < pn; r += 16) begin
                    string ln = $sformatf("   %06h:", pa + r);
                    for (int c = 0; c < 16; c++) ln = {ln, $sformatf(" %02h", peek(24'(pa + r + c)))};
                    $display("%s", ln);
                end
            end
        end
        dump_req = 1;
        wait (dumped);
        $display("   cuadro volcado en pantalla.ppm");
        begin
            string vr;
            int vb;
            if ($value$plusargs("vram=%h", vb)) for (int r = 0; r < 8; r++) begin
                vr = "";
                for (int c = 0; c < 4; c++) vr = {vr, $sformatf("%02h ", peek(24'(vb + r * 80 + c)))};
                $display("   VRAM %06h: %s", vb + r * 80, vr);
            end
        end
        $display("== Bus: latencia maxima %0d ciclos de 54 MHz, %0d errores de bus", max_lat, n_err);
        $display("== SDRAM: %0d errores de protocolo/tiempos", sdram.errors);
        $display("== SDRAM: %0d lecturas comprobadas, %0d mal", rd_n, rd_bad);
        $display("== VIDEO: %0d veces sin datos a tiempo, latencia maxima %0d ciclos de 108 MHz", v_under, v_lat_max);
        begin
            int sb = 0;
            foreach (shadow[k]) begin
                logic [15:0] m = sdram.mem.exists(k) ? sdram.mem[k] : 16'hxxxx;
                if (m !== shadow[k]) begin
                    sb++;
                    if (sb <= 20) $display("!! ESCRITURA PERDIDA adr=%06h esperado=%04h memoria=%04h", k, shadow[k], m);
                end
            end
            $display("== SDRAM: %0d escrituras, %0d palabras distintas de lo esperado", wr_n, sb);
            if (vlog_fd != 0) begin
                int fd = $fopen("vram.bin", "wb");
                for (int i = 0; i < 16384; i++) $fwrite(fd, "%c", peek(24'hC40000 + 24'(i)));
                $fclose(fd); $fclose(vlog_fd);
            end
        end
        $finish;
    end

    initial begin
        #60000ms;                   // tope de seguridad; +ms= decide el final
        $display("TIMEOUT de simulacion");
        $finish;
    end

endmodule
