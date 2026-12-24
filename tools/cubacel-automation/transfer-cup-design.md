# Diseño de automatización — Transferencia CUP

**Estado: preparación funcional y técnica. No se ha activado ni desplegado ninguna automatización de transferencias.** La ruta manual actual debe seguir trabajando exactamente igual.

## Lo que ya hace el checkout

La función actual \`private.submit_payment_proof(...)\` establece el contrato que debemos respetar:

- El pedido tiene método \`Transferencia CUP\` y origen \`direct\`.
- El cliente envía el número de transacción bancaria (\`payment_reference\`), teléfono móvil de origen (\`payment_sender_phone\`) y captura del comprobante.
- La base normaliza la referencia a mayúsculas y elimina espacios.
- La referencia debe tener entre 3 y 100 caracteres y no puede haberse usado en otro pedido ni en un depósito de billetera.
- Se guarda \`payment_reported_amount = NULL\`; el importe esperado se toma de \`orders.price\`, que el servidor calcula desde el producto.
- La captura debe estar realmente subida al bucket \`payment-proofs\`.
- El pedido pasa a \`payment_review\`, y sus datos no deben poder editarse después.

Por tanto, el comparador automático no debe inventar un importe declarado por el cliente ni modificar el checkout. La futura confirmación deberá cotejar el importe comunicado por la fuente bancaria con el precio CUP canónico, y exigir que ese campo siga nulo.

## Arquitectura propuesta, separada de Cubacel

Mantener el mismo principio de eventos seguros, pero con un adaptador por cada fuente bancaria:

1. El teléfono observa solo notificaciones de las aplicaciones bancarias/Transfermóvil que se hayan identificado y autorizado expresamente.
2. Cada adaptador reconoce únicamente avisos entrantes de dinero recibido. Rechaza transferencias salientes, notificaciones genéricas, textos incompletos y remitentes no identificados.
3. El adaptador extrae, cuando existan: entidad/app de origen, importe CUP, referencia o número de transacción, teléfono de origen, cuenta/tarjeta receptora identificable y hora de publicación.
4. El evento se firma desde el mismo dispositivo emparejado, se cifra en la cola local y se envía al backend. No debe conservarse el texto completo del SMS si basta con los campos normalizados.
5. El servidor valida el origen, firma, dispositivo activo, nonce y huella única.
6. La conciliación compara la referencia normalizada de la notificación con \`orders.payment_reference\`, el número de origen con \`orders.payment_sender_phone\`, el importe recibido con \`orders.price\`, \`payment_reported_amount IS NULL\`, el método \`Transferencia CUP\`, origen \`direct\`, estado \`payment_review\`, captura presente y jugador validado.
7. Una única coincidencia permite registrar la confirmación automática auditada. Cero coincidencias permanece pendiente; más de una coincidencia o cualquier conflicto se envía a revisión.
8. El pedido confirmado entra por una reclamación interna separada, reutiliza el despacho actual de Central One y su idempotencia. El pedido solo se marca entregado con respuesta \`completed\`.

El evento CUP debe tener su propia tabla privada, su clave única por referencia/entidad/fingerprint y su auditoría. No debe reutilizar la tabla de eventos ETECSA ni permitir que un SMS de Cubacel confirme una transferencia bancaria.

## Varias tarjetas o cuentas receptoras

La tienda puede recibir transferencias en más de una tarjeta/cuenta. Antes de automatizar habrá que conocer cómo identifica la notificación cuál recibió el dinero.

- Si el aviso muestra la cuenta receptora, guardar un alias interno de esa cuenta y validarlo contra una lista autorizada del comercio.
- Si no la muestra, no adivinar la tarjeta a partir del importe o del teléfono. Se podrá conciliar solo cuando la referencia y los demás datos sean únicos y el origen esté suficientemente identificado.
- Una transferencia de una cuenta distinta o un formato no reconocido no debe confirmar automáticamente.

## Información que falta para comenzar la implementación real

No está verificado el formato de las notificaciones bancarias que recibe el teléfono ni qué aplicaciones son las fuentes autorizadas. Antes de programar un parser específico se necesita observar, sin hacer una transferencia artificial, un aviso real que llegue normalmente y confirmar:

- nombre exacto del remitente mostrado por Android y paquete de la app que publica la notificación;
- ejemplo completo del texto entrante, ocultando datos personales que no sean necesarios;
- campos que aparecen para importe, referencia, teléfono de origen y tarjeta receptora;
- formato de los avisos de salida para poder rechazarlos;
- qué tarjetas/cuentas actuales corresponden a cada tipo de notificación.

No se necesitan contraseñas, PIN, claves bancarias, números completos de tarjeta ni códigos de autenticación. No enviar credenciales bancarias a la app ni al repositorio.

## Pruebas obligatorias antes de producción

- Referencia duplicada o ya usada en otro pedido/depósito.
- Dos pedidos con la misma referencia, mismo teléfono o datos conflictivos.
- Aviso entrante antes/después de crear el pedido.
- Notificación de salida, aviso repetido, mensaje recortado o remitente falso.
- Importe distinto del precio canónico, cuenta receptora no autorizada y teléfono diferente.
- Pedido sin captura o sin validación de jugador.
- Dispositivo revocado, firma inválida, nonce reutilizado y reintentos sin conexión.
- Confirmación automática seguida de un único despacho Central One, sin duplicar la recarga.
- Confirmación manual simultánea: el sistema debe detectar el conflicto y no consumir dos veces el pago.

## Aislamiento obligatorio

La primera implementación se hará en una rama de desarrollo y un proyecto Supabase de pruebas. La revisión manual seguirá disponible en todo momento. No se modificarán checkout ni producción hasta superar las pruebas y recibir autorización explícita.


## Implementación de los dos avisos reales PAGOxMOVIL — 24/12/2026

El propietario compartió estos formatos de destinatario (los números completos se mantienen fuera del repositorio y de la base de datos):

- Formato con móvil: "El titular del teléfono ... le ha realizado una transferencia a la cuenta ... de ... CUP. Nro. Transacción ... Fecha: ...".
- Formato sin móvil: "Se ha realizado una transferencia a la cuenta ... de ... CUP. Nro. Transacción ... Fecha: ...".

Decisiones confirmadas:

- En Transfermóvil, **«Móvil a confirmar»** es el número de la tienda que recibe la notificación.
- La casilla adicional **«El destinatario recibe mi número…»** permite que la notificación incluya el teléfono del ordenante.
- El checkout informa de ambos pasos y exige que el cliente confirme que marcará la casilla adicional. La casilla es una declaración del usuario, no evidencia del pago.
- El parser solo acepta notificaciones PAGOxMOVIL desde la aplicación SMS predeterminada y los dos patrones conocidos. Rechaza operaciones salientes, paquete/remitente distintos y mensajes incompletos.
- Si aparece el móvil, normaliza el prefijo cubano y permite buscar candidatos por referencia, número de origen, importe CUP canónico y fecha/hora.
- Si no aparece el móvil, conserva el aviso con estado de revisión manual y no lo asocia a un pedido.
- La cuenta receptora se convierte a SHA-256 dentro del teléfono y solo se almacenan el hash y los últimos cuatro dígitos. Las cuentas válidas se registran previamente en una lista de permitidas del panel administrativo.

## Estado real de la implementación

- Rama: \`feature/transfermovil-cup-auto\`, basada en \`feature/ete-cubacel-backend-v1\`.
- App: lector combinado Cubacel/Transfermóvil 0.4.0, con parser independiente PAGOxMOVIL, cola cifrada, firma RSA y sincronización HTTPS.
- API Edge \`ete-cubacel-api\`: versión 5 activa únicamente en Supabase de pruebas.
- Migración \`20261224230000_transfer_cup_notification_inbox.sql\` aplicada en Supabase de pruebas. Crea las tablas privadas de cuentas, eventos y auditoría; activa RLS y registra la referencia en la tabla de pedidos.
- Panel \`admin/ete-cubacel-pruebas.html\`: permite registrar/revocar cuentas receptoras y consultar avisos. Nunca muestra el número completo de la cuenta.
- La conciliación puede vincular un candidato único, pero se queda en \`awaiting_credit_verification\`. La tabla conserva \`credit_verified_at = NULL\`; no actualiza el pedido a pagado, no reclama Central One y no dispara ninguna recarga desde un evento PAGOxMOVIL.
- Avisos sin teléfono del ordenante quedan en \`manual_review_missing_sender_phone\`; cuentas no registradas y colisiones también se bloquean.

## Bloqueo imprescindible para la acreditación automática

La notificación PAGOxMOVIL describe una transferencia iniciada desde la aplicación del ordenante; no basta por sí sola para demostrar que el dinero quedó acreditado en la cuenta receptora. Por seguridad, la app y el backend separan aviso recibido de crédito bancario confirmado.

Antes de escribir el parser de confirmación bancaria necesito saber qué banco emite/gestiona la cuenta receptora y conocer el aviso independiente que confirma el abono efectivo (SMS, notificación propia del banco o servicio autorizado). La nueva señal deberá identificar de forma confiable la cuenta receptora y la referencia/importes, usar firma/dispositivo revocable y evitar acreditar un mismo abono dos veces.

Hasta entonces, Transfermóvil puede ayudar a identificar un candidato de pedido, pero el estado de pago no se confirma automáticamente por este aviso.

