# Air Control: cómo mantener el iPhone en nominal/fair durante una hora a 240 fps

**Respuesta corta:** no hay evidencia publicada de que un iPhone sostenga 240 fps + dos modelos por frame + Wi‑Fi a 240 paquetes/s durante una hora sin pasar a serious; lo que sí está documentado es que la palanca más fuerte es bajar la frecuencia de cuadro (Apple: "this will always help system pressure"), así que el camino viable es un pipeline adaptativo que corra a 240 fps solo cuando hace falta (mano moviéndose o pinch inminente) y que en el resto del tiempo baje a 30–120 fps, corra el detector de palma solo cuando se pierde el tracking, apague todo lo que no es landmarks (preview JPEG, pantalla, estabilización, HDR) y reaccione a `systemPressureState` desde fair, no desde serious.

## TL;DR

- **Lo documentado:** Apple dice que bajar el frame rate es "the quickest and easiest way" de aliviar la presión del sistema y que cambiar `activeVideoMinFrameDuration` dentro del mismo formato tiene efecto "immediately without disrupting preview", mientras que cambiar `activeFormat` es una "topology change" con "lengthy reconfiguration". MediaPipe está diseñado para correr el detector de palma solo en el primer frame o cuando se pierde la mano, no en cada frame.\[1\]
- **Lo que inferimos de tus números:** 5 % de batería en 700 s equivale a unos 3–4,5 W sostenidos (según la capacidad de tu modelo), demasiado para un teléfono boca abajo sobre un escritorio. Para quedarte en nominal/fair una hora tenés que bajar el promedio de forma sustancial, y eso solo se logra reduciendo frames procesados y llamadas al Neural Engine, no con ajustes finos.
- **Qué hacer primero:** (1) telemetría + escalera de degradación atada a `systemPressureState`/`thermalState`; (2) detector solo al perder tracking; (3) pantalla negra al mínimo de brillo y preview JPEG apagado; (4) 30 fps sin mano en cuadro y 240 fps solo en movimiento rápido o cerca de un pinch, siempre dentro del mismo formato de 240 fps.

## Hallazgos clave

1. **El frame rate es la palanca principal y Apple la recomienda explícitamente.** En WWDC21 ("What's new in camera capture") Apple dice: "Lower the capture frame rate; this will always help system pressure" y aclara que "AVCaptureSession never frame rate throttles on your behalf".\[2\] En WWDC19 (sesión 225/249) agrega que es "the quickest and easiest way… Immediately, that will relieve system pressure".\[3\]\[4\] En WWDC26 (sesión 303) repite: "As the system pressure state increases, consider reducing the capture device's frame rate, or throttling any use of the GPU or Apple Neural Engine, or minimizing UI work."\[5\]
2. **Cambiar el frame rate dentro de un formato es instantáneo; cambiar de formato no.** El header de `AVCaptureDeviceInput.videoMinFrameDurationOverride` dice que los cambios a `activeVideoMinFrameDuration` "take effect immediately without disrupting preview".\[6\] Un Media Engineer de Apple en los Developer Forums describe un cambio de `activeFormat` como "a topology change, since it has ripple effects in the capture outputs",\[7\] y el SDK de Xcode 26 habla de "a lengthy reconfiguration of the receiver, similar to setting AVCaptureDevice/activeFormat or AVCaptureSession/sessionPreset".\[8\] No encontré ninguna medición publicada en ms del corte que produce un cambio de formato: hay que medirlo.
3. **Mantener un formato de 240 fps y correrlo a 30 no libera el presupuesto de hardware.** Apple (WWDC19‑249): "if you have a 120 FPS format and you say, 'Set the active format to 60,' you still have to pay the cost for a 120, not 60". Para eso existe `videoMinFrameDurationOverride` ("you only pay the hardware cost for 30"),\[9\] pero solo se cambia dentro de `beginConfiguration`/`commitConfiguration`, o sea, es una reconfiguración y no un ajuste en caliente.\[6\]
4. **Los formatos binned son mucho más baratos.** Apple (WWDC19): binned es "a little bit lower quality but way lower in power",\[3\]\[9\] y en WWDC26 "Binned formats use less hardware bandwidth since these formats group pixels".\[5\] Ya estás en 1920x1080 binned, lo cual está bien.
5. **El sensor no es proporcional en energía.** El trabajo de origen (LiKamWa et al., MobiSys 2013) mostró que "modern image sensors are not energy-proportional" y que bajar el frame rate es la mayor oportunidad, pero también que la energía por frame sube cuando baja el frame rate porque domina la potencia en reposo.\[10\]\[11\] Conclusión práctica: pasar de 240 a 30 fps no ahorra 87 % de la potencia del sensor, aunque sí ahorra casi todo lo de aguas abajo (ANE, copias, red).
6. **El Neural Engine es la unidad correcta, pero las llamadas chicas son ineficientes.** Mediciones en Macs M‑series (arXiv 2606.22283, no iPhone) dan al ANE 2 a 14,5 veces la eficiencia energética de la GPU;\[12\]\[13\] un loop de llamadas individuales chicas consume unos 755 mW, "about half the hot-loop figure, because a single small call leaves the engine idle for most of the dispatch window".\[12\]\[14\] Eso sugiere que en modelos chicos el costo lo domina el despacho, no el cómputo.
7. **Wi‑Fi a 240 paquetes/s impide que la radio duerma.** Saha et al. ("Power-Throughput Tradeoffs of 802.11n/ac in Smartphones", U. at Buffalo, INFOCOM 2015) midieron en 4 teléfonos que "power consumption in PSM is very low for all phones (8-26 mW)", mientras que "the idle power consumption is much higher, in the range of 164-827 mW". A 240 paquetes/s (uno cada 4,2 ms) la radio no tiene tiempo de dormir entre paquetes. El cable USB vía `usbmuxd` (librería PeerTalk) es una vía usada por apps aprobadas en el App Store.\[15\]
8. **La pantalla OLED negra casi no consume.** DisplayMate midió que "An entirely Black OLED Screen uses 0 watts of Display Power" y que un iPhone X a 50 % de nivel de imagen promedio y 700 cd/m² consume 1,75 W.\[16\] Como el teléfono está boca abajo (cámaras traseras hacia arriba), la pantalla no aporta nada al usuario.

## Detalles

### 1. De dónde sale el calor

**Documentado:**
- **Sensor + ISP:** Apple modela el costo de captura como "hardware cost" (número de cámaras, resolución del formato, frame rate máximo del formato, binned o no) y "system pressure cost" (temperatura del sistema, demanda de potencia pico, temperatura del módulo de profundidad/proyector IR).\[5\]\[17\] Según WWDC19‑249, un `systemPressureCost` menor a 1 corre indefinidamente, entre 1 y 2 aguanta unos 15 minutos y entre 2 y 3 unos 10 minutos.\[9\]
- **EDR/"video HDR":** Apple explicó en WWDC21 que EDR "essentially doubles the capture frame rate"; a 30 fps nominales "EDR video is actually running the camera at 60 frames a second", y viene activado por defecto (`automaticallyAdjustsVideoHDREnabled = true`).\[2\]
- **Neural Engine vs GPU/CPU:** ver hallazgo 6. En un ResNet‑18 en Mac, el ANE gastó 2,34 mJ por inferencia contra 21,8 mJ de la GPU (torch‑MPS fp16) y 106 mJ de la CPU fp32 (ANEForge, arXiv 2606.17090).\[18\]
- **Pantalla:** OLED negra ≈ 0 W de display; con contenido típico a brillo alto, entre 1,75 y 2,2 W (DisplayMate, iPhone X/XS Max).\[16\]
- **Wi‑Fi:** el estudio de la U. de Buffalo (ICDCS 2014) midió entre 240 y 795 mW de potencia Wi‑Fi activa en smartphones, con una mediana de 434 mW.\[19\] El survey "Wi-Fi: Twenty-Five Years and Counting" (arXiv 2507.09613) estima que la placa 802.11 representa entre el 3 y el 10 % del consumo total de un smartphone, pero Saha et al. (INFOCOM 2015) escriben que las radios "can account for up to 50% of the total power budget under typical use"; el peso real depende mucho de la carga, así que tomalo como rango amplio.

**No encontré:** cifras por componente para un iPhone reciente (sensor a 240 fps, ISP, ANE en iPhone, Wi‑Fi del iPhone). Apple no las publica, y las cifras que circulan en blogs, como un supuesto "techo térmico de 1,8 W para la cámara", no tienen método verificable.\[20\] No las uses.

**Inferencia sobre tu sesión:** 5 % en 700 s equivale a unos 26 % por hora. Con una batería de 13–17 Wh eso da unos 3,3–4,4 W promedio. A ojo, en tu pipeline el reparto probable es: captura + ISP a 240 fps (grande y fijo), dos llamadas al ANE por frame = 480 despachos/s (grande y evitable), copias/crops en CPU y JPEG a 14 Hz (medio), Wi‑Fi siempre activo (medio), pantalla encendida (de casi nada a más de 1 W según contenido y brillo).

### 2. Ajustes de captura que cambian la potencia

| Ajuste | Qué hace | Evidencia |
|---|---|---|
| Formato binned 1080p | Menos ancho de banda de lectura e ISP | Apple WWDC19/WWDC26 (documentado) |
| 120 vs 240 fps | Mitad de frames río abajo; menos lectura | Apple: bajar fps "always help[s]" (documentado); magnitud en iPhone: sin datos |
| `videoMinFrameDurationOverride` | Baja el costo de hardware asignado al tope que prometés | Header/WWDC19 (documentado); ahorro en batería: no documentado |
| Video HDR/EDR off | Evita duplicar el ritmo interno del sensor donde EDR aplica | WWDC21 (documentado); si aplica a formatos de 240 fps: verificalo con `isVideoHDRSupported` |
| Estabilización off | Evita el warp y el buffer extra | Inferencia (no hay cifra publicada) |
| Corrección de distorsión geométrica off (0,5x) | Evita el remapeo del ultra gran angular | Inferencia; además cambia la geometría que ve tu modelo |
| Foco bloqueado (`setFocusModeLocked`) | Evita el trabajo del actuador y la búsqueda de foco | Inferencia; efecto chico |
| Exposición/ISO fijos | Estabilidad de imagen; efecto en potencia no medido | Sin evidencia de ahorro |
| Pixel format nativo 420f | Evita conversiones a BGRA | Inferencia, práctica estándar |
| Multi‑cam, TrueDepth, LiDAR | No los uses: suman hardware cost y presión (el proyector IR es un factor propio) | Apple WWDC19 (documentado) |

### 3. Estrategias adaptativas

- **Bajar fps sin mano en cuadro:** mantené el formato de 240 fps y bajá `activeVideoMinFrameDuration` a 1/30. Según Apple el cambio es inmediato y sin cortar la preview.\[2\] Al detectar mano, volvé a 1/240. Costo: la entrada de la mano se ve a 30 fps durante uno o dos frames (unos 33–66 ms) más el tiempo del detector. Con `didDrop` y timestamps podés medir el tiempo real hasta el primer frame a 240.
- **Frecuencia según el movimiento (inferencia):** tu jitter quieto es una oscilación de 1–4 Hz, no ruido rápido; para una mano quieta, 60–120 fps sobran. Subí a 240 solo si la velocidad de la mano supera un umbral o si la distancia pulgar‑índice entra en la zona de pinch (0,15–0,25 tamaños de mano). Ojo: justamente ahí es donde hoy confundís pinch real con gap de 1 cm, así que no bajes el fps en esa zona.
- **No cambiar `activeFormat` durante la interacción:** es una reconfiguración larga. Si decidís operar siempre a 120 o menos, elegí el formato una vez al arrancar, o usá el override dentro de una configuración, y medí el corte.
- **Detector menos seguido:** MediaPipe Hands "the detector is only applied on the first frame or when the hand prediction indicates that the hand is lost"; la guía del Hand Landmarker dice que en modo video "uses the bounding box defined by the hand landmarks model in one frame to localize the region of hands for subsequent frames".\[1\]\[21\] Si hoy corrés detector + landmarks en todos los frames, al implementar esto pasás de 480 a unas 240 llamadas al ANE por segundo en régimen.
- **Saltear frames que no cambiaron:** sin evidencia publicada de ahorro en este pipeline. Como inferencia, solo vale para una mano quieta y fuera de la zona de pinch, y se reemplaza mejor con la frecuencia por movimiento.
- **Reaccionar antes del throttling:** observá `AVCaptureDevice.systemPressureState` (KVO, con `.initial`)\[22\]\[23\] y `ProcessInfo.thermalStateDidChangeNotification`. Apple documenta que en serious "Reduce usage of resources that generate heat and consume battery… Reduce the target framerate", y que en critical hay que "stop using peripherals such as the camera".\[24\]\[25\] Para la captura: fair = "slightly elevated", serious = "capture performance may be impacted", y en shutdown la sesión se detiene sola.\[2\]\[26\] Desde iOS 26/27 `AVCaptureSession.hardwareCost` está en la sesión simple; chequealo después de `commitConfiguration` (≤ 1,0).\[23\]\[27\]

### 4. Neural Engine

- **ANE sobre GPU/CPU:** la evidencia (todo en Macs M‑series, no iPhone) es consistente: entre 2 y 14,5 veces más eficiente que la GPU (arXiv 2606.22283)\[12\] y unas 9 veces menos energía por inferencia que la GPU en ResNet‑18 (ANEForge).\[18\]\[28\] En iPhone no hay mediciones publicadas de potencia por inferencia: el paper "LLM Inference at the Edge" (arXiv 2603.23640, marzo 2026, iPhone 16 Pro vía MLX en GPU) aclara que "iOS does not expose per-component power draw to third-party applications, so battery state-of-charge is used as the sole energy proxy."
- **Batch vs secuencial:** el loop de llamadas individuales chicas deja al ANE ocioso la mayor parte de la ventana de despacho (unos 755 mW contra unos 1,48 W del hot loop),\[12\] y Manjeet Singh (maderix, "Inside the M4 Apple Neural Engine, Part 2", febrero 2026, M4 Mac mini) midió que "For small operations, CoreML adds 2-4× overhead", con un despacho XPC+IOKit de unos 0,095 ms. Inferencia: juntar las dos manos en una sola llamada con batch=2, o fusionar los dos modelos en uno, reduce despachos y probablemente energía. Hay que medirlo.
- **Cuantización:** en Mac, pesos más angostos bajan la energía por inferencia aunque la potencia instantánea casi no cambie (2,06–2,59 W entre fp16/int8/int4 en una matmul limitada por ancho de banda).\[12\] Un caso con palettización W8 bajó de 0,154 a 0,134 J por decisión (−13 %).\[29\] En modelos tan chicos como los de MediaPipe es probable que el ahorro sea chico, porque los pesos ya entran en caché (inferencia).
- **Tamaño del modelo:** usar la variante "lite" del landmark model (si la precisión de pinch lo tolera) reduce cómputo, pero por tus límites conocidos (pinch vs gap de 1 cm) yo no sacrificaría precisión del landmark antes de agotar las otras palancas.

### 5. Transporte

- **Wi‑Fi:** a 240 paquetes/s la radio queda en modo activo continuo. Batchear dos frames por paquete suma unos 4 ms de latencia y no deja dormir a la radio (sigue a 120 Hz), así que el ahorro esperado es chico (inferencia). Apple recomienda batchear para que la radio quede ociosa, pero esa guía apunta a transferencias, no a streaming de 4 ms.\[30\]\[31\]
- **Cable USB:** PeerTalk usa `usbmuxd` para hacer TCP sobre USB entre app iOS y app macOS, "successfully been released on both the iOS and OS X app store" (Duet Display es el caso conocido).\[15\]\[32\] Una app macOS con sandbox necesita una excepción de entitlement para `/private/var/run/usbmuxd`.\[33\] Con el cable el Mac además carga el teléfono, y cargar genera calor: es un trade‑off que tenés que medir, no un ahorro asegurado.
- **Potencia Wi‑Fi vs USB en iPhone:** no encontré mediciones publicadas.

### 6. Factores físicos y del sistema

- **Pantalla:** no se puede apagar con la cámara corriendo (la app tiene que estar en primer plano), pero sí poner UI 100 % negra y `UIScreen.brightness` al mínimo. En OLED, el negro ≈ 0 W de display (DisplayMate).\[34\]
- **Carga:** cargar por MagSafe genera más calor que por cable. TidBITS documentó que el iPhone pausa la carga MagSafe durante Continuity Camera, y Apple recomienda enchufarlo por cable para mantenerlo cargado.\[35\]\[36\] Evitá MagSafe en sesiones largas.
- **Funda:** Apple sugiere quitar la funda si el iPhone tiende a calentarse mientras carga.\[37\] Sacala.
- **Apoyo:** boca abajo sobre el escritorio, la pantalla queda contra una superficie que puede aislar (madera) o disipar (metal/piedra). Un soporte que deje aire por ambas caras debería ayudar; no encontré mediciones, así que es inferencia y conviene medirlo.
- **Low Power Mode:** Apple dice que reduce la actividad de fondo y el rendimiento. MacRumors midió en 2015 (Geekbench 3, iOS 9 beta) que el iPhone 6 Plus bajaba de 1606/2891 a 1019/1751 (single/multi) y que en el iPhone 5s el rendimiento caía "by about 40 percent"; es un dato viejo que no necesariamente vale para iPhones actuales. Otras fuentes secundarias reportan ProMotion limitado a 60 Hz y GPU −37 % en un benchmark de usuario. Su efecto sobre la captura y el ANE no está documentado. Podría bajar el calor, pero también provocar más frames caídos: probalo, no lo asumas.

## Tabla: medida, ahorro esperado, evidencia, costo para la experiencia

| # | Medida | Ahorro esperado (estimado) | Evidencia | Costo para la experiencia |
|---|---|---|---|---|
| 1 | Escalera de degradación ligada a `systemPressureState`/`thermalState` | No ahorra por sí sola; evita llegar a serious/caídas | Apple WWDC21/WWDC26, docs `ThermalState` | Degradación controlada en vez de frames perdidos |
| 2 | Detector de palma solo al perder tracking | ~50 % menos llamadas al ANE en régimen | Paper y guía MediaPipe (documentado); ahorro en W: inferencia | Ninguno si el re‑disparo es rápido |
| 3 | Pantalla negra + brillo mínimo; preview JPEG apagado (solo a pedido) | De cientos de mW a >1 W en pantalla; JPEG: CPU media | DisplayMate (pantalla); JPEG: inferencia | Ninguno (la pantalla mira al escritorio); debug a pedido |
| 4 | 30 fps sin mano, 240 con mano (mismo formato) | Grande en uso real (las manos están fuera de cuadro gran parte del tiempo) | Apple: cambio inmediato sin cortes (documentado); magnitud: inferencia | 33–66 ms más lento al entrar la mano |
| 5 | fps según movimiento: 120 quieto/lento, 240 rápido o cerca de pinch | ~30–50 % menos frames procesados mientras hay mano | Inferencia sobre tus datos de jitter | +2–4 ms de latencia media en movimiento lento |
| 6 | HDR/EDR off, estabilización off, foco bloqueado, 420f nativo | Chico a medio | WWDC21 (EDR); resto inferencia | Ninguno |
| 7 | Dos manos en una llamada (batch=2) o modelos fusionados; W8 | ~10–30 % de energía ANE (inferencia; −13 % con W8 en Mac) | arXiv 2606.22283, caso W8 | Riesgo bajo de precisión con W8 |
| 8 | USB vía usbmuxd en vez de Wi‑Fi | Desconocido; la radio deja de estar siempre activa, pero suma calor de carga | PeerTalk (viabilidad); sin mediciones de potencia | Cable en el escritorio |
| 9 | Sin funda, sin MagSafe, soporte con aire | Desconocido, plausible | Apple (funda/carga), TidBITS (MagSafe) | Mínimo |
| 10 | Low Power Mode | Incierto | Fuentes secundarias | Riesgo de más frames caídos |

## Orden en que probarlas

1. **Instrumentación primero** (medida 1 y protocolo de abajo). Sin esto no vas a poder comparar nada.
2. **Gratis y sin costo de UX:** medidas 3 y 6. Medí cuánto atrasa la llegada a fair.
3. **Detector condicional** (medida 2).
4. **fps adaptativo:** primero el modo sin mano (4), después el modo por movimiento (5). Medí la latencia de reentrada y la tasa de pinch perdidos.
5. **Optimización del ANE** (7).
6. **Transporte y entorno físico** (8, 9) como experimentos A/B.
7. **Low Power Mode** (10) al final, solo como dato.

## Protocolo de medición

- **Condiciones fijas:** misma habitación (temperatura ambiente registrada, ±1 °C), mismo teléfono sin funda, misma superficie y posición, mismo Wi‑Fi/AP y distancia, batería inicial entre 80 y 90 %, sin cargar (salvo que la variable sea la carga), brillo fijado por código.
- **Arranque en frío:** empezar cada corrida en nominal y con 15 minutos de reposo; si el teléfono no volvió a nominal, esperar.
- **Carga de trabajo reproducible:** un script de manos (o un video reproducido en un monitor sobre el teléfono) con fases fijas: sin mano / mano quieta / movimiento / pinches, en ciclos repetidos durante 60 minutos. Si usás manos reales, alterná el orden.
- **Registro por segundo en la app:** `thermalState`, `systemPressureState.level` y `.factors`, fps efectivo, frames caídos con `droppedFrameReason`,\[38\] latencia p50/p99 de frame a paquete, llamadas al ANE por segundo, `UIDevice.batteryLevel` (granularidad de 1 %, por eso las corridas tienen que ser largas). Complementá con Instruments (Energy/Power y Core ML Instrument) y MetricKit.\[39\]\[40\]
- **Métricas de resultado:** tiempo hasta fair y hasta serious, % del tiempo en cada estado, % de batería por hora, frames caídos por minuto, y métricas de UX: latencia de entrada de mano, tasa de pinch perdidos o falsos.
- **Diseño:** A/B con una sola variable por corrida, 3 repeticiones por condición, orden aleatorio, y una línea base (tu configuración actual) repetida al principio y al final del día para detectar deriva.

## Recomendaciones: shortlist priorizado

1. **Escalera de degradación + telemetría** — Efecto: evita caídas en serious y hace medibles los cambios. Esfuerzo: bajo (1–2 días). Riesgo: umbrales mal elegidos que degraden de más.
2. **Detector de palma solo al perder tracking** — Efecto: ~50 % menos llamadas al ANE. Esfuerzo: bajo a medio. Riesgo: reentrada lenta tras una oclusión (por ejemplo el pulgar tapando el índice).
3. **Pantalla negra, brillo mínimo, JPEG a pedido, HDR/estabilización off, foco bloqueado** — Efecto: probablemente el ahorro más barato del lote. Esfuerzo: bajo. Riesgo: casi nulo (verificar que los ajustes de cámara no cambien la geometría que espera el modelo).
4. **30 fps sin mano, 240 con mano, en el mismo formato** — Efecto: grande en sesiones reales. Esfuerzo: medio. Riesgo: entrada de mano más lenta.
5. **fps por movimiento (120/240) con 240 forzado cerca de pinch** — Efecto: medio a grande. Esfuerzo: medio. Riesgo: perder pinches rápidos si el umbral está mal.
6. **Batch=2 o fusión de modelos + W8** — Efecto: moderado. Esfuerzo: medio a alto. Riesgo: precisión, conversión a Core ML.
7. **USB (usbmuxd) vs Wi‑Fi, soporte con aire, sin MagSafe** — Efecto: desconocido, hay que medirlo. Esfuerzo: medio. Riesgo: el calor de carga puede anular el ahorro de radio.

## Caveats

- Casi todas las cifras de potencia del ANE vienen de Macs M‑series, no de iPhone; sirven como dirección, no como magnitud.
- Las sesiones WWDC26 y los papers de 2026 son recientes; algunos detalles de API (`hardwareCost` en sesión simple, nueva propiedad de duración de frame bloqueada) dependen de iOS 26/27.
- No hay datos públicos de cuánto tarda en iPhone un cambio de `activeFormat` ni de potencia a 240 vs 120 fps: los porcentajes de la tabla son estimaciones a validar con el protocolo.
- Fuentes secundarias sobre Low Power Mode y MagSafe tienen calidad variable; se usaron solo como hipótesis.

## Sources

1. [MediaPipe Hands: On-device Real-time Hand Tracking](https://arxiv.org/html/2006.10214v1)
2. [What’s new in camera capture - WWDC21 - Videos - Apple Developer](https://developer.apple.com/videos/play/wwdc2021/10047/)
3. [Advances in Camera Capture & Photo Segmentation - WWDC19 - Videos - Apple Developer](https://developer.apple.com/videos/play/wwdc2019/225/)
4. [Introducing Multi-Camera Capture for iOS - WWDC19 - Videos - Apple Developer](https://developer.apple.com/videos/play/wwdc2019/249/)
5. [Build a responsive camera app that launches quickly - WWDC26 - Videos - Apple Developer](https://developer.apple.com/videos/play/wwdc2026/303/)
6. [AVCaptureDeviceInput in objc2\_av\_foundation - Rust](https://docs.rs/objc2-av-foundation/latest/objc2_av_foundation/struct.AVCaptureDeviceInput.html)
7. [AVCaptureDevice setActiveFormat: v…](https://developer.apple.com/forums/thread/66498)
8. [AVFoundation iOS xcode26.0 rc · dotnet/macios Wiki · GitHub](https://github.com/dotnet/macios/wiki/AVFoundation-iOS-xcode26.0-rc)
9. [WWDC 2019 Session 249 - Introducing Multi-Camera Capture for iOS - ASCIIwwdc](https://asciiwwdc.com/2019/sessions/249)
10. [Energy proportional image sensors for continuous mobile vision](https://www.researchgate.net/publication/262327876_Energy_proportional_image_sensors_for_continuous_mobile_vision)
11. [Energy Characterization and Optimization of Image Sensing Toward Continuous](https://www.yecl.org/publications/likamwa2013mobisys1.pdf)
12. [Apple Neural Engine: Architecture, Programming, and Performance](https://arxiv.org/pdf/2606.22283)
13. [(PDF) Apple Neural Engine: Architecture, Programming, and Performance](https://www.researchgate.net/publication/407509615_Apple_Neural_Engine_Architecture_Programming_and_Performance)
14. [Apple Neural Engine](https://arxiv.org/html/2606.22283v1)
15. [Read/Write between Mac and iPhone using libusbmuxd - ios](https://ios.developreference.com/article/17666058/Read+Write+between+Mac+and+iPhone+using+libusbmuxd)
16. [iPhone Xs Max OLED Display Technology Shoot-Out](https://www.displaymate.com/iPhoneXS_ShootOut_1s.htm)
17. [iOS-SDKs/iPhoneOS13.0.sdk/System/Library/Frameworks/AVFoundation.framework/Headers/AVCaptureSession.h at master · xybp888/iOS-SDKs · GitHub](https://github.com/xybp888/iOS-SDKs/blob/master/iPhoneOS13.0.sdk/System/Library/Frameworks/AVFoundation.framework/Headers/AVCaptureSession.h)
18. [ANEForge: Python for direct computation on the Apple Neural Engine](https://arxiv.org/pdf/2606.17090)
19. [Modeling WiFi Active Power/Energy Consumption in Smartphones](https://cse.buffalo.edu/faculty/dimitrio/publications/icdcs14.pdf)
20. [iPhone and iPad Camera Plans: Engineering Realities vs. Marketing Hype](https://frameandfocal.com/camera-reviews/camera-plans-for-the-iphone-and-ipad)
21. [Hand landmarks detection guide | Google AI Edge | Google AI for Developers](https://ai.google.dev/edge/mediapipe/solutions/vision/hand_landmarker)
22. [OC's AVCaptureDevice continued - Programmer Sought](https://www.programmersought.com/article/9034775972/)
23. [Launch A Camera App Quickly With Deferred Start](https://www.theswift.dev/posts/launch-a-camera-app-quickly-with-deferred-start/)
24. [ProcessInfo.ThermalState.serious](https://developer.apple.com/documentation/foundation/processinfo/thermalstate-swift.enum/serious)
25. [apple-dev-docs/documentation/Foundation/processinfo/thermalstate-swift.enum/critical.md at main · Averyy/apple-dev-docs · GitHub](https://github.com/Averyy/apple-dev-docs/blob/main/documentation/Foundation/processinfo/thermalstate-swift.enum/critical.md)
26. [What's new in iOS 11.1 for developers](https://www.hackingwithswift.com/articles/22/what-s-new-in-ios-11-1-for-developers)
27. [AVCaptureSession](https://developer.apple.com/documentation/avfoundation/avcapturesession)
28. [Apple Neural Engine](https://arxiv.org/html/2606.22283v2)
29. [Laya on the Neural Engine: 5 ms Decisions, 2.78× Less Energy (Fine Print Included)](https://www.caplaz.com/laya-coreml-neural-engine/)
30. [Designing for Real-World Networks](https://developer.apple.com/library/archive/documentation/NetworkingInternetWeb/Conceptual/NetworkingOverview/WhyNetworkingIsHard/WhyNetworkingIsHard.html)
31. [Documentation Archive](https://developer.apple.com/library/archive/documentation/Performance/Conceptual/EnergyGuide-iOS/DeferNetworking.html)
32. [GitHub - rsms/peertalk: iOS and Mac Cocoa library for communicating over USB · GitHub](https://github.com/rsms/peertalk)
33. [rsms/peertalk](https://deepwiki.com/rsms/peertalk)
34. [Smartphone “Super” LCD-OLED Display Technology Shoot-Out](https://www.displaymate.com/Smartphone_ShootOut_1.htm)
35. [MagSafe Charging and Battery Health: 2026 Test Data + What to Do](https://chargie.org/magsafe-charging-battery-health/)
36. [iPhones Pause MagSafe Charging During Continuity Camera - TidBITS](https://tidbits.com/2024/05/25/iphones-pause-magsafe-charging-during-continuity-camera/)
37. [Does a Case Make Your iPhone Hot on MagSafe? (2.1 mm Rule)](https://glass.torraslife.com/blogs/news/does-a-case-make-iphone-hot-on-magsafe)
38. [Handling Frame Drops with AVCaptureVideoDataOutput](https://developer.apple.com/library/archive/technotes/tn2445/_index.html)
39. [Optimize your Core ML usage - WWDC22 - Videos - Apple Developer](https://developer.apple.com/videos/play/wwdc2022/10027/)
40. [On-Device AI for iOS Apps: Core ML Implementation Guide for Privacy-First Development](https://3nsofts.com/insights/on-device-ai-ios-core-ml-implementation-guide)
