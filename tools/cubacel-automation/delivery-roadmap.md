# Hoja de ruta de entrega — lector y automatización Cubacel ETECSA

**Fecha:** 24-12-2026  
**Rama de trabajo:** `feature/ete-cubacel-auto-confirm`  
**Entorno de base de datos:** `Tienda-El-Castillo-Pruebas` (`kmotmgpzmeooznyymcxl`)  
**Producción:** `main` y `Tienda-El-Castillo` (`kfllglkfncebpknnugnx`) permanecen fuera de esta fase.

## Resultado que se debe entregar

Una aplicación Android instalada en el teléfono de la tienda que detecte únicamente las notificaciones SMS de ETECSA relacionadas con saldo recibido, las conserve de forma segura cuando no haya Internet y las entregue al servidor. El servidor debe reconocer un único pedido válido de Saldo móvil, confirmarlo sin simular una aprobación administrativa y activar la recarga existente de Central One una sola vez. El cliente seguirá pagando primero y enviando después el pedido por el checkout actual.

La aplicación debe mostrar claramente su estado: permisos, aplicación SMS identificada, dispositivo enlazado, conexión, último evento detectado y eventos pendientes de sincronizar. Debe permitir pausar, volver a sincronizar y revocar el dispositivo desde el lado administrativo.

## Reglas que no se pueden romper

1. **Conservar el checkout actual.** El cliente envía primero el saldo móvil y después crea el pedido con sus datos y captura. El intervalo de 2–3 minutos forma parte del flujo y no se sustituirá por un pedido previo al pago.
2. **Aceptar ambos órdenes de llegada.** El SMS puede llegar antes que el pedido o 1–3 minutos después. El evento debe guardarse aunque todavía no exista pedido, y la conciliación debe ejecutarse al entrar el evento y al pasar el pedido a `payment_review`.
3. **No adivinar.** Solo se confirma cuando existe exactamente una coincidencia por remitente ETECSA, importe CUP exacto, teléfono de origen, ventana temporal y pedido elegible. Cero o varias coincidencias quedan pendientes para revisión.
4. **No reutilizar eventos ni pedidos.** Un evento puede vincularse a un solo pedido y un pedido puede consumir un solo evento. Reintentos, avisos duplicados o reinicios del teléfono nunca pueden crear dos recargas.
5. **Mantener la prueba obligatoria.** El pedido debe tener la captura subida y asociada en Storage, los datos del jugador validados y todos los requisitos actuales del pedido.
6. **Separar pago y entrega.** El pago se confirma por una fuente auditada `ete_cubacel`; el pedido solo se considera entregado cuando Central One confirma `completed`.
7. **No confiar secretos al APK.** La app no contendrá claves de Supabase secret/service_role, credenciales de Central One ni un permiso para aprobar pedidos. El servidor autenticará el dispositivo con credenciales revocables y una firma generada con Android Keystore.
8. **No alterar otros medios.** Transferencia CUP, USDT y Coronas conservan sus rutas actuales.
9. **Sin pagos de prueba ni pedidos que gasten dinero real.** Los tests de servidor simularán Central One. Solo se observará un SMS ETECSA real que llegue por una operación normal ya existente; no se pedirá una transferencia solo para probar el lector.
10. **Producción aislada.** No se desplegarán migraciones, funciones ni cambios web en producción durante la construcción y validación.

## Fase 0 — Base, inventario y control de cambios

- Confirmar rama y commit base; revisar el historial reciente y los archivos de automatización.
- Comparar el esquema y funciones de producción con el proyecto de pruebas antes de diseñar migraciones.
- Mantener documentación técnica, pruebas reproducibles y bitácora.
- Bloqueo actual detectado: el proyecto de pruebas figura `ACTIVE_HEALTHY`, pero las consultas SQL y la enumeración de migraciones terminan en `Connection terminated due to connection timeout`. No aplicar DDL hasta resolverlo y leer el esquema real.

**Salida:** inventario verificable y una base de pruebas que permita leer y modificar el esquema sin tocar producción.

## Fase 1 — Lector Android fiable en el Redmi Note 13

**Avance de implementación (24-12-2026):** la rama ya incluye la consulta de visibilidad Android 11+, extracción de título/cuerpo en varios formatos, estado vivo del servicio, deduplicación local y SQLite con cifrado AES-GCM de eventos mediante Android Keystore. El prototipo sigue sin Internet ni permisos SMS; no puede enviar ni confirmar pagos. El build Android aún debe quedar verde y después requiere prueba en el Redmi.

- Completar la comprobación de `Telephony.Sms.getDefaultSmsPackage()` con la declaración de visibilidad de Android 11+ (`SMS_DELIVER`) y mostrar el nombre del paquete reconocido.
- Revisar la extracción de título y cuerpo en distintos formatos de notificación: texto simple, texto ampliado y líneas de mensajes. No depender de una sola presentación visual.
- Aceptar solo el paquete SMS predeterminado y el patrón de entrada `Usted ha recibido … CUP del numero …`; descartar `Usted ha transferido`, otros remitentes, avisos incompletos y cuerpos recortados.
- Añadir pruebas de parser y de normalización de teléfono/importe, sin asumir formatos no observados.
- Mejorar la pantalla de estado e instrucciones Xiaomi: acceso a notificaciones, paquete SMS, servicio conectado, autoinicio y ausencia de restricciones de batería.
- Compilar APK versionado y verificar la instalación. Los APK de diagnóstico CI se firman con claves de desarrollo que pueden cambiar entre ejecuciones; para la entrega final será obligatorio configurar una clave de firma persistente como secreto de GitHub Actions, nunca subirla al repositorio.
- Prueba de campo con el próximo SMS ETECSA que llegue normalmente; no generar una operación artificial.

**Salida:** el Redmi identifica el paquete Mensajes, detecta el SMS real completo y presenta importe, teléfono de origen y hora sin enviar todavía datos al servidor. El siguiente punto de validación es instalar el build 0.2.0 y comprobar la lectura real en el Redmi Note 13.

## Fase 2 — Aplicación operativa: cola local y sincronización

- Crear un identificador de evento estable a partir de campos normalizados y huella del mensaje; conservar la huella, no el texto completo.
- Guardar eventos aceptados en una cola local persistente, cifrada cuando sea posible con Android Keystore.
- Reintentar la sincronización con backoff cuando vuelva Internet; no perder eventos al cerrar la app, reiniciar el teléfono ni cambiar de red.
- Evitar duplicados en el dispositivo y en el servidor. Mantener estados claros: pendiente, enviado, aceptado por servidor, duplicado, rechazado o requiere revisión.
- Mostrar la última sincronización y los errores accionables sin revelar secretos.

**Salida:** los mensajes válidos se conservan sin conexión y llegan al backend una sola vez, aunque haya reintentos.

## Fase 3 — Alta y autenticación segura del dispositivo

- Alta administrativa mediante código de emparejamiento de un solo uso, con caducidad corta y consumo atómico.
- Generar una clave asimétrica en Android Keystore. Enlazar la clave pública al dispositivo; la clave privada no sale del teléfono.
- Firmar cada evento y una marca anti-repetición (nonce/contador/fecha). El servidor validará dispositivo activo, firma, ventana de tiempo y límites de frecuencia.
- Permitir revocar el dispositivo y volver a emparejarlo sin publicar una nueva app.
- La función Edge de ingestión tendrá autenticación propia del dispositivo y no expondrá el service_role en el APK. Los secretos residirán solo en el servidor.
- Registrar auditoría mínima: dispositivo, hora, fingerprint, resultado de validación y motivo de rechazo. No registrar otras notificaciones del móvil.

**Límite de confianza:** Android demuestra qué aplicación publicó la notificación en ese teléfono, pero la notificación por sí sola no es una firma criptográfica de ETECSA. Por eso se exige el patrón exacto y la coincidencia completa del pedido; cualquier duda, formato nuevo o ambigüedad queda en revisión. No se describirá el SMS como prueba infalible.

**Salida:** un solo Redmi autorizado puede enviar eventos autenticados; el token o dispositivo puede revocarse en servidor.

## Fase 4 — Base de datos y conciliación atómica

- Crear exclusivamente en pruebas tablas privadas para dispositivos, eventos, relaciones evento-pedido y trabajos de conciliación/entrega.
- Aplicar RLS y privilegios mínimos; tablas internas fuera de esquemas expuestos y funciones privilegiadas con `search_path` seguro y `EXECUTE` restringido.
- Insertar el evento con una restricción única de fingerprint.
- Conciliar evento y pedido dentro de una única transacción con bloqueos de fila, restricciones únicas y controles de elegibilidad.
- Conciliar desde las dos direcciones: al insertarse el evento y cuando el pedido queda en `payment_review`.
- Comparar importe con precisión de centavos; teléfono Cubacel normalizado; remitente exacto; método `Saldo móvil`; origen `direct`; comprobante presente; jugador validado; sin confirmación previa ni orden de Central One.
- Usar como margen inicial ±6 minutos entre hora del aviso y creación del pedido, guardando también hora del servidor y controlando desfase del reloj. Ajustar solo con evidencia del teléfono.
- Guardar fuente de confirmación `ete_cubacel` y el ID del evento; no inventar ni reutilizar un UUID de administrador.
- Mantener los casos sin coincidencia o ambiguos en cola privada para revisión.

**Salida:** los casos exactos y únicos se confirman una sola vez, incluso si el SMS y el pedido llegan en orden inverso.

## Fase 5 — Despacho protegido a Central One

- Añadir la ruta interna de despacho automático, accesible solo entre funciones del servidor.
- Reutilizar las comprobaciones de la función actual `central-one-order`: jugador, región, paquete activo, precio/margen, saldo del proveedor y clave estable de idempotencia.
- Ampliar la reclamación de pedido solo para aceptar la fuente automática auditada y el vínculo válido al evento; mantener intacta la autorización administrativa manual.
- No reintentar una solicitud incierta con otra clave. Consultar o reintentar usando la clave original.
- Mantener sincronización del proveedor y marcar entregado solo con `completed`.
- Fallos de catálogo, margen cero/negativo, saldo insuficiente, timeout o datos inválidos quedan en estado controlado y no generan una segunda recarga.

**Salida:** un pago Cubacel confirmado provoca como máximo una orden de proveedor; la entrega depende exclusivamente de la respuesta de Central One.

## Fase 6 — Pruebas automáticas y de integración

- Parser: mensaje entrante, saliente, otro remitente, texto vacío/recortado, importe con coma/punto, número inválido y variaciones observadas.
- Tiempo/conciliación: SMS antes del pedido; pedido antes del SMS; retrasos de 1, 2, 3 y 5 minutos; ventana expirada; reloj desfasado.
- Seguridad: dispositivo no emparejado, revocado, firma incorrecta, nonce repetido, evento manipulado, payload excesivo, solicitud repetida y límite de frecuencia.
- Idempotencia: misma notificación muchas veces, mismo evento desde dos reintentos, dos eventos para un pedido y dos pedidos candidatos.
- Elegibilidad: captura ausente, ID de jugador sin validar, método distinto, pedido ya pagado, pedido ya enviado y evento utilizado.
- Integración: transacción atómica, colas, recuperación tras desconexión y despacho simulado con respuestas exitosas, fallidas y ambiguas de Central One.
- Verificar que el checkout y los otros tres métodos de pago no cambien.
- Ejecutar CI con pruebas Node/Kotlin y compilación Android.

**Salida:** suite completa en verde, sin órdenes reales de Central One durante los tests.

## Fase 7 — Validación de campo y entrega

- Instalar APK final en el Redmi; comprobar permiso de notificaciones, paquete SMS, autoinicio, batería sin restricciones y conexión.
- Observar un aviso ETECSA normal; comprobar que el evento se detecta, se firma, se sincroniza y queda registrado.
- Usar pedidos y respuestas simuladas en pruebas para recorrer conciliación y despacho, sin dinero real.
- Revisar logs, alertas de eventos sin coincidencia, métricas de duplicados y revocación.
- Entregar APK final, hash SHA-256, instrucciones de instalación/recuperación, guía de permisos Xiaomi y estado de las pruebas.
- Solo después de cumplir los criterios y revisar el cambio completo, preparar la promoción de esquema y funciones. Mantener el despliegue productivo como etapa separada para no activar una automatización no probada.

## Criterio final de aceptación

La entrega no se considera terminada hasta que: (a) el Redmi identifica el SMS ETECSA real y completo; (b) la app lo conserva y sincroniza de forma segura; (c) el servidor concilia ambos órdenes de llegada con coincidencia única; (d) el pago queda auditado como automático; (e) Central One recibe como máximo una orden con su idempotency key estable; (f) el pedido solo aparece entregado con `completed`; y (g) Transferencia CUP, USDT, Coronas y el checkout actual siguen funcionando sin cambios.

## Estado de ejecución tras iniciar el trabajo (24-12-2026)

- Código Android actualizado a versión 0.2.0: estado de conexión real del `NotificationListenerService`, más formatos de extracción del cuerpo, filtro por la app SMS predeterminada y eliminación de datos de SMS en texto plano.
- Cola local migrada a SQLite; payload de cada evento cifrado AES-GCM con clave Android Keystore. Incluye deduplicación por `event_id`, estados locales y estructura de reintentos prevista para la sincronización.
- Núcleo de conciliación endurecido: ahora exige coincidencia del importe ETECSA, `payment_reported_amount` y `orders.price`; excluye pedidos con `paid_at`, `payment_confirmed_by`, clave de idempotencia o reclamación de Central One.
- Lector y comparador alineados con el validador actual del checkout, que acepta teléfonos con prefijos 5 y 6.
- Pruebas Node nuevas para importe declarado diferente, reutilización de pedidos, hora de notificación y prefijo 6. En CI, el job de pruebas terminó correctamente en el run 32 (`51659117820`); el job Android estaba compilando al registrar este estado.
- El proyecto de pruebas aparece `ACTIVE_HEALTHY`, pero Postgres/API de consultas sigue devolviendo timeout; la herramienta de incidencias indica que el proyecto interno está terminando de restaurarse. No se ha podido leer el esquema de pruebas y no se han aplicado migraciones ni desplegado Edge Functions.
- APK de diagnóstico sigue desconectado del servidor y no es aún la aplicación final. La siguiente prueba en el dispositivo requiere el APK 0.2.0; por las claves debug cambiantes de CI, puede ser necesario desinstalar la versión anterior y volver a habilitar el permiso. La entrega final usará firma persistente configurada fuera del repositorio.


## Avance validado — identidad y huella verificable (24-12-2026)

- Android guarda ahora `packageName` y `messageTime` para cada aviso que supera el filtro ETECSA.
- La identidad RSA de Android Keystore firma: versión, UUID de dispositivo, nonce, hora de envío, ID del evento, remitente, importe, divisa, teléfono de origen, paquete SMS, hora original del mensaje y hora de publicación de la notificación.
- El backend de referencia ya puede verificar esa firma mediante WebCrypto y recalcula `eventId = SHA-256(packageName|amount|senderPhone|messageTime)`; una alteración del importe o del paquete hace fallar la verificación.
- El flujo de verificación no añade permisos de Internet ni envía datos todavía: continúa aislado del servidor y no puede autorizar pagos.
- PR de desarrollo #139: `https://github.com/TiendaElCastillo/tiendaelcastillo.github.io/pull/139`, borrador dirigido a `feature/ete-cubacel-auto-confirm`, nunca a `main`. Se exige integrar mediante PR por protección de rama.
- GitHub Actions run 49 (`51660427035`) aprobó pruebas Node y compilación Android con el APK 0.2.0. Artefacto ID `17798806362`; APK verificado `lector-etecsa-diagnostico-0.2.0.apk`, 898730 bytes, SHA-256 `c05b48177fdf3028dcdb38da7cc68cf332139b80b9d6d7cadb156a7ca86c3fa4`.
- Run 50 (`51660695822`) ya aprobó pruebas Node con las pruebas temporales corregidas; la compilación Android del mismo código sigue ejecutándose al registrar esta actualización.
- La ventana de conciliación sigue siendo un margen inicial de diseño de ±6 minutos. Los tests ahora usan `postedAt` directamente para comprobar la llegada anterior y posterior al pedido, no un campo secundario ignorado por el comparador.
- Las consultas SQL del proyecto de pruebas continúan terminando en timeout, incluso con estado `ACTIVE_HEALTHY`; no se puede aplicar ni validar migraciones ni desplegar la ingesta Cubacel. Solo se consultaron metadatos de producción en modo lectura. No se modificó producción.
