# Plan: un framework de UI en Zig, estilo GPUI y con TigerStyle

Versión 2.3 · 18 de diciembre de 2026 · Nombre provisional: **trazo**

Consolida cuatro fuentes: la investigación "Un GPUI para Zig: viabilidad, piezas y ruta", la primera
versión de este plan (`PLAN-v1.md`), el plan alternativo de `~/outputs/gpui-zig-plan/README.md`, con
las dos revisiones de su autor, y cinco detalles de un tercer plan. Lo que nadie ha comprobado todavía está en la sección 12.

**Cómo leer los códigos.** Cada regla y cada criterio lleva uno, como `T3` o `G1.4`, entre corchetes en
el sitio donde se define. `plan/requirements.zon` dice cómo se verifica cada uno y `zig build ci` lo
comprueba. `zig build gate` lista lo que falta para cerrar la fase. Detalles en `docs/TESTING.md`.

## 1. Qué construimos

Un framework de UI nativo para Linux, en Zig, con render por Vulkan. Toma de GPUI tres ideas: el
estado vive en entidades fuera del árbol, las vistas se describen con código, y todo acaba en pocas
primitivas que dibuja la GPU. Cambia una cosa de raíz: **el árbol es retenido desde el principio**,
así que el trabajo de un frame depende de lo que cambió y no del tamaño de la ventana.

**La 0.1 se demuestra con dos programas:** un buscador de 3.000 registros que se maneja con teclado, y
una barra de escritorio para Hyprland.

**Fuera de alcance hasta la 1.0:** macOS, Windows, web, X11, un lenguaje de marcado propio y una
biblioteca grande de widgets.

### En qué se diferencia

El competidor directo es **gooey** (MIT). Ya sigue TigerStyle, usa memoria estática y tiene simulación
determinista e inspector de recursos, así que nada de eso nos distingue. **zui** (MIT, creado el 7 de
diciembre) tiene Vulkan y escena retenida, con buenas cifras propias.

| Lo que ofrecemos | gooey hoy | GPUI hoy |
| --- | --- | --- |
| Linux y Wayland primero, con layer-shell | Empezó en macOS; no encontré layer-shell | Sí tiene layer-shell |
| Trabajo por frame ligado al cambio, comprobado por una prueba | Su documentación describe reconstruir el frame | Solo con `.cached()` a mano |
| Grabar una sesión real y reproducirla | Simula desde una semilla | No se encontró |
| Hot reload que conserva el estado | Reinicia la app; solo macOS | Experimental; no admite cambios de structs |
| Varias ventanas por app | Una ventana por app | Sí |
| Lector de pantalla en Linux | No | Sí, con AccessKit |

## 2. Principios

Van al inicio de `docs/STYLE.md` y sirven para resolver propuestas que chocan entre sí.

1. Seguridad, rendimiento y experiencia de desarrollo, en ese orden. [P1]
2. Todo recurso tiene un dueño y un ciclo de vida explícito. [P2]
3. Todo tiene un límite conocido. [P3]
4. El núcleo se ejecuta sin GPU y sin ventana. [P4]
5. Todo fallo de simulación se puede repetir. [P5]
6. El render incremental produce lo mismo que reconstruir todo. [P6]
7. Una optimización necesita una medición antes y otra después. [P7]
8. La API pública es sencilla aunque por dentro no lo sea. [P8]
9. Una dependencia justifica su coste por escrito. [P9]
10. Un cambio incluye sus pruebas y su documentación. [P10]

## 3. Arquitectura

### Módulos

Cada capa es un módulo de `build.zig` que solo importa las de abajo. Un import prohibido no compila. [A1]

```
app, ejemplos, herramientas
        │
     runtime        conecta las piezas y administra su ciclo de vida
        │
     elements       div, text, image, list, text_input
        │
       core         entidades, vistas, reconciliación, foco, acciones, eventos
     ┌──┼─────────┐
  layout  text   scene
     └──┼─────────┘
      stdx          pools, arenas, geometría, PRNG

  platform  →  wayland | headless
  gpu       →  vulkan  | recorder
```

`core` no conoce Wayland ni Vulkan. Solo `runtime` importa `platform` y `gpu`. [A2]

### El árbol retenido

La primera versión ponía los nodos en preorden contiguo. **Era un error:** insertar una fila arriba
desplaza miles de nodos y cambia índices que otras partes guardan. Queda así:

- Cada nodo ocupa una **posición estable** en un pool, con generación.
- El orden se guarda en **enlaces por índice** `u32`: padre, primer hijo y siguiente hermano. Se
  recorre con bucles, sin recursión.
- Los campos se separan en arreglos (SoA), para que cada recorrido lea solo lo que usa.
- La posición de un nodo es **relativa a su padre**.
- Las primitivas van en **bloques por vista**, cada uno con su desplazamiento. Mover una vista o hacer
  scroll cambia ese desplazamiento, sin regenerar el bloque.

Esto tampoco es gratis: insertar al inicio de una lista sin virtualizar cambia la posición de todos
los hermanos. La promesa exacta es **trabajo ligado a los nodos cuyo resultado cambia**.

### Un frame

1. **Vaciar la cola de eventos**, con un máximo por vuelta [A5]. Los callbacks de Wayland solo encolan.
2. **Resolver cada entrada contra el último frame presentado** [A3] (ver abajo), no contra el que se
   prepara. gooey encontró este fallo: una tecla llegaba a un botón tapado por un diálogo todavía visible.
3. **Ejecutar handlers**, que cambian entidades y marcan vistas sucias.
4. **Describir** las vistas sucias en la arena del frame.
5. **Reconciliar** con los nodos retenidos y marcar qué cambió: layout, texto o pintura.
6. **Layout** hasta el primer ancestro cuyo tamaño no depende del cambio.
7. **Pintar** las primitivas sucias y **publicar** el frame.

Si no hay nada sucio, no hay frame. [A4]

**Estados de un frame:** en construcción → preparado → enviado → presentado → retirado. También puede
acabar descartado, por ejemplo al cambiar de tamaño. Cada frame tiene un número que lo une a sus zonas
de clic y a sus recursos.

Saber cuándo se presentó es una capacidad opcional: `presentation-time` de Wayland o
`VK_KHR_present_wait`, que el driver de este equipo anuncia. Nunca se espera bloqueando el hilo
principal. Si no hay ninguna, se usa el aviso de frame del compositor como aproximación.

### Publicar es todo o nada

Un frame rechazado no cambia nada visible [A6].

Escena, zonas de clic, layout y referencias a recursos se publican juntos. La transacción es del frame
completo, porque el layout de una vista también afecta a sus ancestros.

| Paso | Qué hace | ¿Puede fallar? |
| --- | --- | --- |
| `prepare` | Describir vistas, procesar texto, preparar glifos | Sí |
| `validate` | Contar lo que hará `commit`, en el mismo orden, y comprobar que cabe | Sí |
| `commit` | Liberar primero, reservar después, escribir | No: devuelve `void` |

`prepare` y `validate` no cambian nada visible, así que no hace falta deshacer. Los pools son nuestros:
lo que `validate` contó sigue libre en `commit`. Probado en S3+S8; detalles en el ADR 0001.

Si se agota un presupuesto [A7]:

- Se avisa con el pool, su capacidad, lo pedido y la vista. En Debug, además, se detiene.
- No se reintenta hasta que algo cambie, para no repetir el fallo en cada frame.
- Los cambios de estado de la app **se conservan**. El modelo puede ir por delante de la pantalla, y
  por eso un evento sobre una entidad ya destruida se descarta y se cuenta.

### El estado de la app

Primera versión: ningún estado puede contener punteros. Era demasiado estricta. Propuesta actual, que
**se decide con la prueba S7**:

| Categoría | Regla | Qué se obtiene |
| --- | --- | --- |
| Motor | Índices y handles, nunca punteros | Copias y comparación directas |
| Estado de vista, por defecto | Sin punteros, comprobado al compilar | Copia directa con el mismo esquema y recursos restaurables. Si cambia el esquema, migración explícita |
| Datos de la app, declarados aparte | Memoria propia con dueño explícito; la vista guarda un handle | Libertad total. Viaje en el tiempo solo si definen `snapshot` y `restore` |

No tener punteros no basta para restaurar: un handle puede señalar un recurso externo que ya no existe,
y el formato puede cambiar entre versiones. Cada grabación lleva versión y se valida al cargarla. [A8]

### Recursos de la GPU

| Recurso | Regla |
| --- | --- |
| Buffers de instancias | Uno por frame en vuelo; se reutiliza cuando su fence termina [A9] |
| Atlas de glifos | No se desaloja un glifo usado por un frame en vuelo [A10] |
| Texturas | Cola de destrucción diferida, con límite [A11] |
| Swapchain | Se recrea sin destruir la anterior hasta que la GPU la suelte; tamaño cero = no dibujar [A12] |
| Zonas de clic | Pertenecen al frame presentado, no al que se prepara |
| Dispositivo perdido | Error recuperable: recrear todo desde la escena retenida [A13] |

### Sobrecarga de entrada [A14]

Los movimientos seguidos del ratón se fusionan. La cola reserva sitio para cerrar la ventana y soltar
teclas. Si aun así se llena, se cancelan captura y composición, se reinicia el estado de teclado y la
pérdida queda en la grabación.

### Decisiones y quién las cierra

Cada una será un ADR en `docs/adr/`.

| # | Decisión | Estado |
| --- | --- | --- |
| 1 [D1] | Invalidar por vista, con marcas por nodo | **Confirmada por S3** (ADR 0001) |
| 2 [D2] | Nodos con posición estable y enlaces por índice | **Confirmada por S3** (ADR 0001) |
| 3 [D3] | Estado sin punteros por defecto, con salida explícita | La decide S7 |
| 4 [D4] | Un solo pipeline con campo `kind` por instancia | La decide S2 |
| 5 [D5] | Memoria reservada al iniciar, con `Limits` por app | Tomada |
| 6 [D6] | Reloj, entrada, tareas y azar entran por una sola cola | Tomada |
| 7 [D7] | Handler = función + entidad + argumento `u64` | S4 revisa cómo sobrevive a una recarga |
| 8 [D8] | Bindings generados al compilar | **Confirmada por S5** (ADR 0002) |
| 9 [D9] | Motor flex propio e incremental | Tomada |
| 10 [D10] | Publicación todo o nada, contando antes de modificar | **Confirmada por S8** (ADR 0001) |

### Ritmo

El ritmo lo marca el frame callback de Wayland, nunca la swapchain, con dos frames pendientes como
mucho [A15]. Sale de S1 (ADR 0002).

### Presupuesto estimado

Cálculo a mano para una ventana grande, no una medición:

| Recurso | Cuenta | Memoria |
| --- | --- | --- |
| Nodos | 16.384 × 200 B | 3,1 MiB |
| Primitivas | 65.536 × 96 B × 3 frames en vuelo | 18 MiB |
| Atlas de glifos | 2048 × 2048, 1 byte | 4 MiB |
| Atlas a color | 1024 × 1024, 4 bytes | 4 MiB |

A 165 Hz un frame dura 6,06 ms. La meta de 1 ms de CPU del núcleo usa un sexto.
CPU y GPU trabajan en paralelo y cada una tiene ese límite, pero cumplirlo no asegura 165 fps: también
depende del compositor. Por eso los fps y la cadencia se publican, sin ser criterio.

## 4. TigerStyle desde el primer commit

`docs/STYLE.md` parte del de Hyprhand, y `tools/tidy.zig` de la base de Upkeep.

**Comprobado por herramienta**, con una muestra que cumple y otra que falla para cada regla:

- `zig fmt` [T1], 100 columnas [T2] y 70 líneas por función [T3].
- `snake_case` en funciones y archivos [T4].
- Sin recursión directa [T5], sin `catch {}` mudo [T6] y sin `usize` en structs propios [T7].
- Todo `TODO` lleva número de issue [T8].
- `std.debug.assert` está prohibido, en favor de `stdx.assert` [T9].
- `@setFloatMode(.optimized)` está prohibido: cambia los resultados y una grabación dejaría de
  reproducirse igual [T10].
- Las capas deterministas no tocan reloj, hilos, archivos, sistema ni direcciones de memoria [T11].
- Todo archivo se usa desde algún sitio [T12].

**Comprobado en revisión**, porque ninguna herramienta puede juzgarlo:

- Dos aserciones útiles por función de media, y a ambos lados de cada frontera [T13].
- Unidades al final del nombre (`latency_ms_max`) y comentarios que explican el porqué [T14].
- `options: struct` cuando dos argumentos se confunden [T15].

### Aserción, pánico o error

`std.debug.assert` se vuelve comportamiento indefinido en ReleaseFast si la condición falla, y una
biblioteca no controla en qué modo la compilan. Por eso el proyecto usa **`stdx.assert`, propio y
activo en todos los modos**: si falla, termina con `@panic`. Solo se quita en un bucle concreto, con
una medición que lo justifique y un comentario en el sitio [T16].

| Situación | Tratamiento |
| --- | --- |
| Invariante interna rota | `stdx.assert` |
| Uso incorrecto detectable al compilar, como un atajo a una acción que no existe | `@compileError` [T17] |
| Uso incorrecto de la API en ejecución, como prestar dos veces una entidad | `@panic` en todos los modos, con un mensaje que nombra la entidad y la causa [T18] |
| Handle de una entidad ya destruida | Resultado opcional: es una situación normal [T19] |
| Compositor, fuentes, archivos, portapapeles, GPU | Error o validación |
| Presupuesto agotado | Se conserva el frame anterior |

El doble préstamo no devuelve error a propósito. Obligaría a poner `try` en cada acceso al estado por
algo que quien programa no puede resolver en ejecución.

Ninguna entrada externa puede provocar un pánico por sí sola. El simulador lo comprueba. [T20]

### Otras adaptaciones

- **Memoria.** El código propio no asigna después de `init`; un allocator con fases lo verifica [T21].
  FreeType recibe un allocator nuestro. HarfBuzz, el driver y la recreación de la swapchain son
  excepciones escritas, con dueño, límite y prueba.
- **Dependencias.** Lista cerrada [T22]: libwayland-client, xkbcommon, Vulkan, HarfBuzz, FreeType y
  Fontconfig del sistema, más los generadores de bindings fijados por hash. Segmentación y texto
  bidireccional: ADR en la fase 3, entre biblioteca y tablas propias.
- **Herramientas en Zig**, sin scripts de Bash o Python en el repositorio [T23].

## 5. Cómo se prueba

| Qué | Cuándo |
| --- | --- |
| Unitarias en Debug y ReleaseSafe, con límite vacío, exacto y superado [K1] | Cada cambio |
| Layout contra los casos de Taffy; Unicode contra los archivos de UAX #9, #14 y #29 [K2] | Cada cambio |
| Simulador con semillas fijas: incremental = completo, foco válido, sin handles viejos [K3] | Cada cambio |
| Simulador con semillas al azar [K4] | Cada noche |
| Fallo de cada asignación de `init`, y de llamadas a C y GPU con dobles [K5] | Cada cambio |
| Imágenes de referencia con Vulkan por software y fuentes fijadas [K6] | Cada cambio |
| Proyecto externo que instala el paquete y compila [K7] | Cada cambio |
| App real en una sesión aislada de Hyprland, y otra en un segundo compositor [K8] | Antes de cada versión |

El simulador usa semillas propias, como TigerBeetle. Cada fallo imprime semilla y commit, y **se
reduce solo: quitar cualquier evento haría que dejara de fallar** [K9]. Esa secuencia se guarda como prueba de
regresión.

**Comparar con una reconstrucción no basta.** Comparten código, así que repiten los mismos errores: en
S3 un color que nunca se escribía pasó inadvertido. El simulador también compara la escena con el
modelo de la app, mediante código independiente. Además, se inyectan fallos a propósito para comprobar
que los detecta [K10].

**Dos niveles de determinismo:**

- **Estricto:** mismo binario, configuración, recursos y orden de entradas dan el mismo estado y la
  misma escena. Se comparan valores lógicos serializados, nunca los bytes de los structs [K11].
- **Lógico:** entre entornos compatibles se conserva el comportamiento observable de la app.

Los píxeles se comparan siempre con una tolerancia documentada. [K12]

**Grabaciones.** Grabar una sesión real se activa a mano. El portapapeles y los campos sensibles no se
guardan nunca [K13]. En el repositorio solo entran datos sintéticos. Ningún pull request externo se ejecuta
en la máquina personal de quien mantiene.

### Protocolo de medición [K14]

- ReleaseFast, 1920 × 1080, escala 1× y luego fraccional.
- Cinco corridas por variante, 5 s de calentamiento y 30 s de captura, alternando el orden.
- Se publican datos crudos, p50 y p99, hardware, driver, compositor, versión de Zig y commit.
- Comparar con otro framework exige la misma app, máquina y protocolo.
- Se publican también los resultados en los que perdamos.

## 6. Fase 0: experimentos

Código desechable en la rama `phase-0`, que no se fusiona y se ve en `experiments/`. Lo que queda es el ADR. **Los
criterios se fijan aquí, antes de medir.**

| Prueba | Prioridad | Pregunta | Se acepta si |
| --- | --- | --- | --- |
| **S1 ventana ✔** [S1] | Crítica | ¿Se redimensiona bien en Hyprland con NVIDIA? | Sin parpadeo ni errores de validación |
| S2 pipeline [S2] | Alta | ¿Uno solo o uno por primitiva, con 33.000 instancias? | Se elige por CPU y GPU |
| **S3 invalidación ✔** [S3] | Crítica | ¿El costo depende del cambio? | Con la transacción activa, cambiar una fila cuesta con 3.000 como mucho el doble que con 100 |
| S4 hot reload [S4] | Exploratoria | ¿Qué pasa con los punteros a función guardados en los nodos? | El handler funciona tras recargar un `.so` |
| **S5 bindings ✔** [S5] | Crítica | ¿vulkan-zig y zig-wayland funcionan con 0.17.1? | Compilan y abren ventana |
| S6 referencia [S6] | Informativa | ¿Cuánta CPU gastan gooey, GPUI y zui en actualizar la interfaz? | Tabla reproducible |
| S7 estado [S7] | Alta | ¿Es cómoda la regla sin punteros? | Los tres casos se escriben sin rodeos frente a la misma versión con slices |
| **S8 transacciones ✔** [S8] | Crítica | ¿Se recupera un frame sin copiar el árbol? | Un frame rechazado no cambia la escena ni deja fugas |

**S1 pasa con un límite conocido:** cero errores de validación y el contenido no parpadea, pero los bordes
derecho e inferior van unos píxeles por detrás al redimensionar, parecido a GTK.

**S3 y S8 están hechas y pasan.** Comparten código en `experiments/s3_s8_update/`.

| Actualización, p50 | 100 filas | 3.000 filas | 10.000 filas |
| --- | --- | --- | --- |
| Cambiar un color o un texto | 180 ns | 200 ns | 210 ns |
| Scroll de una lista virtualizada | 430 ns | 430 ns | 430 ns |
| Insertar al inicio, sin virtualizar | 0,73 µs | 16 µs | 53 µs |
| Cambiar el ancho de la columna | 4,9 µs | 161 µs | 541 µs |
| Reconstruir todo | 15 µs | 495 µs | 1,65 ms |

La razón es 1,11 en p50 y 1,43 como máximo en p99, frente al límite de 2. Son tiempos del algoritmo con
texto y layout simulados y sin GPU: valen para ver cómo crece, **no para comparar con otros
frameworks**.

**S6 compara solo la CPU de actualizar la interfaz**, con 3.000 filas en reposo, construcción inicial,
cambio de una fila y scroll. Si un framework no permite aislar ese tiempo, se publica aparte. La
comparación completa llega en la fase 5.

**S7 usa tres casos sin ventana:** un formulario con textos variables, una lista de 100.000 registros
externos y una petición HTTP que llega cuando la vista ya no existe. Un editor, un visor de imágenes y
más se prueban con el framework real.

**S4 no bloquea.** Se hace ahora porque afecta a cómo se guardan los handlers.

### Qué hacemos con el resultado

| Resultado | Acción |
| --- | --- |
| Se cumplen los criterios | Seguir a la fase 1 |
| Falla una prueba crítica por una causa identificada | Rediseñar y repetir, **dos veces como máximo** |
| Sigue fallando | Replantear el proyecto o contribuir a gooey |

## 7. Fases y versiones

Una capa no se empieza antes de su fase, según `plan/layers.zon` [F2].

Sin fechas: dependen de quién escriba el código. El plan alternativo estimaba de 19 a 31 semanas para
una persona a tiempo completo, sin datos detrás y con otro alcance.

**Antes de cada fase** se escribe un cálculo de una página en `docs/budgets/` [F1]: memoria, ancho de banda y CPU por frame de
lo que se va a construir. Al cerrarla se compara con lo medido y se anota la diferencia.

| Fase | Entrega | Criterio para cerrarla |
| --- | --- | --- |
| 1 · Ventana y escena | CI, `tidy`, ADR, ventana, rectángulos, sombras, recorte | Cero avisos de validación [G1.1], corrupción visual [G1.2] y fugas [G1.3]; con 1.000 rectángulos, CPU [G1.4] y GPU [G1.5] por debajo de 6,06 ms en p99, cada una; **repositorio público** [G1.6] |
| 2 · Núcleo retenido | Entidades, reconciliación, flex, cola de eventos, simulador | Incremental = completo en 10 millones de eventos simulados [G2.1]; cero asignaciones tras `init` [G2.2] |
| 3 · Texto → **0.1-alpha** | Shaping, atlas, fuentes de respaldo, emoji, bidireccional, corte de líneas | "tiếng Việt", "مرحبا" y una línea que los mezcla se ven bien [G3.1]; contador instalado desde un proyecto externo [G3.2] |
| 4 · Interacción → **0.1** | Foco, acciones y atajos validados al compilar, campo de texto, teclas muertas, portapapeles, scroll, lista virtualizada, layer-shell experimental | El buscador se usa entero con teclado [G4.1]; la barra funciona a diario en tu escritorio [G4.2] |
| 5 · Medición → **0.2** | IME, deshacer, grabar y reproducir, gui-bench y los 9 escenarios de GPUI | p99 menor de 1 ms de CPU en cursor y scroll con 3.000 filas, o la brecha publicada y explicada [G5.1] |
| 6 · Escritorio → **0.3** | Varias ventanas; la pantalla principal de Upkeep portada | Upkeep en uso diario con trazo [G6.1] |
| 7 · Herramientas → **0.4** | Memoria por vista, inspector con origen en el código, hot reload, viaje en el tiempo | Reproducir un fallo, corregirlo y ver el arreglo sin perder la sesión [G7.1] |
| 8 · Camino a **1.0** | AT-SPI con Orca, portales, documentación, API estable | Dos apps reales en uso, una ajena [G8.1]; dos versiones seguidas sin romper la API [G8.2] |

Notas:

- Rol, nombre y estado accesible van en la API desde la fase 4, aunque AT-SPI llegue en la 8.
- Layer-shell en la 0.1 es una sola superficie. Si retrasa el buscador, pasa a la 0.2.
- Las teclas muertas van en la 0.1 porque sin ellas no se puede escribir "á". Las resuelve xkbcommon.
- El hot reload compara la huella de los structs, pero no se fía solo de ella: exige versión de ABI y
  migración explícita, y conserva la versión anterior si la carga falla.

## 8. Proyecto de código abierto

- **Licencia: Apache 2.0**, como GPUI y TigerBeetle [R1].
- **Código ajeno:** se estudia, pero no se copia sin atribución en `THIRD_PARTY_NOTICES.md` [R2].
- **Idioma:** código, commits y documentación en inglés. Este plan es la excepción [R3].
- **Cambios:** pull requests pequeños, historial lineal, mensajes con el porqué. Una decisión de
  arquitectura lleva ADR [R4].
- **CI:** `zig build ci` hace lo mismo en local y en GitHub. Acciones fijadas por SHA y permisos
  mínimos [R5].
- **Zig:** solo la versión estable, hoy 0.17.1 [R6].
- **Versiones 0.x:** las rupturas van en versiones menores y con guía de migración [R7].

La documentación crece con el código. Se empieza con `STYLE.md` y `ARCHITECTURE.md`; `TESTING.md` llegó
con el simulador y `BENCHMARKS.md` llega con la primera medición. Siete documentos antes del primer módulo
quedarían desfasados enseguida.

```
trazo/
├── build.zig  build.zig.zon  README.md  LICENSE  CHANGELOG.md  AGENTS.md
├── CONTRIBUTING.md  SECURITY.md  CODE_OF_CONDUCT.md  THIRD_PARTY_NOTICES.md
├── PLAN.md    plan/  requirements.zon  layers.zon
├── docs/      STYLE.md  ARCHITECTURE.md  TESTING.md  adr/  budgets/
├── evidence/  mediciones y testimonios que cierran criterios
├── src/       stdx/  layout/  text/  scene/  core/  elements/  runtime/
│              platform/  gpu/  simulator/  trazo.zig
├── tools/     tidy, verificador del plan, runner de pruebas, inyector de fallos
├── shaders/   GLSL y su SPIR-V; la CI comprueba que coinciden
├── examples/  counter  search  bar
├── tests/     external_consumer/  regressions/  faults.zon
└── bench/
```

## 9. Riesgos

| Riesgo | Señal temprana | Respuesta |
| --- | --- | --- |
| La reconciliación es más compleja de lo previsto | Fallos repetidos del simulador en la fase 2 | No avanzar al texto hasta que pase |
| gooey o zui cubren el mismo hueco | Publican layer-shell o grabación de sesiones | Revisar el alcance al cerrar cada fase |
| La regla sin punteros molesta | S7 | Cambiar el valor por defecto antes de publicar la API |
| Parpadeo con NVIDIA y Wayland | S1 | Probar también con Mesa antes de culpar al código |
| El texto se alarga | La fase 3 crece | Cerrar la alpha con latino y vietnamita; el resto, antes de la 0.1 |
| Cada versión de Zig rompe código | Cambios como los de 0.16 y 0.17 | Solo versiones estables y pocas dependencias |

## 10. Primeros pull requests

Después de la fase 0:

1. Paquete mínimo, proyecto externo que lo consume, licencia, README y STYLE.
2. `tidy.zig`, con muestras inválidas que deben fallar, y CI.
3. `stdx`: `assert` propio, pool con generaciones, arena con límite, allocator con fases, PRNG.
4. ADR con los resultados de la fase 0.
5. Contrato de `platform`, reloj inyectable, cola de eventos y backend sin ventana.
6. Ventana Wayland: configurar, escalar y cerrar sin fugas.
7. Vulkan: color de fondo, recrear la swapchain, tamaño cero y cierre con trabajo pendiente.
8. Rectángulos, recorte y primera imagen de referencia.

## 11. Decisiones abiertas

1. **¿Quién escribe el código del framework?** [O1] Bloquea la fase 1. Propuesta: lo implemento yo en
   pull requests pequeños, y tú escribes las partes que quieras aprender.
2. **Nombre, licencia y momento de publicar.** [O2] Propuesta: trazo, Apache 2.0 y al cerrar la fase 1.
   Hacen falta antes de publicar. Solo busqué el nombre en repositorios Zig de GitHub.

## 12. Lo que nadie ha comprobado

- gooey, GPUI, zui y zig-uikit no se compilaron ni se midieron. Lo dicho sale de su código y su
  documentación. Las cifras de zui son de su autor.
- S1 no se ha ejecutado con escala fraccional, ni en Mesa, ni al pasar de un monitor a otro.
- gui-bench solo se conoce por el README de zui (S6).
- El pipeline único es diseño, no código.
- S3 y S8 no incluyen texto real, un motor flex real, subida a la GPU ni pools fragmentados por un uso
  largo. La geometría solo se comparó con la reconstrucción.
- **Sí se probó con 0.17.1:** la comprobación de punteros al compilar, los handles con generación, la
  restauración de un pool por copia, y que las cinco bibliotecas C de texto y plataforma enlazan.
- En este equipo faltan `vulkan-headers` (no hace falta: `vk.xml` va fijado) y `vulkan-swrast`.
