# Bases para facturación electrónica

## Alcance y estado

Este documento describe una **propuesta para implementación posterior**. Campos todavía no ofrece proformas, facturas, cuentas por cobrar, pagos ni integración con Facturador. No constituye asesoría fiscal: antes de emitir se deben validar los catálogos y disposiciones vigentes con el SAT, el PAC y la persona responsable fiscal.

La selección de servicios, proformas e integración para facturas emitidas desde Campos son parte del diseño objetivo. La importación general de facturas creadas en la web de Facturador se difiere a una fase posterior. Sin embargo, consultar al proveedor para conocer el resultado de una emisión o cancelación iniciada en Campos sí es necesario desde la primera fase de emisión.

La referencia a Desycon proviene del resumen proporcionado por el usuario; no se ha consultado su código. Sus configuraciones, series, valores predeterminados y reglas no se adoptan automáticamente.

## Punto de partida en Campos

| Área | Situación existente | Implicación para facturación |
| --- | --- | --- |
| Servicios de patio | [`YardServiceCharge`](app/models/yard_service_charge.rb) guarda cliente, contenedor, movimiento, cantidades, importe e instantáneas de catálogo y claves SAT. El registro es inmutable y único por movimiento y tipo. | Es una fuente existente de cargos; no debe alterarse ni eliminarse su historial para facturar. |
| Generación de patio | [`YardServiceChargeGenerator`](app/services/yard_service_charge_generator.rb) genera cargos por movimientos elegibles de contenedores sin MBL y calcula el almacenaje al salir. Algunos reacomodos no generan cargo. | No todos los movimientos son servicios facturables; utilizar los cargos generados, no inferirlos del historial. |
| MBL | La [arquitectura operativa](architecture_and_workflows.md#3-flujo-de-despacho-de-mercancía) prevé un servicio único al completar el despacho, pero no lo implementa. | Definir el evento generador, cálculo, tarifa y ajustes antes de ofrecer estos servicios. |
| Carga general | [`CargoManifest`](app/models/cargo_manifest.rb) puede pertenecer a un cliente sin contenedor. Los viajes de [`CargoDispatchTrip`](app/models/cargo_dispatch_trip.rb) tienen origen MBL o general. | Falta una fuente de cargos propia; no exigir MBL ni contenedor para facturar carga general. |
| Tarifas | [`ServiceCatalogItem`](app/models/service_catalog_item.rb) y [`ClientServiceRate`](app/models/client_service_rate.rb) ofrecen tarifas globales y especiales. Los cargos de patio toman instantáneas al generarse. | El catálogo define servicios y precios; una entrada del catálogo por sí sola no acredita una prestación ni constituye un cargo. |
| Datos fiscales | [`ClientFiscalProfile`](app/models/client_fiscal_profile.rb) guarda un perfil opcional por cliente. [`ClientFiscalCatalog`](app/models/client_fiscal_catalog.rb) contiene listas simplificadas; no comprueba vigencia ni compatibilidad fiscal. | Hacen falta validación vigente, datos del emisor e instantáneas para cada comprobante. El perfil actual solo es accesible para administración. |
| Impuestos y pagos | Los cargos de patio conservan importes y objeto de impuesto, pero no calculan IVA ni registran cobros. | No inferir impuestos ni saldo cobrable del objeto de impuesto o del importe de servicio. |
| Permisos | [`YardServiceChargePolicy`](app/policies/yard_service_charge_policy.rb) permite consultar cargos a administración y al cliente titular; [`ClientFiscalProfilePolicy`](app/policies/client_fiscal_profile_policy.rb) reserva los datos fiscales a administración. | Mantener aislamiento por cliente y no ampliar el acceso al perfil fiscal por mostrar una proforma. |

El número de contenedor puede reutilizarse en ciclos distintos: se debe identificar el registro y ciclo, no solo el número. La gestión manual de servicios solicitada previamente es una dependencia aún sin diseño ni migración autorizada; debe definirse antes de integrar esos cargos sin modificar las garantías de los movimientos automáticos.

## Selección, proformas y saldos

### Decisiones acordadas

- Administración selecciona **servicios individuales de un mismo cliente**, con filtros y agrupaciones por MBL, contenedor/ciclo o captura de carga general. Una agrupación facilita la búsqueda; no implica que deban seleccionarse todos sus servicios.
- Cada servicio puede estar reservado en **una sola proforma activa**. Otra proforma no puede reservarlo simultáneamente, incluso ante solicitudes concurrentes.
- Retirar un servicio o cancelar su proforma lo libera si no hay una emisión en curso o de resultado incierto ni una factura vigente asociada. Una emisión rechazada puede permitir corrección o liberación una vez confirmada su ausencia de timbrado; una cancelación solicitada no equivale a cancelación confirmada.
- Administración gestiona las proformas; el cliente consulta únicamente las suyas y sus importes autorizados. No se concede acceso al perfil fiscal administrativo por esa consulta.

Una proforma es un documento comercial provisional, **no es un CFDI ni demuestra un pago**. Debe estar identificada como tal, mostrar conceptos y origen, moneda, subtotales y, solo cuando exista una regla fiscal aprobada, impuestos y total estimados. Debe indicar qué datos o importes siguen pendientes de validación.

### Reserva, edición e historial propuestos

Persistir una relación entre servicio y línea de proforma con estado de reserva y sus eventos. Antes de guardar una selección, verificar bajo transacción que todos los servicios pertenecen al cliente, están habilitados, no están ya reservados ni facturados y conservan la versión esperada. Un índice único parcial o mecanismo equivalente en PostgreSQL debe hacer cumplir la exclusividad aun con solicitudes simultáneas; capturar el conflicto y explicar qué servicio dejó de estar disponible.

Guardar autor, fecha y versión de las líneas y del documento. Los cambios de precio o datos de origen posteriores no deben alterar silenciosamente una versión ya presentada; definir cuándo se actualiza una proforma editable y cuándo se crea una nueva versión. Al iniciar emisión, congelar una instantánea completa y bloquear la edición/liberación hasta conocer el resultado. Una proforma abandonada requiere cancelación o liberación administrativa explícita; no se ha acordado un vencimiento automático.

No asumir que un servicio admite facturación parcial: definir esa regla y, si se autoriza, el control transaccional de cantidades disponibles antes de implementarla. Cancelación fiscal, sustitución y notas de crédito requieren reglas específicas; nunca liberar un cargo únicamente por recibir una solicitud de cancelación.

### Vista de saldo sin doble conteo

Mostrar por separado, por cliente y moneda:

1. **Servicios sin facturar:** cargos elegibles pendientes, identificando cuáles están reservados en una proforma.
2. **Proformas:** documentos y sus importes provisionales; son otra vista de esos mismos cargos, no un cargo adicional.
3. **Facturas y cuentas por cobrar:** importes de CFDI vigentes menos pagos y ajustes reconocidos según reglas aprobadas.

Por ejemplo, un servicio pendiente de $1,000 incluido en una proforma de $1,000 sigue siendo **un solo** servicio pendiente de $1,000, no $2,000. Al facturarse, deja de contarse como pendiente de facturar y pasa al apartado facturado. Un total comercial combinado solo debe calcularse sobre categorías mutuamente excluyentes y con bases fiscales comparables; de lo contrario mostrar los apartados sin total combinado. Sin registro confiable de pagos y ajustes, mostrar «saldo por confirmar», no afirmar que el total facturado es deuda exigible.

## Modelo y ciclo de vida propuestos

La forma exacta de tablas y nombres queda para el diseño técnico futuro; no se ha creado ninguna migración.

- **Servicio facturable:** identidad estable, cliente, estado, moneda, cantidades, precio, claves fiscales y referencia al origen. Puede adaptar el cargo existente de patio y futuras fuentes MBL o carga general; no confundirlo con `ServiceCatalogItem`. Decidir si se usa una entidad común o adaptadores sin duplicar la fuente de verdad.
- **Proforma y líneas:** cliente, estado, versión, autor, servicio origen, reserva, cantidades e instantáneas comerciales. Una línea debe poder rastrearse al cargo y al origen operativo.
- **Factura y conceptos:** referencia a la proforma/versión y a sus servicios, receptor, emisor, moneda, totales, UUID, identificador del proveedor, estado fiscal e instantánea del payload y respuesta pertinente. No guardar secretos dentro de las instantáneas.
- **Intentos y eventos:** identificador interno de operación, usuario o job, fechas, tipo, resultado, errores sanitizados y referencias remotas conocidas. Conservar evidencia de transiciones y evitar cambios o eliminaciones que borren la historia fiscal.
- **Documentos:** XML timbrado, PDF y, cuando se obtenga, acuse de cancelación, vinculados a su comprobante con acceso autorizado. Un comprobante emitido no debe cambiarse in situ para corregir datos; definir cancelación/sustitución o ajuste fiscal con asesoría.

Estados orientativos, sujetos a diseño con AASM:

| Entidad | Estados propuestos y cautelas |
| --- | --- |
| Proforma | Borrador activo → preparación/emisión → facturada; o cancelada. El borrador puede editarse mientras no exista una operación fiscal en curso o incierta. |
| Emisión | Preparada → enviada → emitida, rechazada o resultado incierto. Solo una respuesta validada y/o una consulta concluyente permite confirmar el resultado. |
| Cancelación | No solicitada → solicitada/pendiente → confirmada o rechazada; también puede quedar incierta. No tratar aceptación de solicitud como cancelación efectiva. |
| Pago | Registro de cobro independiente del estado fiscal del complemento de pago; definición y ajustes pendientes. |

Aplicar restricciones de claves foráneas, unicidad y bloqueo de filas según el modelo elegido. Separar las transacciones locales de las llamadas HTTP: no mantener bloqueos de base de datos durante la red.

## Requisitos fiscales y datos

La factura CFDI 4.0 requiere, según el caso y la normativa vigente, información de emisor y receptor, conceptos, claves SAT, cantidades, valores, moneda, forma y método de pago, uso CFDI, impuestos y totales. El contrato de Facturador también usa datos como versión, fecha, tipo de comprobante, exportación, lugar de expedición y serie.

| Dato | Base actual o decisión necesaria |
| --- | --- |
| Emisor | Falta configuración del emisor para Campos: RFC, nombre, régimen, lugar de expedición y demás datos exigibles. No tomar valores de Desycon ni de prueba para producción. |
| Receptor | El perfil actual ofrece RFC, razón social, régimen, código postal, uso CFDI y datos de pago; validar situación fiscal y compatibilidad en el momento oportuno. |
| Concepto | Patio aporta código/nombre, cantidad, precio, clave de producto, unidad y objeto de impuesto. Faltan fuentes y reglas equivalentes para MBL y carga general. |
| Impuestos | Definir traslados, retenciones, base, tasa o cuota, exenciones, redondeo por concepto y totales; `tax_object` por sí solo no determina IVA. |
| Pago | El perfil asigna forma `99` cuando se selecciona PPD; verificar el conjunto de reglas aplicable para cada comprobante y pago con SAT/PAC. |
| Documentos | Conservar el XML timbrado y su correspondencia con UUID y emisor; verificar que la representación PDF corresponde al comprobante. |

Usar decimales, no punto flotante binario, y establecer precisión, escalas y redondeos aprobados antes de construir importes. La compatibilidad de régimen, uso, RFC, nombre y domicilio no queda garantizada por las validaciones actuales. Validar catálogos SAT, vigencia de claves, identidad fiscal y cambios normativos antes de producción.

## Facturador: contrato verificado y puntos pendientes

Las siguientes rutas proceden de las guías públicas y deben verificarse contra el contrato habilitado para la cuenta y el ambiente. Las URL de pruebas documentadas son `https://authcli.stagefacturador.com` para autenticación y `https://pruebas.stagefacturador.com` para emisión. Las URL productivas y permisos deben ser proporcionados o confirmados por Facturador; no derivarlos de las de prueba.

| Operación | Contrato documentado |
| --- | --- |
| Token | `POST /connect/token`, formulario con `grant_type=password`, `scope=offline_access openid APINegocios`, usuario, contraseña en formato requerido por proveedor, `client_id`, `client_secret` y `es_md5=true`. |
| Renovación | `POST /connect/token` con `grant_type=refresh_token`, refresh token y credenciales de cliente. |
| Emisor | `GET /connect/userinfo`, autenticado, devuelve entre otros el `emisorid`. |
| Emitir | `POST /BusinessEmision/api/v1/emisores/{emisorId}/comprobantes?emitir=true`; interpretar tanto HTTP como `esValido`, `errores`, `idComprobante`, `uuid` y estado. |
| Borrador remoto | El mismo POST con `emitir=false` guarda un comprobante pendiente, sin timbrar. Es distinto de una proforma local y no es necesario asumir que Campos deba utilizarlo. |
| Consulta | `GET /BusinessEmision/api/v1/emisores/{emisorId}/comprobantes` admite filtros, rango temporal Unix y paginación `skip`/`take`; la referencia también documenta consulta individual. Verificar límites y significados de estados. |
| Cancelación | `DELETE /BusinessEmision/api/v1/emisores/{emisorId}/comprobantes/{uuid}`, con motivo y, para motivo `01`, folio de sustitución. Diferenciar respuesta directa de espera de aceptación. |
| XML | `GET /BusinessEmision/api/v1/emisores/{emisorId}/descargacomprobantes/{uuid}?tipoContenido=xml`. |
| PDF | La guía documenta `POST .../pdfs/{uuid}` y después `GET .../comprobantes/{uuid}/pdf`; el resultado puede ser un enlace temporal. Validar formato y recuperación segura. |
| Correo | `POST .../emisores/{emisorId}/enviocorreo`; restringir destinatarios y permisos, y habilitarlo por separado. |

La guía describe actualizar un comprobante pendiente con `PUT` usando `idComprobante`, mientras que la referencia OpenAPI presenta el parámetro como `{uuid}`. Confirmar identificador, ruta, capitalización, respuestas y disponibilidad con Facturador antes de usarlo. La guía describe `expires_in` en milisegundos pero muestra `3600`; confirmar la unidad real y el comportamiento de renovación, sin codificar una suposición. Las explicaciones de la guía de cancelación incluyen umbrales inconsistentes: no automatizar esas condiciones sin validación fiscal y contractual.

### Configuración y protección

Separar credenciales, emisor, URLs, almacenamiento y flags de desarrollo/staging y producción. Los nombres de configuración propuestos son `FACTURADOR_USERNAME`, `FACTURADOR_PASSWORD_MD5`, `FACTURADOR_CLIENT_ID` y `FACTURADOR_CLIENT_SECRET`; inyectarlos desde variables o un gestor de secretos, nunca en código, ejemplos con valores reales ni logs. El formato MD5 es una exigencia de la referencia del proveedor, no una recomendación general para almacenar contraseñas.

Proteger tokens y refresh tokens, serializar su renovación cuando corresponda y evitar filtrarlos en excepciones, métricas o trazas. Configurar banderas independientes para emisión, acciones manuales, conciliación, REP y correo, desactivadas por defecto hasta su validación. Minimizar y proteger datos fiscales, payloads, respuestas y documentos; definir cifrado, acceso por rol, retención y auditoría con el responsable del negocio.

### Emisión segura y conciliación mínima

1. Validar cliente, servicios reservados, perfil fiscal, importes y permisos. Dentro de una transacción, congelar instantáneas, registrar el intento y marcar la selección no editable; impedir otro intento concurrente.
2. Encolar un job identificable y persistente después de confirmar la transacción. Ejecutar la llamada HTTP fuera de la transacción; registrar resultado sin secretos.
3. Ante rechazo concluyente, conservar errores y habilitar corrección o liberación según el estado. Ante respuesta confirmada, persistir UUID, identificador remoto y estado, y obtener los documentos.
4. Ante timeout, caída después del envío o respuesta ambigua, conservar estado **incierto** y mantener la reserva. Consultar el proveedor, validar identidad y contenido del comprobante y solo resolver con evidencia concluyente; si no es posible correlacionar inequívocamente, escalar a revisión humana. No reemitir automáticamente.
5. Reconciliar cancelaciones pendientes hasta obtener el estado definitivo; conservar solicitudes, respuestas y evidencia. Revisar también cambios externos de estado de comprobantes originados en Campos.

La documentación consultada no demuestra una clave de idempotencia remota ni un mecanismo infalible para buscar por identificador local. Un identificador propio, bloqueo local y búsqueda por fecha/cliente/importes **no prueban** por sí solos que no exista un CFDI duplicado. Confirmar con el proveedor cómo correlacionar y consultar intentos; si no existe garantía suficiente, el resultado ambiguo requiere intervención manual antes de cualquier nuevo envío.

La futura importación general desde la web deberá tener deduplicación por emisor y UUID, paginación, seguimiento de estado y conciliación explícita de servicios. No asociar automáticamente cargos por coincidencias débiles de importe, fecha o nombre. Sus reglas, interfaz y tratamiento de documentos externos quedan fuera de la primera implementación.

## Cobros y complemento de pago

Un cobro real y un complemento fiscal son eventos distintos. Una futura solución necesita identificar pagos, sus aplicaciones, moneda, saldos, ajustes y auditoría antes de prometer una cuenta por cobrar. El resumen de Desycon indica uso de REP para facturas PPD y soporte de pagos agrupados bajo restricciones; es referencia técnica, no regla suficiente para Campos.

Definir con asesoría fiscal cuándo corresponde REP, parciales, fechas, monedas, saldos anteriores/insolutos, impuestos por documento relacionado y condiciones para agrupar pagos. Verificar complemento de pagos 2.0 y sus redondeos con normativa vigente y XML timbrado en sandbox; no inferir pago real de un REP ni emitir un REP solo por cambiar el estado de una factura.

## Ambientes, validación y pruebas

Los datos de emisor y receptores de demostración suministrados para desarrollo/staging corresponden a los publicados en las guías de [autenticación](https://apidocs.facturador.com/emision/autenticacion/) y [emisión](https://apidocs.facturador.com/emision/emitir-cfdis/). Utilizar esos datos solo en pruebas autorizadas; el uso CFDI `G03` indicado en la referencia del usuario y cada combinación de régimen/uso deben validarse con el PAC. No cargar perfiles por defecto ni usar estos datos como configuración productiva. Las credenciales de prueba publicadas por el proveedor tampoco deben copiarse a archivos o logs del proyecto.

Pruebas futuras mínimas:

- Selección por origen, cliente y ciclo; acceso denegado entre clientes y ausencia de acceso indebido a datos fiscales. Los servicios MBL y generales solo se prueban cuando tengan una fuente real implementada.
- Reserva exclusiva concurrente; liberar al retirar/cancelar; impedir liberación durante emisión incierta; conflicto visible; saldos que no suman dos veces servicios reservados.
- Cambios de tarifa o perfil después de una versión de proforma y después del timbrado; preservar instantáneas y trazabilidad.
- Con mocks: autenticación y refresh, vencimiento, rechazo HTTP y de negocio, timbrado exitoso, timeout antes/después del envío, reintentos de jobs y concurrencia sin CFDI duplicados.
- Cancelación directa, pendiente, rechazada, confirmada e incierta; sustitución cuando corresponda; sin liberar cargos antes de resolución segura.
- Descarga y validación de XML/PDF, acceso autorizado, enlaces temporales vencidos, errores de descarga y ausencia de secretos en logs.
- Registro y aplicación de pagos parciales, saldos, REP y agrupación solo cuando se definan sus reglas.
- Pruebas integradas en sandbox, con datos y credenciales proporcionados para ese ambiente: confirmar contrato, correlación, estados y XML; no enviar datos reales. Validación fiscal, monitoreo y activación gradual antes de producción.

## Fases posteriores y criterios de aceptación

Estas fases no autorizan implementación ni ejecución de migraciones:

1. **Definición de negocio y fiscal:** aprobar origen y tarifa de cada servicio, reglas de impuestos, permisos, pagos, cancelación, facturación parcial y tratamiento de cargos manuales. Criterio: matriz de reglas, responsables y ejemplos revisados.
2. **Servicios facturables y proformas:** exponer fuentes reales, selección agrupada y reserva exclusiva transaccional; auditar versiones y mostrar saldos sin duplicados. Criterio: pruebas de concurrencia, liberación, aislamiento y totales aprobadas.
3. **Emisión controlada:** configurar Facturador por ambiente; jobs, snapshots, emisión y conciliación segura de intentos; XML/PDF. Criterio: pruebas de contrato y sandbox aprobadas, sin reemisión ciega y con resolución manual de incertidumbre.
4. **Cancelaciones y cobros/REP:** incorporar estados, controles, documentos y reglas fiscales aprobadas. Criterio: flujos de aceptación/rechazo, pagos parciales y XML/REP verificados con PAC.
5. **Conciliación externa ampliada:** importar facturas creadas fuera de Campos y asociarlas mediante revisión o reglas aprobadas. Criterio: importación repetible, sin duplicados y sin asignación ambigua.
6. **Producción:** validación de emisor real, credenciales y URL de producción, revisión fiscal, permisos, respaldos, monitoreo, contingencias y activación progresiva por bandera.

Cada migración futura debe presentarse al usuario y requiere autorización explícita antes de ejecutarse, incluso en desarrollo o pruebas. La edición y baja manual de servicios, y su convivencia con cargos automáticos inmutables, requieren diseño y autorización separados.

## Cuestiones por resolver

- ¿Qué evento crea cada cargo de MBL o carga general, cuáles son sus precios y cómo se tratan cargos históricos?
- ¿Cómo se crean, corrigen o anulan servicios manuales y automáticos, especialmente si están reservados o facturados?
- ¿Se permiten facturas parciales o varios conceptos para un servicio, descuentos, créditos, anticipos o sustituciones?
- ¿Qué impuestos, escalas, redondeos, series, sucursales y datos de emisor aplican? ¿Quién confirma catálogos, vigencia y compatibilidad SAT?
- ¿Qué excepciones y permisos corresponden a administración, cliente y otros roles? ¿Cuánto tiempo conservar payloads, documentos y eventos?
- ¿Cómo se registra y corrige un pago, cuándo se exige REP y cómo se reconcilian cambios externos?
- ¿Qué identificador o mecanismo garantiza Facturador para correlación e idempotencia? ¿Qué procedimiento aplica si no se puede resolver una operación incierta?

## Fuentes

- [Arquitectura y flujos operativos de Campos](architecture_and_workflows.md), incluidos despacho, perfiles fiscales, patio y tarifas.
- Facturador: [autenticación](https://apidocs.facturador.com/emision/autenticacion/), [emisión, XML, PDF y correo](https://apidocs.facturador.com/emision/emitir-cfdis/), [búsqueda](https://apidocs.facturador.com/emision/busqueda-de-cfdis/), [cancelación](https://apidocs.facturador.com/emision/cancelacion-de-cfdis/) y [referencia OpenAPI](https://apidocs.facturador.com/specs/emision.json).
- Normativa y catálogos SAT vigentes: **pendiente de contrastar**. La consulta pública al SAT intentada durante este análisis respondió 403, por lo que este documento no afirma haber verificado requisitos normativos actuales.
