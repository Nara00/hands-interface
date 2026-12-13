# Auditoría de complejidad — 2026-12-08

Pedido que llegó por la sesión `air-control-0c` como instrucción de Matías. Hecha por el dueño técnico del
proyecto, sin revisor externo. **Es una propuesta: no se borró ni se cambió nada.** Matías decide.

Alcance: lo agregado desde `8410e11` (14:10 de hoy) en `apps/AirControlLab` y `swift/ACTrackingCore`.

## Los números

| | A las 14:10 (`8410e11`) | Ahora (`d3b39ba`) |
|---|---|---|
| App (`apps/AirControlLab/Sources`), líneas Swift | 8.775 | 24.394 |
| …de las cuales solo corren con `--selftest` | ~590 | ~7.680 |
| Motor (`swift/ACTrackingCore/Sources`) | 4.235 | 4.718 |
| Tests del motor | 2.366 (29 de interacción) | 3.451 (57 de interacción, 110 en total) |
| Commits | | 40, de los cuales 34 llevan "review" en el título |

Adónde fueron las +15.600 líneas de la app:

| Qué | Líneas | Parte |
|---|---|---|
| Chequeos (código que solo corre en el self-test) | +7.100 | 45 % |
| Demos nuevas: Agua, Instrumento (con su sintetizador y MIDI), Cabeza/ventana | +4.500 | 29 % |
| Demos que ya estaban y crecieron (3D, Board, Paint, Targets, Partículas, menú) | +1.900 | 12 % |
| Núcleo: puntero del Mac, lector de entrada, pipeline, reloj de frames, mezclador, fuentes | +2.100 | 13 % |

Dos cosas que estos números dicen solos:

* Casi la mitad de lo agregado son chequeos, y la mayoría existe para reproducir una secuencia que un revisor
  describió leyendo, no algo que alguien haya visto con la mano.
* En las ocho grabaciones, los 393 pinches salen idénticos antes y después de **todos** los cambios al motor
  desde `374cd45` (lo dice R-9 y lo repite R-10: "a fifth time"). Cinco rondas de cambios al motor no movieron
  nada de lo grabado.
  Tampoco hubo prueba en vivo desde L-2.

Las líneas de cada ítem de abajo son estimaciones mías a partir del tamaño de funciones y archivos (±30 %).

## SACAR

Lógica defensiva para casos que no aparecieron en uso real. Para cada una digo qué queda en su lugar.

| # | Qué | Producción | Chequeos | Por qué sacarla | Qué queda |
|---|---|---|---|---|---|
| 1 | **Puntero del Mac: "¿de quién es este click?"** (`SystemPointer`: registro de cada pulsación, "asentar" la soltada, reintentos con evidencia, espera del eco, "el botón puede estar trabado", cola de pulsaciones diferidas, despedida al salir) | ~280 | ~560 (`RoutingSelfCheck`, el escritorio de mentira) | Se construyó en cuatro rondas contra carreras de eventos que nadie observó: **el puntero nunca corrió en el escritorio real.** Fue bloqueante en las revisiones 08, 09 y 10, cada vez por una secuencia nueva | Bajar y subir el botón, sin más. Soltar al apagar, al salir y al parar. Las paradas de seguridad (Escape, mover el mouse físico). ~250 líneas en total, como a las 14:10 más las paradas |
| 2 | **Cercos (fences) en el lector** (`Input.swift`: qué mano queda "cercada" al cambiar de dueño, hasta cuándo, máscaras de puño/apertura/palma, pose neutral por paquete) | ~200 | ~350 (chequeos 22 a 30 del lector) | Bloqueante en 08, 09 y 10; cada versión del cerco abrió casos nuevos | Una regla de ~15 líneas: al cambiar de pantalla o de consumidor, un pinch que ya estaba hecho no cuenta hasta que se suelte |
| 3 | **Edad exacta de cada evento** (`edgeAge`, `endedAge`, `happenedAt`, hora de la pose congelada) | ~80 | ~110 | Corrige decenas de milisegundos en cuándo se fecha un destello o un acierto; nadie lo percibió ni lo midió con la mano | El evento se fecha con su frame. Se mantiene el punto de presión (ver MANTENER 2) |
| 4 | **Dos teléfonos mandando a la vez** (`HandOwnership` en la red) | ~80 | ~60 | Hay un iPhone | El primero que manda es el que vale |
| 5 | **Dudas de identidad en el motor** (asignaciones plausibles, `doubt`, `rivals`, `paused`, tres identidades, intercambios) | ~200 | ~600 (tests de interacción agregados) | No cambió ningún pinch grabado. Las secuencias son de tres manos o de manos que se cruzan a más de un tamaño de mano por paquete | Vecino más cercano con radio, y ante la duda entre dos manos no se intercambia nada. **Salvedad honesta:** no hay grabaciones de dos manos cruzándose; si aparece en uso, va a pendientes |
| 6 | **Admisión de drawables en la vista 3D** (drawables ajenos, capa reemplazada, contabilidad por disparo, vista sin tamaño) | ~150 | ~140 | Estados de AppKit que solo se alcanzan en una vista sin ventana | "Si la GPU ya tiene dos frames en vuelo, este se saltea" |
| 7 | **Cámara del Mac compartida entre cabeza y manos** (ganchos, `DeviceUse`, ciclo de vida) | ~80 | ~440 (`HeadLifecycleCheck` y chequeos de Head) | El sensor de manos es el iPhone; la cámara del Mac la usa la cabeza | La cabeza abre y cierra la cámara; si se elige la cámara del Mac como fuente de manos, la cabeza se apaga |
| 8 | **Mezclador: épocas de salida, comandos sellados, retiro diferido de sintetizadores, barrera en medio de un callback** | ~150 | ~400 (`SoundChecks`) | Carreras de un reinicio de audio a mitad de un callback de 2,7 ms; nadie las oyó | Limitador, fundido al silenciar, reinicio al cambiar de dispositivo (ver MANTENER 7) |
| 9 | **Salida MIDI** (`MIDIOut.swift` y su cableado) | ~440 | ~350 | El revisor puso "MIDI externo desconectado" como condición en sus cuatro últimos veredictos. **Es una función, no una defensa: sacarla solo si no vas a tocar un DAW con esto** | El instrumento suena con su sintetizador |

Subtotal: ~1.200 líneas de producción (~1.650 con MIDI) y ~2.650 de chequeos (~3.000 con MIDI).

## SIMPLIFICAR

| # | Qué | Hoy | Quedaría | Cómo |
|---|---|---|---|---|
| 1 | **El self-test** (15 chequeos, ~7.680 líneas) | 7.680 | ~2.400 | Dejar lo que detecta una regresión que el usuario sentiría: bordes entregados una vez, click rápido, soltar, mano que se va, agua finita y dentro del tanque, sonido sin picos, cuadros por disparo. Sacar lo que reproduce una secuencia de revisión (lo de SACAR) y los chequeos de chequeos |
| 2 | `InputSelfCheck` (49 casos) | 825 | ~250 | Quedan los ~15 de entrega de bordes y de fuente que se corta |
| 3 | `InstrumentSelfCheck` | 920 | ~200 | Sin huecos, renovaciones ni MIDI |
| 4 | `WaterSelfCheck` | 787 | ~250 | Finito, dentro del tanque, reposo, costo de GPU. Sin auditorías de penetración ni cadencia |
| 5 | Chequeos dentro de `HandMenu`, `SceneDemos`, `BoardDemo`, `PaintDemo`, `TargetsDemo`, `ParticlesSelfCheck` | ~2.630 | ~800 | Uno por comportamiento que se ve |
| 6 | Agua: gobernador de tiempo real e historial por ranura | ~175 | ~60 | Tope fijo de subpasos por cuadro |
| 7 | Instrumento: huecos, renovaciones con fecha, nota en vuelo | ~100 | ~30 | Si la mano falta más de un momento, la nota se apaga |
| 8 | Menú: confirmación de giro, congelado y descongelado | ~80 | ~30 | La palma arriba abre, la palma abajo cierra, con un retardo |
| 9 | `apps/AirControlLab/README.md`, sección del puntero | larga | corta | Describir lo que queda después de SACAR 1 |

Con SACAR y SIMPLIFICAR completos: la app pasaría de ~24.400 a ~17.900 líneas (~17.400 sin MIDI), de las
cuales ~2.400 de chequeos; el motor de 4.718 a ~4.500 y sus tests de 3.451 a ~2.850. La app sigue siendo el
doble que a las 14:10 porque las demos nuevas se quedan (los ítems 2 a 5 de SIMPLIFICAR son el detalle del 1).

## MANTENER

Cada una con la falla real que evita.

| # | Qué | Qué falla evita |
|---|---|---|
| 1 | **Regla de pinch v2** (`PinchTrigger`: permanencia, pinch provisional, puño que no es pinch, tramo limpio para soltar) y sus 35 tests | Lo que pediste con la mano: que el puño cerrado no cuente como pinch y que suelte con precisión |
| 2 | **Punto de presión y filtro del puntero** (el click cae donde estaba el puntero antes de cerrar los dedos; Kalman, quieto en reposo, lectura adelantada P-2, altura sin inclinación) | Temblor visible, click que se corre al pinchar, retraso al mover lento |
| 3 | **Un solo reloj por refresco** (`FrameClock`: la demo avanza y se dibuja en el mismo disparo) y la resolución 3D que sigue a la GPU | Los cuadros perdidos y el lag al pinchar que reportaste |
| 4 | **Entrega de bordes** (un pinch que empieza y termina entre dos cuadros igual llega, una sola vez) | Clicks rápidos que se pierden o se duplican |
| 5 | **Fin de un agarre cuando la mano sale de cuadro, cuando no se ven los dedos y cuando el teléfono deja de mandar** | Objetos que quedan pegados a una mano que ya no está; lanzamientos fantasma |
| 6 | **Paradas de seguridad del puntero del Mac** (Escape, mouse físico, soltar el botón al apagar) | Un botón trabado o un puntero que no te devuelve el control. Es lo único de esa zona que no depende de adivinar |
| 7 | **Limitador de audio, fundido al silenciar, reinicio al cambiar de dispositivo** | Un pico fuerte en los parlantes o en los AirPods; chasquidos |
| 8 | **Lanzamientos por ventana de velocidad** (T-2) | Que el objeto salga para otro lado que el gesto |
| 9 | **Menú de palma arriba con ticks, reinicio fácil, demos en X/Y/Z** | Son los pedidos de tu prueba |
| 10 | **Paridad de repetición sobre las ocho grabaciones** (los 393 pinches) y los tests del motor de pinch y filtro | Es lo único que hoy detecta una regresión real del tracking |
| 11 | **El ledger y el banco de pruebas** | Saber qué se midió y qué no |

## Lo que de verdad mejora el producto

Lo que se siente con la mano, en orden. Nada de esto salió de una revisión.

1. **Media hora en vivo con el teléfono.** No hay prueba con la mano desde L-2 y todo lo de arriba se ordena
   con lo que se sienta ahí. Lo primero.
2. **Calor del teléfono.** Llegó a estado térmico "serious" a los 7 minutos (L-2). El prompt de investigación
   `09-sustained-240fps-without-overheating` quedó sin correr. Sin esto no hay demo de más de 7 minutos.
3. **Pinch falso a 1 cm.** El único error del pinch que las reglas no arreglan. La investigación 01 propone un
   clasificador de contacto sobre recortes de las yemas; el camino crítico son datos etiquetados propios.
4. **El índice tapado por el pulgar.** Filtro que sabe cuándo la punta no se ve y la sostiene en el marco de
   la mano (investigación 04). Es chico y ataca pinches perdidos.
5. **Cuadros salteados en las pantallas 2D.** Medido hoy: hasta 1,6 % de los disparos llegan un refresco
   tarde, con mucha variación entre corridas e igual con el build anterior (R-10). Hipótesis de una línea sin probar: el reloj pide "mínimo 60"
   cuadros y el sistema puede entregar uno a 60.
6. **Latencia de punta a punta, medida en vivo.** Es el número que define "se siente como Vision Pro".
7. **Temblor en reposo contra precisión.** Se afina con la mano, no leyendo.
8. **El puntero del Mac en el escritorio real**, primero solo moviendo. Recién ahí se sabe qué protección
   hace falta.
9. **Los sonidos nuevos, a oído.**

## Regla de ahora en más

* No más revisiones externas encadenadas. Como mucho una puntual, cuando Matías la pida.
* Un hallazgo que no se ve en uso real va a "pendientes conocidos", no a un arreglo inmediato.
* Los pendientes conocidos de hoy son la lista "Accepted, not done" de R-10 en `docs/experiments/LEDGER.md`.

## Lo que se hizo (2026-12-08, noche)

Matías: "usá tu criterio para sacar lo que vos consideres". Hecho en `b892ff5`, `003ecb6` y `5e9d6e7`,
verificados juntos en un árbol limpio (110 tests del motor, 15 chequeos en las ocho grabaciones, los mismos
eventos entregados que antes). **Ninguna demo perdió nada.**

| Qué | Antes | Ahora |
|---|---|---|
| App, líneas Swift | 24.394 | 18.353 |
| …de las cuales solo corren en el self-test | ~7.680 | ~2.870 |
| Puntero del Mac (`SystemPointer.swift`) | 719 | 380 |
| Salida MIDI | 380 + lo suyo en el instrumento | no existe |
| Cabeza (`Head/`), con la regla "la cámara del Mac es de la cabeza o de las manos, no de las dos" | 1.564 | 902 |

Lo que **no** saqué aunque la propuesta lo listaba, y por qué:

* **Cercos del lector y edad de los eventos (SACAR 2 y 3), dudas de identidad del motor (SACAR 5).** Están en
  el camino por el que pasa la entrada de todas las demos, funcionan y están comprobados contra las
  grabaciones. Reemplazarlos la noche antes de la primera prueba en vivo en un día es riesgo sin nada que la
  mano vaya a sentir. Se quedan con sus chequeos, y se revisan después de esa prueba. Para el motor, además,
  falta una grabación de dos manos cruzándose con la que comprobar un reemplazo.
* **Dueño de la red (SACAR 4).** Cubre un caso que sí pasa: el teléfono reconecta cada vez que se reinicia el
  stream. Son 41 líneas. Se fue solo su chequeo.
* **Admisión de drawables y mezclador (SACAR 6 y 8), gobernador del agua, huecos del instrumento, confirmación
  del menú (SIMPLIFICAR 6 a 8).** El código de producción quedó igual: en la ventana no mostraba cuadros
  tardíos en 3D y el audio es código de tiempo real que funciona. Se fueron sus chequeos de secuencias y los
  ganchos que existían para ellos.

Queda pendiente: una corrida de 12 s en la ventana de Agua y de Partículas (sus caminos de cuadro perdieron
ganchos de prueba, no comportamiento), y la prueba en vivo.

