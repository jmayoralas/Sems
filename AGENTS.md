# AGENTS.md — Sems + JMZeta80

Guía para agentes de código que trabajen en este repositorio. Léela completa antes de tocar nada.

## Qué es esto

- **Sems**: emulador ZX Spectrum 48K para macOS (Swift). Proyecto original de José Luis Fernández-Mayoralas (jmayoralas), 2016-2018.
- **JMZeta80**: framework/microprocesador Z80 usado por Sems. Vive anidado como **paquete SwiftPM local**, no como submódulo ni vendorizado.

## Layout del repositorio

- `/Users/jluis/agent/Sems` = raíz git del repo **Sems**.
- `Sems/JMZeta80/` = repo git **independiente** anidado, ignorado por el `.gitignore` de Sems (decisión del usuario). Se edita y se commitea por separado.
- `HANDOFF.md` también ignorado (notas de sesión, no del proyecto).
- Ambos repos trabajan directamente sobre `develop` (`master` intacto). No crear ramas salvo que el usuario lo pida expresamente.
- **Nada pusheado.** Ver regla de flujo más abajo.

## Toolchain

- Xcode 26.5 (Build 17F42) activo en `xcode-select`; macOS 26.7.x, x86_64 (Hackintosh).
- **Modo Swift 5** (decisión del usuario; Swift 6 aplazado). Manifiestos con tools 5.9 → modo 5 es el default.
- Deployment target: **macOS 13.0**. Firma: solo local ad hoc (`CODE_SIGN_IDENTITY = "-"`, sin team). Sandbox mantenido.

## Build y verificación

```bash
# App completa (desde la raíz de Sems):
xcodebuild -scheme Sems build
# → ~/Library/Developer/Xcode/DerivedData/Sems-dcrcosbhccninnbgpfpcraycrglu/Build/Products/Release/Sems.app

# Test de la app (testScreenTiming):
xcodebuild -scheme Sems test

# Suite Z80 (122 tests) — requiere el toolchain de Xcode (el CLT solo no trae XCTest):
cd JMZeta80 && swift test
```

Criterio de "verificado" tras cualquier cambio: `swift test` 122/122 verdes **y** `xcodebuild -scheme Sems build` → BUILD SUCCEEDED.

## Flujo de trabajo obligatorio (impuesto por el usuario)

1. **Revisar la memoria Engram lo primero**, antes de empezar o retomar cualquier trabajo (`mem_context` y, si hace falta, `mem_search`), para recuperar referencias de trabajos anteriores. Todo va bajo el proyecto **'sems'** (`expected_project: "sems"`). La observación canónica es **#17** (topic `project/sems-emulator-retoma`); actualizar con `mem_update` por ID, no duplicar.
2. **Conversar en español**; código, rutas y comandos se citan tal cual.
3. **Ir despacio: PREGUNTAR (question tool) antes de acometer cada tarea.** No asumir.
4. **Nada de `git push` sin permiso explícito.** Los commits locales van directamente a `develop` (en Sems y en JMZeta80), sin crear rama salvo que el usuario lo pida. Los merges con `--no-ff` a `develop` se mantienen cuando sí se trabaja en una rama. Los cambios de versión van en su propio commit (`Bumps version to X.Y.Z`) cuando así se pida.

## Herramienta de depuración headless (`Tools/HeadlessHarness`)

Arnés sin UI para reproducir y depurar fallos de CPU/cinta/timings con `vm.step()` controlado. Requiere el repo anidado `JMZeta80` y `python3`; no modifica las fuentes de producción (copia a `.build/src` y aplica instrumentación temporal con `patch_sources.py`).

```bash
# Compilar (harness + disasm + librerías en Tools/HeadlessHarness/.build/)
Tools/HeadlessHarness/build.sh

# Ejecutar un .tap: genera traza (.txt) y volcado de memoria (.txt.mem)
Tools/HeadlessHarness/run.sh <tap> [outputTrace] [maxFrames] [ringCapacity]
# Ejemplo:
Tools/HeadlessHarness/run.sh \
  /Users/jluis/Desktop/Timing_Tests-48k_v1.0.tap \
  /tmp/timing-trace.txt 6500 131072

# Desensamblar una zona del volcado de memoria
Tools/HeadlessHarness/disasm.sh <mem-file> <startHex> [endHex]
```

- Por defecto: salida `Tools/HeadlessHarness/.build/trace.txt`, `maxFrames=5000`, `ringCapacity=131072`; `.build/` está ignorado por git.
- La traza incluye buffer circular de instrucciones, registros/T-states/estado de interrupción, eventos de cinta (`tape.readBlock`, `tape.blockDone`, pausas), pantalla en texto y parada al llegar a `PC=0x0000` o al terminar la cinta.
- Tras cambiar fuentes del emulador o del arnés, recompilar con `build.sh` o `run.sh --rebuild ...`. Si `patch_sources.py` no encuentra un anclaje, falla explícitamente: actualizar el parche.
- Documentación completa en `Tools/HeadlessHarness/README.md`.

## Notas de arquitectura

- **Wiring del paquete**: `Sems.xcodeproj` usa `XCLocalSwiftPackageReference` (relativePath `JMZeta80`). JMZeta80 se enlaza **estático** via SwiftPM (no hace falta Embed Frameworks). `PBXProject` REQUIERE `packageReferences` o Xcode ignora el paquete en silencio ("Missing package product"). Las dependencias de producto locales NO llevan atributo `package`.
- **Timing (auditado y cerrado 2026-12-19)**: ventana de contención `[14335, 57343)` (`Timings48k.swift`), patrón por línea `[6,5,4,3,2,1,0,0]` ×16 + 96 ciclos libres. Coincide **ciclo a ciclo** con la referencia 48K de World of Spectrum, incluidas sus anotaciones de puntos de delay por instrucción (`pc:4, hl:3, hl:1, hl(write):3` para RMW; el punto `hl:1` intermedio ES hardware real según la corrección documentada de WOS). `applyIOContention` es la transcripción literal de la tabla WOS "Contended Input/Output" (`N:1 C:3`, `C:1 C:3`, `C:1×4`, `N:4`).
- **La suite Z80 (122 tests) fija los T-counts base** del modelo (su `TestBus`+`Clock` no modelan contención). Cualquier cambio del modelo de timing exige decidir con el usuario si actualizar expects.
- **Desviaciones aceptadas documentalmente** (no "bugs" — decisiones del autor):
  - `Tape.step` sustrae `contentionTCycles` del reloj global mientras `isPlaying`: cinta Y timing de pantalla ignoran contención durante la carga de cinta.
  - Floating bus `[14339, 57344)` con tabla de 4 slots por grupo de 8T: modelo empírico del autor, WOS solo lo documenta cualitativamente.
  - WOS advierte que las máquinas físicas varían ±1 T-state entre sí: la perfección T-state exacta excede la variación real de hardware.

## Mapa Z80 — trampas verificadas (no fiarse de la memoria)

- **Modos de interrupción**: IM 0 = `ED 46`, IM 1 = `ED 56`, IM 2 = `ED 5E` (¡NO 4E/56!). `ED 4E` y `ED 6E` son equivalentes **no documentados** de IM 0 (corregidos en el modelo, commit `57ac026`).
- **JP (IX)/(IY)** = `DD E9`/`FD E9` (8T), implementados en la tabla XX vía sustitución HL↔IX/IY (no existen en la tabla ED). `ED 66` = duplicado no documentado de IM 0.
- **JP (HL)** = 4T. **RLC (HL)** = 15T base; la variante indexada `RLC (IX+d)` = 23T (no confundir).
- Tabla CB: `0x34`/`0x35` = SLL h/l (no documentados); INC (HL)/DEC (HL) son `0x34`/`0x35` de la tabla **principal**.

## Gotchas de código

- `UTType(filenameExtension:)` es failable en SDK 26.5 → usar `compactMap`, nunca force-unwrap.
- `swiftLanguageVersions` ya no existe en manifiestos SwiftPM 6.3 (el manifest falla si se usa).
- ROM: `NSDataAsset(name: "Rom48k")!` force-unwrap en runtime — la ROM vive en `Sems/Sems/Assets.xcassets/Rom48k.dataset/48.rom` (16 KB). Un `.app` armado a mano sin `Assets.car` (actool) crashea; usar `xcodebuild -scheme Sems build`.
- `IoBus.swift` es código muerto (compila, nunca se instancia).
- Ruido benigno en logs: `linkd.autoShortcut` 4097, `appintentsmetadataprocessor`, y warnings `ld` de XCTest (macOS 14+) vs deployment 13.0 en el bundle de tests.

## Estado actual (2026-12-20)

- Tareas 1-4 de la migración **completadas y verificadas** (SwiftPM, wiring Xcode, warnings, layout git). Smoke test del usuario OK: Green Beret sin flicker, Aqua Plane alineado.
- Auditoría de timings (tarea 6) **cerrada**: el modelo es fiel al hardware documentado; único fix aplicado: ED 4E/6E → `im 0` (`57ac026`) + comentario `DataBus` 4→3 (`b2968be`).
- Arnés de depuración headless: **persistente en el repo** en `Tools/HeadlessHarness/` (ver sección propia). Sustituye al antiguo arnés temporal `sems-setup/harness`. Referencias de timings (WOS 48K, grauw) siguen en temp y se redescargan de `worldofspectrum.org/faq/reference/48kreference.htm` y `map.grauw.nl/resources/z80instr.php`.
- Corregido el reinicio al cargar `Timing_Tests-48k_v1.0.tap`: `Tape.pause` alternaba el nivel de cinta en cada instrucción durante la pausa; ahora emite una sola transición (`pauseEdgeEmitted`). Versión en `Sems/Info.plist`: `2.3.1` (build `0`).
- Pendientes sin decisión del usuario: copiar `Sems.app` a `/Applications` (oferta), y push (requiere permiso explícito).