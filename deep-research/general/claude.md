# Arquitectura para un sistema de interacción espacial de ultra-baja latencia en macOS con hardware Apple existente

La mejor arquitectura es deliberadamente más simple que la visión original: un iPhone Pro boca abajo sobre el escritorio, con la cámara trasera ultra gran angular a 120 fps (240 fps si la luz lo permite), inferencia de landmarks 3D de mano **en el propio iPhone** sobre el Neural Engine, transmisión de landmarks compactos con semántica "solo el último dato" por **USB-C** (Wi-Fi de infraestructura sin AWDL como respaldo), y en el Mac un motor de estado (filtro 1€/Kalman + predicción al instante de display) que inyecta eventos con `CGEvent`. LiDAR, Doppler acústico, multicámara estéreo y la fusión de la cámara del MacBook en el lazo crítico deben **excluirse**; los AirPods y el acelerómetro del iPhone solo se justifican como canales auxiliares de eventos discretos.

## TL;DR

- **Arquitectura A (procesar en el iPhone, enviar landmarks) gana claramente**: un payload de ~0,5–1 KB por frame frente a cientos de MB/s de vídeo crudo; según el paper de Google (Zhang et al., "MediaPipe Hands", 2020), el modelo de landmarks "Full" tarda 5,3 ms en un iPhone 11 con TensorFlow Lite GPU (no el ANE), y el cuello de botella real no es la red sino la captura, la cadencia de frames y el display. Presupuesto estimado (no medido): ~25–40 ms P50 de movimiento a fotón, frente a ~70 ms medidos para Quest 3 y ~128 ms para Vision Pro (visionOS 1.1.1) por Road to VR.\[1\]
- **Los sensores "llamativos" no aportan al lazo crítico**: el LiDAR del iPhone entrega 256×192 interpolado con un mínimo fiable de ~26–30 cm (la mano estará a 10–35 cm); el estéreo wide+ultra-wide vía `AVCaptureMultiCamSession` está limitado por coste de hardware y una línea base de ~1–2 cm; el Doppler acústico (SoundWave, LLAP) funciona en laboratorio pero en un MacBook choca con micrófonos con beamforming, música, cancelación de eco y señal unidimensional.
- **El riesgo dominante no es la latencia sino la calidad perceptiva del puntero**: un proyecto open-source que implementó exactamente esto (MediaPipe + 1€ + `CGEventPost`) acabó retirando el control de cursor porque "a mouse points better". La interacción debe diseñarse como un trackpad relativo con embrague (clutch), pinch con histéresis y modelo cinemático calibrado por usuario, no como un puntero absoluto.

## 1. Arquitectura recomendada (visión general)

```
 ┌──────────────────────── iPhone Pro (boca abajo, cámaras hacia arriba) ───────────────────────┐
 │ Ultra-wide @120 fps (240 si hay luz), exposición manual corta, AF bloqueado, sin estabilización│
 │   │ CVPixelBuffer (IOSurface, zero-copy)                                                      │
 │   ▼                                                                                           │
 │ [Detector de palma] ──(solo al perder tracking / cada N frames)──┐                            │
 │   ▼                                                               │                           │
 │ [Tracker de landmarks 3D sobre crop 192–256 px] (Core ML → ANE)   │                           │
 │   ▼                                                               │                           │
 │ [Ajuste cinemático: longitudes de hueso calibradas por usuario] ◄─┘                           │
 │   ▼                                                                                           │
 │ Paquete: t_captura, seq, 2×21 joints (xyz), confianza, handedness  ≈ 0,5–1 KB                 │
 │ CMDeviceMotion (acelerómetro) → detector de impacto en mesa (evento + t)                      │
 └───────────────┬───────────────────────────────────────────────────────────────────────────────┘
                 │ USB-C (usbmuxd/TCP, TCP_NODELAY, cola de 1)  │ respaldo: UDP sobre Wi-Fi infra
                 ▼
 ┌────────────────────────────────────── Mac ───────────────────────────────────────────────────┐
 │ Receptor (hilo de alta prioridad) → sincronía de relojes (ping-pong) → estimador de estado    │
 │ (1€ adaptativo o Kalman de velocidad constante por joint) → predicción a t_display            │
 │   ▼                                                                                           │
 │ Máquina de estados de gestos (pinch con histéresis, clutch, scroll, drag) → CGEvent           │
 │ Auxiliares fuera del lazo crítico: AirPods (CMHeadphoneMotionManager) para gestos de cabeza;  │
 │ cámara del Mac a baja tasa para presencia/orientación de cabeza (opcional)                    │
 └──────────────────────────────────────────────────────────────────────────────────────────────┘
```

**Por qué este diseño:** cada etapa añadida al lazo crítico suma latencia y varianza; solo se incluyen sensores cuya contribución sea medible. La cámara del iPhone es el único sensor del ecosistema que ve los dedos con resolución, frecuencia y punto de vista adecuados; todo lo demás es redundancia de bajo valor o contexto lento.

## 2. Arte previo: ¿existe ya?

**Conclusión:** no encontré ningún sistema que combine iPhone como sensor tipo Leap Motion + Mac como receptor de entrada a nivel de sistema con calidad de producto. Existen piezas sueltas y varias lecciones duras.

| Sistema | Sensado / pipeline | Latencia / calidad publicada | Código | Lección |
|---|---|---|---|---|
| **gurul/Leap** (GitHub) | MediaPipe Tasks + OpenCV, fuente webcam, Leap Motion o teléfono vía WebRTC a 60 fps; filtro 1€; `CGEventPost` vía PyObjC/Quartz | Corpus de 3.639 frames grabados reproducidos en CI; 352 clics registrados para cazar "clics fantasma" | Sí (Python + app iOS `LeapDepth`) | El autor **retiró el control de cursor** ("a mouse points better, and every expensive bug here lived in the pointing path") y dejó solo cinco poses discretas.\[2\] Señal clara de que el puntero es el problema difícil. |
| **aysunsuleymanii/LeapMotion** | Ultraleap → `CGEvent` al flujo HID; cursor por punta del índice, scroll por velocidad de palma | Sin métricas | Sí | Confirma que `CGEvent` basta para inyección sistema-wide.\[3\] |
| **satiricalguru/Mac-gesture-control** | MediaPipe 21 landmarks + 1€ con f_min = 1,25 Hz + `CGEventMouseMoved` | Sin métricas | Sí | Patrón típico de webcam; misma arquitectura que la mayoría de demos. |
| **Simo** (CHI EA 2020) | Un solo iPhone con tracking simultáneo de cara (frontal) y mundo (trasera) para interactuar con pantallas distantes | Paper de resumen extendido | Sí (Unity) | El iPhone como sensor de interacción es viable, pero con movimiento del propio teléfono, no de dedos.\[4\] |
| **Pose-on-the-Go** (tesis "Practical and Rich User Digitization") | iPhone XR, tres cámaras, ARKit + CoreMotion | **358 ms** de movimiento a fotón (DE 63 ms) medidos con cámara de 240 fps; ~5,3 W de consumo extra | — | La fusión de muchos sensores sin optimización produce latencias inaceptables; método de medición reutilizable.\[5\] |
| **MotionCues** (GitHub) | iPhone `CMDeviceMotion` a 100 Hz por UDP (`NWListener`) al Mac; AirPods como respaldo "degradado" a ~25 Hz | — | Sí | Patrón de transporte iPhone→Mac con Network.framework ya probado.\[6\] |
| **Ultraleap Leap Motion Controller 2** | Estéreo IR (850 nm), hasta 120 fps, 160°×160°, profundidad 10–110 cm, modelo de 27 elementos | Datasheet: la cadencia de cámara "impone 8 ms"; procesamiento sub-ms según benchmarks internos (afirmación del fabricante) | SDK cerrado\[7\]\[8\] | Referencia de diseño: vista de abajo hacia arriba, IR activo (independiente de luz ambiente), estéreo para profundidad. El iPhone no puede replicar el IR estéreo con APIs públicas. |
| **Meta Quest (MEgATrack, SIGGRAPH 2020)** | 4 cámaras monocromas fisheye; DetNet solo al perder tracking; KeyNet con historial; optimización de pose con escala cinemática calibrada | 60 Hz en PC, 30 Hz en móvil (versión del paper); Road to VR midió ~70 ms en Quest 3 (OS v63) | Reimplementación no oficial\[1\]\[9\]\[10\] | Arquitectura detector+tracker+modelo cinemático es el patrón probado en producto. |
| **Apple Vision Pro** | Múltiples cámaras + fusión propietaria; ARKit `HandTrackingProvider` | 30 Hz en visionOS 1 → tasa de display (típ. 90 Hz) en visionOS 2, con API de predicción opcional; Road to VR midió ~128 ms en visionOS 1.1.1 | Cerrado | Incluso Apple compensa latencia con **predicción** y advierte de pérdida de precisión.\[1\]\[11\]\[12\] El "look and pinch" funciona porque el pinch es un evento discreto robusto, no un puntero continuo de mano. |
| **SoundWave** (CHI 2012), **LLAP** (MobiCom 2016), **FingerIO** | Sonar acústico con altavoz+micrófono | SoundWave: tonos 18–22 kHz, rango ~1 m; LLAP: 3,5 mm (1D), 4,57 mm (2D), <15 ms; FingerIO: 8 mm a 169 fps, <0,5 m | Demos/reimplementaciones\[13\]\[14\] | Alta precisión relativa en condiciones controladas; ver §3.5 para por qué no conviene aquí. |
| **Toffee** (MobileHCI 2014) | TDOA acústico de toques en mesa | Error medio de rumbo de 4,3° en prototipo de portátil | — | Usaba **sensores piezoeléctricos** acoplados a la mesa, no los micrófonos del portátil.\[15\]\[16\] |
| **SurfaceXR** (2026) | IMU de reloj a 200 Hz + pose de mano de Quest 3 a 60 Hz para toques en superficie | Pipeline de 13,61 ms; histéresis de 3 frames (~50 ms) | — | La fusión IMU+visión para **contacto** con superficie sí está justificada.\[17\] |

**Limitación de esta sección:** revisé los README y la documentación de estos repositorios; no auditamos línea por línea su código fuente, por lo que sus afirmaciones de rendimiento deben tratarse como del autor.

## 3. Capacidades de hardware y sensores

### Matriz de compatibilidad y veredicto

| Sensor | Dato verificado | Limitación clave | Rol recomendado |
|---|---|---|---|
| iPhone cámara trasera (ultra-wide/wide) | Formatos 1080p a 240 fps (binned) existen desde iPhone 6; `minimumFocusDistance` publicado desde iOS 15; ultra-wide del 13 Pro enfoca a ~2 cm, wide a 15 cm (13 Pro) y 20 cm (14 Pro) | Rolling shutter, ruido a exposiciones cortas, dominio de entrenamiento (vista inferior) | **Sensor primario** |
| iPhone LiDAR | Mapa `sceneDepth` 256×192 interpolado desde LiDAR disperso; mínimo medido ~0,26 m (trasero) | La mano estará dentro o por debajo del rango mínimo; resolución insuficiente para dedos | **Excluir**\[18\]\[19\] |
| TrueDepth | Profundidad 640×480; mínimo medido ~0,22 m; hasta ~15 cm según Structure | Apunta a la mesa si el teléfono está boca abajo; 30 fps con profundidad en mediciones de aficionados | Excluir del lazo crítico\[18\]\[20\]\[21\] |
| Multicámara (`AVCaptureMultiCamSession`) | Soportado desde A12; `hardwareCost` debe ser ≤1,0; combinaciones limitadas; en WWDC19 los formatos multicámara se ofrecían "up to 60 fps" | Coste de hardware y presión térmica; línea base minúscula | Excluir (ver §3.2)\[22\]\[23\]\[24\] |
| Cámara del MacBook | Existe y es accesible vía AVFoundation | Punto de vista frontal, tasa probablemente 30 fps (no verificado), sin sincronía con iPhone | Opcional, fuera del lazo crítico |
| Micrófonos/altavoces del Mac | MacBook Air: "three-mic array with directional beamforming", modos Voice Isolation/Wide Spectrum | Acceso a canales crudos no documentado; respuesta >18 kHz no especificada | **Excluir** el sonar; no apto para toques en mesa |
| AirPods (`CMHeadphoneMotionManager`) | macOS 14+; 50 Hz medidos en AirPods Pro 2/3 en macOS; ~25 Hz en otros informes; tasa no configurable | Sin datos de movimiento si los AirPods son el micrófono activo (modo HFP) | Auxiliar: gestos de cabeza discretos\[25\]\[26\] |
| Acelerómetro iPhone | `CMDeviceMotion` a 100 Hz en uso real | Solo detecta impactos/vibración, no posición | Auxiliar: instante de toque en mesa\[6\] |
| Apple Watch, UWB/Nearby Interaction | — | Sin evidencia de streaming de baja latencia al Mac; UWB no resuelve dedos | **Excluir** |

### 3.1 iPhone Pro como sensor de manos

**Posición:** boca abajo, cámaras hacia arriba, centrado delante del teclado o a un lado (para el usuario diestro, a la derecha del trackpad). Altura de mano típica: 10–35 cm sobre la lente.

**Cámara a usar: ultra gran angular**, por tres razones verificables: (1) su enfoque mínimo (~2 cm en 13 Pro) evita que la mano caiga por debajo del enfoque mínimo de la wide (15–20 cm según modelo);\[27\] (2) su FOV cubre ambas manos a corta distancia; (3) a 15–30 cm, incluso con menor resolución angular, una mano ocupa cientos de píxeles, más que los 192–256 px que consume un modelo de landmarks. Bloquear el autofoco (o fijar la lente) elimina saltos de foco y latencia de AF.

**Frecuencia:** 120 fps como base; 240 fps solo si la iluminación permite exposiciones ≤~3 ms sin ruido excesivo. El formato de 240 fps es "binned" según la nota técnica TN2409 de Apple.\[28\] A 120 fps el periodo de muestreo es 8,3 ms (retardo medio de muestreo ~4,2 ms); a 240 fps, 4,2 ms (~2,1 ms medio). Cuidado con el coste de `AVCaptureMultiCamSession`: Apple explica que se paga el coste del formato máximo, no de la tasa activa — aunque solo aplica si se usa multicámara.\[24\]

**Exposición y rolling shutter:** exposición manual corta para minimizar desenfoque de movimiento; el rolling shutter deforma dedos rápidos, pero con ~1080 líneas a 240 fps la lectura completa ocupa menos de un periodo. *Dato no verificado:* Apple no publica la latencia de lectura del sensor ni del ISP hasta la entrega del `CVPixelBuffer`; debe medirse (ver §11).

**Vista inferior y oclusión:** desde abajo se ve la palma; el pulgar y el índice suelen ser visibles durante un pinch, pero los dedos cerrados en puño se ocluyen. Los modelos públicos no están optimizados para esta perspectiva: según el paper de MediaPipe Hands (arXiv:2006.10214, §3), el modelo se entrenó con 6K imágenes "in-the-wild" y 10K imágenes de gestos captadas internamente de solo 30 personas, más 100K imágenes sintéticas (la guía oficial de Google habla de ~30K imágenes reales). **Hay que afinar o entrenar con datos de vista inferior**. Esto es un requisito de calidad, no un detalle.

**Iluminación:** sin IR activo (a diferencia de Ultraleap), el sistema depende de la luz ambiente y del fondo (techo, cara del usuario). Una fuente sin control es la principal causa esperable de pérdida de tracking. *Hipótesis no verificada:* el flash/linterna del iPhone a baja intensidad podría usarse como iluminación de relleno; habría que evaluar el impacto térmico y en la comodidad visual.

### 3.2 Multicámara: ¿más cámaras = mejor?

No en este caso. Hechos verificados: `AVCaptureMultiCamSession` existe desde iOS 13 en hardware A12+; solo acepta combinaciones soportadas; el `hardwareCost` debe permanecer ≤1,0 y el `systemPressureCost` debe estar por debajo de 1,0 para funcionar indefinidamente (se apaga por encima de 3,0); en las cámaras virtuales, las constituyentes comparten resolución y tasa. En WWDC19 los formatos multicámara se describieron como disponibles "up to 60 fps".\[22\]\[23\]\[29\]\[30\]

Análisis: la wide y la ultra-wide traseras están separadas ~1–2 cm (estimación geométrica), con focales distintas. La disparidad estéreo a 25 cm con esa línea base produce errores de profundidad de varios milímetros por píxel de error de correspondencia, peores que el error de un modelo monocular con prior cinemático. Además, duplicar la inferencia duplica consumo y calor, y probablemente limita la tasa a 60 fps. **Recomendación: una sola cámara a alta tasa supera a dos a baja tasa.** La segunda cámara solo tiene sentido como herramienta de calibración offline (estimar longitudes de hueso del usuario).

### 3.3 LiDAR y profundidad

- ARKit `sceneDepth`: 256×192, interpolado a partir de LiDAR disperso; un issue técnico de AllFeature-VSLAM lo describe con "nominal range of roughly 0.3-5 m" y confirma que cerca del límite inferior los valores son extrapolados.\[19\]
- Mediciones independientes (OpenCV.ai): mínimo ~0,26 m para el sensor trasero, ~0,22 m para el frontal.\[18\]
- ARKit además toma el control de la sesión de cámara, lo que impide elegir formatos de 120/240 fps.

**Veredicto: LiDAR no mejora el tracking de dedos a 10–35 cm; empeora la latencia y fija la tasa de cámara.** La alternativa técnicamente superior es monocular + modelo cinemático (escala fija por usuario, como hace MEgATrack tras calibrar con ~100 frames), que resuelve la ambigüedad de escala/profundidad que más importa (distancia pulgar-índice para el pinch).\[10\]

### 3.4 Cámara del MacBook

Aporta un segundo punto de vista, pero: (1) no hay sincronización de hardware con el iPhone; con relojes alineados por software y tasas distintas (probablemente 30 vs 120 fps), la reconstrucción multivista sufre desalineación temporal de hasta un periodo de la cámara lenta (~33 ms), lo que en movimientos rápidos supera el error que pretende corregir; (2) la mano sobre el iPhone suele estar en el borde inferior del campo de visión de la webcam; (3) la calibración extrínseca entre un teléfono en la mesa y una pantalla con bisagra variable es frágil.

**Rol justificado:** contexto lento — presencia del usuario, orientación aproximada de la cabeza (para elegir monitor o ventana objetivo) y, opcionalmente, asistencia a la calibración. Nunca en la ruta crítica del puntero.

### 3.5 Sensado acústico (Doppler/FMCW/fase)

Evidencia publicada: SoundWave usó tonos de 18–22 kHz en portátiles comerciales, con rango de ~1 m y preferencia por 18–19 kHz; LLAP logra 3,5 mm en 1D y 4,57 mm en 2D con latencia <15 ms en móviles; FingerIO 8 mm a <0,5 m.\[13\]\[14\] Pero el trabajo "Dual-User Virtual Mouse System Using Acoustic-Based Hand Tracking" reporta para LLAP un error medio de 17,9 mm, Strata (Yun et al., MobiSys 2017) midió en LLAP 0,7 cm de error en 1D y 1,9 cm en trayectorias 2D (con más degradación si hay personas moviéndose cerca), y la encuesta de IEEE señala que FingerIO y LLAP son "sensitive to nearby interference".

Problemas específicos del MacBook: el array de tres micrófonos se comercializa con beamforming direccional y modos de aislamiento de voz;\[31\] el acceso a canales crudos sin procesar **no está documentado** (no verificado); la respuesta en frecuencia >18 kHz de altavoces y micrófonos no está especificada; la reproducción de música y la cancelación de eco interfieren; y la señal es esencialmente radial/1D frente a la mano, el antebrazo y el torso a la vez (tecleo incluido).

**¿Mejora la respuesta?** El sonar puede tener latencia de detección baja, pero la cámara a 120 fps ya entrega posición 3D con más dimensiones y sin ambigüedad de qué parte del cuerpo se mueve. **¿Detecta fuera del FOV?** Sí, pero un gesto fuera del FOV de la cámara no tiene posición útil para el puntero. **Recomendación: eliminar el sonar acústico del producto.** Como investigación, la cámara sí podría generar etiquetas para entrenar un modelo acústico, pero no hay un rol de producto que lo justifique hoy.

### 3.6 Interacción acústica con superficies

Toffee logró un error de rumbo de 4,3°, pero con sensores piezoeléctricos acoplados a la mesa.\[32\] Los micrófonos del MacBook están acoplados por aire y procesados; localizar toques con ellos es una hipótesis sin evidencia en este estudio. **Mejor alternativa:** el iPhone ya está apoyado sobre la mesa — su acelerómetro detecta el *instante* de impacto con buen contraste, y la cámara detecta *dónde* está la yema. Este es el único caso de fusión multisensor claramente justificado (patrón SurfaceXR: IMU para contacto + pose para posición).\[17\] *A verificar:* la frecuencia máxima real del acelerómetro accesible en iOS (100 Hz confirmados en uso de `CMDeviceMotion`) y si es suficiente para distinguir toques del tecleo vecino.

### 3.7 AirPods

Verificado: `CMHeadphoneMotionManager` disponible en macOS 14+; tasa no configurable; 50 Hz medidos en AirPods Pro 2/3 en macOS (otros informes ~25 Hz); si los AirPods son el micrófono activo (HFP), no llegan muestras.\[26\]\[33\] Latencia y jitter no documentados.\[25\]

A 25–50 Hz, con latencia Bluetooth desconocida, los AirPods **no sirven para puntero**. Sí sirven para gestos de cabeza discretos (asentir/negar para confirmar/cancelar) y para un "sesgo" lento de selección (qué monitor mira el usuario). Fusionarlos con la pose de cabeza de la cámara del Mac solo tiene sentido si se implementa selección asistida por cabeza; para la mayoría de interacciones, no aporta lo suficiente para justificar la complejidad.

### 3.8 Otros sensores

Apple Watch: sin evidencia de streaming de IMU de alta tasa y baja latencia hacia el Mac con APIs públicas; excluir. UWB/Nearby Interaction: proporciona distancia/dirección entre dispositivos, irrelevante para dedos; excluir.

## 4. Tecnologías de hand tracking

| Enfoque | Latencia publicada | 3D | Comentario |
|---|---|---|---|
| Apple Vision `VNDetectHumanHandPoseRequest` | 16–23 ms por frame en iPhone 15 Pro (medición de aficionado, proyecto air-drum); ~20 ms en paper Touvigation (incluye reproyección); ~14 ms en proyecto GestureAR | No (2D, 21 puntos)\[20\]\[34\]\[35\] | Fácil, pero limita a ~45–60 Hz y no expone control de detector/tracker ni ajuste fino. **Línea base, no producto.** |
| MediaPipe Hands (BlazePalm + landmark) | Paper: 5,3 ms en iPhone 11 (188 FPS), 16,1 ms en Pixel 3; guía oficial: 17,12 ms CPU / 12,27 ms GPU en Pixel 6 | 2.5D (z relativa) + world landmarks\[36\]\[37\] | Licencia Apache 2.0; detector solo al perder tracking. Arquitectura correcta; hay que convertir a Core ML y afinar a vista inferior. |
| ARKit hand tracking en visionOS | Tasa de display (típ. 90 Hz) + predicción | Sí (27 joints)\[11\]\[38\] | Solo en visionOS; no disponible en iPhone. |
| MEgATrack (Meta) | 60 Hz PC / 30 Hz móvil (2020) | Sí, multivista\[9\] | Patrón: detector intermitente + keypoints con historial + optimización cinemática. |
| Monocular 3D de malla (HaMeR, WiLoR, etc.) | No verificado en este estudio | Sí | Pesados para 120 Hz en móvil; útiles como "profesor" para generar etiquetas 3D de entrenamiento. |
| OpenCV clásico (piel, contornos) | Muy rápido | No | Frágil ante luz y fondo; solo útil como pre-filtro o ROI. |
| Ultraleap (IR estéreo + modelo) | Cámara 8 ms a 120 fps; procesamiento "sub-ms" (afirmación del fabricante) | Sí\[39\] | Hardware distinto; no replicable con APIs del iPhone. |

**Recomendación:** pipeline híbrido propio en Core ML — detector de palma ligero ejecutado solo al inicio o al caer la confianza, tracker de landmarks 3D sobre un crop de 192–256 px en cada frame (Neural Engine), y un ajuste cinemático con longitudes de hueso calibradas por usuario que impone restricciones anatómicas y estabiliza la profundidad. Entrenar con datos de vista inferior, usando modelos pesados de malla offline como generadores de etiquetas. Apple Vision sirve como referencia de calidad, pero no debe elegirse por ser nativo: su latencia medida no permite 120 Hz.

Sobre el Neural Engine vs GPU: Core ML decide la asignación de capas; un modelo de ~2M parámetros (el landmark "Full" de MediaPipe tiene 1,98M según la Tabla 3 del paper de MediaPipe Hands; las variantes "Light" de 1M y "Heavy" de 4,02M tardan 1,1 ms y 7,5 ms en iPhone 11 con TensorFlow Lite GPU) debería caber en pocos ms en el ANE, pero **la cifra concreta en A17/A18 hay que medirla**; no la encontré publicada.

## 5. Arquitectura distribuida: A vs B vs C

| Criterio | A: todo en iPhone | B: todo en Mac | C: híbrido (crops/features) |
|---|---|---|---|
| Payload por frame | ~0,5–1 KB (2×21×3 floats + metadatos) | 1080p NV12 ≈ 3 MB → ~370 MB/s a 120 fps crudo; requiere compresión | Crops de 256² ≈ 100 KB crudos por mano |
| Latencia añadida | Inferencia local (pocos ms, estimación) | Codificación + decodificación + buffer del códec + transporte | Recorte + transporte medio + inferencia en Mac |
| Jitter | Mínimo (payload diminuto) | Alto (tamaño variable de frames, keyframes) | Medio |
| Robustez a red | Alta: un paquete perdido es irrelevante con "último dato" | Baja | Media |
| Térmica del iPhone | Cámara + ANE | Cámara + codificador | Cámara + recorte |
| Calidad del modelo | Limitada al presupuesto del ANE del iPhone | Puede usar modelos mayores en el Mac | Modelos mayores en el Mac sin vídeo completo |

**Decisión: A.** La compresión de vídeo añade latencia y artefactos justo en los bordes de los dedos, y el ancho de banda crudo es inviable. El argumento a favor de B/C (modelos más grandes en el Mac) no compensa: el modelo de landmarks ya es pequeño, y el ANE del iPhone es más que suficiente. **Matiz:** un canal secundario de crops a baja tasa (C) es útil para diagnóstico, captura de datos y mejora de modelos, pero nunca en el lazo crítico.

**Adaptación:** bajo presión térmica (`systemPressureCost` en aumento), degradar en este orden: 240→120 fps, apagar el segundo rastreo de mano si no hay mano, reducir el crop; nunca aumentar el filtrado (eso se percibe como lag).

## 6. Comunicación iPhone ↔ Mac

**Wi-Fi peer-to-peer (AWDL) — evitar en la ruta crítica.** AWDL sincroniza a los pares en un periodo de 512 TU (524,288 ms); Vishwas Prakash (ExtendPilot) midió en DEV Community que "across 97 episodes the median interval was 528 ms" entre pausas, y otro proyecto midió con Wi-Fi P2P ~10 ms típicos pero **~294 ms de P95**.\[40\] Otro informe mide p95 de 149 ms con ráfagas cada ~0,52 s.\[41\] Esto es inherente al diseño, no un bug: el investigador Christoff Visser (IIJ Research Lab) mostró en RIPE 91, según The Register, que fuera de los canales "sociales" de AWDL (6; 44/149) se produce un "periodic Wi-Fi channel swapping… to create very rhythmic stuttering".

**Wi-Fi de infraestructura:** mediana baja pero colas variables y dependientes de la red del usuario; usar `NWConnection` UDP con `includePeerToPeer = false`, paquetes autocontenidos con timestamp y número de secuencia, y descartar cualquier paquete más antiguo que el último procesado.

**USB-C (recomendado como primario):** en iOS no existe una API pública "USB socket", pero el patrón de peertalk funciona: la app iOS escucha en un puerto TCP local y el Mac se conecta a través del daemon `usbmuxd` (socket Unix `/var/run/usbmuxd`). El protocolo de usbmuxd no está documentado oficialmente y una app con sandbox necesita una excepción de red saliente;\[42\]\[43\] lo usan herramientas como Duet Display.\[44\] Al ser TCP, existe head-of-line blocking teórico, pero en un enlace USB sin pérdidas apenas se manifiesta; mitigar con `TCP_NODELAY`, mensajes pequeños de tamaño fijo y una cola de envío de profundidad 1 (descartar el anterior si no salió). *No verificado:* latencia de un paquete por usbmuxd; estimación de ~1 ms, a medir.

**Descartados:** WebRTC/RTP (diseñados para medios con jitter buffer; añaden latencia), WebSockets/TCP sobre Wi-Fi (HOL con pérdidas), QUIC (sin ventaja frente a UDP crudo para datagramas de ~1 KB), Multipeer Connectivity (elige el transporte por ti, incluido AWDL),\[45\] BLE (ancho de banda y latencia de intervalos de conexión).

**Semántica de datos:**
- *Estado continuo (landmarks):* no fiable, solo el último, sin reintentos.
- *Eventos discretos (toque en mesa detectado por IMU):* reenviar el evento redundantemente en los N paquetes siguientes con ID único; deduplicar en el Mac.
- *Control/calibración:* canal fiable aparte.

**Sincronía de relojes:** marcar cada frame con el timestamp de captura del `CMSampleBuffer` (reloj de host del iPhone); estimar el offset iPhone↔Mac con intercambio ping-pong estilo NTP (mínimo RTT de una ventana deslizante) por el mismo enlace. Con USB, el error de offset debería ser sub-milisegundo (estimación).

## 7. Pipeline de ultra-baja latencia y presupuesto

### 7.1 Presupuesto estimado de movimiento a fotón (120 fps, USB, display ProMotion de 120 Hz)

| Etapa | Estimación | Tipo de dato |
|---|---|---|
| Retardo medio de muestreo (medio periodo) | ~4,2 ms | Teórico (1/240 s) |
| Exposición (mitad de exposición de 2–4 ms) | ~1–2 ms | Teórico |
| Lectura del sensor + ISP + entrega del buffer | ~5–10 ms | **Estimación no verificada**, a medir |
| Inferencia (tracker sobre crop, ANE) | ~3–6 ms | Estimación a partir de 5,3 ms del modelo "Full" en iPhone 11 con TensorFlow Lite GPU (paper de MediaPipe Hands) |
| Ajuste cinemático + serialización | <1 ms | Estimación |
| Transporte USB | ~1 ms | Estimación |
| Estimador de estado + gestos + `CGEventPost` | <1 ms | Estimación |
| Composición del cursor por WindowServer + espera al vsync + scan-out | ~4–12 ms | Teórico para 120 Hz; el doble a 60 Hz |
| **Total P50** | **~20–37 ms** antes de predicción | Estimación de ingeniería |

**Objetivos propuestos (de ingeniería, no medidos):** P50 ≤ 35 ms, P95 ≤ 50 ms, P99 ≤ 70 ms de movimiento físico a fotón, con tasa de actualización sostenida de 120 Hz y jitter estático < 1 mm. Contexto con datos medidos: Quest 3 ~70 ms y Vision Pro ~128 ms (Road to VR, cifras parcialmente basadas en latencia de passthrough medida por OptoFidelity); un proyecto de aficionado en iPhone 15 Pro estima ~80 ms de software de cámara a sonido con Vision a 30 fps;\[1\]\[46\] el paper del 1€ cita que con tracking 3D de mano solo 50 ms de lag ya degradan el rendimiento.\[47\] El Leap Motion impone 8 ms solo por la cadencia de cámara.\[7\]

### 7.2 Técnicas clave

- **Zero-copy:** `CVPixelBuffer` respaldado por `IOSurface` directo al modelo Core ML (o a un kernel de Metal para el recorte/redimensionado); nunca pasar por `CGImage` ni `UIImage`.
- **Latest-frame-only:** `alwaysDiscardsLateVideoFrames = true`; una sola inferencia en vuelo; si llega un frame nuevo mientras se procesa, descartar el viejo.
- **Pipeline paralelo:** el detector de palma se ejecuta en otro hilo o cola y nunca bloquea al tracker.
- **Sin asignaciones en el lazo caliente:** buffers preasignados; hot path en C/C++ o Swift sin ARC en el bucle (structs, `UnsafeMutableBufferPointer`).
- **Prioridad:** en macOS, hilos con política de tiempo real (`THREAD_TIME_CONSTRAINT_POLICY`) para receptor y estimador; nada en el hilo principal.
- **Predicción al instante de display:** extrapolar el estado al timestamp objetivo del próximo vsync (`CVDisplayLink`/`CADisplayLink`), compensando la latencia medida del pipeline. Apple hace lo mismo en visionOS 2 y advierte que la predicción "may come at the expense of some accuracy"; recomienda no usarla cuando la fluidez del trazo importa (dibujo 3D).\[11\]\[12\]

### 7.3 Estabilidad vs. latencia

- **1€ (Casiez, Roussel y Vogel, CHI 2012):** frecuencia de corte adaptativa a la velocidad; en su evaluación, para igual reducción de jitter, menos lag que media móvil o suavizado exponencial.\[48\]\[49\] Un experimento de teleoperación con MediaPipe midió que 1€ eliminó un 23–31% del temblor frente a un 10–16% del EMA, con error de seguimiento similar o menor.\[50\]
- **Kalman de velocidad constante/aceleración:** aporta estimación de velocidad para predecir y modela la incertidumbre (útil para fusionar la confianza del modelo).
- **Recomendación:** 1€ sobre la posición del cursor (con β alto para que los movimientos balísticos pasen sin lag) y Kalman sobre la cinemática de dedos para predicción y estimación de distancia de pinch; la predicción se limita a ≤1–2 frames y se amortigua cuando la aceleración es alta (para evitar sobreimpulso en paradas bruscas).

## 8. Fusión sensorial y representación espacial

**Principio:** fusión selectiva en el nivel de **estado/evento**, no un motor centralizado de datos crudos. Cada sensor tiene un rol estrecho:

| Entrada | Nivel de fusión | Rol |
|---|---|---|
| Landmarks del iPhone | Estado (estimador por joint) | Puntero, pinch, gestos continuos |
| Acelerómetro del iPhone | Evento con timestamp | Instante de toque en mesa; se asocia a la yema visible más cercana al plano de la mesa en ±1 frame |
| AirPods | Evento discreto | Asentir/negar; sesgo de selección de monitor |
| Cámara del Mac (opcional) | Contexto lento | Presencia, orientación de cabeza |

**Coordenadas:** el espacio de interacción se define en el sistema de la cámara del iPhone. Para el puntero, usar **mapeo relativo** (como un trackpad: el desplazamiento de la mano mueve el cursor con una función de ganancia dependiente de la velocidad), lo que elimina la necesidad de calibración extrínseca con la pantalla y tolera que el teléfono se mueva. El mapeo absoluto (mano→pantalla) solo para modos específicos, con calibración por "toca las cuatro esquinas".

**Degradación gradual:** si cae la confianza → congelar el cursor (no extrapolar más de ~50 ms) y soltar cualquier botón mantenido tras un tiempo de gracia; si se pierde el enlace → liberar todos los botones (como hace el proceso guardián de gurul/Leap, que libera todo incluso ante `SIGKILL`).\[2\]

**Entrenamiento cruzado:** la visión puede etiquetar automáticamente datos de IMU o acústicos; es una vía de investigación, no una razón para incluir esos sensores en el producto.

## 9. Calidad de interacción e interpretación de gestos

- **Puntero relativo con embrague (clutch):** mano en "pose neutra" = cursor en movimiento; mano cerrada o fuera del volumen = embrague suelto (reposicionar sin mover el cursor). Evita la fatiga del "brazo de gorila" y el problema de alcance.
- **Pinch como el evento central:** distancia 3D pulgar-índice normalizada por el tamaño de la mano, con **histéresis** (umbral de entrada < umbral de salida) y velocidad de cierre como señal temprana. Es un gesto continuo cuyo cruce de umbral es instantáneo; no hace falta una ventana de observación larga. *Detalle importante:* congelar la posición del cursor unos ms alrededor del cruce de umbral evita el "salto al clicar" (el propio pinch desplaza el índice); gurul/Leap documentó jitter atribuible exactamente a la cola de Schmitt al soltar un dedo.\[2\]
- **Drag:** pinch mantenido + movimiento; soltar con histéresis.
- **Scroll:** pinch con dos dedos o "pinch y arrastre" con modo de inercia; enviar fases de scroll (began/changed/ended) para que macOS aplique la física nativa.
- **Zoom/rotación/ventanas:** gestos bimanuales sobre una capa de overlay propia y la API de Accesibilidad (`AXUIElement`) para mover y redimensionar ventanas.
- **Midas Touch:** la mano siempre está "visible"; nada debe activarse por estar presente. Solo el pinch (o una pose explícita) activa; las poses estáticas requieren mantenerse (anillo de progreso, como en gurul/Leap) y solo para comandos no frecuentes.\[2\]
- **Falsos positivos:** medir en sesiones de tecleo y uso de ratón reales; el volumen de interacción sobre el teléfono está naturalmente separado del teclado, lo cual ayuda.
- **Pérdida y readquisición:** al recuperar tracking, no reanudar el arrastre hasta confirmar estado de pinch con alta confianza durante 1–2 frames.

## 10. Integración con macOS

| Opción | Pros | Contras | Veredicto |
|---|---|---|---|
| `CGEventPost` (Quartz Event Services) | Movimiento, botones, scroll con fases y unidades de píxel; sistema-wide; probado por todos los proyectos revisados | Requiere permiso de Accesibilidad; no puede sintetizar gestos de trackpad multitáctil | **Primario** |
| CoreHID `HIDVirtualDevice` (macOS 15+) | Dispositivo HID real visto por el sistema, sin extensión DriverKit | Requiere el entitlement `com.apple.developer.hid.virtual.device` gestionado por Apple | Mejora futura si se obtiene el entitlement\[51\]\[52\] |
| DriverKit (Karabiner-VirtualHIDDevice) | Teclado/ratón virtuales a nivel de driver | El cliente debe ejecutarse como root; entitlements de DriverKit | Innecesario si `CGEvent` basta\[53\] |
| Trackpad multitáctil virtual | Gestos nativos (pinch-zoom, Mission Control) | Sin API pública; incluso proyectos de pantallas táctiles externas confirman que no hay equivalente público | No disponible\[51\] |
| Capa de overlay propia (AppKit/Metal) | Interacciones espaciales ricas, feedback visual del estado del pinch | Solo dentro de lo que el overlay controla | Complemento |

**Recomendación:** comportarse como un **ratón virtual + scroll con fases** vía `CGEvent`, más una capa de overlay para feedback visual y manipulación de ventanas por Accesibilidad. El feedback visual (anillo que se cierra al acercarse el pinch) es crucial para la sensación de inmediatez.

**Lenguajes:** Swift para la app y la integración con el sistema; el hot path (receptor, estimador, máquina de estados) en C/C++ o Swift sin asignaciones; Metal solo para el preprocesado de imagen en el iPhone; Core ML para la inferencia. Rust no aporta nada que justifique la frontera FFI aquí.

## 11. Evaluación del rendimiento

1. **Movimiento a fotón:** cámara de alta velocidad (≥240 fps; mejor 960–1000 fps) que filme la mano y la pantalla en la misma toma, como hizo Pose-on-the-Go (358 ms medidos así).\[5\] Mejor aún: un actuador mecánico (servo o péndulo) con una mano artificial y un fotodiodo en la pantalla para obtener cientos de muestras automáticas → P50/P95/P99.
2. **Latencia por etapa:** timestamps `mach_absolute_time` en cada frontera (presentación del buffer, inicio y fin de inferencia, envío, recepción, `CGEventPost`), con offset de relojes estimado; reportar distribución, no media.
3. **Frecuencia y frames perdidos:** contador de secuencia; histograma de intervalos entre actualizaciones en el Mac.
4. **Jitter estático:** mano fija en soporte durante 60 s → desviación estándar de cada landmark en mm y del cursor en px.
5. **Precisión espacial:** comparar con un sistema de captura de movimiento de referencia o con un Leap Motion Controller 2 como referencia relativa.
6. **Rendimiento de apuntado:** tareas de Fitts (ISO 9241-411) → throughput en bits/s vs trackpad y ratón; tasa de error por tamaño de objetivo (el jitter aumenta drásticamente los errores en objetivos pequeños, según la literatura citada en el paper del 1€).\[49\]
7. **Gestos:** precisión, latencia de detección del pinch (desde el contacto físico de los dedos, visto por la cámara de alta velocidad) y **falsos positivos por hora** durante tecleo, uso del ratón y conversación.
8. **Oclusión:** tiempo de recuperación tras ocultar/mostrar la mano; tasa de pérdida por pose.
9. **Sostenibilidad térmica:** sesiones de 60 min registrando `systemPressureCost`, fps, latencia P95 y temperatura; el sistema debe mantener P95 ≤ objetivo tras la saturación térmica.
10. **Sensación de respuesta:** combinar métricas objetivas con umbrales de detección de latencia mediante protocolos psicofísicos (escalera adaptativa comparando latencia añadida artificialmente), en lugar de opiniones.

## Caveats

- **Cifras de latencia de componentes en iPhone recientes:** no encontré benchmarks controlados de lectura del sensor+ISP ni de inferencia en A17/A18; el presupuesto de §7 es una estimación de ingeniería que debe validarse primero.
- **Mediciones de comunidad:** varias cifras (AWDL, tasas de AirPods, tiempos de Vision en iPhone 15 Pro) provienen de repositorios o artículos individuales, no de estudios controlados. Las cifras de Road to VR combinan medición propia con latencias de passthrough de OptoFidelity; para visionOS 2 solo existe una estimación teórica (mejora de hasta 22 ms), no una medición.\[1\]\[54\]
- **Afirmaciones del fabricante:** el procesamiento "sub-ms" de Ultraleap procede de benchmarks internos.\[39\]
- **APIs no documentadas:** el transporte USB vía `usbmuxd` usa un protocolo no documentado por Apple; podría cambiar. `HIDVirtualDevice` requiere un entitlement que Apple concede caso por caso.\[55\]
- **Sin auditoría de código:** las conclusiones sobre repositorios se basan en su documentación y README, no en una revisión completa del código.
- **Hipótesis abiertas:** rendimiento del modelo en vista inferior tras afinado, viabilidad de iluminación de relleno, y si el acelerómetro del iPhone distingue toques en mesa del tecleo.

## Sources

1. [Vision Pro and Quest 3 Hand-tracking Latency Compared](https://roadtovr.com/apple-vision-pro-meta-quest-3-hand-tracking-latency-comparison/)
2. [GitHub - gurul/Leap: Hand tracking → real macOS cursor input. Point to move, pinch to click — Leap Motion or plain webcam.](https://github.com/gurul/Leap)
3. [GitHub - aysunsuleymanii/LeapMotion: A macOS application that translates Ultraleap (Leap Motion) hand tracking into native system-wide multi-touch gestures and 3D-exclusive interactions — replacing the trackpad entirely, for any application. · GitHub](https://github.com/aysunsuleymanii/LeapMotion)
4. [GitHub - teobabic/Simo: An iPhone app enabling hand, head, eye and body motion tracking. · GitHub](https://github.com/teobabic/Simo)
5. [Practical and Rich User Digitization](https://arxiv.org/pdf/2403.00153)
6. [GitHub - mcpeixoto/MotionCues: Vehicle Motion Cues for macOS — dots at the screen edges move with the car's real acceleration to reduce motion sickness. Menu-bar app plus an iPhone sensor companion. Swift/SwiftUI, no telemetry, no dependencies. · GitHub](https://github.com/mcpeixoto/MotionCues)
7. [Leap Motion Controller TM The world’s leading hand tracking technology](https://cdn.sparkfun.com/assets/9/6/c/2/5/DS-16844-Leap_Motion_Controller_Optical_Hand-Tracking_Module.pdf)
8. [Leap Motion Controller 2 Smaller, lighter, better. The second generation of](https://www.mouser.com/datasheet/2/1031/Ultraleap_Leap_Motion_Controller_2_Datasheet-3364400.pdf)
9. [Inside-out tracking - VR & AR Wiki - Virtual Reality & Augmented Reality Wiki](https://vrarwiki.com/wiki/Inside-out_tracking)
10. [解密Oculus Quest手勢追蹤系統：MEgATrack Hand Tracking](https://medium.com/%E8%BB%9F%E9%AB%94%E4%B9%8B%E5%BF%83/%E8%A7%A3%E5%AF%86oculus-quest%E6%89%8B%E5%8B%A2%E8%BF%BD%E8%B9%A4%E7%B3%BB%E7%B5%B1-megatrack-hand-tracking-547008f016a6)
11. [Create enhanced spatial computing experiences with ARKit - WWDC24 - Videos - Apple Developer](https://developer.apple.com/videos/play/wwdc2024/10100/)
12. [visionOS 2 Also Improves Apple Vision Pro's Hand Tracking](https://www.uploadvr.com/visionos-2-improves-apple-vision-pro-hand-tracking/)
13. [SoundWave: Using the Doppler Effect to Sense Gestures](https://www.microsoft.com/en-us/research/wp-content/uploads/2016/11/GuptaSoundWaveCHI2012.pdf)
14. [A Survey on Acoustic Sensing](https://arxiv.org/html/1901.03450v1)
15. [1 Toffee: Enabling Ad Hoc, Around-Device Interaction](https://chrisharrison.net/projects/toffee/ToffeeCMU.pdf)
16. [Toffee](https://dx.doi.org/10.1145/2628363.2628383)
17. [SurfaceXR: Fusing Smartwatch IMUs and Egocentric Hand Pose for Seamless Surface Interactions](https://arxiv.org/pdf/2603.19529)
18. [Depth Estimation: Revolutionizing Photography and AR with iPhone's LiDAR Technology](https://www.opencv.ai/blog/depth-estimation)
19. [LiDAR RGB-D: tracking degrades close to objects - sensor range, depth path, this host's depth weighting, or the images (compare mono)? · Issue #63 · alejandrofontan/AllFeature-VSLAM · GitHub](https://github.com/alejandrofontan/AllFeature-VSLAM/issues/63)
20. [Air Drum 네이티브 앱 (iPhone·iPad) 스펙 · Issue #1 · yeongkyo1997/air-drum · GitHub](https://github.com/yeongkyo1997/air-drum/issues/1)
21. [Which Scanner is Best? TrueDepth vs LiDAR vs Structure Sensor 3 - Structure](https://structure.io/blog/which-scanner-is-best-truedepth-vs-lidar-vs-structure-sensor-3-/)
22. [Advances in Camera Capture & Photo Segmentation - WWDC19 - Videos - Apple Developer](https://developer.apple.com/videos/play/wwdc2019/225/)
23. [AVCaptureMultiCamSession: the real limits, and why the stock Camera app doesn't offer dual recording - DEV Community](https://dev.to/tbds_2dadf2b626f315902eae/avcapturemulticamsession-the-real-limits-and-why-the-stock-camera-app-doesnt-offer-dual-recording-4o7e)
24. [WWDC 2019 Session 249 - Introducing Multi-Camera Capture for iOS - ASCIIwwdc](https://asciiwwdc.com/2019/sessions/249)
25. [Facts of CMHeadphoneMotionManager on macOS · Issue #3 · andreaspitzer/subvox · GitHub](https://github.com/andreaspitzer/subvox/issues/3)
26. [feat(camera): steer the gimbal with AirPods head tracking by ibraschwan · Pull Request #13 · Ripwords/insta360-luna-ultra-desktop · GitHub](https://github.com/Ripwords/insta360-luna-ultra-desktop/pull/13)
27. [Shoot Macro Like a Pro on iPhone](https://www.camera-m.com/blog/shoot-macro-like-a-pro)
28. [Technical Note TN2409: New AV Foundation Camera Features for the iPhone 6 and iPhone 6 Plus](https://developer.apple.com/library/archive/technotes/tn2409/_index.html)
29. [contributors | originalUrl |](https://github.com/FiveStarsBlog/WWDCNotes/blob/main/content/notes/wwdc19/249.md)
30. [WWDC 2019 Session 225 - Advances in Camera Capture & Photo Segmentation - ASCIIwwdc](https://asciiwwdc.com/2019/sessions/225)
31. [MacBook Air - Tech Specs - Apple](https://www.apple.com/macbook-air/specs/)
32. [(PDF) ALTo: Ad Hoc High-Accuracy Touch Interaction Using Acoustic Localization](https://www.researchgate.net/publication/353941102_ALTo_Ad_Hoc_High-Accuracy_Touch_Interaction_Using_Acoustic_Localization)
33. [Silent mouthing to text from AirPods motion · Issue #1 · andreaspitzer/subvox · GitHub](https://github.com/andreaspitzer/subvox/issues/1)
34. [Touvigation: Embodied Adaptive Object Acquisition for Blind and Low-Vision Users in Unfamiliar Indoor Environments](https://arxiv.org/html/2609.21828)
35. [GitHub - reshma-merin/GestureAR · GitHub](https://github.com/reshma-merin/GestureAR)
36. [MediaPipe Hands: On-device Real-time Hand Tracking](https://www.alphaxiv.org/overview/2006.10214v1)
37. [Hand landmarks detection guide | Google AI Edge | Google AI for Developers](https://ai.google.dev/edge/mediapipe/solutions/vision/hand_landmarker)
38. [DELUGE: Decomposed Entropy-coded Live Unstructured Geometry Exchange for Real-time Particle Streaming](https://arxiv.org/pdf/2609.19750)
39. [Leap Motion Controller TM The world’s leading hand tracking technology The Leap](https://www.inforabreu.pt/cte/I_1450.pdf)
40. [Shelved: a faster wire than Bluetooth, and what it taught us · Issue #6 · ItFeelsLikeMagic/NewMotion · GitHub](https://github.com/ItFeelsLikeMagic/NewMotion/issues/6)
41. [docs(wireless): W0 measurement findings; tail accepted as known gap by jonyardley · Pull Request #159 · jonyardley/SharePad · GitHub](https://github.com/jonyardley/SharePad/pull/159)
42. [Three, Mac and USB communication - Programmer Sought](https://www.programmersought.com/article/17455181096/)
43. [rsms/peertalk](https://deepwiki.com/rsms/peertalk)
44. [Read/Write between Mac and iPhone using libusbmuxd - ios](https://ios.developreference.com/article/17666058/Read+Write+between+Mac+and+iPhone+using+libusbmuxd)
45. [AWDL goes quiet every 528 ms, and it looks exactly like your bug - DEV Community](https://dev.to/vishwas3000/awdl-goes-quiet-every-528-ms-and-it-looks-exactly-like-your-bug-2dja)
46. [실기기 측정 · Issue #8 · yeongkyo1997/air-drum · GitHub](https://github.com/yeongkyo1997/air-drum/issues/8)
47. [(PDF) 1€ Filter: A Simple Speed-based Low-pass Filter for Noisy Input in Interactive Systems](https://www.researchgate.net/publication/254005010_1_Filter_A_Simple_Speed-based_Low-pass_Filter_for_Noisy_Input_in_Interactive_Systems)
48. [One Euro Filter for Noisy Signals](https://www.scribd.com/document/898509293/Casiez-et-al-1-eur-filter)
49. [\[PDF\] 1 € filter: a simple speed-based low-pass filter for noisy input in interactive systems](https://www.semanticscholar.org/paper/1-%E2%82%AC-filter:-a-simple-speed-based-low-pass-filter-in-Casiez-Roussel/9dc90eec1eaeee77e17c21642597b871e8e7a6c8)
50. [GitHub - Diego2250/hand-teleop-sim · GitHub](https://github.com/Diego2250/hand-teleop-sim)
51. [macOS 27 native external touch: displayUUID gate findings — any DriverKit/native path? · Issue #1 · efekurucay/usethatscreen · GitHub](https://github.com/efekurucay/usethatscreen/issues/1)
52. [Core HID](https://developer.apple.com/documentation/corehid)
53. [GitHub - pqrs-org/Karabiner-DriverKit-VirtualHIDDevice · GitHub](https://github.com/pqrs-org/Karabiner-DriverKit-VirtualHIDDevice)
54. [VisionOS 2 Improvement Targets Key Vision Pro Critique Among Developers](https://www.roadtovr.com/visionos-2-hand-tracking-latency-prediction/)
55. [macOS: obtain and verify CoreHID HID Virtual Device capability · Issue #153 · luceat-lux-vestra/crossinput · GitHub](https://github.com/luceat-lux-vestra/crossinput/issues/153)
