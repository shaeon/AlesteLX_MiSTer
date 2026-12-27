; irqrace.asm - ROM de prueba para la simulacion del core (tb_lx, +rom=)
; Shaeon (Carlos Palmero), para el core AlesteLX_MiSTer.
;
; Busca la carrera de SYSTEST en la MiSTer: un programa en MODO USUARIO hace
; llamadas al sistema nulas sin parar (OUT (F2h),A y salida en el RET, como
; SYSTEST) mientras el comparador del temporizador (linea 6 del PIC) lanza
; interrupciones cada 60..123 us (variando el desfase con R). La rutina de
; interrupcion hace CALL/RET, como el despachador del LX-DOS.
;
; Si una interrupcion entra entre OUT (F1h),A (que arma la salida) y el RET
; que sale, un RET de la rutina sacaria al supervisor a mitad de ella. Lo que
; no es codigo esta lleno de HALT: un salto perdido acaba en HALT y el banco
; de pruebas lo dice ("== HALT a los ... ms").
;
; Contadores (fisica C0xxxx = esta ROM en la SDRAM): C03F00 llamadas,
; C03F02 interrupciones desde el usuario, C03F04 desde el nucleo.
;
;   z88dk-z80asm -b -oirqrace.rom irqrace.asm
;   cd sim && make ROM=irqrace/irqrace.rom PLUSARGS="+ms=30 +peek=C03F00 +peekn=16"
; Sin el bloqueo temprano del armado (mmu_native.sv) acaba en HALT a los
; ~2,8 ms de CPU; con el, 30 ms sin HALT (unas 620 llamadas y 300 interrupciones).
;
; Mapper v3 (9-12-2026): el supervisor usa ECh-EFh y el usuario FBh/FCh-FFh;
; GATE = WRAP (7F00h); el vector de la interrupcion ya se lee con el mapa del
; supervisor, asi que la pagina 0 del usuario no necesita el JP en 0038h.
; Con el mapper v3: 20 ms sin HALT (395 llamadas y 197 interrupciones).
;
; MMU v4a (23-12-2026): GATE en E2h-E3h, pagina MMIO del supervisor en EAh y
; la salida se arma con OUT (F1h),A.
;
; MMU v4b (26-12-2026): ya no hay bloqueo temprano del armado; lo tapan los
; contadores INT_OFF/INT_ON. Cada entrada desde el usuario suma 1 (el nucleo lo
; quita con OUT (E9h),A ya en su pila) y antes de armar se hace OUT (E8h),A; el
; RET de la salida resta 1. C03F0A: OR de los F1h leidos en cada llamada (el
; bit 3, depth_error, tiene que quedar a 0).
;   cd sim && make ROM=$PWD/irqrace/irqrace.rom PLUSARGS="+ms=20 +peek=C03F00 +peekn=12"
; Con la v4b: 20 ms sin HALT, 276 llamadas, 137 interrupciones desde el usuario
; y 70 desde el nucleo; C03F0A = 01h (sin depth_error).

CTRL_USR equ 06h               ; nativo, trampas (v4a: la salida se arma con OUT (F1h),A)
UBANK0   equ 40h               ; usuario: paginas 0-1 en los bancos 40h-41h (D00000h)
UBANK1   equ 41h
WRAP     equ 7F00h
USTACK   equ 7E00h
KSP_SAVE equ 4FFEh             ; nucleo: su pila (pagina 1, banco 1 = esta ROM)
ISTACK   equ 4D00h
NSYS     equ 3F00h
NIRQU    equ 3F02h
NIRQK    equ 3F04h
CTXU     equ 3F06h             ; 1 = el usuario esta en marcha
ISP      equ 3F08h
XSTAT    equ 3F0Ah             ; v4b: OR de los F1h leidos (bit 3 = depth_error)

        org 0
        di
        jp start
        defs 38h - $, 76h
        jp isr                 ; 0038h (el mismo JP en la pagina 0 del usuario)
        defs 100h - $, 76h

start:  ld sp, 3E00h
        ld a, 1                ; supervisor: paginas 0-3 = bancos 0-3 (esta ROM)
        out (0EDh), a
        ld a, 2
        out (0EEh), a
        ld a, 3
        out (0EFh), a
        ld hl, 0
        ld (NSYS), hl
        xor a
        ld (XSTAT), a
        ld (NIRQU), hl
        ld (NIRQK), hl
        xor a
        ld (CTXU), a
        ; ---- memoria del usuario, por la pagina 1 del supervisor
        ld a, UBANK0
        out (0EDh), a          ; pagina 1 del supervisor -> 40h
        ld hl, 4000h           ; su pagina 0 (el principio) llena de HALT
        ld de, 4001h
        ld bc, 01FFh
        ld (hl), 76h
        ldir
        ld hl, uimg
        ld de, 4100h
        ld bc, uimg_end - uimg
        ldir
        ld a, UBANK1           ; su pagina 1: HALT, WRAP y la pila
        out (0EDh), a
        ld hl, 7C00h
        ld de, 7C01h
        ld bc, 03FFh
        ld (hl), 76h
        ldir
        ld a, 0D3h             ; 7F00h: OUT (F2h),A
        ld (WRAP), a
        ld a, 0F2h
        ld (WRAP + 1), a
        ld hl, 0100h
        ld (USTACK - 2), hl
        ld a, 1
        out (0EDh), a          ; el supervisor, otra vez sus bancos 0-3
        ld a, 0FFh             ; usuario: todo en el slot 3; paginas 0-1 suyas,
        out (0FBh), a          ; 2-3 las de esta ROM
        ld a, UBANK0
        out (0FCh), a
        ld a, UBANK1
        out (0FDh), a
        ld a, 2
        out (0FEh), a
        ld a, 3
        out (0FFh), a
        xor a                  ; GATE = WRAP (v4a: E2h-E3h)
        out (0E2h), a
        ld a, WRAP / 256
        out (0E3h), a
        ; ---- PIC: linea 6 (temporizador)
        xor a
        out (0EAh), a
        ld a, 36h              ; DISABLE 6
        out (00h), a
        ld a, 66h              ; borrar
        out (00h), a
        ld a, 16h              ; COMPLETE
        out (00h), a
        ld a, 86h              ; prioridad 0
        out (00h), a
        ld a, 26h              ; ENABLE 6
        out (00h), a
        call tmr_arm
        im 1
        ; ---- al usuario
        ld (KSP_SAVE), sp
        ld a, CTRL_USR
        out (0F0h), a          ; nativo, trampas
        out (0E8h), a          ; v4b: INT_OFF, tapadas hasta el RET
        out (0F1h), a          ; arma la salida (06h: bit 3 a 0)
        ld a, 1
        ld (CTXU), a
        ld sp, USTACK - 2
        ei
        ret

; ---- comparador: RT + 60..123 us (con R, para barrer el desfase)
tmr_arm:
        in a, (0F4h)           ; RT (instantanea)
        ld l, a
        in a, (0F5h)
        ld h, a
        ld a, r
        and 3Fh
        add a, 60
        ld e, a
        ld d, 0
        add hl, de
        ld a, l
        out (0F4h), a
        ld a, h
        out (0F5h), a          ; arma
        ret

; ---- llamada: supervisor, tapadas (contador 1); la vuelta en la pila del usuario
k_entry:
        xor a
        ld (CTXU), a
        ld (KSP_SAVE), sp
        ld sp, KSP_SAVE
        out (0E9h), a          ; v4b: INT_ON (la entrada sumo 1)
        in a, (0F1h)           ; EXIT_STATUS
        push hl
        ld hl, XSTAT
        or (hl)
        ld (hl), a
        ld hl, (NSYS)
        inc hl
        ld (NSYS), hl
        pop hl
        out (0E8h), a          ; v4b: INT_OFF, tapadas hasta el RET
        ld a, CTRL_USR
        out (0F1h), a          ; arma la salida (bit 3 a 0)
        ld a, 1
        ld (CTXU), a
        ld sp, (KSP_SAVE)
        ret                    ; sale aqui

; ---- IM 1
isr:    ex af, af'
        ld a, (CTXU)
        or a
        jr z, isr_k
        ld (ISP), sp           ; desde el usuario
        ld sp, ISTACK
        out (0E9h), a          ; v4b: la entrada sumo 1
        xor a
        ld (CTXU), a
        push hl
        ld hl, (NIRQU)
        inc hl
        ld (NIRQU), hl
        pop hl
        ex af, af'
        call body
        push af
        out (0E8h), a          ; v4b: INT_OFF, tapadas hasta el RET
        ld a, CTRL_USR
        out (0F1h), a          ; arma la salida (bit 3 a 0)
        ld a, 1
        ld (CTXU), a
        pop af
        ld sp, (ISP)
        ret                    ; al usuario
isr_k:  ex af, af'             ; desde el nucleo, con su pila
        push hl
        ld hl, (NIRQK)
        inc hl
        ld (NIRQK), hl
        pop hl
        call body
        ret

; la rutina: CLAIM / COMPLETE en el PIC, rearma el comparador; acaba en EI;
; RETI y hace un CALL/RET por el camino, como el despachador del LX-DOS
body:   push af
        push bc
        push de
        push hl
        xor a
        out (0EAh), a
        in a, (01h)            ; CLAIM
        ld a, 16h
        out (00h), a           ; COMPLETE 6
        call tmr_arm
        pop hl
        pop de
        pop bc
        pop af
        ei
        reti

; ---- el programa de usuario (en su 0100h)
uimg:
uloop:  ld b, 6                ; v4b: un rato en modo usuario, para que lleguen
uwait:  djnz uwait             ; interrupciones tambien aqui (si no, con el
        ld a, 3                ; desfase del bucle, todas caen en el nucleo)
        call WRAP
        jr uloop
uimg_end:

        defs 7F02h - $, 76h
        jp k_entry             ; 7F02h del supervisor (tras el OUT (F2h),A)
        defs 10000h - $, 76h
