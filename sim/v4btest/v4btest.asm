; v4btest.asm - ROM de prueba de la MMU v4b para la simulacion del core (tb_lx)
; Shaeon (Carlos Palmero), para el core AlesteLX_MiSTer.
;
; Al usuario (OUT (E8h),A, OUT (F1h),A y RET); el usuario hace RST 20h; el
; nucleo (0020h) mira RST_SRC, F0h, E8h y F1h y vuelve con RETN (OUT (E8h),A,
; OUT (F1h),A y RETN). El usuario hace entonces OUT (F9h),A con su contador a 0:
; depth_error y la NMI, que entra al supervisor (M1 de 0066h); la rutina mira
; F1h, E8h y F8h, borra depth_error (OUT (F1h),A con el bit 3 a 1) y para en
; HALT. Resultados en C03F00 (esta ROM en la SDRAM):
;
; Controlador de NMI (E5h, 1-1-2027): el nucleo corre en una copia de la pagina
; 0 en el banco 42h, con HALT en su 0066h. La NMI tiene que cambiar sola al
; banco 0 (C00000h); su rutina trae los resultados de la copia.
;
;   3F00-01 RST_SRC        0102h (el RST esta en 0101h)
;   3F02    E8h en RST     01h (la entrada sumo 1)
;   3F03    F1h en RST     01h (supervisor, sin armar, prev_super 0, sin error)
;   3F04    vuelta         01h si el usuario siguio tras el RETN
;   3F05    F1h en NMI     09h (supervisor y depth_error)
;   3F06    E8h en NMI     01h
;   3F07    F1h borrado    01h
;   3F08    F0h en RST     2Fh (bit 3: interrupciones tapadas)
;   3F09    AAh            la NMI llego
;   3F0A    F8h en NMI     00h (se quedo en 0)
;   3F0B    E8h tras E9h   00h
;   3F0C    v4c            C4h: con el bit 5 de F0h a 0, el RST 20h del usuario
;                          fue a su propio 0020h
;   3F0D    E0h en NMI     02h: ese RST no toco RST_SRC
;   3F0E    E5h en NMI     02h (depth_error)
;   3F0F    E5h tras OUT   00h
;   3F10    ECh en NMI     00h (era 42h)
;   3F11-12 PC de la pila  el de uloop (o la instruccion siguiente), leido con
;                          el mapa del supervisor
;
;   z88dk-z80asm -b -ov4btest.rom v4btest.asm
;   cd sim && make ROM=$PWD/v4btest/v4btest.rom PLUSARGS="+ms=80 +peek=C03F00 +peekn=20"
; Resultado: HALT a los 39 ms y 02 01 01 01 01 09 01 01 2F AA 00 00 C4 02 02 00 00 0E 01 00
; (todo como arriba; uloop = 010Eh).

UBANK0   equ 40h
UBANK1   equ 41h
USTACK   equ 7E00h
KSTACK   equ 3E00h
USP      equ 3F20h
KBANK    equ 42h                ; la pagina 0 del nucleo
RES        equ 3F00h

        org 0
        di
        jp start
        defs 20h - $, 76h
        jp rst_k               ; 0020h: RST 20h desde el usuario
        defs 66h - $, 76h
        jp nmi_k               ; 0066h: la NMI desde el usuario
        defs 100h - $, 76h

start:  ld sp, KSTACK
        ld a, 1                ; supervisor: paginas 0-3 = bancos 0-3 (esta ROM)
        out (0EDh), a
        ld a, 2
        out (0EEh), a
        ld a, 3
        out (0EFh), a
        ld hl, RES             ; resultados a 0
        ld de, RES + 1
        ld bc, 1Fh
        ld (hl), 0
        ldir
        ld a, UBANK0           ; su pagina 0: HALT y el programa en 0100h
        out (0EDh), a
        ld hl, 4000h
        ld de, 4001h
        ld bc, 01FFh
        ld (hl), 76h
        ldir
        ld hl, uimg
        ld de, 4100h
        ld bc, uimg_end - uimg
        ldir
        ld hl, u20             ; v4c: su 0020h
        ld de, 4020h
        ld bc, u20_end - u20
        ldir
        ld a, UBANK1           ; su pagina 1: la pila, con 0100h
        out (0EDh), a
        ld hl, 0100h
        ld (USTACK - 2), hl
        ld a, 1
        out (0EDh), a
        ld a, 0FFh             ; usuario: paginas 0-1 suyas, 2-3 las de esta ROM
        out (0FBh), a
        ld a, UBANK0
        out (0FCh), a
        ld a, UBANK1
        out (0FDh), a
        ld a, 2
        out (0FEh), a
        ld a, 3
        out (0FFh), a
        ld a, KBANK            ; el nucleo, a una copia de la pagina 0
        out (0EDh), a
        ld hl, 0
        ld de, 4000h
        ld bc, 4000h
        ldir
        ld hl, 0076h           ; HALT en su 0066h
        ld (4066h), hl
        ld a, KBANK
        out (0ECh), a
        ld a, 1
        out (0EDh), a
        ; ---- al usuario
        ld a, 26h              ; nativo, trampas, RST 20h (v4c), puertos desbloqueados
        out (0F0h), a
        out (0E8h), a          ; INT_OFF hasta el RET
        xor a
        out (0F1h), a          ; arma la salida
        ld sp, USTACK - 2
        ret

; ---- RST 20h: supervisor, SP del usuario, contador 1
rst_k:  ld (USP), sp
        ld sp, KSTACK
        push af
        in a, (0E0h)
        ld (RES + 0), a
        in a, (0E1h)
        ld (RES + 1), a
        in a, (0F0h)
        ld (RES + 8), a
        in a, (0E8h)
        ld (RES + 2), a
        in a, (0F1h)
        ld (RES + 3), a
        out (0E9h), a          ; INT_ON
        in a, (0E8h)
        ld (RES + 0Bh), a
        out (0E8h), a          ; y la vuelta con RETN
        xor a
        out (0F1h), a
        pop af
        ld sp, (USP)
        retn

; ---- NMI (depth_error): supervisor, SP del usuario
nmi_k:  ld (USP), sp
        pop hl                 ; el PC (en la pila, con el mapa del supervisor)
        ld sp, KSTACK
        push hl
        ld a, KBANK            ; los resultados del RST 20h estan en la copia
        out (0EDh), a
        ld hl, RES + 4000h
        ld de, RES
        ld bc, 10h
        ldir
        ld a, 1
        out (0EDh), a
        pop hl
        ld (RES + 11h), hl
        in a, (0E5h)
        ld (RES + 0Eh), a
        in a, (0ECh)
        ld (RES + 10h), a
        in a, (0F1h)
        ld (RES + 5), a
        in a, (0E8h)
        ld (RES + 6), a
        in a, (0F8h)
        ld (RES + 0Ah), a
        ld a, 08h              ; borra depth_error (no arma)
        out (0F1h), a
        in a, (0F1h)
        ld (RES + 7), a
        out (0E9h), a
        ld a, (vuelta)         ; lo que dejo el usuario (pagina 2: compartida)
        ld (RES + 4), a
        ld a, (vuelta2)
        ld (RES + 0Ch), a
        in a, (0E0h)
        ld (RES + 0Dh), a
        out (0E5h), a
        in a, (0E5h)
        ld (RES + 0Fh), a
        ld a, 0AAh
        ld (RES + 9), a
        halt

; ---- el programa de usuario (en su 0100h)
uimg:
        nop                    ; 0100h
        rst 20h                ; 0101h
        ld a, 1                ; 0102h: de vuelta del RETN
        ld (vuelta), a
        ld a, 06h              ; v4c: sin la trampa de RST 20h (bit 5 a 0)
        out (0F0h), a
        rst 20h                ; va a su propio 0020h (u20)
        out (0F9h), a          ; su INT_ON con el contador a 0: depth_error
uloop:  jr uloop
uimg_end:

; ---- su 0020h (v4c)
u20:    ld a, 0C4h
        ld (vuelta2), a
        ret
u20_end:

        defs 8000h - $, 76h
vuelta2: db 0                  ; 8000h: pagina 2 (banco 2, compartida)
vuelta: db 0
