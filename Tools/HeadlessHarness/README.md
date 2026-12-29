# HeadlessHarness

Arnés de depuración sin interfaz gráfica para Sems. Ejecuta el Spectrum 48K
con el mismo núcleo (`VirtualMachine`, `Ula`, `Tape`, `Bus`, `Clock` y
`JMZeta80`) y un bucle de `vm.step()` controlado, sin Cocoa ni audio.

## Requisitos

- Toolchain de Xcode (`xcrun swiftc`, Swift 5).
- El repo anidado `JMZeta80` presente en `JMZeta80/JMZeta80` (ignorado por git).
- `python3`.

## Compilar

```bash
Tools/HeadlessHarness/build.sh
```

Los binarios y módulos quedan en `Tools/HeadlessHarness/.build/` (ignorado por
git):

- `.build/harness`
- `.build/disasm`
- `.build/lib/libSemsCore.dylib`, `.build/lib/libJMZeta80.dylib`

`build.sh` copia las fuentes necesarias a `.build/src` y aplica allí la
instrumentación mínima con `patch_sources.py`:

- expone `VirtualMachine.tape` para poder conectar el callback de eventos;
- desactiva `AudioStreamer` en `Ula` para que no se cree ninguna `AudioQueue`;
- añade `Tape.debugCallback` y logs de bloques/pausas;
- añade `Clock.contentionTCycles` para registrar la contención por instrucción en la traza;
- añade `Cpu.getDebugStatus()` mediante `support/JMZeta80Debug.swift`.

**Las fuentes de producción no se modifican.** Si cambian los anclajes que usa
`patch_sources.py`, el build falla de forma explícita.

## Ejecutar

```bash
Tools/HeadlessHarness/run.sh <tap> [outputTrace] [maxFrames] [ringCapacity]
```

Ejemplo con el test de timings:

```bash
Tools/HeadlessHarness/run.sh \
  /Users/jluis/Desktop/Timing_Tests-48k_v1.0.tap \
  /tmp/timing-trace.txt 6500 131072
```

Por defecto usa:

- salida: `Tools/HeadlessHarness/.build/trace.txt` (y `.mem` con los 64 KB de
  memoria al terminar);
- `maxFrames`: `5000`;
- `ringCapacity`: `131072` instrucciones en el buffer circular.

El arnés arranca la ROM de 48K, espera al BASIC, teclea `LOAD ""` + Enter,
pulsa Play, pulsa una tecla y ejecuta `vm.step()` mientras captura:

- últimas instrucciones antes de parar (`PC`, registros, `frameTCycles`,
  `T-states`, estado de interrupción, `IN`/`OUT`, etc.);
- eventos de cinta: `tape.start/stop`, `tape.readBlock`, `tape.blockDone`,
  `tape.pauseToggle`, `tape.pauseFinished`;
- volcado de pantalla en texto en los eventos de cinta;
- parada automática al llegar a `PC = 0x0000` o al terminar la cinta
  (`150` frames extra), y volcado final de registros/memoria.

La traza contiene la memoria final en `outputTrace.mem` y el volcado de
instrucciones desensambladas usa esa foto.

## Desensamblar memoria

```bash
Tools/HeadlessHarness/disasm.sh <mem-file> <startHex> [endHex]
Tools/HeadlessHarness/disasm.sh .build/trace.txt.mem 0000 0030
```

## Recompilar tras cambios

`run.sh` solo compila si `.build/harness` o `.build/disasm` no existen. Tras
cambiar fuentes del emulador o del propio arnés:

```bash
Tools/HeadlessHarness/build.sh
# o
Tools/HeadlessHarness/run.sh --rebuild <tap> ...
```
