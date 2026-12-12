# Bases para facturación electrónica

## Alcance y estado

Este documento describe la implementación parcial y el diseño pendiente. Campos permite capturar y consultar proformas locales y solicitar su emisión mediante un flujo protegido, desactivado por defecto; no ofrece cuentas por cobrar ni pagos. No constituye asesoría fiscal: antes de emitir en producción se deben validar los catálogos y disposiciones vigentes con el SAT, el PAC y la persona responsable fiscal.

La selección manual de conceptos y proformas y la solicitud explícita de emisión están implementadas; el contrato de emisión todavía no se ha validado en sandbox ni está habilitado. La importación general de facturas creadas en la web y la conciliación de facturas se difieren; la conciliación futura se ejecutará únicamente en producción. La sincronización de XML/PDF de una factura identificada es independiente y está prevista desde la primera fase.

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

- Administración selecciona un cliente y agrega conceptos manuales del catálogo, con cantidad entera positiva, precio unitario editable y descripción. Los precios editados no modifican el catálogo ni los cargos históricos.
- Esta primera fase no vincula ni reserva cargos existentes: advertir que un servicio podría capturarse más de una vez. La selección agrupada y conciliación con cargos reales, incluidos MBL y carga general, se difieren.
- Los precios no incluyen IVA: los conceptos con objeto `02` aplicarán IVA del 16 %; los de objeto `01` no llevarán ni desglosarán IVA, según la decisión del usuario. En el catálogo, `02` es la primera opción y el valor inicial; `01` sigue disponible. No cambiar silenciosamente datos ni cargos históricos.
- Administración gestiona las proformas; el cliente consulta únicamente las suyas y sus importes autorizados. No se concede acceso al perfil fiscal administrativo por esa consulta.

Una proforma es un documento comercial provisional, **no es un CFDI ni demuestra un pago**. Debe estar identificada como tal, mostrar conceptos, moneda, subtotal, IVA y total estimados, e indicar los datos o importes pendientes de validación.

El listado incluye «Nuevo CFDI» y una columna de correo con icono verde para envío aceptado y rojo para no enviado, pendiente o fallido; el detalle está disponible mediante etiqueta accesible y tooltip. El envío de correo tiene una base durable, pero permanece deshabilitado hasta validar el contrato. Si falta el correo o es inválido, no bloquea el timbrado y administración puede corregirlo y solicitar un reintento seguro.

El detalle muestra errores y secciones desplegables de eventos, payload y respuesta del proveedor. Administración y el cliente titular autorizado pueden consultar solo la información de esa factura, con campos de snapshots permitidos explícitamente y mensajes de error sanitizados.

### Edición e historial propuestos

Guardar autor, fecha e instantáneas de las líneas y del receptor. Guardar no solicita ni encola emisión: administración debe revisarla y solicitarla explícitamente. Desde esa solicitud se bloquea la edición; durante una operación en curso o incierta se bloquean cambios y reemisiones. La corrección y nueva solicitud después de un rechazo aún no están implementadas. Cancelación fiscal, sustitución y notas de crédito requieren reglas específicas.

### Vista de saldo sin doble conteo

Sin vinculación de conceptos con cargos ni registro confiable de pagos, no sumar proformas y cargos como si fueran obligaciones independientes ni presentar sus totales como una cuenta por cobrar confiable. La conciliación de cargos y los saldos quedan para una fase posterior.

## Modelo y ciclo de vida propuestos

La migración de facturas, conceptos, operaciones y eventos se aplicó en desarrollo y pruebas con autorización. Hay modelos y políticas iniciales, captura, listado y detalle autorizados, preparación transaccional de conceptos y operación pendiente, cálculo provisional, construcción de payload, control del reclamo y despachador durable. La captura guarda proformas **sin emitirlas ni solicitar emisión**, como advierte la interfaz; no son CFDI. El precio inicial es la tarifa global del catálogo y debe revisarse manualmente cuando exista una tarifa especial.

Administración puede editar una proforma únicamente antes de solicitar su emisión, con control de versión y bloqueo transaccional. Cada cambio conserva la instantánea anterior y su autor en un evento; las claves del catálogo y los datos fiscales se actualizan con los vigentes al guardar. El detalle presenta el emisor, receptor y totales para revisión y un botón de solicitud, deshabilitado si faltan datos o banderas. La solicitud congela el emisor y la versión de proforma, registra al solicitante y no significa que el proveedor haya emitido el CFDI. La edición posterior a un rechazo y la eliminación todavía no están implementadas. Existe una base para descargar y almacenar XML de facturas confirmadas, pero aún no está conectada a trabajos ni a la interfaz. El contrato de emisión, el correo y la sincronización completa de documentos requieren validación en sandbox. Cualquier ejecución de la migración en otros ambientes requiere autorización explícita.

- **Servicio facturable futuro:** identidad estable, cliente, estado, moneda, cantidades, precio, claves fiscales y referencia al origen. No confundirlo con `ServiceCatalogItem`.
- **Proforma y líneas:** cliente, estado, versión, autor y conceptos manuales con instantáneas comerciales. En esta fase no hay relación con cargos ni reserva.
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

La interfaz prevé mostrar las etiquetas del portal: Pendiente, Emitido, Cancelado (Directo), Emitido (Espera Cancelación), Emitido (Cancelación Rechazada), Cancelado (Aceptado), Cancelado (Plazo Vencido) y Pendiente (Espera Generación). Los códigos y transiciones deben confirmarse con Facturador; los estados locales de procesamiento e incertidumbre son independientes y no deben presentarse como confirmaciones remotas.

## Requisitos fiscales y datos

La factura CFDI 4.0 requiere, según el caso y la normativa vigente, información de emisor y receptor, conceptos, claves SAT, cantidades, valores, moneda, forma y método de pago, uso CFDI, impuestos y totales. El contrato de Facturador también usa datos como versión, fecha, tipo de comprobante, exportación, lugar de expedición y serie.

| Dato | Base actual o decisión necesaria |
| --- | --- |
| Emisor | Falta configuración del emisor para Campos: RFC, nombre, régimen, lugar de expedición y demás datos exigibles. No tomar valores de Desycon ni de prueba para producción. |
| Receptor | El perfil actual ofrece RFC, razón social, régimen, código postal, uso CFDI y datos de pago; validar situación fiscal y compatibilidad en el momento oportuno. |
| Concepto | Patio aporta código/nombre, cantidad, precio, clave de producto, unidad y objeto de impuesto. Faltan fuentes y reglas equivalentes para MBL y carga general. |
| Impuestos | Aplicar IVA del 16 % a conceptos `02` y no desglosar impuestos en `01`. Validar con fiscal/PAC la clasificación de cada servicio, retenciones, excepciones y redondeos antes de emitir. |
| Pago | El perfil asigna forma `99` cuando se selecciona PPD; verificar el conjunto de reglas aplicable para cada comprobante y pago con SAT/PAC. |
| Documentos | Conservar el XML timbrado y su correspondencia con UUID y emisor; verificar que la representación PDF corresponde al comprobante. |

Usar decimales, no punto flotante binario, y establecer precisión, escalas y redondeos aprobados antes de construir importes. La compatibilidad de régimen, uso, RFC, nombre y domicilio no queda garantizada por las validaciones actuales. Validar catálogos SAT, vigencia de claves, identidad fiscal y cambios normativos antes de producción.

La referencia calcula subtotales e IVA con decimales, guarda importes de líneas y factura a dos decimales y expresa la tasa en el payload con seis decimales. Suma importes sin redondear para la factura, mientras que las líneas se guardan por separado a dos decimales; esto puede provocar diferencias de centavos. Definir y verificar con el PAC un criterio consistente por concepto y total antes de adoptarlo, sin copiar ciegamente ese comportamiento.

Como base comercial provisional, `CfdiInvoiceEstimate` calcula con `BigDecimal`, redondea el IVA de cada concepto `02` a dos decimales mediante `ROUND_HALF_UP` y suma esos importes; los conceptos `01` no llevan impuesto. Rechaza cantidades no enteras, precios con más de dos decimales y desbordamientos. Este cálculo aún no está conectado a una interfaz ni habilita el timbrado; sus reglas y el tratamiento de importes que redondean a cero deben validarse con el PAC.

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

Las peticiones de XML y PDF envían el UUID en mayúsculas, como la aplicación de referencia, sin modificar el UUID almacenado. Esta diferencia de formato requiere validación con Facturador; no se ha confirmado que explique las respuestas XML vacías.

La guía describe actualizar un comprobante pendiente con `PUT` usando `idComprobante`, mientras que la referencia OpenAPI presenta el parámetro como `{uuid}`. Confirmar identificador, ruta, capitalización, respuestas y disponibilidad con Facturador antes de usarlo. La guía describe `expires_in` en milisegundos pero muestra `3600`; confirmar la unidad real y el comportamiento de renovación, sin codificar una suposición. Las explicaciones de la guía de cancelación incluyen umbrales inconsistentes: no automatizar esas condiciones sin validación fiscal y contractual.

### Configuración y protección

Separar credenciales, emisor, URLs, almacenamiento y flags de desarrollo/staging y producción. Los nombres de configuración propuestos son `FACTURADOR_USERNAME`, `FACTURADOR_PASSWORD_MD5`, `FACTURADOR_CLIENT_ID` y `FACTURADOR_CLIENT_SECRET`; inyectarlos desde variables o un gestor de secretos, nunca en código, ejemplos con valores reales ni logs. El formato MD5 es una exigencia de la referencia del proveedor, no una recomendación general para almacenar contraseñas.

El cliente inicial lee esas cuatro variables y permite configurar los orígenes HTTPS mediante `FACTURADOR_AUTH_URL` y `FACTURADOR_BUSINESS_URL`. En desarrollo, pruebas y staging usa por defecto los orígenes sandbox documentados y restringe los hosts al dominio `stagefacturador.com`; producción exige URLs configuradas y rechaza ese dominio. No sigue redirecciones ni reintenta automáticamente las solicitudes HTTP. El cliente exige `FACTURADOR_ISSUE_ENABLED=true` para emitir. La antigua variable `FACTURADOR_FISCAL_VALIDATED` ya no se consulta; su eliminación no sustituye la revisión fiscal antes de producción. El job usa `FACTURADOR_ISSUER_RFC`, `FACTURADOR_ISSUER_NAME`, `FACTURADOR_ISSUER_TAX_REGIME` y `FACTURADOR_ISSUER_POSTAL_CODE`.

Como en la referencia, en desarrollo y pruebas `dotenv-rails` carga los archivos locales `.env`, que Git ignora; restringir sus permisos y no compartirlos. Alternativamente, guardar las claves `username`, `password_md5`, `client_id` y `client_secret` bajo `facturador` en las credenciales cifradas de Rails del ambiente correspondiente. Las variables de entorno tienen prioridad incluso si están vacías; una credencial vacía se rechaza, no se sustituye silenciosamente. Las claves de descifrado y las credenciales cifradas locales de desarrollo/pruebas están ignoradas por Git. En staging y producción usar variables del entorno o credenciales cifradas apropiadas para ese ambiente; `dotenv-rails` no se carga allí. Las URL y banderas siguen configurándose por variables de entorno.

Para configurar sandbox localmente, sin enviar secretos por chat, elegir una de estas opciones:

- Crear `.env.development.local` con permisos restrictivos y asignar `FACTURADOR_USERNAME`, `FACTURADOR_PASSWORD_MD5`, `FACTURADOR_CLIENT_ID` y `FACTURADOR_CLIENT_SECRET`. Usar valores de prueba entregados por el proveedor; activar emisión solo para pruebas autorizadas y mantener el correo desactivado hasta validar su contrato.
- Ejecutar `bin/rails credentials:edit --environment development` con un editor configurado y agregar:

  ```yaml
  facturador:
    username: valor_de_prueba
    password_md5: valor_md5_de_prueba
    client_id: valor_de_prueba
    client_secret: valor_de_prueba
  ```

  Sustituir los ejemplos directamente en el editor, sin compartirlos. Rails usa las credenciales específicas del ambiente cuando existen, en lugar de combinarlas con las credenciales globales; conservar allí también cualquier otra configuración necesaria para desarrollo. Guardar la clave de descifrado de manera segura, fuera de Git.

Para el emisor de demostración en desarrollo se puede usar el archivo local `.env.development` (ignorado por Git), no la configuración productiva:

```dotenv
FACTURADOR_ISSUER_RFC='GOYA780416GM0'
FACTURADOR_ISSUER_NAME='EMPRESA DEMOSTRACIÓN'
FACTURADOR_ISSUER_TAX_REGIME='612'
FACTURADOR_ISSUER_POSTAL_CODE='77500'
FACTURADOR_SERIE='MZ'
```

Las variables ya exportadas y las de `.env.development.local` tienen prioridad; reiniciar el servidor después de cambiar archivos `.env`. `FACTURADOR_SERIE` es obligatoria: el payload envía `serie` y Facturador rechaza con `FAC100` si está vacía. `G03` es el uso CFDI del receptor, no un dato del emisor; se captura en el perfil fiscal del cliente. El worker usa la instantánea confirmada al solicitar y verifica que el RFC de la cuenta autenticada coincida con el emisor antes del reclamo. Los datos de demostración no sustituyen la validación fiscal ni las pruebas del proveedor.

### Configuración por ambiente

Los datos del emisor se configuran solo con variables de entorno (sin pantalla de administración por ahora). Cada factura conserva en `issuer_snapshot` los datos con los que se solicitó la emisión, así que cambiar las variables afecta únicamente a las emisiones nuevas.

Staging:

- Credenciales de sandbox en las variables del entorno o en las credenciales cifradas de staging; no usar `.env`.
- `FACTURADOR_ISSUER_RFC`, `FACTURADOR_ISSUER_NAME`, `FACTURADOR_ISSUER_TAX_REGIME`, `FACTURADOR_ISSUER_POSTAL_CODE` y `FACTURADOR_SERIE` con datos de prueba autorizados.
- Las URLs pueden omitirse para usar el sandbox; deben apuntar a `stagefacturador.com`.
- Banderas (`FACTURADOR_ISSUE_ENABLED`, `FACTURADOR_OUTBOX_ENABLED`, `FACTURADOR_CANCEL_ENABLED`, `FACTURADOR_CANCEL_OUTBOX_ENABLED`, `FACTURADOR_DOCUMENT_SYNC_ENABLED`, `FACTURADOR_EMAIL_*`) desactivadas salvo para pruebas autorizadas.
- Confirmar que `FACTURADOR_ISSUER_RFC` coincide con la cuenta autenticada; si no coincide, la emisión se bloquea antes de reclamar la operación.

Producción:

- `FACTURADOR_AUTH_URL` y `FACTURADOR_BUSINESS_URL` obligatorias; no se usan URLs sandbox ni dominios `stagefacturador.com`.
- Credenciales de producción en las variables del entorno o en las credenciales cifradas de producción.
- Datos reales del emisor, validados con el responsable fiscal y el PAC; no usar datos de demostración.
- `FACTURADOR_SERIE` real del contrato.
- Todas las banderas desactivadas hasta completar la revisión fiscal, el contrato con el PAC, respaldos, monitoreo y la activación progresiva descrita en la fase de producción.
- Solid Queue en ejecución, porque el despacho y la conciliación dependen de sus tareas programadas.

Cuando Facturador rechaza una emisión (`esValido:false` sin UUID), la operación queda `rejected` y la pantalla de la factura muestra cada error como `CODIGO: mensaje` tomado de `errores` de la respuesta del proveedor. La documentación pública solo muestra algunos códigos como ejemplo (p. ej. `FAC092`, `FAC106` y `FAC402` en cancelación; `FAC100` en emisión); no publica un catálogo completo, así que Campos no traduce códigos y muestra el mensaje del proveedor tal cual.

El recuperador de emisión exige además `FACTURADOR_OUTBOX_ENABLED=true`; ambas banderas están desactivadas por defecto. Para pruebas autorizadas se pueden habilitar en sandbox con datos de prueba, preferentemente en un ambiente aislado. En producción deben permanecer desactivadas hasta validar el flujo, las reglas fiscales y el contrato con el PAC. El recuperador solo considera operaciones con una solicitud explícita registrada por administración: **las proformas existentes y las que se guardan actualmente no la generan**. En desarrollo, staging y producción, el programador de Solid Queue está configurado para revisar esas solicitudes cada minuto; requiere ejecutar el proceso de jobs. Active Job usa Solid Queue en desarrollo, producción y staging; desarrollo usa la base principal y los otros ambientes pueden tener una base separada. La intención se conserva en la base principal incluso si se pierde el encolado. El despacho puede publicarse de nuevo tras dos minutos, pero el reclamo serializado impide dos envíos fiscales. Se permiten como máximo tres intentos de autenticación y validación anteriores al reclamo; después se registra el fallo sin emitir. También se revalida el permiso del solicitante. Las operaciones pendientes con evidencia inconsistente se bloquean para revisión y no se despachan.

Las tablas de Solid Queue se cargaron con autorización en la base local de desarrollo; la base de pruebas no las tiene. Se configuró el adaptador de Solid Queue en desarrollo, pero todavía no se ha iniciado un worker para esta configuración. En una base temporal aislada se probaron el programador y un worker real de Solid Queue con supervisor en modo `async`, PostgreSQL y un proveedor simulado sin acceso HTTP: se recuperó un despacho perdido, se procesó una tarea persistida durante una parada, y no se reenviaron operaciones inciertas ni interrumpidas tras el reclamo. La base temporal se eliminó al finalizar. La prueba no valida el modo `fork`, una base de cola separada ni la configuración del despliegue. Preparar tablas de cola en otras bases requiere autorización explícita antes de ejecutar migraciones o cargar esquemas.

Si un proceso desaparece después de reclamar una emisión, esta permanece en procesamiento y no se reemite automáticamente. Su recuperación manual y la resolución segura de resultados inciertos aún no están implementadas; el estado no demuestra que el proveedor haya recibido o rechazado el CFDI. La captura todavía no solicita ni encola automáticamente la emisión.

La sincronización de XML y PDF exige `FACTURADOR_DOCUMENT_SYNC_ENABLED=true`, desactivada por defecto. Al confirmarse una emisión se encola la sincronización y la solicitud queda registrada en la base principal para recuperarse si falla el encolado. Solid Queue revisa las solicitudes cada minuto; las facturas anteriores no se sincronizan retroactivamente. Se permiten hasta tres intentos y un fallo no cambia el estado de emisión; también es posible sincronizar manualmente. El XML debe coincidir con la estructura CFDI 4.0, UUID, RFC del emisor y receptor, moneda y total antes de almacenarse; no se verifica criptográficamente el sello.

El detalle actualiza únicamente la sección de documentos mediante una señal Turbo y una consulta autorizada; mientras la emisión o sincronización estén pendientes, consulta periódicamente como respaldo, incluso cuando los procesos de desarrollo no comparten Action Cable. Cada archivo se ofrece en cuanto está disponible y los errores se muestran según el rol.

La pestaña que solicita la emisión consulta su resultado en segundo plano y muestra un aviso cuando el proveedor confirma el CFDI. Una solicitud pendiente, rechazada o incierta no se presenta como emisión confirmada.

En el detalle, el icono de correo es verde únicamente cuando el proveedor aceptó el último envío y rojo en los demás estados; su etiqueta distingue pendiente, procesamiento, fallo y resultado incierto. Las acciones autorizadas de correo y cancelación aparecen después de los documentos. La cancelación se confirma en un diálogo con el motivo y, para el motivo `01`, el UUID sustituto.

El envío de correo requiere `FACTURADOR_EMAIL_ENABLED=true`, `FACTURADOR_EMAIL_CONTRACT_VALIDATED=true` y `FACTURADOR_EMAIL_OUTBOX_ENABLED=true`, desactivadas por defecto. La confirmación de emisión registra una tarea en la base principal y el programador de Solid Queue la revisa cada minuto; la tarea se conserva si falla o se pierde el encolado. Un despacho puede repetirse tras dos minutos, pero el reclamo serializado impide enviar dos veces. Se permiten como máximo tres intentos de autenticación y consulta anteriores al reclamo. Los datos inconsistentes se bloquean para revisión y no detienen el despacho de otras facturas.

### Cancelación segura

La cancelación usa `FACTURADOR_CANCEL_ENABLED=true` y `FACTURADOR_CANCEL_OUTBOX_ENABLED=true`. Administración solicita el motivo desde el detalle de un CFDI emitido; se admiten `01`, `02`, `03` y `04`. Solo `01` requiere el UUID del comprobante sustituto, que se envía como `folioSustitucion`. Las otras claves rechazan un UUID sustituto. La validación existe tanto en Rails como mediante restricciones PostgreSQL.

La solicitud crea una operación `cancel` y conserva motivo, UUID sustituto, actor, snapshots, errores y eventos. El job envía una petición HTTP `DELETE` al endpoint documentado por Facturador; no elimina la factura ni sus documentos de Campos. `subEstatusId=3`, `FAC106` o un estado textual confirmado como cancelado finalizan en `cancelled`. `subEstatusId=4`, `FAC092` o `Espera Cancelación` mantienen `cancel_pending`, porque la aceptación del receptor o la conciliación todavía puede cambiar el resultado. Los timeouts posteriores al envío quedan inciertos y se concilian; no se solicita otra cancelación automáticamente.

Solid Queue revisa operaciones nuevas cada minuto. Las cancelaciones pendientes se concilian cada hora y administración puede solicitar una actualización manual. La conciliación nunca vuelve a timbrar ni repite la solicitud fiscal: solo busca el UUID en el proveedor y aplica un estado confirmado. Los rechazos regresan la factura a emitida, conservando la evidencia para un intento administrativo posterior.

Cuando el proveedor confirma `cancelled`, la misma transacción crea una única operación automática de correo con el disparador `auto_cancel` o `auto_reconcile_cancel`. El envío usa el outbox existente, el UUID y el resumen validados, y respeta las tres banderas de correo. Un fallo o resultado incierto de correo no revierte la cancelación; tampoco se envía mientras la cancelación sigue pendiente o fue rechazada. Si el correo del cliente falta o es inválido, la operación queda fallida y puede reintentarse de forma autorizada.

El servicio consulta exclusivamente el UUID local y verifica el resumen, incluido RFC y total, antes de reclamar el envío; registra el destinatario fiscal actual y la solicitud antes del POST. Solo una respuesta explícitamente aceptada se marca como enviada. Una respuesta ambigua o un fallo posterior al POST queda incierto y bloquea reenvíos; una interrupción tras el reclamo permanece en procesamiento y también requiere revisión. El correo inválido se registra como fallo sin afectar la emisión.

Administración puede revisar el perfil fiscal y solicitar desde el detalle de la factura un nuevo intento si todos los intentos anteriores tienen evidencia de fallo antes del POST. Se conserva el historial, el solicitante y la referencia al intento anterior; solicitudes simultáneas u obsoletas no crean duplicados. Se revalida el rol de quien solicitó el reintento antes del despacho y del reclamo; si fue revocado, la operación se bloquea para revisión. No se ofrece reintento para envíos inciertos, en proceso, exitosos o sin evidencia suficiente. La solicitud queda pendiente mientras las banderas estén deshabilitadas. Faltan validar el contrato y sus respuestas en sandbox y verificar la configuración real de despliegue antes de habilitarlas.

Proteger tokens y refresh tokens, serializar su renovación cuando corresponda y evitar filtrarlos en excepciones, métricas o trazas. Configurar banderas independientes para emisión, acciones manuales, conciliación, REP y correo, desactivadas por defecto hasta su validación. Minimizar y proteger datos fiscales, payloads, respuestas y documentos; definir cifrado, acceso por rol, retención y auditoría con el responsable del negocio.

### Emisión segura y documentos

1. Validar cliente, conceptos manuales, perfil fiscal, importes y permisos. Dentro de una transacción, congelar instantáneas, registrar el intento y marcar la proforma no editable; impedir otro intento concurrente.
2. Encolar un job identificable y persistente después de confirmar la transacción. Ejecutar la llamada HTTP fuera de la transacción; registrar resultado sin secretos.
3. Ante rechazo definitivo, conservar errores y permitir corregir y solicitar nuevamente. Ante respuesta confirmada, persistir UUID, identificador remoto y estado, obtener documentos y encolar el correo.
4. Ante timeout, caída después del envío o respuesta ambigua, conservar estado **incierto** y bloquear nuevas emisiones. Sugerir la sincronización manual de XML/PDF cuando exista un UUID validado; sin UUID la referencia no puede descargarlos y el bloqueo permanece hasta una verificación concluyente con el proveedor. La ausencia de documentos no demuestra que no exista una factura.
5. La sincronización automática y manual de documentos debe ser idempotente y nunca reemitir; registrar errores por documento y validar UUID, contenido y acceso. La conciliación de estados y cancelaciones queda para una fase posterior solo en producción.

La documentación consultada no demuestra una clave de idempotencia remota ni un mecanismo infalible para buscar por identificador local. Un identificador propio, bloqueo local y búsqueda por fecha/cliente/importes **no prueban** por sí solos que no exista un CFDI duplicado. Confirmar con el proveedor cómo correlacionar y consultar intentos; si no existe garantía suficiente, el resultado ambiguo requiere intervención manual antes de cualquier nuevo envío.

La futura importación general desde la web deberá tener deduplicación por emisor y UUID, paginación, seguimiento de estado y conciliación explícita de servicios. No asociar automáticamente cargos por coincidencias débiles de importe, fecha o nombre. Sus reglas, interfaz y tratamiento de documentos externos quedan fuera de la primera implementación.

## Cobros y complemento de pago

Un cobro real y un complemento fiscal son eventos distintos. Una futura solución necesita identificar pagos, sus aplicaciones, moneda, saldos, ajustes y auditoría antes de prometer una cuenta por cobrar. El resumen de Desycon indica uso de REP para facturas PPD y soporte de pagos agrupados bajo restricciones; es referencia técnica, no regla suficiente para Campos.

Definir con asesoría fiscal cuándo corresponde REP, parciales, fechas, monedas, saldos anteriores/insolutos, impuestos por documento relacionado y condiciones para agrupar pagos. Verificar complemento de pagos 2.0 y sus redondeos con normativa vigente y XML timbrado en sandbox; no inferir pago real de un REP ni emitir un REP solo por cambiar el estado de una factura.

## Ambientes, validación y pruebas

Los datos de emisor y receptores de demostración suministrados para desarrollo/staging corresponden a los publicados en las guías de [autenticación](https://apidocs.facturador.com/emision/autenticacion/) y [emisión](https://apidocs.facturador.com/emision/emitir-cfdis/). Utilizar esos datos solo en pruebas autorizadas; el uso CFDI `G03` indicado en la referencia del usuario y cada combinación de régimen/uso deben validarse con el PAC. No cargar perfiles por defecto ni usar estos datos como configuración productiva. Las credenciales de prueba tampoco deben copiarse a archivos versionados ni a logs.

| Tipo | RFC | Nombre | Régimen | Uso CFDI | Código postal |
| --- | --- | --- | --- | --- | --- |
| Emisor | GOYA780416GM0 | EMPRESA DEMOSTRACIÓN | 612 | G03 | 77500 |
| Receptor | EKU9003173C9 | ESCUELA KEMPER URGATE | 601 | G03 | 06370 |
| Receptor | H&E951128469 | HERRERIA & ELECTRICOS | 601 | G03 | 06370 |
| Receptor | EWE1709045U0 | ESCUELA WILSON ESQUIVEL | 622 | G03 | 94915 |
| Receptor | FUNK671228PH6 | KARLA FUENTE NOLASCO | 605 | G03 | 06370 |

El uso CFDI corresponde al receptor; el valor del emisor se conserva aquí tal como fue proporcionado y no debe enviarse como atributo fiscal del emisor sin validación del contrato.

Pruebas futuras mínimas:

- Captura manual, cantidades enteras, IVA, acceso denegado entre clientes y ausencia de acceso indebido a datos fiscales.
- Carreras entre edición, eliminación y reclamo; bloqueo de reemisiones inciertas y advertencia de posibles conceptos duplicados.
- Cambios de tarifa o perfil después de una versión de proforma y después del timbrado; preservar instantáneas y trazabilidad.
- Con mocks: autenticación y refresh, vencimiento, rechazo HTTP y de negocio, timbrado exitoso, timeout antes/después del envío, reintentos de jobs y concurrencia sin CFDI duplicados.
- Cancelación directa, pendiente, rechazada, confirmada e incierta; sustitución cuando corresponda; sin liberar cargos antes de resolución segura.
- Descarga y validación de XML/PDF, acceso autorizado, enlaces temporales vencidos, errores de descarga y ausencia de secretos en logs.
- Registro y aplicación de pagos parciales, saldos, REP y agrupación solo cuando se definan sus reglas.
- Pruebas integradas en sandbox, con datos y credenciales proporcionados para ese ambiente: confirmar contrato, correlación, estados y XML; no enviar datos reales. Validación fiscal, monitoreo y activación gradual antes de producción.

## Fases posteriores y criterios de aceptación

La implementación fue aprobada; cada migración requiere autorización explícita antes de ejecutarse:

1. **Definición de negocio y fiscal:** aprobar origen y tarifa de cada servicio, reglas de impuestos, permisos, pagos, cancelación, facturación parcial y tratamiento de cargos manuales. Criterio: matriz de reglas, responsables y ejemplos revisados.
2. **Proformas manuales:** capturar conceptos del catálogo sin vincular cargos; auditar versiones y advertir posibles duplicados. Criterio: pruebas de concurrencia, aislamiento y totales aprobadas.
3. **Emisión controlada:** configurar Facturador por ambiente; jobs, snapshots, emisión, correo y sincronización XML/PDF. Criterio: pruebas de contrato y sandbox aprobadas, sin reemisión ciega y con resolución manual de incertidumbre.
4. **Cancelaciones y cobros/REP:** incorporar estados, controles, documentos y reglas fiscales aprobadas. Criterio: flujos de aceptación/rechazo, pagos parciales y XML/REP verificados con PAC.
5. **Conciliación futura, solo en producción:** conciliar estados e importar facturas creadas fuera de Campos mediante revisión o reglas aprobadas. Criterio: importación repetible, sin duplicados y sin asignación ambigua.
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
