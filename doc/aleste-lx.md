# Aleste LX: hardware y BIOS

El Aleste LX de hww (aleste-lx-fpga-sv) se quedó a medias: la parte compatible
(Z80, MMU, CRTC, paleta, SDRAM) funcionaba, pero el PIC, la DMA, la Magic
Sound 2 y el acelerador gráfico estaban sueltos, solo con pruebas unitarias, y
la BIOS (aleste-xi-bios) no llegaba a arrancar en hardware real. Este core lo
completa para MiSTer.

## Arranque

La CPU arranca en modo nativo en C00000 (slot 3, banco 0 tras el reset de la
MMU), donde el cargador deja LX.ROM (índice 0). LX.ROM son 128 KB: los primeros
64 KB (la BIOS) van a C00000-C0FFFF y los segundos (los overlays de la BIOS,
secciones `OVL_<NOMBRE>_P<n>`) a EC0000-ECFFFF (segmentos B0h-B3h). En la SD,
`games/AlesteLX/boot.rom` es LX.ROM y se carga sola; desde el OSD se puede
recargar (Developer → Reload LX ROM).

### Modo compatible Aleste 520EX

Si `boot.rom` lleva AL512.BIN (la ROM del 520EX, MAME `al520ex`, CRC32
e8c2a9a1) detrás de LX.ROM (a partir de 20000h), el cargador la deja en 400000, donde la busca el
modo legacy. La orden `520EX` del monitor hace lo mismo que el arranque del
core del 520EX: apaga los periféricos LX, pone `OUT (0F0h),A` en FFFEh y salta
allí con A = 0; la MMU pasa a modo legacy y la CPU da la vuelta a 0000h, en la
ROM del 520EX, como tras un reset (AlesteDOS, MSX-DOS, software del CPC). El
reset del OSD vuelve al LX.

    copy /b LX.ROM + AL512.BIN boot.rom

## La BIOS

La BIOS, el LX-DOS y sus herramientas viven en el repositorio de hww
([aleste-xi-bios](https://github.com/hww/aleste-xi-bios)), que el core usa
como submódulo (`lx/aleste-xi-bios`); su README explica qué hace cada parte.
`lx/build.sh` llama a su `Makefile` (`make rom dos disk`) y deja `LX.ROM`,
`bios_abi.asm`, `LXDOS.SYS` y `LXDOS.DSK` en `lx/build/`; con `--sd`, además
en `sd/`. Rutas de este documento como `drivers/int` o `dos/` son de ese
repositorio.

Hasta noviembre de 2026 el core aplicaba aquí dos parches a los ficheros de
hww y copiaba encima su código (`lx/overlay`); hoy son commits de su
repositorio. Lo que arreglaban los parches:

- `0001`: enlazado (las rutinas de la biblioteca quedaban en 0000h, encima del
  crt0, y DRV_DATA se salía de los 64 KB); puertos (CRTC en 20h/21h de la
  página MMIO 2, slot del supervisor en FAh); los drivers de CRTC y paleta
  eligen su página y conservan los registros; paso de parámetros de
  `vbuf_clear` y `vbuf_draw_char`; modo 16k1b (640x200, 1 bit, lineal, 80
  bytes por línea) con el vídeo en C40000.
- `0002`: el vector de IM 1 (0038h) salta al driver de interrupciones.

### Drivers nuevos

Siguen el esquema de hww: una VTable polimórfica en dirección fija (DRV_VTABLE,
FD00h en adelante) que `xxx_activate_lx()` rellena con la del driver
concreto, interfaz en registros para ensamblador y envoltorios en C
(`include/drivers/*.h`).

**Interrupciones** (`drivers/int`, `int.h`): `int_install()` pone IM 1 con
todo enmascarado; `int_set_handler(linea, rutina)`, `int_enable(linea)`,
`int_disable(linea)`. El despachador guarda los registros y la página MMIO
(puerto EAh, que se puede leer) y repite CLAIM → rutina (A = línea) →
COMPLETE hasta que CLAIM no da ninguna línea. Las rutinas en C son funciones
normales `void f(void)`.

**Temporizador** (`drivers/timer`, `timer.h`): `timer_get_ms()` y
`timer_delay_ms()` cuentan los milisegundos en software a partir de RT (16
bits a 1 MHz); el driver rearma el comparador cada 30 ms como mucho (línea 6)
para no perder vueltas de RT, y eso mismo hace de
`timer_set_periodic(periodo_us, rutina)` (periodos hasta 65535 µs). Se instala
después de `int_install()`.

**DMA** (`drivers/dma`, `dma.h`): `dma_start(&peticion)`, `dma_wait()`,
`dma_busy()`, y las ayudas `dma_copy`, `dma_fill` y `dma_rect` (rectángulos
con paso de línea, relleno y copia con transparente). `dma_phys(puntero)` da
la dirección física de una dirección de la CPU con el mapa actual de la MMU.

**Teclado** (`drivers/kbd`, `kbd.h`): la interrupción de la línea 7 vacía la
cola del hardware y traduce a ASCII (teclado de EE. UU.) con mayúsculas,
control y bloq mayús; `kbd_hit()`, `kbd_getc()`, `kbd_shift_state()` y
`kbd_row(fila)` para la matriz. Cursores, inicio/fin, páginas e insert dan
80h-88h, suprimir 7Fh y F1-F10 90h-99h.

**Sonido** (`drivers/snd`, `snd.h`): la Magic Sound 2. `snd_play(&voz)`
programa un canal (inicio, fin, vuelta del bucle, volúmenes izquierdo y
derecho, paso y 8/16 bits) y lo hace sonar desde el principio;
`snd_stop(canal)`, `snd_set_volume(canal, izq, der)`, `snd_set_step(canal,
paso)` (cambia el tono al vuelo), `snd_master(izq, der)`, `snd_status()` y
`snd_set_timer(periodo, rutina)`, el temporizador de la MS2 en muestras de
48 kHz (960 = 50 Hz, el ritmo de los MOD) por la línea 3. Ayudas:
`snd_voice_set` (inicio, longitud y bucle como en un MOD), `snd_step_rate(hz)`
y `snd_step_period(periodo)` (periodo de Amiga PAL → paso). Las rutinas de un
canal guardan y restauran el estado de las interrupciones, así que se pueden
llamar desde una rutina de interrupción (un reproductor).

**Disquetera** (`drivers/fdc`, `fdc.h`): uPD765 sin DMA (los bytes se
recogen sondeando RQM/EXM). `fdc_read(unidad, pista, cara, sector, bufer)` y
`fdc_read_lba(unidad, lba, bufer)` para discos de 720 KB (80 pistas, 2 caras,
9 sectores de 512 bytes); recalibra la primera vez y solo busca si cambia de
pista. `fdc_read_multi` lee varios sectores seguidos de una pista con una
sola orden, sin perder vueltas entre ellos.

**Ficheros** (`fat.h`, `src/fat.c`): discos MSX-DOS (FAT12), directorio raíz,
solo lectura. `fat_mount(unidad)`, `fat_dir(rutina)`, `fat_find(nombre,
&entrada)`, `fat_load(&entrada, direccion_fisica, progreso)` y `fat_free_kb()`.
`fat_load` junta los clústeres seguidos y lee hasta una pista entera de una
vez en un búfer de pista (la ventana 2 pasa un momento del vídeo, banco 10h,
al banco 11h, C44000); la DMA lo lleva luego a su sitio.

**MOD** (`mod.h`, `src/mod.c`): reproductor de MOD de ProTracker de 4
canales (M.K., M!K!, 4CHN, FLT4) y de STM de Scream Tracker 2 (como las
canciones del reproductor MAG de la MagicSound del 520EX) que suena en segundo plano desde la
interrupción del temporizador de la MS2; las muestras se tocan directamente de
la memoria donde está el MOD y cada fila del patrón se lee por DMA.
`mod_load(direccion_fisica)`, `mod_play()`, `mod_stop()`, y `mod_title`,
`mod_position`, `mod_length`, `mod_row`, `mod_patterns`. Efectos: 0 arpegio,
1/2 portamento, 3 portamento hacia la nota, 4 vibrato, 5 y 6, 9
desplazamiento de muestra, A volumen, B salto de posición, C volumen, D salto
de patrón, F velocidad/tempo, E1/E2, EA/EB y EC. Sin afinación fina; muestras
de hasta 64 KB. Canales 0 y 3 a la izquierda, 1 y 2 a la derecha. Los STM
tienen los mismos patrones (64 filas x 4 canales x 4 bytes): cada fila se
traduce al formato del MOD (la nota con la C2SPD del instrumento pasa a
periodo de Amiga; efectos A velocidad, B, C, D, E, F, G, H y J) y la columna
de volumen se aplica aparte; `mod_kind()` dice cuál es.

**Consola** (`console.h`, `src/console.c`): texto de 80x25 sobre el modo 640x200 con
el scroll y el borrado por la DMA; `con_putc`, `con_puts`, `con_putu`,
`con_puthex`, `con_gotoxy`, una ventana de scroll (`con_set_window`), y
`con_getc`/`con_gets` con cursor y una rutina que se llama mientras espera
(`con_set_idle`).

Los textos del monitor (órdenes, ayuda y mensajes) están en inglés.

`main.c` instala todo, da un pitido por la Magic Sound 2 y arranca un monitor
con las órdenes HELP, CLS, TIME, BEEP, DIR (ficheros del disco de la unidad
A), LOAD fichero [dir] (lo carga en memoria física), MOD [fichero|dir] (carga
y toca un MOD o STM del disco, o el que se cargó con "Load MOD" en el OSD, en
000000), PLAY/STOP (`src/tune.c`: el Himno de
la alegría a cuatro canales, con melodía, bajo, arpegio y charles, secuenciado
por el temporizador de la MS2), DUMP (memoria física por la DMA), KEYS
(la matriz del teclado) y DEMO (un bloque que rebota con el blitter
sincronizado con el VBlank). La primera línea lleva el tiempo desde el
arranque.

### Modo 320×200 con 256 colores (8 bpp lineal)

El CRTC extendido ya lo tiene: R18 = 03h (8 bpp), R19 = byte alto de la
VRAM, R20 = 07h (dirección lineal, paso de 4 bytes dos veces por carácter: 8
bytes), R21 = 02h (8 bytes por carácter), R12/R13 = inicio, con R1 = 40,
R6 = 25 y R9 = 7 como el modo de texto. Un byte por píxel, 64 000 bytes; la
paleta da 256 colores de 4096. `dos/test/gfx/gfx8test.asm`
(GFX8TEST.COM) lo prueba con la VRAM en C50000: en simulación, la imagen del
core es idéntica píxel a píxel a la del emulador alestelx.

640×200 con 256 colores necesita 16 bytes por carácter (R21 = 03h), pero el
contador de direcciones lineales avanza como mucho 8 (paso de 4, dos veces
por carácter) y el `video_buffer` lee 4 bytes por petición y hace como mucho
dos peticiones por carácter: hace falta rediseñar el búfer (y comprobar el
ancho de banda de la SDRAM, unos 27 MB/s).

Driver (`dos/gfx8.c`, en el LX-DOS): poner y quitar el modo (guarda y
restaura el CRTC y los colores del texto), paleta, borrar, rectángulo
relleno, copia de rectángulos opaca o con color transparente, scroll
vertical y texto con la fuente de la BIOS; lo que mueve memoria lo hace la
DMA. Imágenes `.LXI` (`tools/img2lx.py` de la BIOS): `LXI1`, ancho, alto, número de
colores, paleta de 12 bits y píxeles. Los programas lo usan con funciones
propias del BDOS:

| Función | Entrada | |
|---|---|---|
| A2h | DE = nombre ASCIIZ (0 = texto) | muestra una imagen .LXI; A = 0 bien, 1 no está, 2 disco, 3 formato |
| A3h | E = 1 / 0 | modo gráfico / texto |
| A4h | DE = 512 bytes | paleta de 256 colores (0RGB de 12 bits) |
| A5h | DE = x, y, w, h, color | rectángulo relleno |
| A6h | DE = x, y, w, h, origen, transparente, clave | copia un rectángulo de la TPA |
| A7h | DE = x, y, tinta, fondo, transparente, texto | texto 8×8 |
| A9h | E = líneas (con signo), D = color | scroll |

Al acabar un programa que dejó el modo gráfico, el LX-DOS vuelve al texto.
`VIEW.COM` (visor: `VIEW`, `VIEW *.LXI`; una tecla la siguiente, Esc sale) y
`TUNNEL.COM` (rectángulos, texto y paleta rotando) están en `dos/test/gfx`
y en `sd/LXDOS.DSK`, con cuatro imágenes de ejemplo.

### Llamada al sistema: OUT (F2h),A (decidido con hww tras dos prototipos)

La llamada al sistema es **escribir en el puerto F2h** (`F2xxh` en legacy), el
mecanismo original de la MMU de hww: la MMU entra al supervisor y la
instrucción siguiente ya se lee con su mapa. El número de función va en A y los
argumentos en registros (resultado en HL, error en el acarreo); el núcleo no
lee nada de la memoria del usuario. Funciona aunque el usuario tenga los
puertos bloqueados, y deja libre 0030h (CALLF de MSX, user restart del CPC).

Cómo se llega a ella: se probó antes `RST 6` (trampa en el M1 de 0030h) con
el formato de un CALLF de MSX (`RST 30h` / `DB 0FFh` / `DW número`). Funcionaba,
pero costaba **1511 ciclos por llamada nula**, casi todo en leer los 3 bytes
de detrás del RST de la memoria privada del usuario. Con `OUT (F2h),A`: 413
ciclos con un trampolín en una página compartida, y **380** con el esquema
acordado (abajo), contando el `LD A,n`, el `CALL` y el contador de llamadas de
la prueba.

**Salida en el RET** (propuesta de hww). `OUT (F0h),A` con el bit 0 a 0 solo
**arma** la salida (desde la v4a, `OUT (F1h),A`); la MMU sale del supervisor en el M1 que lee un `C9`
(`RET`). Ese código de operación se lee con el mapa del supervisor, y las
lecturas de la pila del `RET` (la vuelta) ya con el del usuario. Así el núcleo
restaura AF y el SP del usuario todavía en supervisor, desde su propia pila, y
la pila del usuario puede ser privada. Al pasar a legacy (bit 1 a 0, el modo
520EX), la salida sigue siendo en el M1 siguiente.

**Bloqueo de interrupciones** (propuesta de hww; bit 3 del registro de
control). La MMU tapa la petición de interrupción a la CPU durante las dos
secciones críticas; la interrupción sigue pendiente en el PIC y llega en cuanto
se quita el bloqueo. Lo pone la llamada (`OUT (F2h),A`), y el núcleo lo quita
escribiendo el control con el bit 3 a 0 (y el 0 a 1) una vez cambiada la pila.
Lo pone también el armado de la salida, y lo quita la propia salida en el
`RET`. Así no hacen falta `DI` ni `EI`: el estado de las interrupciones del Z80
que tenía el usuario se conserva, y un `RET` de una rutina de interrupción no
puede disparar la salida. Al leer el control, el bit 3 dice si hay bloqueo. Al
pasar a legacy no hay bloqueo. La NMI no se tapa (en legacy la usa la Magic
Sound). Pruebas unitarias: `sim/unit/mmu_native` (`test_exit_on_ret` y
`test_int_hold`). Desde la MMU v4b, el bloqueo son los contadores
INT_OFF/INT_ON (abajo).

**Cuándo cambia el mapa** (medido con la primera versión de `MAPTEST2.COM`,
igual en el core y en el emulador): en una trampa (M1 de 0038h/0066h) el cambio se registra en el mismo
M1, cuando la dirección de ese código de operación ya ha salido: el código de
operación se lee con el mapa anterior; sus operandos, la pila y lo que sigue,
con el nuevo. Por eso en 0038h tenía que haber el mismo código de operación en
los dos mapas (en la prueba, el mismo `JP` en las dos páginas 0). Con el mapper
v3 (abajo) ya no: tras el INTA, el vector se lee entero con el mapa del
supervisor. La llamada
`OUT (F2h),A` cambia en la propia escritura. En la salida, el `C9` del `RET`
se lee con el mapa del supervisor, y la pila del `RET` y lo que sigue, con el
del usuario (`MAPTEST.COM` y `MAPTEST2.COM` de ahora).

**Mapper v3** (propuesta de hww, 9-12-2026; `rtl/core/mmu_native.sv`,
alestelx y la BIOS a la vez). Cada modo tiene su juego de registros, sin
enrutado por slot: dirección física = {slot_X[página], banco_X[página],
desplazamiento}, con X el del modo en curso.

| Puerto | Supervisor | | Puerto | Usuario |
|---|---|---|---|---|
| EBh | SLOT_SUPER | | FBh | SLOT_USER |
| ECh-EFh | SUPER_MAPPER_0..3 | | FCh-FFh | USER_MAPPER_0..3 |
| E8h-E9h | GATE (16 bits) | | | |

- E0h-E7h y EAh quedan libres (leen FFh). Reset: los dos slots a FFh y los
  bancos a 00-03 (C00000h).
- Con el bloqueo de puertos, el usuario puede **leer** todos los registros de
  la MMU (E0h-FFh, sin efectos al leer) y el temporizador; no escribirlos.
  Sin bloqueo (usuario de confianza), un programa de MSX usa FCh-FFh
  directamente sin tocar el mapa del núcleo.
- **Interrupción en modo usuario** (trampas activas): tras el INTA, el M1 que
  lee el vector (0038h en IM 1) va ya con el mapa del supervisor; el PC se
  guarda antes, en la pila del usuario y con su mapa. La rutina no necesita
  leer esa pila: la vuelta es la salida en el `RET`, que la lee con el mapa
  del usuario. Un salto del usuario a 0038h ya no es una interrupción. La NMI
  (M1 de 0066h) lee también su código de operación con el mapa del
  supervisor.
- **GATE**: `OUT (F2h),A` solo pasa al supervisor si el M1 de ese `OUT` está en
  GATE (GATE = 0000h: desde cualquier sitio, como antes). El núcleo sigue en
  GATE+2 con su mapa. Así el usuario no elige por dónde entra.
- Pruebas: `sim/unit/mmu_native` (`test_mapper_v3`, 84 comprobaciones) y
  `sim/irqrace` (20 ms sin HALT: 395 llamadas, 197 interrupciones, con la
  página 0 del usuario llena de HALT).

**MMU v4a** (acordada con hww, 23-12-2026; `rtl/core/mmu_native.sv`, alestelx
y la BIOS a la vez). Primer paso de la v4 de hww: mueve puertos para que E8h-EFh
y F8h-FFh sean dos bloques simétricos, y cada modo tiene su página MMIO.

| Puerto | Supervisor | | Puerto | Usuario / global |
|---|---|---|---|---|
| E2h-E3h | GATE (antes E8h-E9h) | | F0h | control (bit 0 de solo lectura) |
| E7h | MMU_VERSION = 04h (solo lectura) | | F1h | EXIT_STATUS |
| E8h-E9h | (v4b; leen 00h) | | F8h-F9h | (v4b; leen 00h) |
| EAh | página MMIO del supervisor | | FAh | página MMIO del usuario |
| EBh, ECh-EFh | SLOT_SUPER, SUPER_MAPPER_0..3 | | FBh, FCh-FFh | SLOT_USER, USER_MAPPER_0..3 |

- **Página MMIO por modo**: los puertos `00h-7Fh` van a FF0000 + página × 128
  + puerto con la página del modo en curso (EAh en supervisor, FAh en
  usuario; 7 bits, 00h tras el reset). Al entrar y salir del supervisor ya no
  hay que guardarla y restaurarla.
- **F1h = EXIT_STATUS**: `OUT (F1h),A` (cualquier valor) **arma la salida** y
  pone el bloqueo de interrupciones (antes, `OUT (F0h),A` con el bit 0 a 0).
  Al leer: bit 0 supervisor, bit 1 salida armada, bit 2 `prev_super`.
- **`prev_super`** se guarda en cada entrada: 0 si viene del usuario (llamada,
  interrupción o NMI con las trampas activas), 1 si la interrupción (INTA) o
  la NMI (M1 de 0066h, solo en el primer ciclo de ese M1) llegan ya en
  supervisor. La rutina de la NMI lo lee al empezar.
- **F0h**: el bit 0 dice el modo y no se escribe; el bit 3 sigue siendo el
  bloqueo de interrupciones (el núcleo lo quita escribiendo 0); escribir el
  bit 1 (nativo) a 0 sigue saliendo del supervisor en el M1 siguiente (el paso
  al 520EX).
- E0h-E1h y E4h-E6h quedan libres (leen FFh; E4h y E5h tienen ahora uso,
  abajo). La v4b (contadores
  INT_OFF/INT_ON en E8h-E9h/F8h-F9h, trampa de `RST 20h`, `RETN` como salida)
  viene después (abajo).
- Pruebas: `sim/unit/mmu_native` (114 comprobaciones, 30 de `test_mmu_v4a`) y
  `sim/irqrace` (20 ms sin HALT: 395 llamadas y 197 interrupciones, como con
  la v3; sin el bloqueo temprano del armado en F1h acaba en HALT a las 6
  llamadas).

**MMU v4b** (acordada con hww, 26-12-2026; `mmu_native.sv`, alestelx y la
BIOS a la vez). MMU_VERSION sigue siendo 04h.

| Puerto | Supervisor | | Puerto | Usuario / global |
|---|---|---|---|---|
| E0h-E1h | RST_SRC (solo lectura) | | F0h | bit 3 de solo lectura: interrupciones tapadas |
| E8h | INT_OFF: escribir suma 1; leer da el contador | | F8h | lo mismo, contador del usuario |
| E9h | INT_ON: escribir resta 1 (lee 00h) | | F9h | lo mismo, contador del usuario |
| | | | F1h | EXIT_STATUS: bit 3 = depth_error |

- **Contadores INT_OFF/INT_ON** (sustituyen al bloqueo del bit 3): las
  interrupciones llegan a la CPU solo con los dos contadores a 0; el bit 3 de
  F0h lo dice y no se escribe. El usuario solo escribe F8h/F9h (y el resto de
  la MMU) con los puertos desbloqueados. Al pasar a legacy vuelven a 0.
- **Entradas y salida**: cada entrada desde el usuario (llamada, `RST 20h`,
  interrupción, NMI) suma 1 al contador del supervisor; una interrupción o NMI
  que llega ya en supervisor no suma. El núcleo, ya en su pila, hace
  `OUT (E9h),A`; para volver, `OUT (E8h),A`, `OUT (F1h),A` con el bit 3 a 0
  (arma la salida), el SP del usuario y `RET` o `RETN` (`ED 45h`): en ese M1
  la MMU pasa a usuario y resta 1 (la resta, un ciclo de reloj después, para
  que el código de operación del bus no pase por la suma: tiempos). Tras `CB` o `ED`, un `C9` no es un `RET`
  (`CB C9` es `SET 1,C`); el estado de los prefijos se actualiza al acabar cada
  M1. Ya no hay bloqueo temprano en el armado: lo cubre el `OUT (E8h),A`.
- **depth_error**: sumar con el contador a 255 o restar con él a 0 lo deja como
  está, pone el bit 3 de F1h (fijo) y pide una NMI (un pulso de 64 ciclos de
  reloj de CPU, `nmi_req_o`, que `z80_system.sv` junta con las otras fuentes:
  la Magic Sound y el depurador; ahí se conectará el futuro controlador de
  NMI). El supervisor lo borra con `OUT (F1h),A` con el bit 3 a 1, que no arma
  la salida.
- **`RST 20h`** (`RST_USER_HOOK`): un M1 en 0020h en modo usuario con las
  trampas activas entra al supervisor (también un `CALL 0020h`). RST_SRC
  guarda la dirección de vuelta: la del M1 anterior + 1 (la del `RST` + 1).
  En la BIOS, `enter_user` pone en 0020h un salto a `env_rst_hook`, que de
  momento vuelve enseguida.
- Pruebas: `sim/unit/mmu_native` (157 comprobaciones: los contadores en
  `test_int_hold`, el resto en `test_mmu_v4b`) y `sim/irqrace` (20 ms sin
  HALT: 276 llamadas, 137 interrupciones desde el usuario y 70 desde el
  núcleo, sin depth_error; el programa de usuario espera un poco en cada
  vuelta para que también lleguen interrupciones en modo usuario) y
  `sim/v4btest` (ROM suelta: `RST 20h` y RST_SRC, salida con `RETN`,
  depth_error con su NMI y el borrado; todo como se espera).

**MMU v4c** (acordada con hww, 28-12-2026). MMU_VERSION sigue siendo 04h.

- **F0h bit 5 = `rst20_trap_en`**, a 1 tras el reset (F0h = 33h). A 1, como en
  la v4b. A 0, un `RST 20h` del usuario no entra al supervisor: sigue en el
  0020h de su propio mapa (programas de CPC, MSX...), sin tocar RST_SRC ni los
  contadores. Las interrupciones, la NMI (0066h) y `OUT (F2h),A` siguen
  entrando. Es un bit global: si las tareas usan valores distintos, el núcleo
  lo escribe al cambiar de tarea.
- `enter_user` escribe 26h en F0h (antes 06h, que ahora apagaría la trampa);
  en la v4b el bit 5 no hace nada.
- Pruebas: `sim/unit/mmu_native` (168 comprobaciones, 11 de `test_mmu_v4c`),
  `sim/v4btest` (C03F0C-0D) y ENVSYS en alestelx (paso 23).

**Salida de depuración, puerto E4h** (`DBG_PORT_DATA`; especificación de hww,
1-1-2027). Solo en modo nativo.

- `OUT (E4h),A` manda un carácter. El supervisor siempre puede; el usuario,
  solo con los puertos desbloqueados (bit 4 de F0h a 0): si no, se ignora.
- `IN A,(E4h)`: bit 0 = TX_READY (hay sitio en la FIFO), los demás a 0. Se
  puede leer siempre y no tiene efectos.
- `rtl/core/dbg_uart.sv`: FIFO de 4 KB y serie a 115200 8N1 por `UART_TXD`, la
  UART que va al Linux de la MiSTer (`/dev/ttyS1`). Con la FIFO llena el
  carácter se pierde: hay que mirar TX_READY. No se borra al reiniciar la CPU.
- Para verlo en la MiSTer, por SSH:
  `stty -F /dev/ttyS1 115200 raw -echo; cat /dev/ttyS1`
- Pruebas: `sim/unit/mmu_native` (`test_dbg_port`) y `sim/uarttest`. `tb_lx`
  recibe la línea serie y la guarda en `sim/obj/uart.txt`.

**Controlador de NMI, puerto E5h** (`NMI_PORT_CTRL`; acordado con hww,
1-1-2027). Solo en modo nativo; en modo CPC la NMI de la Magic Sound va directa
a la CPU, como antes. En Aleste LX la NMI es siempre fatal: su rutina enseña la
ficha de error y para.

- `IN A,(E5h)`: causa de la última NMI: 1 de fuera (Magic Sound o depurador), 2
  depth_error, 0 ninguna. `OUT (E5h),A`: la borra y permite otra NMI. Mientras
  haya causa, las demás NMI esperan.
- Cuando la CPU acepta la NMI (salida `nmi_ack_n` de `tv80lx`, antes de guardar
  el PC), la MMU pasa al supervisor y pone su página 0 en C00000h (slot 3, banco
  0; EBh y ECh cambian). El PC va a la pila ya con el mapa del supervisor. El
  banco y el slot de antes se pierden: no se vuelve.
- Si venía del usuario, suma 1 al contador del supervisor. prev_super se guarda
  una sola vez, en ese momento. La salida que estuviera armada se desarma.
- Pruebas: `sim/unit/mmu_native` (`test_nmi_ctrl`) y `sim/v4btest`
  (C03F0E-12). Con la BIOS de hww (79d70a9), `NMITEST --N` en la simulación del
  core completo saca la ficha de error entera por la línea serie (causa 02).

**Prototipo** (`dos/test/sys/systest.asm`, `SYSTEST.COM` en
`sd/LXDOS.DSK`):

| | Usuario | Supervisor |
|---|---|---|
| 7F00h | `OUT (F2h),A` (entra y bloquea) | |
| 7F02h | | `JP k_entry` |

- **Entrada**: el usuario hace `CALL 7F00h`. El núcleo guarda el SP del
  usuario en 4FFEh (`LD (nn),SP`, que no toca los indicadores), usa su propia
  pila debajo (W1) y quita el bloqueo: la llamada corre con interrupciones si
  el usuario las tenía.
- **Vuelta**: `PUSH AF` (el resultado); `OUT (F1h),A` (arma y bloquea; antes
  de la v4a, `OUT (F0h),A`);
  `POP AF`; `LD SP,(4FFEh)`; `RET`. El usuario recibe HL y AF enteros.
- **Interrupciones en modo usuario**: la rutina de 0038h mira si viene del
  usuario sin tocar la pila (`EX AF,AF'` y una variable de contexto, que se
  marca después de armar la salida), guarda su SP con `LD (nn),SP`, usa su
  propia pila y vuelve con la misma salida en el `RET`.

Resultados, iguales en el core (simulación) y en el emulador: 20009 llamadas,
páginas privadas bien (también la pila del usuario). Con las teclas, 8
interrupciones en modo usuario; con el VBlank activo (`VBLANK equ 1`), 103
en el core y 69 en el emulador, todas de vuelta por el `RET`. **427 ciclos por
vuelta del bucle** de llamadas nulas (≈ 24 µs a 18 MHz), contando el
`LD A,n`, el `CALL` y el bucle.

Versiones anteriores: `RST 6` con el formato de un CALLF de MSX costaba 1511
ciclos (leer los 3 bytes de detrás del `RST` de la memoria privada del
usuario). La v3 (salida en el M1 siguiente a `OUT (F0h),A`) daba 380 ciclos,
pero necesitaba un byte de transición igual en los dos mapas, la pila del
usuario en una página compartida y detectar la carrera tras `OUT (F2h),A` por
la dirección de vuelta; con el VBlank activo, en el core la consola dejaba de
dibujar. La v4 (salida en el `RET`, con `DI` en el wrapper y `EI` al volver)
ya funcionaba en el core también con el VBlank (425 ciclos), pero siempre
devolvía al usuario con las interrupciones activas; el bloqueo de la v5 lo
evita.

Pendiente: la variante legacy (`F2xxh`) desde un programa del CPC.

## LX-DOS

Sistema de disco propio del LX, compatible con los programas de CP/M 2.2 y
MSX-DOS 1. La ROM, al arrancar (o con la orden `BOOT` del monitor), busca
`LXDOS.SYS` en la unidad A; si está, lo carga en el slot 3, bancos 20h-21h
(C80000), y `__boot_jump` (`bios/boot.asm`, en la ventana 3) pone los bancos
20h-22h en las ventanas 0-2 y salta a 0000h. Sin disco de sistema queda el
monitor. `sd/LXDOS.DSK` es el disco de arranque, con los programas de prueba
(`README.TXT` del disco los lista); lo monta `make disk`.

`LXDOS.SYS` (`dos/`) se compila aparte y usa los drivers de la ROM por sus
direcciones fijas. Por eso la ROM y el sistema tienen que ser de la misma
compilación: el `Makefile` graba una huella de la ABI (16 bits del CRC de
`bios_abi.asm`) en la ROM (`bios_abi_id`) y en la cabecera de `LXDOS.SYS`
(`LXDS` y la huella en 0007h); si no coinciden, la ROM avisa y se queda en
el monitor en vez de colgarse. Las direcciones: el `Makefile` saca del mapa de
la ROM sus símbolos públicos residentes (ventana 3) a `output/bios_abi.asm`
(`lx/build/bios_abi.asm` en el core). Las dos cosas se compilan juntas.

Mapas de memoria (slot 3):

| | Ventanas 0-2 | Ventana 3 |
|---|---|---|
| ROM (monitor) | bancos 0-2 | drivers (banco 3) |
| LX-DOS | bancos 20h-22h (pila en C000h) | drivers |
| programa .COM | bancos 24h-26h (física C90000) | drivers |

La ventana 3 es la única común, así que allí están las puertas
(`bios/dosgate.asm`): `__dos_exec` (pone el mapa del programa y salta a
0100h), `__dos_bdos_gate` (`CALL 5`), `__dos_bios_gate` (tabla del BIOS de
CP/M), `__dos_isr_gate` (interrupciones con el programa en marcha) y
`__dos_wboot_gate` (fin del programa). El LX-DOS ve la memoria del programa
con la DMA (física = C90000 + dirección).

Página cero del programa: 0000h `JP BF06h` (WBOOT), 0005h `JP BF00h` (BDOS),
0038h a la puerta de interrupciones, FCB en 005Ch y 006Ch, línea de órdenes
en 0080h. La TPA llega a BF00h: `JP __dos_bdos_gate` en BF00h, la tabla del
BIOS de CP/M en BF03h y sus entradas (`LD A,n / JP __dos_bios_gate`) en
BF40h.

Funciones: consola (1, 2, 6, 7, 8, 9, 10, 11), versión (12, CP/M 2.2),
unidades (13, 14, 24, 25, 37), DMA (26), usuario (32) y ficheros por FCB:
abrir (15), cerrar (16), buscar (17, 18, con `?`), borrar (19), leer y
escribir secuencial (20, 21) y aleatorio (33, 34, 40), crear (22),
renombrar (23), tamaño (35) y registro aleatorio (36). El estado del fichero
abierto va en los bytes 16-31 del FCB, en los sitios de MSX-DOS 1 (16-19
tamaño, 25 entrada del directorio, 26-27 primer clúster). BIOS de CP/M:
CONST, CONIN, CONOUT y WBOOT.

Funciones de MSX-DOS 1 (además de las de CP/M): 07h y 08h (entrada sin eco,
como en MSX-DOS; no las de IOBYTE de CP/M), 03h-05h (auxiliar e impresora:
nada), 1Bh (asignación: A sectores por clúster, BC 512, DE clústeres, HL
libres), 26h y 27h (bloques: tamaño de registro en los bytes 14-15 del FCB,
registro aleatorio de 4 bytes en 33-36, HL registros; HL = 0 en 26h fija el
tamaño), 28h (= 40), 2Ah-2Dh (fecha y hora, del reloj MC146818), 2Eh
(verificación) y 2Fh/30h (sectores absolutos: DE sector, H cuántos, L unidad).
Las que devuelven varios registros dejan A, BC, DE y HL en `__dos_ret_*` y la
puerta los carga al volver (`__dos_xret`).

Disco: `fat.c` con `FAT_WRITE` (solo en el LX-DOS) escribe. Un sector en
caché agrupa las escrituras de 128 bytes; la FAT está en memoria y
`fat_sync` (al cerrar, al borrar o renombrar y al acabar un programa) la
escribe en sus dos copias. El driver `fdc` escribe con la orden WRITE DATA
del 765 (`fdc_write_multi`).

Música: el LX-DOS lleva el reproductor de MOD y STM (`src/mod.c`) y dos
funciones propias del BDOS, en números que CP/M y MSX-DOS no usan: `A0h`
(DE = nombre ASCIIZ: lo carga en la física 100000h y lo toca de fondo; DE = 0
la para; A = 0 bien, 1 no está, 2 error de disco, 3 formato, 4 demasiado
grande) y `A1h` (DE = 32 bytes: sonando, posición, posiciones, patrones,
fila, tipo y título). `MODPLAY.COM` (`dos/test/modplay.asm`) las usa:
`MODPLAY fichero` toca y vuelve al DOS con la música sonando, `MODPLAY /S`
la para y `MODPLAY` solo dice qué suena. La música sigue mientras se
ejecutan otros programas (la interrupción del temporizador de la MS2 pasa
por la puerta de interrupciones al mapa del LX-DOS). LXDOS.SYS ocupa ahora
los bancos 20h-22h (hasta 44 KB; la pila va arriba de la ventana 2).

Consola de los programas: además de los controles de CP/M, las secuencias de
escape de la BIOS del MSX (VT52) que usan los programas de MSX-DOS: `ESC Y`
fila columna, `ESC A/B/C/D`, `ESC H`, `ESC E`/`ESC j`, `ESC J`, `ESC K`,
`ESC l`, 0Bh, 0Ch y 1Ch-1Fh; `ESC b/c/x/y` y su parámetro se ignoran. Las
filas cuentan desde la primera de la ventana del LX-DOS (debajo del
título).

Teclado: de EE. UU. o español, según la opción Keyboard del OSD al arrancar;
`KEYB US` / `KEYB ES` lo cambia (en el LX-DOS y en el monitor). El español
lleva AltGr (`@ # | \ [ ] { } ~`), la tecla `< >` y ñ, ç, º, ª, ¡, ¿ en
Windows-1252, como la fuente; sin teclas muertas.

Órdenes del LX-DOS: `A:`, `B:`, `DIR`, `TYPE`, `COPY origen destino`
(destino puede ser `B:`), `DEL` (con comodines), `REN`, `CLS`, `VER`,
`MONITOR`, `HELP` y `nombre [argumentos]` para ejecutar `NOMBRE.COM`. Al
arrancar ejecuta `AUTOEXEC.BAT` si lo hay.

## Mapa de E/S nativo

Puerto `EAh` = página MMIO del supervisor y `FAh` la del usuario (se pueden
leer; antes de la MMU v4a, `F1h`); los puertos `00h-7Fh` acceden a
FF0000 + página × 128 + puerto, con la página del modo en curso. Las direcciones de DMA son físicas (24 bits): C00000-C0FFFF es la imagen de la
BIOS, C40000 la memoria de vídeo del modo 16k1b.

| Página | Dirección | Dispositivo | Fichero |
|---|---|---|---|
| 0 | FF0000-FF001F | PIC | rtl/core/lx/lx_sys.sv |
| 0 | FF0060-FF0061 | Reloj MC146818 (índice, dato) | rtl/core/cpc/rtc146818.sv |
| 2 | FF0100-FF011F | Paleta | (vídeo del LX) |
| 2 | FF0120-FF013F | CRTC | (vídeo del LX) |
| 3 | FF0180-FF01FF | LX-GPU | rtl/core/lx/lx_gpu.sv (y `deps/lx-gpu-rtl` de la BIOS) |
| 6 | FF0300-FF037F | DMA / blitter | rtl/core/lx/lx_dma.sv |
| 7 | FF0380-FF03FF | Magic Sound 2 | rtl/core/lx/lx_ms2.sv |
| 8 | FF0400-FF047F | Teclado | rtl/core/lx/lx_input.sv |
| 9 | FF0480-FF04FF | Disquetera (uPD765) | rtl/core/cpc/u765.sv |

### Temporizador del sistema rev 6 (puertos F4h-F6h)

Diseño de hww (`rtl/core/lx/lx_sys.sv`; aleste-xi-doc, `17-systime-r6`). RT
es un contador libre de 16 bits a 1 MHz (vuelta cada 65,5 ms), y COMPARE un
objetivo absoluto: cuando RT lo alcanza salta la línea 6 del PIC, una sola
vez por cada objetivo escrito. La MMU pasa los puertos F4h-F7h a `lx_sys` en
modo nativo (F7h lee FFh); en legacy no existen.

| Puerto | Lectura | Escritura (solo supervisor) |
|---|---|---|
| F4h | copia RT en la instantánea del modo (supervisor o usuario) y da su byte bajo | byte bajo de COMPARE; abre WINDOW |
| F5h | byte alto de la instantánea del modo | byte alto: escribe COMPARE, ARMED = ENABLE = 1, FIRED = 0, cierra WINDOW |
| F6h | bit 4 FIRED, 3 DUE, 2 WINDOW, 1 ARMED, 0 ENABLE | bit 0 ENABLE |

- **Lectura coherente:** `LD C,0F4h / IN L,(C) / INC C / IN H,(C)`. Cada modo
  tiene su instantánea, así que una rutina de supervisor no estropea el par de
  un programa de usuario. El código de supervisor que comparte la instantánea
  con la rutina del temporizador de la ROM lee el par con `DI`.
- **WINDOW:** entre la escritura de F4h y la de F5h no llega INT al Z80 (el NMI
  sí); se cierra sola a los 32 µs.
- **Objetivo:** como mucho 32767 µs por delante (la comparación es con signo
  de 16 bits). Un objetivo ya pasado salta al escribir F5h.
- **FIRED:** el objetivo pide la interrupción una vez; aunque RT vuelva a pasar
  por él 65,5 ms después, no salta otra vez hasta el siguiente F5h.

Pruebas: `test_timer` en `sim/unit/mmu_native` (el paso de F4h-F7h a
`lx_sys`), `pictest` (abajo) y, en LX-DOS, `TIMTEST` (aleste-xi-bios,
`dos/test/sys/timtest.asm`: ritmo frente al VBlank, instantáneas por modo,
comparador, una sola vez y objetivo pasado).

### PIC v2 (página 0, 00-0C)

Diseño de hww (aleste-xi-doc, `12-pic-r2`), en IM 1 (la CPU va a 0038h). En
el acuse de la interrupción, el core pone VECTOR en el bus (IM 2; FFh = RST
38h en IM 0).

| Puerto | | |
|---|---|---|
| 00 | W (supervisor) | COMMAND: bit 7 = 0: orden en los bits 6-4 y línea en los 3-0 (1 COMPLETE, 2 ENABLE, 3 DISABLE, 4 CLEAR_PENDING, 5 CLEAR_REPEAT, 6 CLEAR_BOTH); bit 7 = 1: prioridad (bits 6-4) de la línea |
| 01 | R | CLAIM: bit 7 válida, bit 6 REPEAT, bits 3-0 línea; la pasa a servicio |
| 02 | RW | VECTOR (escritura solo supervisor) |
| 03/04 | R | PENDING |
| 05/06 | R | REPEAT (otro flanco antes de atenderla) |
| 07/08 | R | IN_SERVICE |
| 09/0A | R | ENABLE |
| 0B/0C | R | pendientes, habilitadas y fuera de servicio (las que piden INT) |

Las líneas se capturan por flanco de subida (aunque estén deshabilitadas).
INT se mantiene mientras haya alguna pendiente, habilitada y fuera de
servicio. CLAIM da la de más prioridad (a igual prioridad, la de número
menor), borra su pendiente y la pone en servicio hasta el COMPLETE.

| Línea | Fuente |
|---|---|
| 0 | STORAGE: disquetera (la INT del uPD765, ver abajo) |
| 1 | DMA_COM: fin de la DMA |
| 2 | VBlank del vídeo nativo |
| 3 | AUDIO: Magic Sound 2 |
| 4 | LEGACY: interrupción del Gate Array (300 Hz) |
| 5 | GPU: la instrucción IRQ de la LX-GPU (hasta leer IRQ_CODE) |
| 6 | SYSTIMER: temporizador (dentro de `lx_sys.sv`) |
| 7 | INPUT: hay eventos de teclado |

La INT de la disquetera (también en el bit PB1 de la PPI, en el modo 520EX)
sigue al uPD765 sin DMA, igual en el core y en el emulador: sube al terminar
una búsqueda (hasta SENSE INTERRUPT STATUS), en la fase de ejecución y en la
de resultado; no mientras recibe el comando ni mientras busca el sector.
Prueba: `FDCINT.COM` (`dos/test/sys/fdcint.asm` de la BIOS).

Diferencia conocida: en el core, la línea 4 (el contador del Gate Array, cada
52 líneas del CRTC del CPC) sigue funcionando en modo nativo; el emulador solo
simula ese CRTC en el modo 520EX, así que en nativo no la levanta. Ni la BIOS
ni el LX-DOS la usan.

### Temporizador (página 0, 40-46)

| Puerto | | |
|---|---|---|
| 40 | RW | bit 0 marcha, bit 1 periódico |
| 41/42 | RW | periodo en µs (0 = 65536) |
| 43/44 | R | cuenta que queda (leer 43 congela 44) |
| 45/46 | R | contador libre de milisegundos |

### Magic Sound 2 (página 7)

Reescrita a partir de la de hww (allí el control pisaba los volúmenes, el paso
se salía del bloque del canal y el mezclador usaba el canal 0 para los cuatro).
Cuatro canales de muestras con signo (8 o 16 bits) leídas por DMA a 48 kHz.

| Puerto | | |
|---|---|---|
| 00 | RW | bit 0 habilita |
| 01/02 | RW | volumen global izquierdo / derecho |
| 03 | R | [3:0] fin de muestra, [7:4] sonando; W 1 = borra el fin |
| 04 | RW | bit 0 IRQ de fin de muestra, bit 1 IRQ del temporizador |
| 05 | R | bit 0 fin, bit 1 temporizador; W 1 = borra |
| 10/11 | RW | periodo del temporizador en muestras (160 = 300 Hz, 960 = 50 Hz) |
| 20-2F … 50-5F | | canales 0-3 |

Canal (+0 a +F): `+0` CTRL (bit 0 suena, 1 bucle, 2 16 bits, 3 IRQ al
terminar), `+1..+3` START, `+4..+6` END (no incluido), `+7..+9` LOOP,
`+A`/`+B` volumen izquierdo/derecho, `+C..+E` paso 8.16 (010000h = 48 kHz),
`+F` estado. El byte alto (+3, +6, +9, +E) aplica el valor.

### Disquetera (página 9)

El mismo uPD765 del modo legacy (puertos FB7E/FB7F y FA7E del CPC), con las
imágenes que se montan en el OSD (Mount Drive A:/B:; las de 720 KB de
MSX-DOS del 520EX, o DSK/EDSK del CPC). Su interrupción va a la línea 0.

| Puerto | | |
|---|---|---|
| 00 | R | registro de estado principal (RQM, DIO, EXM, CB) |
| 01 | RW | datos |
| 02 | W | motor (D0) |

### LX-GPU (página 3)

La GPU de hww ([lx-gpu-rtl](https://github.com/hww/lx-gpu-rtl), submódulo
`deps/lx-gpu-rtl` de la BIOS): un procesador de 16 bits con microcódigo y
cuatro canales de píxeles (16, 8, 4, 2 y 1 bpp). Los píxeles van en el orden
en que los lee el vídeo: los bytes por dirección y, dentro de cada byte,
desde los bits altos (en 8 bpp, el píxel i es el byte i). El núcleo y sus
registros van a 54 MHz, en el bus del Z80; solo la petición al árbitro de la
SDRAM va a 108 MHz (puerto GPU del `memory_arbiter`, el de menos prioridad).

| Puerto | | |
|---|---|---|
| 00-02 | RW | GPU_ADDR: dirección física del paquete [SIZE, START, palabras] |
| 03 | W | COMMAND: 1 START (el cargador de la ROM copia el paquete y salta a START), 2 RESET |
| 04 | R | STATUS: bit 7 parada, bits 6-0 código de error |
| 05 | R | IRQ_CODE: código de la última instrucción IRQ; leerlo reconoce la interrupción (línea 5) |

Pruebas (LX-DOS, `dos/test/gpu` de la BIOS; igual en el emulador): GPUTEST,
GPULOOP, GPUCHW, GPUSPR y GPUIRQ.

### Reloj (página 0, 60h-61h)

El mismo MC146818 del 520EX (el que se pone en hora con la de MiSTer y se
guarda en ALESTE.CMO), por índice y dato como en un PC: 60h índice (0-63),
61h dato. Registros 0 segundos, 2 minutos, 4 horas, 6 día de la semana
(1 = domingo), 7 día, 8 mes, 9 año (en BCD 00-99 = 2000-2099; en binario,
años desde 1980) y 0Bh (bit 2 = binario). Usa la puerta de la RAM del reloj
que también usa la copia de ALESTE.CMO, que tiene preferencia.

### Teclado (página 8)

Cola de 16 eventos del teclado PS/2 (los que manda MiSTer) y lectura directa
de la matriz del 520EX/CPC para juegos.

| Puerto | | |
|---|---|---|
| 00 | R | bit 0 hay eventos, bit 1 se perdieron (se borra al leer) |
| 01 | R | del evento más antiguo: bit 0 pulsada, bit 1 extendida (E0) |
| 02 | R | código PS/2 (juego 2) del evento más antiguo; leerlo lo saca de la cola |
| 03 | RW | bit 0 interrupción mientras haya eventos (línea 7) |
| 10-1A | R | filas 0-10 de la matriz, activo a 0 (la 9 lleva el joystick) |

### DMA / blitter (página 6)

Copia y relleno de rectángulos, byte a byte. Tras cada byte suelta el bus
un ciclo, para que la Magic Sound 2 (que comparte con ella el segundo
maestro) no se quede sin muestras durante una copia larga.

| Puerto | | |
|---|---|---|
| 00 | W | bit 0 arranca, bits 2-1 modo (0 copia, 1 relleno, 2 copia con transparente), bit 3 IRQ al terminar; R bit 0 ocupado |
| 01 | R | bit 0 fin pendiente; W 1 = borra |
| 02-04 | | origen |
| 05-07 | | destino |
| 08/09 | | ancho en bytes |
| 0A/0B | | alto en líneas |
| 0C/0D | | paso de línea del origen (con signo) |
| 0E/0F | | paso de línea del destino |
| 10 | | byte de relleno o color transparente |

### Reloj (página 0, 60h-61h)

El mismo MC146818 del 520EX (el que se pone en hora con la de MiSTer y se
guarda en ALESTE.CMO), por índice y dato como en un PC: 60h índice (0-63),
61h dato. Registros 0 segundos, 2 minutos, 4 horas, 6 día de la semana
(1 = domingo), 7 día, 8 mes, 9 año (en BCD 00-99 = 2000-2099; en binario,
años desde 1980) y 0Bh (bit 2 = binario). Usa la puerta de la RAM del reloj
que también usa la copia de ALESTE.CMO, que tiene preferencia.

### Teclado (página 8)

| Puerto | | |
|---|---|---|
| 00 | R | bit 0 hay eventos, bit 1 la cola se llenó (se borra al leer) |
| 01 | R | del evento más antiguo: bit 0 pulsada, bit 1 extendida (E0) |
| 02 | R | código PS/2 (juego 2) del evento más antiguo; leerlo lo saca de la cola |
| 03 | RW | bit 0 interrupción con eventos (línea 7) |
| 04 | R | bit 0 teclado español elegido en el OSD (Keyboard) |
| 10-1A | R | filas 0-10 de la matriz del 520EX/CPC, activo a 0 (la 9 con el joystick) |

## Pruebas

`sim/tb_lx.sv` (`make ROM=...` en `sim/`) carga la ROM, traza E/S y bus, mide
el audio de la MS2, enseña memoria (`+peek=HEX +peekn=N`), teclea
(`+type=help|`, `_` es el espacio), monta un disco (`+dsk=imagen`; el disco va 3
veces más deprisa que el real salvo con `-DFDC_REAL`), guarda el audio de la MS2 (`+pcm=fichero`, estéreo de 16 bits
a 48 kHz) y vuelca un cuadro. ROMs de prueba en `lx/test/` (pasmo):

| ROM | Resultado en simulación |
|---|---|
| MSXTEST (funciones de MSX-DOS 1) | fecha y hora puestas y leídas, día de la semana, asignación, bloques de 300 × 1 byte con fin de fichero, sector absoluto |
| VIEW, TUNNEL (en `sd/LXDOS.DSK`) | las cuatro imágenes de ejemplo y la demo de la paleta, en el emulador |
| MODPLAY LXDEMO.MOD | carga y toca el MOD de fondo y vuelve al DOS; MODPLAY sin nada dice qué suena |
| ZEXDOC y ZEXALL (`dos/test/zex`, en `sd/LXDOS.DSK`) | arrancan en el LX-DOS (cabecera y primera prueba); completos, en la placa |
| M80 y L80 (de `alestedos-dev.dsk` del 520EX) con `dos/test/TEST.MAC` | `m80 =test`, `l80 test,test/n/e` y `test`: ensambla, enlaza y el TEST.COM nuevo se ejecuta |
| MSXTEST (`dos/test/msxtest.asm`) | fecha y hora del reloj, 1Bh, bloques 26h/27h (escribe 300, lee 500: fin de fichero y 300 leídos, datos iguales) y sector absoluto 2Fh correctos |
| LX-DOS (`sd/LXDOS.DSK`) | arranca; HELLO (consola, BIOS, argumentos) y FILETEST (crear, escribir, cerrar, abrir, leer, renombrar, buscar y borrar) correctos; el disco queda coherente (`+dsk_out=`) |
| BIOS LX | consola, pitido, órdenes tecleadas; PLAY: melodía E4-E4-F4-G4 y bajo C3/G2 en la salida de la MS2 (`+pcm=fichero` guarda el audio) |
| pictest | PIC v2 (CLAIM/COMPLETE) y comparador rearmado cada 1000 µs: 59 interrupciones del temporizador en 60 ms, 4 VBlank |
| ms2test | onda cuadrada a 187,5 Hz, ±4064, 7 fines de muestra y 11 ticks de 300 Hz en 40 ms |
| DIR y MOD SLL1.STM con `mag-player.dsk` (`+dsk=`) | lista los 10 ficheros; carga SLL1.STM (82 KB, 169 sectores) y la toca |
| MOD (`lx/test/LXDEMO.MOD`, de `tools/make_test_mod.py` de la BIOS) | `+mod=` lo carga como el OSD; MOD toca la melodía (E4, F4) y el bajo (C3), con la posición y la fila en la línea de estado |
| dmatest | relleno 8x3, copia 4x2 y copia con transparente correctos, 4 IRQ |
| GPUTEST, GPULOOP, GPUCHW, GPUSPR, GPUIRQ (`dos/test/gpu` de la BIOS) | la LX-GPU: relleno, bucles por hardware, canales en cada formato, sprite (CH0 → CH1), interrupción e IRQ_CODE; todas OK, igual que en el emulador |
| MAG AXELF (`dos/test/mag` de la BIOS, en `sd/LXDOS.DSK`; las cinco canciones en `sd/MAGSONGS.DSK`) | homenaje al MAG del 520EX: título al doble con degradado, estrellas y medidores dibujados por la LX-GPU a 50 cuadros por segundo; igual que en el emulador, y fluido en la placa |

## Pendiente

- Afinación fina de las muestras en el reproductor de MOD y los efectos que faltan
  (E3-E9, EE, 7).
- Teclado español (ahora la tabla es la de EE. UU.).
- IPC (FF0020): en MiSTer el "MCU" podría ser el ARM por hps_io.
