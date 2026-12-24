# Diseño de automatización — Transferencia CUP

**Estado: implementación integrada en desarrollo y migraciones aplicadas en Supabase staging. No se ha desplegado ni activado en producción.** La ruta de producción permanece intacta.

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

## Arquitectura implementada, separada de Cubacel

Mantener el mismo principio de eventos seguros, pero con un adaptador por cada fuente bancaria:

1. El teléfono observa solo notificaciones de las aplicaciones bancarias/Transfermóvil que se hayan identificado y autorizado expresamente.
2. Cada adaptador reconoce únicamente avisos entrantes de dinero recibido. Rechaza transferencias salientes, notificaciones genéricas, textos incompletos y remitentes no identificados.
3. El adaptador extrae, cuando existan: entidad/app de origen, importe CUP, referencia o número de transacción, teléfono de origen, cuenta/tarjeta receptora identificable y hora de publicación.
4. El evento se firma desde el mismo dispositivo emparejado, se cifra en la cola local y se envía al backend. No debe conservarse el texto completo del SMS si basta con los campos normalizados.
5. El servidor valida el origen, firma, dispositivo activo, nonce y huella única.
6. La conciliación compara la tarjeta destinataria del aviso con la tarjeta BANDEC activa del checkout y la allowlist; la referencia con el pedido; el importe con el precio CUP canónico; y exige comprobante almacenado, jugador validado, origen directo, método Transferencia CUP, estado payment_review y pedido único. El móvil del ordenante se compara solo cuando aparece en el SMS.
7. Una única coincidencia permite registrar la confirmación automática auditada. Cero coincidencias permanece pendiente; más de una coincidencia o cualquier conflicto se envía a revisión.
8. El pedido confirmado entra por una reclamación interna separada, reutiliza el despacho actual de Central One y su idempotencia. El pedido solo se marca entregado con respuesta \`completed\`.

El evento CUP debe tener su propia tabla privada, su clave única por referencia/entidad/fingerprint y su auditoría. No debe reutilizar la tabla de eventos ETECSA ni permitir que un SMS de Cubacel confirme una transferencia bancaria.

## Varias tarjetas o cuentas receptoras

La tienda puede recibir transferencias en más de una tarjeta/cuenta. Antes de automatizar habrá que conocer cómo identifica la notificación cuál recibió el dinero.

- Si el aviso muestra la cuenta receptora, guardar un alias interno de esa cuenta y validarlo contra una lista autorizada del comercio.
- Si no la muestra, no adivinar la tarjeta a partir del importe o del teléfono. Se podrá conciliar solo cuando la referencia y los demás datos sean únicos y el origen esté suficientemente identificado.
- Una transferencia de una cuenta distinta o un formato no reconocido no debe confirmar automáticamente.

## Datos confirmados para PAGOxMOVIL / BANDEC

El propietario confirmó que la tarjeta receptora es de BANDEC y compartió dos formatos reales de aviso entrante: uno incluye el móvil del ordenante y otro no. Ambos contienen el destinatario, importe CUP, Nro. de Transacción y fecha. El título de la notificación es PAGOxMOVIL. Se rechazan las transferencias salientes y los avisos incompletos.

No se necesitan contraseñas, PIN, claves bancarias ni códigos de autenticación. Los números completos de tarjeta no deben guardarse en fixtures, logs ni repositorio.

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


## Implementación PAGOxMOVIL — 24/12/2026

El propietario compartió dos formatos reales de notificación (los fixtures del repositorio usan datos sintéticos):

- Aviso entrante con móvil del ordenante: el texto identifica al titular, cuenta destinataria, importe, Nro. de Transacción y fecha.
- Aviso entrante sin móvil del ordenante: el texto identifica cuenta destinataria, importe, Nro. de Transacción y fecha.

Comportamiento implementado:

- «Móvil a confirmar» es el móvil de la tienda donde llega el aviso.
- «El destinatario recibe mi número…» es una opción adicional. Se recomienda activarla, pero ya no es requisito para acreditar automáticamente.
- La confirmación del cliente no cuenta como prueba. Si el SMS contiene el móvil del ordenante, el servidor lo comprueba; si no aparece, se omite exclusivamente esa comprobación.
- Se acepta solo el título PAGOxMOVIL desde la aplicación SMS predeterminada. Se reconocen los dos formatos entrantes y se rechazan avisos salientes, incluyendo «Usted ha transferido…».
- En ambos formatos el servidor exige tarjeta destinataria exacta, importe CUP exacto, Nro. de Transacción exacto, ventana temporal y una única coincidencia con un pedido elegible.
- La tarjeta completa se transforma a SHA-256 dentro de Android. En cola local, API, base de datos y panel solo se conservan hash, últimos cuatro dígitos y etiqueta interna.
- Una cuenta aún no registrada queda en revisión hasta ser autorizada. Si la tarjeta del SMS no coincide con la tarjeta activa del checkout, no se acredita.
- Las referencias repetidas se deduplican y un evento no puede consumirse por dos pedidos.
- Una coincidencia válida confirma el pago y mueve el pedido a processing; una cola separada verifica el pedido y despacha a Central One con idempotencia.

## Confirmación BANDEC — criterio acordado con el propietario

El propietario confirmó el 24/12/2026 que la tarjeta receptora es de **BANDEC** y que el aviso PAGOxMOVIL llega cuando se realiza la transferencia. También identificó el riesgo principal: el cliente puede poner el móvil de la tienda en «Móvil a confirmar», pero enviar el dinero a otra tarjeta. Por tanto, que el SMS llegue al teléfono de la tienda no prueba que el dinero haya llegado a la tarjeta correcta.

La condición para acreditar automáticamente es que se cumplan **todas** estas comprobaciones:

1. El aviso procede de la aplicación SMS predeterminada, con título PAGOxMOVIL, y el dispositivo emparejado firma los campos.
2. El número de cuenta/tarjeta destinataria incluido en el SMS, convertido a SHA-256, coincide con la cuenta o tarjeta que aparece actualmente en las instrucciones activas de «Transferencia CUP» del checkout.
3. Esa misma huella está registrada como cuenta receptora BANDEC autorizada en el panel de pruebas.
4. El importe CUP coincide exactamente con el precio canónico del pedido.
5. El Nro. de Transacción coincide exactamente con la referencia que el cliente introdujo en su pedido.
6. El móvil del ordenante está presente y coincide con el móvil indicado en el pedido.
7. Existe un único pedido compatible, con comprobante realmente almacenado, ID de jugador validado, método «Transferencia CUP», origen directo y estado `payment_review`.

Si la tarjeta destinataria no coincide, el evento queda en `manual_review_recipient_mismatch`. Si el SMS no incluye el móvil del ordenante, queda en `manual_review_missing_sender_phone`. No se infiere la tarjeta correcta por el móvil de confirmación, el importe ni la referencia.

La tarjeta completa se transforma a SHA-256 y se compara en el servidor. La lista privada solo conserva la huella, últimos cuatro dígitos, etiqueta interna y banco; el panel no presenta el número completo. El servidor vuelve a comprobar la configuración vigente en la conciliación y en la reclamación a Central One, de modo que un cambio de tarjeta en el checkout invalida la coincidencia automática anterior.

Una coincidencia exacta y única guarda `credit_verified_at`, vincula el evento a un solo pedido, deja `payment_confirmation_source='transfermovil'` y mueve el pedido a `processing`. El envío a Central One se realiza en una cola separada, con clave de idempotencia estable y controles de producto, región, jugador, precio y comprobante. Un aviso no puede consumirse por dos pedidos.

No se debe enviar dinero real para las pruebas de desarrollo. Los fixtures y comprobaciones de esta etapa usan datos sintéticos. La migración se aplicó solo a Supabase staging; no se desplegó en producción.

## Confirmación BANDEC — criterio acordado con el propietario

El propietario confirmó que la tarjeta receptora es de BANDEC y explicó el riesgo: el cliente puede indicar el móvil de la tienda en «Móvil a confirmar», pero enviar el dinero a otra tarjeta. Por tanto, que el SMS llegue al teléfono de la tienda no demuestra que el dinero llegara a la tarjeta correcta.

La acreditación automática exige todas estas condiciones:

1. El aviso procede de la aplicación SMS predeterminada, tiene título PAGOxMOVIL y el lector emparejado firma sus campos.
2. La huella SHA-256 de la tarjeta destinataria del SMS coincide exactamente con la tarjeta que aparece actualmente en las instrucciones activas de «Transferencia CUP» del checkout.
3. Esa misma tarjeta está registrada como receptora BANDEC autorizada.
4. El importe CUP coincide exactamente con el precio canónico del pedido.
5. El Nro. de Transacción coincide exactamente con la referencia que el cliente introdujo en el pedido.
6. Si el SMS incluye el móvil del ordenante, coincide con el móvil indicado en el pedido. Si el SMS no lo incluye, no bloquea la conciliación.
7. Existe un único pedido compatible, con comprobante almacenado, ID de jugador validado, origen directo, método Transferencia CUP y estado payment_review.

Una tarjeta destinataria distinta queda en manual_review_recipient_mismatch. Un importe, referencia o pedido no coincidente no produce acreditación. La ausencia del móvil del ordenante no se manda a revisión manual: se concilia por tarjeta destinataria, importe y referencia exactos.

La tarjeta completa se transforma a SHA-256 y se compara en el servidor. La lista privada solo conserva la huella, últimos cuatro dígitos, etiqueta interna y banco. El servidor vuelve a comprobar la configuración vigente durante la conciliación y en la reclamación a Central One; cambiar la tarjeta del checkout invalida cualquier coincidencia basada en la configuración anterior.

Una coincidencia única guarda credit_verified_at, vincula el evento a un solo pedido, fija payment_confirmation_source='transfermovil' y mueve el pedido a processing. El despacho a Central One usa clave de idempotencia y controles de producto, región, jugador, precio y comprobante. La tienda solo marca la entrega como completada cuando Central One confirma completed.

No se debe enviar dinero real para las pruebas. Los fixtures usan datos sintéticos. Las migraciones se aplican solo a Supabase staging; no se despliegan a producción.

## Desarrollo BANDEC — seguimiento técnico (24/12/2026)

- La integración inicial BANDEC se fusionó en feature/ete-cubacel-backend-v1 mediante PR #144.
- La corrección para permitir avisos sin móvil del ordenante se prepara en feature/bandec-reference-amount-without-sender.
- La migración de corrección sustituye private.transfer_cup_reconcile_event y public.claim_central_one_transfer_cup_order para permitir omitir el teléfono solo cuando el SMS no lo contiene.
- Los eventos antiguos que estaban en manual_review_missing_sender_phone se reintentan después de aplicar la regla nueva.
- La app Android marca esos avisos como elegibles para conciliación, conserva el estado del servidor cifrado localmente y lo muestra sin etiquetarlos como revisión manual.
- No hay tarjetas reales ni eventos bancarios reales cargados en staging. Producción permanece intacta.
