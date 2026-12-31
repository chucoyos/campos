# Propuesta de Arquitectura y Flujos Operativos: Aplicación Logistics "Campos"
**Sistema Modular de Desconsolidación de Contenedores y Patio de Maniobras**

---

## 1. Visión General del Sistema
La aplicación **Soluciones Campos** es una plataforma web logística diseñada para gestionar dos módulos de operación portuaria y terrestre de bajo acoplamiento pero alta integración:
1. **Módulo de Desconsolidación (Desycon) y Despacho:** Manejo de mercancía suelta asociada a un Conocimiento de Embarque Master (`MasterBl`), vaciado de contenedores y entrega a transporte terrestre.
2. **Módulo de Patio de Maniobras y Resguardo:** Control de ingreso, posicionamiento, traspaleo, resguardo de contenedores independientes y salida mediante pases de garita (`GatePass` / `Eir`).

---

### 2. Flujo de Desconsolidación e Ingreso

```
[Ingreso MBL/Excel] ──> [Generación EIR + QR] ──> [Escaneo en Caseta / Asignación Ubicación]
                                                                  │
[Bodega / Registro Ubicación] <── [Desycon + Registro Fotos] <─── [Notificación Grúa]
            │
[Estatus Contenedor: Vacío] ──> [Notificación Grúa a Patio Vacíos] ──> [Asignación Transporte Vacío]
```

1. **Captura de MBL:**
   * El cliente o personal interno registra el MBL.
   * Cada contenedor, tanto de MBL como de resguardo, requiere una categoría (`Imp`, `Exp`, `N/A` o `Empty`). Los registros anteriores pueden conservar la categoría vacía; la base de datos no impone esta validación.
   * Carga masiva mediante plantilla de Excel con la relación de contenedores, su categoría y el desglose de carga (rollos o lingotes de acero).
   * Administración puede eliminar un MBL y sus capturas únicamente tras revisar y confirmar el detalle. Todos sus contenedores deben estar activos, sin ciclo cerrado ni ubicación en patio; las referencias operativas, listas de trabajo y secciones de patio bloquean toda la eliminación. Se borran también mercancías confirmadas, eventos, inventario inicial y su auditoría, documentos y fotografías; la mercancía desaparece del inventario de la aplicación aunque exista físicamente. Si los datos cambian durante la revisión, debe revisarse de nuevo.
2. **Control de Acceso (EIR & QR):**
   * Emisión automática del PDF EIR con un código QR único.
   * Al arribo, caseta escanea el QR $\rightarrow$ Redirección a la vista de detalle del contenedor.
   * Registro de fotos de entrada, captura de movimiento y notificación automática a la **Grúa** con la ubicación asignada en patio.
3. **Traslado a Desycon:**
   * Personal interno genera listas de trabajo específicas para la grúa.
   * Movimiento del contenedor del patio al área de **Desycon** (Desconsolidación).
4. **Proceso de Desconsolidación y Bodega:**
   * Desde el detalle del MBL, administración o el cliente titular (mientras el MBL esté abierto para el cliente) puede confirmar en bloque las capturas ordinarias de sus contenedores. El resumen identifica capturas confirmadas, vacías, faltantes y de inventario inicial. Si falta alguna captura o está vacía, no se confirma ninguna. Las capturas de inventario inicial se excluyen y se confirman individualmente; si el resumen cambia, debe revisarse de nuevo. Cada confirmación conserva la auditoría individual.
   * Captura de evidencia fotográfica agrupada por etapas:
     * *Apertura*
     * *Desconsolidación*
     * *Contenedor Vacío*
   * **Maniobra de Montacargas:**
     * Descarga de mercancía y colocación en bodega (agrupada por contenedor origen).
     * Registro de ubicación en bodega mediante **etiquetas QR adheribles** por bulto/lote de acero.
   * **Proceso `Deconsolidation`** (uno por contenedor con MBL, se crea al llegar a DESYCON o manualmente desde `/deconsolidations`): `apertura → desconsolidando → vaciado`. Opera solo el administrador (política `DeconsolidationPolicy#operator?`, punto único para abrir un rol nuevo).
     * Apertura → Desconsolidación exige ≥1 foto de apertura; Desconsolidación → Vacío exige ≥1 foto de vacío y toda la mercancía del manifiesto ubicada en bodega.
     * Las fotos usan las secciones del contenedor (`opening`, `deconsolidation`, `empty`).
   * **Consola `/forklift` (montacargas):** 1) escanea el QR del bulto (o elige la línea si no tiene QR); 2) escanea el QR fijo de la ubicación de bodega y la sección, lo que confirma el movimiento (`CargoItem#store_at!`). No ubica mientras el contenedor está en apertura. Las etiquetas QR de los bultos se imprimen desde el detalle de la desconsolidación.
5. **Cierre de Contenedor:**
   * Tras completar el vaciado, el contenedor cambia automáticamente a estatus `Vacío`.
   * Al marcar vacío se crea automáticamente la tarea de reacomodo para la grúa, con posición sugerida (sección del MBL o área del cliente) que la grúa puede cambiar; si no hay espacio libre, el administrador la crea desde la grúa.
   * Programación y asignación de transporte para retiro del contenedor vacío.

---

### Inventario inicial mediante la interfaz

Este procedimiento es exclusivo de administración y sirve para registrar inventario que ya está físicamente en las instalaciones. Antes de empezar, verificar los catálogos y las ubicaciones habilitadas de patio y bodega. Las ubicaciones existentes pueden provenir de los seeds del proyecto; revisar sus efectos antes de ejecutarlos sobre una base con datos.

1. Registrar o verificar clientes, transportes, servicios y embalajes. El intercambio de Excel descrito abajo permite trasladar estos catálogos entre entornos.
2. Crear el MBL o editar uno existente sin operaciones en conflicto. Seleccionar **Registrar como inventario inicial** e indicar, si se conoce, la fecha original del MBL. Administración puede corregir o borrar esta fecha posteriormente desde la edición; el cambio afecta los listados, filtros y la prioridad de despacho. Si se desconoce, se utiliza la fecha real de creación para ordenar, sin inventar una fecha histórica.
3. Crear o editar cada contenedor con o sin MBL, seleccionar **Registrar como inventario inicial** e indicar su estado físico, ubicación actual y fecha original de ingreso si se conoce. La ubicación es opcional; si se indica, debe estar habilitada, disponible y contar con espacio suficiente. Durante esta captura se admiten niveles superiores aunque los contenedores de soporte todavía no estén registrados: verificar la estiba física y capturar también los inferiores antes de operar. Esta excepción no aplica a los movimientos ordinarios. Un contenedor de MBL puede ubicarse en DESYCON sin iniciar la desconsolidación. Para resguardo, una fecha conocida se usa como inicio del almacenaje cuando también se indica la ubicación; de lo contrario, se deberá registrar el inicio del almacenaje antes de la salida.
4. Abrir la captura de mercancías del contenedor o crear una captura de carga general y elegir **Registrar mercancía existente como inventario inicial**. Agregar o completar las partidas con el embalaje, cantidad y peso correspondientes, su ubicación de bodega y sección reales, y la fecha original de ubicación si se conoce.
5. Confirmar solo cuando todas las partidas estén completas: la confirmación ubica todas las partidas y habilita su disponibilidad para despacho. La carga general inicial no requiere generar una recepción ficticia. Un manifiesto inicial confirmado no se puede reabrir para modificar partidas; verificarlo cuidadosamente antes de confirmar.

Las fechas históricas son opcionales y no pueden ser futuras. Administración puede consultar la auditoría con el usuario, la fecha real de captura y la información original declarada. No se fabrican pases, movimientos, órdenes ni servicios históricos. Los registros existentes solo pueden incorporarse si no tienen operaciones incompatibles; las operaciones posteriores deben seguir los flujos normales. Esta captura no sustituye la conciliación física ni importa datos de staging automáticamente.

### Intercambio de catálogos

Administración puede exportar e importar Excel desde las listas de clientes, transportes, servicios y embalajes. Las importaciones omiten registros existentes sin modificarlos y muestran las filas omitidas; una fila inválida o una identidad ambigua impide crear cualquier registro del archivo. Los servicios predeterminados se omiten, por lo que sus tarifas y días de gracia deben ajustarse manualmente. El intercambio no incluye usuarios, perfiles fiscales ni tarifas particulares.

Exportar primero el catálogo deseado para obtener sus encabezados y luego importar un archivo `.xlsx` de hasta 5 MB y 2,000 filas. Se incluyen registros activos e inactivos. Las identidades se comparan por nombre para clientes y transportes, código para embalajes y código o tipo operativo para servicios. Los campos booleanos se expresan como `true` o `false`. Revisar las filas omitidas aunque tengan datos diferentes: nunca se sobrescriben.

Los embalajes básicos se insertan mediante una migración, no en `db:seed`; una base creada directamente desde el esquema puede necesitar que administración los incorpore. Los embalajes adicionales pueden transferirse desde otro entorno mediante Excel.

---

### 3. Flujo de Despacho de Mercancía

```
[Solicitud Cliente (Destino)] ──> [Asignación Transportista] ──> [Generación QR Transportista]
                                                                         │
[Carga a Camión (Montacargas)] <── [Escaneo QR en Caseta] <──────────────┘
            │
[Despacho Completo del MBL?] ──> (Sí) ──> [Generación Automática de Servicio] ──> [Facturación Manual]
```

1. **Instrucción de Despacho:**
   * El cliente registra la solicitud en la app especificando cantidad de mercancía y destino nacional.
2. **Asignación de Transporte:**
   * Personal interno asigna la empresa transportista.
   * El transportista ingresa al portal, consulta el viaje asignado y genera su pase de acceso QR.
3. **Carga y Salida:**
   * Escaneo del QR en caseta e ingreso del transporte.
   * Notificación enviada al **Montacargas** en su vista especializada, indicando mercancía (lectura con QR adherible) y transporte asignado.
   * Carga del material y liberación del camión.
4. **Facturación Unificada:**
   * El sistema monitorea el despacho acumulado de la mercancía de un MBL.
   * **Condición de cierre prevista, aún no implementada:** cuando se despache la *totalidad* de la mercancía de un MBL, crear el Servicio Único; la facturación será manual.

### Despacho implementado

El cliente indica el total deseado por cantidad de embalaje o peso y puede seleccionar uno o varios contenedores como referencias preferidas. Los contenedores se filtran por el cliente seleccionado; no limitan la reserva. Administración decide de qué partidas completar el objetivo y puede tomar mercancía de otros contenedores/MBL del mismo cliente. Las solicitudes por peso admiten solo partidas con peso conocido y muestran la diferencia entre el objetivo y el peso reservado o despachado. Para evitar sobrecargar antes de colocar la mercancía en el camión, el peso confirmado más las reservas vigentes de cada instrucción no puede superar el objetivo en más de 500 kg; al sobrepasar el objetivo dentro de ese margen, el detalle del viaje muestra un warning antes de preparar/cargar. La confirmación vuelve a validar el peso real reportado. Las instrucciones históricas de contenedor completo o medio se conservan para consulta, pero no se ofrecen en solicitudes nuevas. Un viaje contiene mercancía de MBL o carga general, nunca ambas; una solicitud puede tener varios viajes.

Al crear una solicitud o agregar una instrucción, se pueden seleccionar varios MBL con mercancía disponible para filtrar los contenedores preferidos. Se muestra la fecha de registro y el saldo por embalaje, peso conocido y unidades sin peso; se ordena por antigüedad y menor saldo en el mismo día, o por menor saldo primero. Desmarcar un MBL elimina sus preferencias de contenedor. Estas selecciones son opcionales, no reservan ni restringen mercancía y no impiden solicitar carga general.

Cada contenedor muestra su disponibilidad por embalaje y peso conocido, y señala las unidades sin peso registrado o la ausencia de mercancía disponible. El resumen de los contenedores seleccionados suma unidades por embalaje y presenta por separado el peso conocido y las unidades sin peso; es orientativo y se actualiza al seleccionar o desmarcar contenedores.

Al solicitar por peso, el resumen compara el peso seleccionado con el objetivo: indica si es menor, igual o mayor. Si alguna unidad seleccionada carece de peso, la comparación se identifica como incompleta. Al solicitar por cantidad, compara únicamente las unidades disponibles del embalaje elegido. Los indicadores son orientativos y no sustituyen la validación al reservar.

El cliente titular o administración puede eliminar instrucciones sin historial de reservas mientras la solicitud esté pendiente o en proceso; las que tienen reservas, incluso liberadas o confirmadas, se conservan para trazabilidad. Eliminar una instrucción no elimina mercancía de bodega; una solicitud puede quedar sin instrucciones y recibir otras posteriormente.

Al solicitar o consultar un despacho se muestra la mercancía confirmada y ubicada disponible por origen y embalaje, descontando reservas y despachos. Se informa el peso conocido por separado de las unidades sin peso registrado; la disponibilidad puede cambiar antes de reservar.

Al preparar un viaje de MBL, administración elige manualmente una partida agrupada por MBL. Los grupos se ordenan por día de registro más antiguo y, dentro del mismo día, por menor saldo disponible total, con desempate estable por hora e identificador. Se muestra el desglose por embalaje; el total suma unidades de distintos embalajes y es orientativo, no implica cierre ni disponibilidad para cualquier instrucción. La reserva se revalida al enviarse.

Administración asigna el transportista para mercancía de MBL. Para carga general el cliente puede proporcionar transporte en texto libre o solicitar que administración asigne uno del catálogo. Solo el cliente titular emite el pase para su transporte propio; para transporte asignado lo emite el transportista correspondiente o administración. El pase QR se escanea en Garita al entrar y al salir. El ingreso habilita una cola independiente en Montacargas, sin generar una orden de Grúa; Montacargas reporta las cantidades cargadas y administración confirma lo efectivamente cargado. La salida requiere la confirmación de carga y el segundo escaneo. Una salida sin carga requiere motivo administrativo.

Las reservas impiden asignar la misma mercancía a otro viaje. Al confirmar una carga parcial se descuenta solo lo cargado y se libera lo no cargado; el resto puede asignarse a otro viaje. Cancelar o vencer un pase antes del ingreso conserva la reserva; administración puede cancelar el viaje antes del ingreso y liberarla. Los eventos y las partidas confirmadas conservan usuario, cantidades y ubicación de origen. Una partida totalmente despachada deja de aparecer en bodega, pero su captura permanece para trazabilidad.

La confirmación de carga no significa entrega física: esta se calcula por viaje a partir de las asignaciones confirmadas con cantidad positiva y del pase cuya salida fue confirmada por Garita. La fecha de salida es `completed_at` del pase, no la hora del primer escaneo. La captura muestra entregas parciales o totales, sumando también salidas históricas completadas; el historial detallado solo aparece para viajes nuevos. Una salida sin carga no entrega mercancía. La confirmación de salida registra el usuario en el evento del viaje.

Para viajes nuevos, la tarja PDF está disponible desde la confirmación administrativa de carga y para quienes tengan acceso al viaje. Presenta en tablas la fecha de confirmación antes y después de la salida, la salida pendiente o su fecha confirmada, mercancía realmente cargada y datos de origen y transporte disponibles; incluye espacios de firma y el aviso legal de recepción, traslado, resguardo y responsabilidad indicado para el documento. El peso total conocido excluye unidades sin peso registrado; los datos no capturados no se inventan. Desde que Garita confirma el ingreso al patio, administración puede agregar o eliminar fotos opcionales desde una única sección colapsable del viaje, con carga directa, galería diferida y descarga ZIP; las fotos permanecen tras la salida y su consulta requiere acceso autorizado al viaje. Las fotografías no confirman la carga ni la salida; esta última debe confirmarla Garita. Los viajes existentes sin evidencia habilitada no adquieren tarja, fotos ni historial detallado retroactivos.

**Aceptación digital pendiente de diseño:** podrían considerarse una aceptación con cuentas individuales autenticadas y registro de consentimiento, o una plataforma especializada de firma electrónica. En ambos casos debe decidirse cómo identificar al operador individual (una cuenta compartida de transportista o cliente no lo identifica por sí sola), autenticar a cada participante, registrar su aceptación y hora, vincularla a una versión íntegra del documento y conservar evidencia auditable. También debe decidirse si la aceptación sería independiente de la salida y qué sucede si cambia la tarja tras ella. La prueba de identidad y la autenticación son procesos distintos según [NIST SP 800-63A](https://pages.nist.gov/800-63-4/sp800-63a.html) y [SP 800-63B](https://pages.nist.gov/800-63-4/sp800-63b.html). La viabilidad y efectos legales requieren revisión especializada; actualmente solo se ofrece espacio para firma manuscrita, sin aceptación digital implementada.

El listado de MBL se ordena por fecha de registro, con filtros de fecha, cliente y disponibilidad y opción de ordenar por menor saldo. Un MBL sin captura se distingue de uno sin disponibilidad; ninguno se considera cerrado automáticamente. El cierre automático, servicio y facturación siguen pendientes.

### Datos fiscales de clientes

Administración puede registrar un perfil fiscal opcional por cliente desde su detalle; solo administración puede consultarlo o modificarlo. Incluye RFC, razón social, régimen fiscal, uso CFDI, forma y método de pago, así como domicilio fiscal. País, estado, código postal y correo son obligatorios; el resto del domicilio es opcional. Para México se selecciona estado por clave y se exige un código postal de cinco dígitos; los domicilios extranjeros admiten estado y código postal en texto. Al elegir PPD se asigna automáticamente la forma 99.

Los selectores fiscales utilizan la lista simplificada proporcionada para este proyecto: no se comprueba su vigencia ni la compatibilidad entre régimen y uso CFDI. Las claves de países y estados se contrastaron con el esquema SAT `catCFDI.xsd` publicado en 2024; los nombres de países provienen de la gema `countries`. Estos datos no validan la inscripción o situación del contribuyente ni generan facturas; deben verificarse frente al catálogo SAT vigente antes de facturar.

Para el alcance implementado y el diseño pendiente de proformas y facturación electrónica, consulta [Bases para facturación electrónica](facturacion_electronica.md). La captura de proformas aún no emite ni envía CFDI.

### Captura inicial de mercancías

La mercancía se registra en un manifiesto asociado a un cliente. Si procede de un contenedor, se asocia al contenedor y hereda la relación con su MBL; si es carga general, se registra directamente para el cliente, sin MBL ni contenedor.

El listado de registros permite combinar filtros por contenedor, cliente, MBL, fecha de creación, estado, origen e IMO. El cliente se busca y selecciona por nombre en un autocompletado con las opciones autorizadas. Inicialmente muestra los registros creados desde tres meses calendario antes hasta el día actual, inclusive; los filtros aplicados son visibles y se pueden quitar individualmente. Al quitar una fecha se abre ese extremo del rango, y al restablecer los filtros vuelve el rango inicial.

Los contenedores de MBL y resguardo pueden marcarse como IMO. La mercancía del contenedor refleja dinámicamente su condición IMO actual, incluso si ya fue confirmada o despachada. En carga general, IMO se declara para todo el manifiesto y solo puede modificarse según las reglas normales de edición de la captura. Los registros existentes se inicializan como No IMO. Las plantillas Excel incluyen IMO en los contenedores, no en las partidas. Los archivos anteriores con IMO opcional en las partidas siguen siendo compatibles: el valor debe coincidir con el contenedor o manifiesto y no modifica su condición.

El catálogo inicial de embalajes distingue unidades individuales (pallet y rollo) de cantidades agrupadas (caja). Cada pallet y rollo se captura individualmente y requiere su peso; el QR interno es opcional para ambos. El identificador de origen es opcional y aplica a cualquier embalaje; cuando se captura en mercancía de contenedores, debe ser único sin distinguir mayúsculas/minúsculas entre todas las mercancías del mismo MBL. Esta validación aplica al modelo y a la importación Excel, no a la base de datos; no restringe carga general ni identificadores de otros MBL. Las cajas se registran en líneas agrupadas por descripción y cantidad, sin peso por unidad.

Los registros pueden capturarse manualmente o importarse desde Excel de forma transaccional. Al confirmar la captura, sus líneas quedan bloqueadas para edición. El ciclo `draft → confirmed` se gestiona con AASM; un administrador puede reabrir la captura mientras no tenga historial de reservas, despacho o una recepción de carga general. Cada confirmación y reapertura se registra en `cargo_manifest_events` (usuario, fecha, estado origen y destino, inmutable) y el historial solo lo ve el administrador.

Desde el detalle del MBL se puede importar un Excel con hojas de contenedores y mercancías vinculadas por número de contenedor. Las mercancías pueden corresponder a contenedores nuevos o existentes del mismo MBL; en este último caso no se repite el contenedor en su hoja. Se crea una captura en borrador si falta y solo se agregan partidas a capturas cuya importación esté permitida. Un error revierte toda la importación. Las partidas no se deduplican: volver a cargar las mismas filas las duplica. Las plantillas anteriores de solo contenedores siguen siendo válidas.

La columna de contenedor en la hoja de mercancías ofrece los números capturados en el archivo y los existentes en el MBL al descargarlo. Para actualizar la lista de existentes, descargar otra plantilla. La hoja de contenedores valida el número con cuatro letras y siete dígitos; la mercancía hereda su IMO sin capturarlo nuevamente. Los archivos anteriores que incluyen IMO en mercancías siguen aceptándose y ese valor se valida contra el contenedor. Estas ayudas de Excel no sustituyen las validaciones del servidor.

Las capturas de carga general, incluidas las históricas sin recepción, disponen de fotografías opcionales de apertura, desconsolidación y vacío en su detalle. Administración puede agregarlas o eliminarlas en cualquier estado; administración, Seguridad y el cliente titular pueden consultarlas y descargar cada sección en ZIP. Estas fotografías son independientes de las fotos de ingreso y salida de Garita y no bloquean el proceso.

### Ingreso de carga general

Cada captura confirmada de carga general corresponde a un camión. El cliente titular o administración emite un pase con operador, placas y tipo de unidad; el número económico es opcional. El PDF contiene un QR para Garita y tiene vigencia de 48 horas hasta el ingreso; después no vence por tiempo. Antes del ingreso se puede cancelar o reemplazar un pase vencido. Garita confirma la entrada y puede adjuntar fotos opcionales; entonces la recepción aparece en una cola independiente de Montacargas, sin generar una tarea de Grúa ni requerir contenedor.

Montacargas ubica las partidas y puede reportar diferencias en las pendientes. La partida observada queda bloqueada, sin impedir la ubicación de las demás. Administración puede ajustar, agregar o retirar partidas pendientes; los cambios conservan usuario, fecha y valores anteriores y nuevos. Las partidas ya ubicadas no se modifican. Tras confirmar los ajustes y ubicar todas las partidas, administración confirma la recepción; solo entonces la mercancía se ofrece o acepta para reservas de despacho. La ubicación física pendiente de confirmación permanece visible en bodega, identificada como tal.

Garita escanea de nuevo el mismo pase para registrar y confirmar la salida, disponible únicamente después de la confirmación administrativa y sin diferencias pendientes. Puede adjuntar fotos opcionales de salida. La mercancía puede reservarse y despacharse antes de la salida del camión de ingreso. Las fotos y los eventos quedan disponibles para consulta autorizada; el historial administrativo incluye emisión, cancelación, vencimiento, ingreso, diferencias, ajustes, confirmación y salida.

Para compatibilidad, la migración conserva el flujo anterior en capturas que ya tenían partidas con estado distinto de `captured`, ubicación, movimientos o asignaciones de despacho, y en capturas de contenedor. Las capturas generales existentes sin ese historial, y las nuevas, requieren el ingreso mediante pase.

### Ubicaciones en bodega

La bodega tiene 4 naves con ubicaciones de piso numeradas del 1 al 16 (la nave 1 no tiene la ubicación 8; en el mapa se dibuja un espacio libre entre la 4 y la 5). Cada ubicación se divide en las subdivisiones A, B y C, con capacidad aproximada de 3 contenedores; no hay estado "llena", la ocupación se calcula con las líneas ubicadas. Cada ubicación tiene una etiqueta QR (`qr_token`) que abre su detalle.

Solo las líneas de una captura confirmada se pueden ubicar (`captured → stored`, AASM), por administrador o montacargas, también para reubicar. Cada ubicación o reubicación se registra de forma inmutable en `cargo_item_movements` (origen, destino, usuario y fecha). Una línea de cajas agrupadas se ubica completa en una sola ubicación. El catálogo se carga con `bin/rails db:seed:warehouse` y el mapa 3D está en `/warehouse`.

En el detalle de una ubicación se busca por contenedor, cliente, mercancía o número de partida. La mercancía pendiente de contenedores se muestra separada de la carga general pendiente y las reubicaciones; seleccionar una partida no modifica el inventario hasta confirmar la ubicación.

En las ubicaciones, la cantidad mostrada de una partida agrupada corresponde al saldo físico en bodega: cantidad original menos cargas confirmadas por administración en todos los viajes. Las reservas o reportes aún no confirmados no lo reducen. Si el saldo llega a cero, la partida deja de ocupar la ubicación; su cantidad original y el historial de despacho se conservan. El mapa cuenta partidas ubicadas, no suma unidades de embalajes diferentes; una partida parcial sigue ocupando su subdivisión.

---

### 4. Flujo Diferenciado: Patio de Maniobras (Resguardo y Traspaleo)

Este módulo opera de forma **independiente** del flujo de desconsolidación:

*   **Servicios prestados:** Resguardo, almacenaje temporal, traspaleo de contenedor a contenedor y reubicaciones.
*   **Gestión por Cliente:** El cliente o administración solicita el ingreso, salida o traspaleo de un contenedor de resguardo desde su detalle, generando el pase QR. Las asignaciones de MBL se solicitan desde la lista de pases o asignaciones.
    Los PDF de ingreso y salida de contenedores, tanto de resguardo como de MBL, se titulan «Pase de movimiento» con los subtítulos «Recepción de Contenedor» y «Entrega de Contenedor», respectivamente.
*   **Estado de carga:** Al crear un pase de resguardo se preselecciona el estado actual del contenedor; quien emite el pase puede cambiarlo. Al confirmar la maniobra se aplica el estado declarado en el pase cuando se proporciona.
*   **Control en Garita:** El QR del pase contiene un enlace web absoluto que abre directamente el detalle del pase al escanearlo con la cámara nativa del dispositivo. Si no hay sesión, se solicita iniciar sesión y luego se vuelve al pase; solo Seguridad o administración pueden continuar. En la consola `/gate` también se puede escanear con la cámara del navegador o capturar manualmente el token. Ingreso y salida requieren escanear el mismo pase al entrar y al salir; tras el primer registro, el pase deja de vencer por tiempo y no se puede cancelar hasta cerrar el ciclo. El traspaleo también usa dos escaneos: el primero crea la tarea para la grúa y, al confirmarla, se registra el movimiento; el segundo cierra el pase. La cámara integrada requiere un navegador compatible, permiso explícito y HTTPS fuera de localhost; si no está disponible, el formulario manual permanece visible.
*   **Evidencia antes de confirmar:** En el detalle del pase, Garita puede cargar hasta 30 fotos JPG, PNG o WebP (10 MB máximo cada una). Las fotos quedan temporalmente en el pase vigente y solo se transfieren al historial inmutable del movimiento al confirmar; si el pase vence o se cancela, las fotos temporales se eliminan.
*   **Ingreso a patio:** Garita busca y elige una posición exacta habilitada y libre, no usa un menú desplegable. La búsqueda prioriza la sección/área de la asignación; después, las secciones activas del MBL y, por último, las áreas activas del cliente, sin ocultar otras posiciones libres compatibles. Un contenedor de 40 pies reserva su bahía ancla impar y la contigua en la misma fila y nivel. Un nivel superior al 1 solo se ofrece y acepta si hay un contenedor en el nivel inferior bajo toda la huella (ambas bahías en 40 pies); un contenedor que soporta a otro no puede salir hasta retirar el de arriba.
*   **Ingreso y colocación por la grúa:** En el primer escaneo, Garita registra la entrada del camión y reserva la posición elegida mediante una tarea de grúa (`WorkOrder`, AASM `pendiente → completada | cancelada`). El contenedor no tiene posición en patio hasta que la grúa concluye la tarea; entonces se registra el movimiento y el pase queda abierto hasta el segundo escaneo al salir. Una posición reservada bloquea la huella (no se ofrece ni se acepta de nuevo), pero no sirve de soporte para apilar hasta que el contenedor esté físicamente colocado; tampoco se puede retirar el contenedor de abajo mientras haya una reserva encima. Un contenedor con tarea pendiente no admite otro movimiento.
*   **Vehículo del pase:** el transportista se elige de un select de `Carrier` (libre para el admin; bloqueado en el transportista vinculado para los demás, por lo que un cliente necesita también un transportista vinculado) y se captura el número económico (opcional), el operador, las placas y el tipo de unidad: sencillo, full o patona/plana de 2 ejes.
*   **Consola de la grúa (`/crane`):** Los usuarios con rol `grua` (y el administrador) ven en tiempo real, vía Turbo Streams, las tareas pendientes con tipo de movimiento, contenedor, origen y destino, y datos del transporte (empresa, operador, placas y tipo de unidad). Al pulsar "Concluir tarea", `CraneTaskService` revalida el destino con bloqueo de filas, fija `current_yard_slot`, pasa el contenedor de Activo a Lleno al ingresar y de Vacío a Entregado al salir de un MBL, registra el movimiento inmutable con las fotos del pase y cierra la tarea. Los eventos de montacargas permanecen separados.
*   **Mapa 3D del patio:** Las posiciones ocupadas se muestran con una geometría opaca de contenedor (nervaduras y esquineros) distinta de los cubos translúcidos de posiciones libres. Al seleccionar un contenedor se muestran su número, tamaño y ubicación. Cada cliente puede tener un `container_color` (asignable en su detalle); sus contenedores, o los de sus MBL, se dibujan con ese color, y sin color se usa el rojo predeterminado.
*   **Salida y reacomodo:** En el primer escaneo de salida, Garita crea la tarea de carga si el contenedor está libre o un plan de movimiento si hay contenedores encima. La misma orquestación permite que Grúa solicite un reacomodo independiente de un contenedor bloqueado. En este caso, el destino final se elige y reserva al crear el plan; la reserva impide colisiones, pero no cuenta como ocupación física ni como soporte. En ambos flujos se mueve un bloqueador superior a la vez a un destino libre y soportado; tras cada confirmación el sistema recalcula el siguiente y, cuando se despeja el objetivo, programa la carga o el reacomodo final. Si el destino reservado deja de ser válido, el plan permanece visible para cambiarlo y reintentar; si no hay bloqueador movible, se puede reintentar al cambiar la disponibilidad del patio. Los reacomodos independientes aparecen agrupados con sus movimientos subordinados en `/crane`; la búsqueda usa el número y excluye contenedores con tarea o plan pendiente. Si un plan de salida se cancela, los movimientos físicos ya confirmados permanecen en el historial y el camión puede salir sin el contenedor solicitado. Tras completar la carga, Seguridad escanea nuevamente el pase y confirma visualmente que el contenedor correcto salió; el pase y el movimiento se cierran aunque la verificación visual detecte una discrepancia, que se resuelve por radio y no deshace el historial. El traspaleo registra el cambio entre vehículos sin ocupar una posición de patio: Garita escanea al entrar, la grúa confirma el cambio y Garita escanea de nuevo para verificar la salida, con fotos opcionales.
*   **Programación (lista de trabajo de desconsolidación):** El administrador abre `/work_schedules`, elige un MBL con contenedores en patio, ajusta con casillas los contenedores que se moverán a DESYCON (bloques `1CFS`, `2CFS` y `3CFS`) y define la fecha de ejecución (el día anterior o el mismo día para ejecutarla en la noche). `WorkScheduleService` crea de forma atómica una tarea de reacomodo (`WorkOrder`) por contenedor libre, con una posición sugerida y reservada en DESYCON; si el contenedor está bloqueado, crea un `MovementPlan` agrupado que mueve un bloqueador a la vez (nunca hacia DESYCON) antes del movimiento final. En `/crane` la grúa alterna entre las pestañas "Movimientos normales" y "Programación"; esta última agrupa las tareas por programación, permite cambiar la posición dentro de DESYCON y confirma cada movimiento individualmente. Al confirmar se actualiza la ubicación del contenedor y se libera su posición anterior; las tareas programadas solo aceptan destinos en DESYCON. Solo el administrador cancela una programación y esta se cierra automáticamente cuando no quedan tareas ni planes pendientes.
*   **Unicidad por ciclo:** el número de contenedor es único entre instancias vigentes, tanto por validación de modelo como por un índice único parcial en BD (`closed_at IS NULL`), y se valida desde la creación o importación. El ciclo termina (`closed_at`) cuando la Grúa completa la salida o el traspaleo; el contenedor cerrado conserva su historial, deja de aparecer en listados por defecto (filtro "Ciclo") y no admite nuevos pases. Si necesita regresar, se crea una nueva instancia con el mismo número.
*   **Listado de contenedores:** por defecto muestra los creados desde un mes calendario antes hasta el día actual, inclusive, según la zona horaria de la aplicación. Los filtros de fecha permiten consultar otros períodos o abrir un extremo; al limpiar todos los filtros se restablece el rango inicial y el ciclo vigente.
*   **Historial y ocupación:** Cada operación conserva un movimiento inmutable con contenedor, pase, usuario, tipo, origen/destino, fotos y estado de carga cuando aplica. En el detalle del contenedor, cada operación aparece en una sección colapsable cerrada por defecto; la galería se carga de forma diferida al abrirla. En resguardo se muestra el historial, incluso cuando aún no hay movimientos, en lugar de las secciones fotográficas de desconsolidación. La ubicación física actual se mantiene separada del estado de carga.
*   **Servicios de resguardo:** al confirmar Grúa un movimiento físico de un contenedor sin MBL, se registra el servicio correspondiente: camión-piso, piso-camión, camión-camión o reacomodo. Los reacomodos de bloqueadores de otro movimiento no generan cobro. Los contenedores de MBL y la carga general no generan estos cargos individuales.
*   **Almacenaje:** al confirmar la salida, se calcula desde el día de colocación hasta el día de salida, ambos inclusive, en la zona horaria de la aplicación. Se restan los días de gracia y se multiplican los días restantes por la tarifa diaria vigente a la salida. Si el importe es cero, no se genera servicio de almacenaje. Para un ciclo anterior sin ingreso registrado, administración debe capturar una fecha inicial y un motivo auditados antes de completar la salida.
*   **Tarifas y SAT:** administración gestiona el catálogo, consulta el detalle de cada servicio y puede establecer precios y días de gracia especiales por cliente. Los cinco servicios se inicializan en 100 MXN, con siete días de gracia globales para almacenaje. Las claves SAT de producto/servicio y unidad se seleccionan como `81141601 — Logística` y `E48 — Unidad de servicio`; el objeto de impuestos permite `01` o `02`. Los servicios generados conservan una instantánea de su tarifa y datos SAT; no se calcula IVA ni se factura en esta etapa. Administración y el cliente titular pueden consultarlos.
*   **Preparación:** los servicios iniciales se crean al aplicar la migración correspondiente y mediante los datos iniciales en instalaciones nuevas; volver a cargar estos datos no cambia tarifas configuradas. No se reconstruyen cargos anteriores. Si falta un servicio activo o su configuración, Grúa recibe un aviso y no puede completar el movimiento hasta que administración lo corrija. La facturación de MBL y carga general sigue pendiente.

---
