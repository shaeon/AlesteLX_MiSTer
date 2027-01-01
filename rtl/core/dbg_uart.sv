// ============================================================================
// dbg_uart.sv - Salida de depuracion del puerto E4h (DBG_PORT_DATA, hww)
// Shaeon (Carlos Palmero), para el core AlesteLX_MiSTer.
//
// FIFO (4 KB, un bloque de RAM) y transmisor serie 8N1. ready_o = hay sitio
// (TX_READY, bit 0 de E4h); un caracter que llega con la FIFO llena se pierde.
// El reset es el del PLL, no el de la CPU: asi, al reiniciar la maquina, sale
// todo lo que quedaba por enviar (por ejemplo, la ficha de error de una NMI).
// ============================================================================
`default_nettype none

module dbg_uart #(
    parameter int CLK_HZ = 54_000_000,
    parameter int BAUD   = 115_200,
    parameter int AW     = 12               // 2**AW caracteres
) (
    input  logic       clk,
    input  logic       reset,
    input  logic       stb_i,               // un ciclo por caracter
    input  logic [7:0] dat_i,
    output logic       ready_o,
    output logic       txd_o                // en reposo, 1
);
    localparam int DIV = (CLK_HZ + BAUD / 2) / BAUD;

    logic [7:0]  mem [0:(1 << AW) - 1];
    logic [7:0]  q;
    logic [AW:0] wp, rp;                    // un bit mas: llena / vacia
    wire         empty = (wp == rp);
    wire         full  = (wp[AW] != rp[AW]) && (wp[AW-1:0] == rp[AW-1:0]);

    always_ff @(posedge clk) begin
        if (stb_i && !full) mem[wp[AW-1:0]] <= dat_i;
        q <= mem[rp[AW-1:0]];
    end

    logic [15:0] div;
    logic [3:0]  bits;                      // bits que faltan (0: en reposo)
    logic [8:0]  sh;
    logic        load;                      // q ya tiene el caracter

    always_ff @(posedge clk) begin
        if (reset) begin
            wp      <= '0;
            rp      <= '0;
            div     <= '0;
            bits    <= 4'd0;
            sh      <= '1;
            load    <= 1'b0;
            txd_o   <= 1'b1;
            ready_o <= 1'b1;
        end else begin
            ready_o <= !full;
            if (stb_i && !full) wp <= wp + 1'b1;

            if (bits != 4'd0) begin
                if (div == 16'd0) begin
                    div   <= 16'(DIV - 1);
                    bits  <= bits - 4'd1;
                    txd_o <= sh[0];         // datos (LSB primero) y parada
                    sh    <= {1'b1, sh[8:1]};
                end else
                    div <= div - 16'd1;
            end else if (load) begin
                load  <= 1'b0;
                sh    <= {1'b1, q};
                txd_o <= 1'b0;              // arranque
                div   <= 16'(DIV - 1);
                bits  <= 4'd10;             // 8 datos, parada y su duracion
                rp    <= rp + 1'b1;
            end else if (!empty)
                load <= 1'b1;
        end
    end
endmodule
`default_nettype wire
