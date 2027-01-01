// ============================================================================
// FICHERO GENERADO por tools/gen_rtl.py - no editar a mano.
// Origen: aleste-lx/src/components/memory/mmu/mmu_native.sv @ ?
// Cambios: direccion MMIO FF0000+pagina*128+puerto; senales declaradas antes de usarse (Quartus 10161).
// Editado a mano despues: bloqueo temprano del armado (71f6db0) y mapper v3.
//
// Mapper v3 (propuesta de hww, 9-12-2026): un juego de registros por modo,
// sin enrutado por slot. Direccion fisica = {slot_X[pag], bank_X[pag], offset},
// con X = supervisor o usuario segun el modo:
//   EBh       SLOT_SUPER          FBh       SLOT_USER
//   ECh-EFh   SUPER_MAPPER_0..3   FCh-FFh   USER_MAPPER_0..3
//   E8h-E9h   GATE (16 bits)      E0h-E7h, EAh: libres
// Reset: los dos slots a FFh y los bancos a 00-03 (C00000h).
// Con el bloqueo de puertos, el usuario puede leer todos los registros de
// la MMU (E0h-FFh, sin efectos al leer), pero no escribirlos.
//
// MMU v4a (acordado con hww, 23-12-2026): mismos bloques simetricos, con
//   E2h-E3h   GATE (antes E8h-E9h)
//   E7h       MMU_VERSION, solo lectura: 04h
//   EAh       pagina MMIO del supervisor    FAh  pagina MMIO del usuario
//             (7 bits; la direccion MMIO usa la del modo en curso)
//   F1h       EXIT_STATUS: escribir arma la salida (y bloquea interrupciones,
//             como antes OUT (F0h) con el bit 0 a 0); leer da
//             b0 supervisor, b1 salida armada, b2 prev_super
//   F0h       el bit 0 (supervisor) es de solo lectura; el 3 sigue siendo el
//             bloqueo de interrupciones; native = 0 sigue saliendo del
//             supervisor en el M1 siguiente (el paso al 520EX)
//   E8h-E9h, F8h-F9h: leen 00h y no hacen nada (contadores de v4b)
//   E0h-E1h, E4h-E6h: libres (leen FFh)
// prev_super se guarda en cada entrada: 0 si viene del usuario (syscall,
// interrupcion o NMI con traps), 1 si la interrupcion (INTA) o el M1 en 0066h
// (NMI) llegan ya en supervisor.
//
// MMU v4b (hww, 26-12-2026):
//   E0h-E1h   RST_SRC, solo lectura: la direccion de vuelta (la del RST + 1)
//             de la ultima trampa de RST 20h (RST_USER_HOOK)
//   E8h/E9h   INT_OFF/INT_ON del supervisor: escribir E8h suma 1 al contador,
//             E9h resta 1; leer E8h da el contador (E9h lee 00h)
//   F8h/F9h   lo mismo para el usuario (el usuario solo con los puertos
//             desbloqueados)
//   Las interrupciones llegan a la CPU solo con los dos contadores a 0 (bit 3
//   de F0h, ahora de solo lectura). Pasar de 255 o bajar de 0 pone depth_error
//   (bit 3 de F1h) y pide una NMI (nmi_req_o, junto a las demas fuentes).
//   El supervisor lo borra escribiendo F1h con el bit 3 a 1 (eso no arma la
//   salida; con el bit 3 a 0, OUT (F1h),A arma la salida como en la v4a).
//   Cada entrada desde el usuario (syscall, RST 20h, interrupcion, NMI) suma 1
//   al contador del supervisor; la salida (RET, o RETN = ED 45h) resta 1. El
//   nucleo, una vez cambiada la pila, hace OUT (E9h),A, y antes de volver
//   OUT (E8h),A y OUT (F1h),A. La trampa de RST 20h es un M1 en 0020h en modo
//   usuario con las trampas activas (un CALL 0020h tambien entra).
//
// MMU v4c (hww, 28-12-2026):
//   F0h bit 5 = rst20_trap_en (1 tras el reset: F0h = 33h). A 0, RST 20h desde
//             el usuario no entra al supervisor: sigue en el 0020h de su propio
//             mapa (CPC, MSX...), sin tocar RST_SRC ni los contadores. Las
//             interrupciones y la NMI (0066h) siguen entrando.
//
// 1-1-2027 (hww): puertos E4h (salida de depuracion, a dbg_uart.sv) y E5h
// (controlador de NMI, abajo). Con la NMI, el cambio de mapa, el +1 al contador
// y prev_super se hacen una vez, cuando la CPU la acepta.
// Interrupcion en modo usuario (traps on): tras el INTA, el M1 que lee el
// vector (0038h) ya va con el mapa del supervisor; la pila del PC, con el del
// usuario. OUT (F2h),A solo entra al supervisor si el M1 del OUT esta en GATE
// (GATE = 0000h: en cualquier direccion, como antes).
// ============================================================================
// =============================================================================
// MMU Native Module for Aleste LX System - SIMPLIFIED VERSION
// =============================================================================
// Memory Management Unit with direct CPU register access (no Wishbone Slave)
// =============================================================================

`default_nettype none

// Disable some Verilator lint warnings that are benign for this testbench
// verilator lint_off WIDTHEXPAND
// verilator lint_off WIDTHTRUNC
// verilator lint_off CASEINCOMPLETE
// verilator lint_off UNDRIVEN

module mmu_native (
    // -------------------------------------------------------------------------
    // Clock and Reset
    // -------------------------------------------------------------------------
    input  logic        clk,
    input  logic        clke,
    input  logic        reset,
    
    // -------------------------------------------------------------------------
    // Operation Modes and Legacy MMU Interface
    // -------------------------------------------------------------------------
    output logic        native_mode_o,
    output logic        int_hold_o,               // v4b: interrupciones tapadas (algun contador distinto de 0)
    output logic        nmi_req_o,                // NMI a la CPU (pulso): depth_error o la de fuera (E5h)
    input  logic        ext_nmi_i,                // NMI de fuera (MagicSound); cuenta el flanco, solo en modo nativo
    input  logic        nmi_ack_i,                // la CPU esta aceptando una NMI (M1 vacio y PC a la pila)

    // -------------------------------------------------------------------------
    // Z80 Bus Interface
    // -------------------------------------------------------------------------
    input  logic [15:0] cpu_a,                    // Z80 address bus
    input  logic        cpu_mreq_n,               // Memory request
    input  logic        cpu_iorq_n,               // I/O request  
    input  logic        cpu_rd_n,                 // Read strobe
    input  logic        cpu_wr_n,                 // Write strobe
    input  logic        cpu_m1_n,                 // Machine cycle 1
    input  logic [7:0]  cpu_din,                  // Z80 data in
    output logic [7:0]  cpu_dout,                 // Z80 data out
    // Settings and info
    output logic [3:0]  cpu_clock_conf,           // Control speed of Z80
    output logic        cpu_mmu_access_o,         // Access to mmu
    // Temporizador del sistema (lx_sys): ciclo de E/S a F4h-F7h
    output logic        tmr_cs_o,
    output logic        tmr_we_o,
    input  logic [7:0]  tmr_dat_i,
    // Salida de depuracion (E4h, DBG_PORT_DATA; hww, 1-1-2027)
    output logic        dbg_tx_stb_o,             // un ciclo por caracter escrito
    output logic [7:0]  dbg_tx_dat_o,
    input  logic        dbg_tx_ready_i,           // TX_READY: hay sitio en la FIFO
    
    // -------------------------------------------------------------------------
    // MASTER Wishbone Interface (Memory/Device Access ONLY)
    // -------------------------------------------------------------------------
    output logic        m_wb_cyc_o,               // Cycle valid
    output logic        m_wb_stb_o,               // Strobe
    output logic        m_wb_we_o,                // Write enable
    output logic [23:0] m_wb_adr_o,               // 24-bit physical address
    output logic [7:0]  m_wb_dat_o,               // Data out
    input  logic [7:0]  m_wb_dat_i,               // Data in
    input  logic        m_wb_ack_i,               // Transfer acknowledge
    // Debug / Status outputs
    input  logic        debug_supervisor_mode_i,  // Test mode override (prefixed)
    output logic        debug_syscall_trigger_o,
    output logic        debug_supervisor_mode_o,
    output logic        debug_mmio_userlock_o,
    output logic [7:0]  debug_mapper_bank_o,
    output logic [1:0]  debug_current_slot_o,     // There is current slot
    output logic [3:0]  debug_mapper_index_o,       // There is the index for mapper address
    // Debug Registers
    output logic [7:0]  debug_reg_syscall_function_o,
    output logic [7:0]  debug_reg_control_o,
    output logic [7:0]  debug_reg_mmio_page_o,
    output logic [7:0]  debug_reg_super_slot_o,
    output logic [7:0]  debug_reg_user_slot_o
    
    );

    // The control registers F0-F7
    localparam CONTROL_REG_ADDR = 8'hF0; 
    localparam EXIT_STATUS_ADDR = 8'hF1;  // v4a: arm the exit / status
    localparam SYSCALL_ADDR     = 8'hF2; // F2XX in the legacy mode  
    localparam CLOCK_CTRL_ADDR  = 8'hF3; 
    // Mapper v3/v4a: two mirror-symmetric sets, A4 picks the set
    localparam GATE_LO_ADDR     = 8'hE2;  // v4a (v3: E8h-E9h)
    localparam GATE_HI_ADDR     = 8'hE3;
    localparam VERSION_ADDR     = 8'hE7;  // v4a: read-only, MMU_VERSION
    localparam MMIO_SUPER_ADDR  = 8'hEA;  // v4a: one MMIO page per mode
    localparam MMIO_USER_ADDR   = 8'hFA;
    localparam SLOT_SUPER_ADDR  = 8'hEB;
    localparam SLOT_USER_ADDR   = 8'hFB;
    localparam MMU_VERSION      = 8'h04;
    // v4b
    localparam RST_SRC_LO_ADDR  = 8'hE0;
    localparam RST_SRC_HI_ADDR  = 8'hE1;
    localparam INT_OFF_SUP_ADDR = 8'hE8;
    localparam INT_ON_SUP_ADDR  = 8'hE9;
    localparam INT_OFF_USR_ADDR = 8'hF8;
    localparam INT_ON_USR_ADDR  = 8'hF9;
    localparam RST_USER_HOOK    = 16'h0020;
    localparam NMI_CTRL_ADDR    = 8'hE5;  // NMI: IN causa (1 de fuera, 2 depth_error), OUT la borra y quita la mascara
    localparam DBG_DATA_ADDR    = 8'hE4;  // salida de depuracion: OUT caracter, IN bit 0 = TX_READY


    logic [4:0] cpu_address_reg;
    logic [7:0] cpu_write_data_reg;
    logic       cpu_write_pending;
    logic       cpu_write_stb;

    // =========================================================================
    // Internal Registers
    // =========================================================================
    logic [7:0] reg_clock;                        // Clock divider 
    logic [7:0] reg_control;                      // D7: [5]=rst20_trap_en (v4c), [4]=mmio_userlock, [1]=supervisor, [0]=native
    logic [6:0] reg_mmio_super;                   // EAh
    logic [6:0] reg_mmio_user;                    // FAh
    logic       prev_super;                       // F1h bit 2
    logic [7:0] reg_super_slot;                   // D9
    logic [7:0] reg_user_slot;                    // DB
    logic [7:0] super_bank[0:3];                  // ECh-EFh
    logic [7:0] user_bank[0:3];                   // FCh-FFh

    // =========================================================================
    // Current State
    // =========================================================================
    logic [1:0]  current_slot;                    // Текущий слот (0-3)
    logic [7:0]  mapper_bank;                     // Текущий банк
    logic [3:0]  mapper_index;                    // Индекс в reg_bank
    logic [1:0]  cpu_page;                        // 00=0-3FFF, 01=4000-7FFF, 10=8000-BFFF, 11=C000-FFFF
    
    logic [7:0]  reg_syscall_function;
    logic        supervisor_mode_reg;             // Текущий режим привилегий

    // =========================================================================
    // 4. ДОСТУП К РЕГИСТРАМ MMU (исправленная защита)
    // =========================================================================

    // =========================================================================
    // Основные сигналы
    // =========================================================================
    
    wire reg_ctrl_super_in     = cpu_write_data_reg[0];  // Бит отвечающий за режим супервизора
    wire reg_ctrl_native_mode  = reg_control[1];  // запретить использование легаси регистров
    wire reg_ctrl_trap_enabled = reg_control[2];  // разрешить ловушку для supervisor
    wire reg_ctrl_user_lock    = reg_control[4];  // разрешить доступ к портам в режиме пользователя
    wire reg_ctrl_rst20_trap   = reg_control[5];  // v4c: RST 20h desde el usuario entra al supervisor
    // Combinational supervisor view (includes test override)
    wire m1_detected   = ~cpu_m1_n & ~cpu_mreq_n;
    // Trap. Interrupt: INTA in user mode arms it, and the next M1 (the vector
    // fetch at 0038h in IM1) is already read with the supervisor's map. NMI:
    // the M1 at 0066h, also with the supervisor's map. A jump to 0038h by
    // the user program is not an interrupt any more and stays in user mode.
    wire inta = ~cpu_m1_n & ~cpu_iorq_n;
    logic int_ack_pending;
    wire vec_fetch = int_ack_pending & m1_detected;
    wire nmi_fetch = ~supervisor_mode_reg & reg_ctrl_trap_enabled & m1_detected & (cpu_a == 16'h0066);
    // v4b: RST 20h (RST_USER_HOOK) desde el usuario
    // (v4c: solo con el bit 5 de F0h a 1)
    wire rst_fetch = ~supervisor_mode_reg & reg_ctrl_trap_enabled & reg_ctrl_rst20_trap & m1_detected & (cpu_a == RST_USER_HOOK);
    wire trap_condition = vec_fetch | nmi_fetch | rst_fetch;
    // The map in use: the vector fetch of an interrupt taken in user mode
    // (and the M1 at 0066h) already goes to the supervisor's set
    wire supervisor_mode = supervisor_mode_reg || debug_supervisor_mode_i || trap_condition;

    // Z80 сигналы
    wire is_io_access  = ~cpu_iorq_n & (~cpu_rd_n | ~cpu_wr_n);  // E/S (no INTA) - tools/gen_rtl.py
    wire is_mem_access = ~cpu_mreq_n;
    wire is_write      = ~cpu_wr_n;
    wire is_read       = ~cpu_rd_n;

    wire addr_is_mmio_space = !cpu_a[7];
    wire addr_is_mmu_space  =  cpu_a[7] && (cpu_a[7] && cpu_a[6] && cpu_a[5]);

    // Разрешение доступа к портам: разрешено если supervisor ИЛИ unlock установлен
    // По архитектуре: user+lock блокирует, supervisor или unlock разрешает
    wire port_access_grant = supervisor_mode || !reg_ctrl_user_lock;  // supervisor OR user-unlock
    
    // Temporizador (F4h-F7h, en lx_sys): se lee tambien en modo usuario con el
    // bloqueo de puertos (sin efectos, salvo la copia de ese modo)
    wire is_tmr_read = is_io_access && is_read &&
                       reg_ctrl_native_mode &&
                       (cpu_a[7:2] == 6'b111101);

    // With the ports locked the user can still read every MMU register
    // (E0h-FFh: no read has side effects; hww, 9-12-2026). Writes stay blocked.
    wire is_umap_read = is_io_access && is_read && reg_ctrl_native_mode && addr_is_mmu_space;

    // Is this an MMU register port (D0-DF)
    wire is_mmu_access = (is_io_access && 
                          addr_is_mmu_space &&
                          reg_ctrl_native_mode &&       // Только в Native режиме
                          port_access_grant) ||
                         is_tmr_read || is_umap_read;

    // =========================================================================
    // 5. MMIO ACCESS (порты 00-BF) с защитой
    // =========================================================================
    wire is_mmio_access = is_io_access && 
                          addr_is_mmio_space &&
                          reg_ctrl_native_mode &&     // Только в Native режиме
                          port_access_grant;
                          
    // For memory acces the page selected by A[15:14]
    // but for IO acces the page selected by A[1:0]
    assign cpu_page = cpu_a[15:14];

    // v4a: the MMIO page of the mode in use (EAh supervisor, FAh user)
    wire [6:0] mmio_page = supervisor_mode ? reg_mmio_super : reg_mmio_user;

    // =========================================================================
    // 1. ВЫБОР ТЕКУЩЕГО СЛОТА (исправлено)
    // =========================================================================
    // Current slot is bales of A[15:14] bits for memory access
    // amd based of A[1:0] for IO access
    always_comb begin
        if (supervisor_mode) begin
            // Supervisor всегда использует свой слот
            case(cpu_page)
                2'b00: current_slot = reg_super_slot[1:0];
                2'b01: current_slot = reg_super_slot[3:2];
                2'b10: current_slot = reg_super_slot[5:4];
                2'b11: current_slot = reg_super_slot[7:6];
            endcase
        end else begin
            // User использует свой слот
            case(cpu_page)
                2'b00: current_slot = reg_user_slot[1:0];
                2'b01: current_slot = reg_user_slot[3:2];
                2'b10: current_slot = reg_user_slot[5:4];
                2'b11: current_slot = reg_user_slot[7:6];
            endcase
        end
    end

    // =========================================================================
    // 2. ВЫБОР БАНКА (с регистром для разрыва комбинаторной петли!)
    // =========================================================================
    // cpu page is
    // for memory acces the page selected by A[15:14]
    // but for IO acces the page selected by A[1:0]
    assign mapper_index = {1'b0, supervisor_mode, cpu_page};   // debug only

    assign mapper_bank = supervisor_mode ? super_bank[cpu_page] : user_bank[cpu_page];
    
    // =========================================================================
    // 3. СУПЕРВИЗОР MODE и TRAP (исправлено)
    // =========================================================================
    // SysCall
    wire is_syscall_trigger_cs = (SYSCALL_ADDR == (reg_ctrl_native_mode ?  cpu_a[7:0] : cpu_a[15:8]));
    // uses is_io_access instead is_mmu_access потому что полный дешифратор в is_syscall_trigger_cs
    wire is_syscall_access  = is_io_access && is_syscall_trigger_cs;  
    wire is_syscall_trigger = is_syscall_access && is_write;  
    // GATE: the syscall only counts from the OUT at GATE (0000h: anywhere)
    logic [15:0] reg_gate;
    logic [15:0] last_m1_addr;
    wire gate_ok = (reg_gate == 16'h0000) || (last_m1_addr == reg_gate);
    
    logic supervisor_exit_pending;
    // v4b: contadores de bloqueo de interrupciones (sustituyen a int_hold)
    logic [7:0]  sup_depth, usr_depth;
    logic        depth_error;                     // F1h bit 3, fijo hasta que el supervisor lo borra
    logic [15:0] rst_src;                         // E0h-E1h
    logic        ed_prev;                         // el ultimo M1 leyo un prefijo ED (para RETN = ED 45h)
    logic        cb_prev;                         // ... un prefijo CB (CB C9 es SET 1,C, no un RET)
    logic        ix_prev;                         // ... un DD/FD (DD CB d op: ese CB no va seguido de M1)
    logic [5:0]  nmi_cnt;                         // pulso de NMI (64 clke)
    wire         int_masked = (sup_depth != 8'd0) || (usr_depth != 8'd0);   // F0h bit 3

    // Eventos de este ciclo
    wire entry_ev = clke && ~supervisor_mode_reg && (trap_condition || (is_syscall_trigger && gate_ok));
    logic [7:0] op_last;                          // codigo de operacion de este M1
    logic       m1_prev;                          // M1 en el ciclo anterior (sin clke)
    // (el M1 vacio de una NMI no cuenta: la CPU no ejecuta ese codigo)
    wire op_ack   = m1_detected && m_wb_ack_i && !nmi_ack_i;    // lectura de un codigo de operacion
    wire exit_ev  = supervisor_mode_reg && supervisor_exit_pending && op_ack &&
                    ((m_wb_dat_i == 8'hC9 && !ed_prev && !cb_prev) || (ed_prev && m_wb_dat_i == 8'h45));
    wire legacy_ev = clke && supervisor_exit_pending && m1_detected && !reg_ctrl_native_mode;
    wire wr_e8 = cpu_write_stb && cpu_address_reg == INT_OFF_SUP_ADDR[4:0];
    wire wr_e9 = cpu_write_stb && cpu_address_reg == INT_ON_SUP_ADDR[4:0];
    wire wr_f8 = cpu_write_stb && cpu_address_reg == INT_OFF_USR_ADDR[4:0];
    wire wr_f9 = cpu_write_stb && cpu_address_reg == INT_ON_USR_ADDR[4:0];
    wire wr_f1 = cpu_write_stb && cpu_address_reg == EXIT_STATUS_ADDR[4:0];

    // Controlador de NMI (puerto E5h; hww, 1-1-2027). En Aleste LX la NMI es
    // siempre fatal. La CPU la acepta (nmi_ack_i) antes de guardar el PC, y en
    // ese momento la MMU pasa al supervisor con la pagina 0 en C00000h (slot 3,
    // banco 0): el PC va ya a la pila con el mapa del supervisor. La causa
    // queda guardada y tapa las demas NMI hasta un OUT (E5h),A.
    logic [1:0]  nmi_cause;                       // 0 nada, 1 de fuera, 2 depth_error
    logic        nmi_pend_mmu, nmi_pend_ext;
    logic        nmi_armed;                       // pedida a la CPU y aun sin aceptar
    logic        nmi_ack_q, ext_nmi_q;
    wire nmi_take  = nmi_ack_i && !nmi_ack_q && reg_ctrl_native_mode;
    wire nmi_entry = nmi_take && !supervisor_mode_reg;
    wire wr_e5 = cpu_write_stb && cpu_address_reg == NMI_CTRL_ADDR[4:0];

    // La salida resta 1 un ciclo despues (exit_dec): asi el codigo de operacion
    // que llega del bus no pasa por la suma (tiempos); el siguiente M1 o la
    // siguiente escritura de un puerto quedan muy lejos.
    logic exit_dec;

    // Siguiente valor de un contador: +inc -dec, sin pasar de 0..255 (y error)
    wire signed [9:0] sup_next = $signed({2'b00, sup_depth}) + $signed({9'd0, entry_ev | nmi_entry}) + $signed({9'd0, wr_e8})
                                 - $signed({9'd0, exit_dec}) - $signed({9'd0, wr_e9});
    wire signed [9:0] usr_next = $signed({2'b00, usr_depth}) + $signed({9'd0, wr_f8}) - $signed({9'd0, wr_f9});
    wire sup_err = sup_next < 0 || sup_next > 255;
    wire usr_err = usr_next < 0 || usr_next > 255;

    always_ff @(posedge clk or posedge reset) begin
        if (reset) begin
            supervisor_mode_reg <= 1'b1;
            supervisor_exit_pending <= 1'b0;
            int_ack_pending <= 1'b0;
            last_m1_addr <= 16'h0000;
            prev_super <= 1'b0;
            sup_depth <= 8'd0;
            usr_depth <= 8'd0;
            depth_error <= 1'b0;
            rst_src <= 16'h0000;
            ed_prev <= 1'b0;
            cb_prev <= 1'b0;
            ix_prev <= 1'b0;
            op_last <= 8'h00;
            m1_prev <= 1'b0;
            exit_dec <= 1'b0;
            nmi_cnt <= 6'd0;
            nmi_cause <= 2'd0;
            nmi_pend_mmu <= 1'b0;
            nmi_pend_ext <= 1'b0;
            nmi_armed <= 1'b0;
            nmi_ack_q <= 1'b0;
            ext_nmi_q <= 1'b0;
        end else begin
            
            if (clke) begin
                if (m1_detected) last_m1_addr <= cpu_a;
                if (~supervisor_mode_reg && reg_ctrl_trap_enabled && inta)
                    int_ack_pending <= 1'b1;
                // v4a: an interrupt taken already in supervisor mode (the NMI
                // sets prev_super once, when the CPU accepts it: nmi_take)
                if (supervisor_mode_reg && inta)
                    prev_super <= 1'b1;
                if (nmi_cnt != 6'd0) nmi_cnt <= nmi_cnt - 6'd1;
            end

            // Вход в супервизор только с прерывания или системного вызова
            // (v4b: tambien RST 20h); el contador del supervisor sube en sup_next
            if (entry_ev) begin
                supervisor_mode_reg     <= 1'b1;
                supervisor_exit_pending <= 1'b0;
                int_ack_pending         <= 1'b0;
                prev_super              <= 1'b0;            // v4a: entered from the user
                if (rst_fetch) rst_src  <= last_m1_addr + 16'd1;   // v4b: la vuelta del RST 20h
            end

            // Prefijos del ultimo M1: ED seguido de 45 = RETN; tras CB o ED, un
            // C9 no es un RET. Tras DD/FD, el CB va seguido de d y op sin M1.
            // Se actualizan al terminar el M1 (el ack puede durar varios ciclos).
            m1_prev <= m1_detected;
            if (op_ack) op_last <= m_wb_dat_i;
            if (m1_prev && !m1_detected) begin
                ed_prev <= (op_last == 8'hED);
                cb_prev <= (op_last == 8'hCB) && !ix_prev;
                ix_prev <= (op_last == 8'hDD) || (op_last == 8'hFD);
            end

            // Salida del supervisor en el RET (propuesta de hww), y desde la v4b
            // tambien en el RETN (ED 45h, para volver de la NMI al usuario): el
            // codigo de operacion ya se ha leido con el mapa del supervisor, y
            // las lecturas de la pila ya se hacen con el del usuario. Resta 1 al
            // contador del supervisor (el OUT (E8h),A que el nucleo hace antes
            // de armar la salida tapa las interrupciones hasta aqui).
            if (exit_ev) begin
                supervisor_mode_reg     <= 1'b0;
                supervisor_exit_pending <= 1'b0;
            end
            exit_dec <= exit_ev;

            // Al pasar a legacy (bit 1 de F0h a 0, el 520EX): sale en el M1
            // siguiente y los contadores vuelven a 0 (el 520EX no los conoce)
            if (legacy_ev) begin
                supervisor_mode_reg     <= 1'b0;
                supervisor_exit_pending <= 1'b0;
            end

            // OUT (F1h),A: con el bit 3 a 1 (en supervisor) borra depth_error;
            // si no, arma la salida. OUT (F0h),A con native = 0: al legacy.
            if (cpu_write_stb) begin
                if (cpu_address_reg == EXIT_STATUS_ADDR[4:0]) begin
                    if (!cpu_write_data_reg[3]) supervisor_exit_pending <= 1'b1;
                end
                else if (cpu_address_reg == CONTROL_REG_ADDR[4:0] && !cpu_write_data_reg[1])
                    supervisor_exit_pending <= 1'b1;         // al legacy: sale en el M1 siguiente
            end

            // Contadores
            if (legacy_ev) begin
                sup_depth <= 8'd0;
                usr_depth <= 8'd0;
            end else begin
                sup_depth <= sup_err ? (sup_next < 0 ? 8'd0 : 8'd255) : sup_next[7:0];
                usr_depth <= usr_err ? (usr_next < 0 ? 8'd0 : 8'd255) : usr_next[7:0];
            end
            if ((sup_err || usr_err) && !legacy_ev) begin
                depth_error <= 1'b1;
                nmi_pend_mmu <= 1'b1;                     // pide una NMI
            end
            else if (wr_f1 && cpu_write_data_reg[3] && supervisor_mode_reg)
                depth_error <= 1'b0;

            // NMI: una cada vez; con la causa sin borrar, las demas esperan
            nmi_ack_q <= nmi_ack_i;
            ext_nmi_q <= ext_nmi_i;
            if (ext_nmi_i && !ext_nmi_q) nmi_pend_ext <= 1'b1;
            if ((nmi_pend_mmu || nmi_pend_ext) && nmi_cause == 2'd0 && !nmi_armed) begin
                nmi_armed <= 1'b1;
                nmi_cnt   <= 6'd63;
            end
            if (wr_e5) nmi_cause <= 2'd0;
            if (nmi_take) begin
                prev_super              <= supervisor_mode_reg;
                supervisor_mode_reg     <= 1'b1;
                supervisor_exit_pending <= 1'b0;
                int_ack_pending         <= 1'b0;
                {ed_prev, cb_prev, ix_prev} <= 3'b000;
                op_last                 <= 8'h00;
                nmi_cause               <= nmi_pend_mmu ? 2'd2 : 2'd1;
                nmi_pend_mmu            <= 1'b0;
                nmi_pend_ext            <= 1'b0;
                nmi_armed               <= 1'b0;
            end
            if (!reg_ctrl_native_mode) begin              // modo CPC: la NMI de fuera va directa
                nmi_cause    <= 2'd0;
                nmi_pend_mmu <= 1'b0;
                nmi_pend_ext <= 1'b0;
                nmi_armed    <= 1'b0;
            end
        end
    end


    // =========================================================================
    // 6. ОБРАБОТКА РЕГИСТРОВ
    // =========================================================================



    // Generate the write stobe after cycler of writing is finished
    always_ff @(posedge clk) begin
        if (reset) begin
            cpu_write_data_reg <= 8'h00;
            cpu_write_pending   <= 1'b0;
            cpu_write_stb       <= 1'b0;
            cpu_address_reg     <= 5'b0_0000;
        end else begin
            // Автосброс строба записи (всегда длится 1 такт clk)
            cpu_write_stb       <= 1'b0;
            if ((is_syscall_access || is_mmu_access) && is_write) begin
                // Защелкиваем данные только в момент процессорного такта (clke)
                if (clke) begin
                    cpu_write_data_reg  <= cpu_din;
                    cpu_write_pending   <= 1'b1;
                    cpu_address_reg     <= cpu_a[5:0];
                end
            end else begin
                // Как только is_write упал (конец цикла записи Z80)
                // формируем строб для системной логики
                if (cpu_write_pending) begin
                    cpu_write_pending   <= 1'b0;
                    cpu_write_stb       <= 1'b1;
                end
            end
        end
    end

    always_ff @(posedge clk) begin
        if (reset) begin
            // По спецификации: после сброса supervisor=1, native=1, mmio_userlock=1
            reg_clock      <= 8'b0000_0010;  // Divide clock by 4
            reg_control    <= 8'b0011_0011;  // [5]=1(v4c: trampa de RST 20h), [4]=1(unlock), [1]=1(supervisor), [0]=1(native)
            reg_mmio_super <= 7'h00;
            reg_mmio_user  <= 7'h00;
            reg_super_slot <= 8'hFF;         // the two sets: slot 3, banks 00-03 (C00000h)
            reg_user_slot  <= 8'hFF;
            for (int i = 0; i < 4; i++) begin
                super_bank[i] <= i[7:0];
                user_bank[i]  <= i[7:0];
            end
            reg_gate       <= 16'h0000;

            reg_syscall_function    <= 8'h00;
        end else begin
            // Запись в регистры
            if (cpu_write_stb) begin
                casez (cpu_address_reg)
                    CONTROL_REG_ADDR[4:0]:  reg_control             <= cpu_write_data_reg;  // Может изменить supervisor_mode
                    MMIO_SUPER_ADDR[4:0]:   reg_mmio_super          <= cpu_write_data_reg[6:0];
                    MMIO_USER_ADDR[4:0]:    reg_mmio_user           <= cpu_write_data_reg[6:0];
                    SYSCALL_ADDR[4:0]:      reg_syscall_function    <= cpu_write_data_reg;
                    CLOCK_CTRL_ADDR[4:0]:   reg_clock               <= cpu_write_data_reg;
                    SLOT_SUPER_ADDR[4:0]:   reg_super_slot          <= cpu_write_data_reg;
                    SLOT_USER_ADDR[4:0]:    reg_user_slot           <= cpu_write_data_reg;
                    GATE_LO_ADDR[4:0]:      reg_gate[7:0]           <= cpu_write_data_reg;
                    GATE_HI_ADDR[4:0]:      reg_gate[15:8]          <= cpu_write_data_reg;
                    5'b011??:               super_bank[cpu_address_reg[1:0]] <= cpu_write_data_reg;  // ECh-EFh
                    5'b111??:               user_bank[cpu_address_reg[1:0]]  <= cpu_write_data_reg;  // FCh-FFh
                endcase
            end
            // NMI aceptada: la pagina 0 del supervisor, a C00000h
            if (nmi_take) begin
                reg_super_slot[1:0] <= 2'b11;
                super_bank[0]       <= 8'h00;
            end
        end 
    end

    // =========================================================================
    // Temporizador del sistema (F4h-F6h, rev 6 de hww): esta en lx_sys, fuera
    // de la MMU. La MMU le pasa el ciclo de E/S (tmr_cs_o) y lee su dato
    // (tmr_dat_i). Las lecturas valen tambien en modo usuario con el bloqueo
    // de puertos; las escrituras solo las acepta lx_sys en supervisor.
    // =========================================================================
    assign tmr_cs_o = is_io_access && reg_ctrl_native_mode && (cpu_a[7:2] == 6'b111101);
    assign tmr_we_o = is_write;

    logic [7:0] cpu_read_data_reg_mux;

    always_comb begin
        casez (cpu_a[4:0])
            // Управляющие регистры
            CLOCK_CTRL_ADDR[4:0]:    cpu_read_data_reg_mux = reg_clock;
            EXIT_STATUS_ADDR[4:0]:   cpu_read_data_reg_mux = {4'b0000, depth_error, prev_super, supervisor_exit_pending, supervisor_mode_reg};
            SYSCALL_ADDR[4:0]:       cpu_read_data_reg_mux = reg_syscall_function;
            CONTROL_REG_ADDR[4:0]:   cpu_read_data_reg_mux = {reg_control[7:4], int_masked, reg_control[2:1], supervisor_mode_reg};
            5'b101??:                cpu_read_data_reg_mux = tmr_dat_i;  // F4h-F7h: temporizador (lx_sys)

            // Mapper v3
            SLOT_SUPER_ADDR[4:0]:    cpu_read_data_reg_mux = reg_super_slot;
            SLOT_USER_ADDR[4:0]:     cpu_read_data_reg_mux = reg_user_slot;
            GATE_LO_ADDR[4:0]:       cpu_read_data_reg_mux = reg_gate[7:0];
            GATE_HI_ADDR[4:0]:       cpu_read_data_reg_mux = reg_gate[15:8];
            VERSION_ADDR[4:0]:       cpu_read_data_reg_mux = MMU_VERSION;
            MMIO_SUPER_ADDR[4:0]:    cpu_read_data_reg_mux = {1'b0, reg_mmio_super};
            MMIO_USER_ADDR[4:0]:     cpu_read_data_reg_mux = {1'b0, reg_mmio_user};
            RST_SRC_LO_ADDR[4:0]:    cpu_read_data_reg_mux = rst_src[7:0];
            NMI_CTRL_ADDR[4:0]:      cpu_read_data_reg_mux = {6'b00_0000, nmi_cause};
            DBG_DATA_ADDR[4:0]:      cpu_read_data_reg_mux = {7'b000_0000, dbg_tx_ready_i};
            RST_SRC_HI_ADDR[4:0]:    cpu_read_data_reg_mux = rst_src[15:8];
            INT_OFF_SUP_ADDR[4:0]:   cpu_read_data_reg_mux = sup_depth;
            INT_OFF_USR_ADDR[4:0]:   cpu_read_data_reg_mux = usr_depth;
            INT_ON_SUP_ADDR[4:0], INT_ON_USR_ADDR[4:0]: cpu_read_data_reg_mux = 8'h00;
            5'b011??:                cpu_read_data_reg_mux = super_bank[cpu_a[1:0]];
            5'b111??:                cpu_read_data_reg_mux = user_bank[cpu_a[1:0]];
            default:                cpu_read_data_reg_mux = 8'hFF;
        endcase
    end
    
    // =========================================================================
    // Just break comb loops
    // =========================================================================

    logic [7:0] cpu_read_data_reg;

    always_ff @(posedge clk) begin
        if (reset) begin
            cpu_read_data_reg   <= 8'h00;         
        end else begin
            cpu_read_data_reg    <= cpu_read_data_reg_mux;
        end
    end

    // =========================================================================
    // 7. ФОРМИРОВАНИЕ ФИЗИЧЕСКОГО АДРЕСА (КОМБИНАТОРНАЯ ЛОГИКА)
    // =========================================================================
    // Address formation moved to combinatorial always_comb block in section 8

    // =========================================================================
    // 8. УПРАВЛЕНИЕ ШИНОЙ WISHBONE
    // =========================================================================
    always_comb begin
        // По умолчанию
        m_wb_cyc_o = 1'b0;
        m_wb_stb_o = 1'b0;
        m_wb_we_o  = is_write;
        m_wb_dat_o = cpu_din;
        m_wb_adr_o = 24'h000000;  // Default address (all access types set this below)

        // Address formation (COMBINATORIAL - no delay)
        if (is_mem_access) begin
            if (reg_ctrl_native_mode) begin
                // Native Mode: {slot, bank, offset}
                m_wb_adr_o = {current_slot, mapper_bank, cpu_a[13:0]};
            end
        end
        else if (is_mmio_access) begin
            // MMIO: {FF, page, port}
            m_wb_adr_o = {8'hFF, 2'b00, mmio_page, cpu_a[6:0]};  // FF0000 + pagina*128 + puerto; v4a: la del modo en curso
        end
        else begin
            // MMIO: {FF, page, port}
            m_wb_adr_o = {8'hFF, cpu_a[15:0]};
        end

        // CPU data output: MMU register reads take priority, otherwise passthrough from Wishbone
        //if (cpu_read_data_valid) begin
        if (is_mmu_access) begin
            cpu_dout = cpu_read_data_reg;
        end else begin
            cpu_dout = m_wb_dat_i;
        end

        // Wishbone activation rules (simplified and explicit):
        // 1) always for memory accesses
        // 2) for IO ports when allowed (supervisor OR user-unlock) and not MMU registers
        // 3) mmio_access is handled separately (it already respects native_mode and locking)
        if (is_mem_access || is_mmio_access) begin
            m_wb_cyc_o = 1'b1;
            m_wb_stb_o = 1'b1;
        end
    end

    // =========================================================================
    // 9. WAIT STATES 
    // =========================================================================
    assign cpu_mmu_access_o = is_mmu_access;

    // =========================================================================
    // 10. Other Outputs
    // =========================================================================
    assign native_mode_o    =  reg_ctrl_native_mode;
    // E4h: con los puertos bloqueados la escritura del usuario no llega aqui
    assign dbg_tx_stb_o     = cpu_write_stb && (cpu_address_reg == DBG_DATA_ADDR[4:0]);
    assign dbg_tx_dat_o     = cpu_write_data_reg;
    assign cpu_clock_conf   = reg_clock[3:0];

    // =========================================================================
    // 11. Debugging
    // =========================================================================
    assign debug_supervisor_mode_o  = supervisor_mode;
    assign debug_mmio_userlock_o    = reg_ctrl_user_lock;
    assign debug_mapper_bank_o      = mapper_bank;
    assign debug_current_slot_o     = current_slot;
    assign debug_mapper_index_o     = mapper_index;

    assign debug_syscall_trigger_o  = is_syscall_trigger;
    // registers
    assign debug_reg_control_o      = reg_control;
    assign int_hold_o               = int_masked;
    assign nmi_req_o                = (nmi_cnt != 6'd0);
    assign debug_reg_mmio_page_o    = {1'b0, mmio_page};
    assign debug_reg_super_slot_o   = reg_super_slot;
    assign debug_reg_user_slot_o    = reg_user_slot;
    assign debug_reg_syscall_function_o = reg_syscall_function;

endmodule
