#!/usr/bin/env python3
# Comprueba lo que ha salido por la linea serie con uarttest.rom
import sys
d = open(sys.argv[1], 'rb').read()
assert d.startswith(b'E4h OK\r\n'), d[:16]
assert d.endswith(b'END'), d[-16:]
s = d[8:-3]
bad = [i for i, c in enumerate(s) if c != 0x30 + (i & 63)]
assert not bad, 'serie rota en %d' % bad[0]
print('OK: %d caracteres seguidos, ninguno perdido' % len(s))
