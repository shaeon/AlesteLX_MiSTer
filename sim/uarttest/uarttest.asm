; uarttest.asm - ROM de prueba del puerto E4h (DBG_PORT_DATA) para tb_lx
; Shaeon (Carlos Palmero), para el core AlesteLX_MiSTer.
;
; 1. Manda "E4h OK" CR LF.
; 2. Sin esperar, manda '0'..'o' (64 caracteres, en bucle) mientras TX_READY = 1,
;    y cuenta cuantos caben hasta que la FIFO se llena.
; 3. Con la FIFO llena manda '!' (se tiene que perder).
; 4. Sigue la serie 1000 caracteres mas esperando a TX_READY, y "END".
; Despues espera a que salga todo y para en HALT.
;
;   C03F00  E4h al empezar  01h
;   C03F01  E4h llena       00h
;   C03F02  caracteres hasta llenarla (palabra): algo mas de 1000h
;
;   z88dk-z80asm -b -ouarttest.rom uarttest.asm
;   cd sim && make ROM=$PWD/uarttest/uarttest.rom PLUSARGS="+ms=900 +peek=C03F00 +peekn=4"
;   python3 uarttest/check.py obj/uart.txt

RES     equ 3F00h
        org 0
        di
        ld sp, 3E00h
        in a, (0E4h)
        ld (RES), a
        ld hl, msg
puts:   ld a, (hl)
        or a
        jr z, fill
        out (0E4h), a
        inc hl
        jr puts

fill:   ld hl, 0               ; HL: caracteres de la serie
f1:     in a, (0E4h)
        rra
        jr nc, llena
        call serie
        jr f1
llena:  in a, (0E4h)
        ld (RES + 1), a
        ld (RES + 2), hl
        ld a, '!'
        out (0E4h), a

        ld de, 1000
f2:     call espera
        call serie
        dec de
        ld a, d
        or e
        jr nz, f2
        ld hl, fin
f3:     ld a, (hl)
        or a
        jr z, drena
        call espera
        ld a, (hl)
        out (0E4h), a
        inc hl
        jr f3

drena:  ld b, 4                ; mas de lo que tarda en salir una FIFO llena
d1:     ld de, 0
d2:     dec de
        ld a, d
        or e
        jr nz, d2
        djnz d1
        halt

espera: in a, (0E4h)
        rra
        jr nc, espera
        ret

serie:  ld a, l
        and 3Fh
        add a, '0'
        out (0E4h), a
        inc hl
        ret

msg:    defm "E4h OK", 13, 10, 0
fin:    defm "END", 0
        defs 8000h - $, 76h
