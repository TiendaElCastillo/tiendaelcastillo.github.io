# Automatización de pagos móviles — diseño y estado

**Estado actual:** desarrollo aislado en `feature/bandec-reference-amount-without-sender`, PR #145 abierto hacia `feature/ete-cubacel-backend-v1`. Las migraciones se aplican solo a Supabase staging. No hay cambios en `main`, el sitio público ni Supabase de producción.

## Alcance

Automatizar dos métodos de pago directos de pedidos:

- **Saldo móvil (Cubacel / ETECSA):** el SMS entrante incluye número remitente e importe; ambos se comparan con un pedido único.
- **Transferencia CUP (BANDEC / PAGOxMOVIL):** el SMS contiene tarjeta/cuenta destinataria, importe y Nro. de Transacción. Puede o no incluir el móvil del ordenante.

Los pedidos de Wallet/Coronas y USDT conservan sus flujos independientes. Esta implementación no debe alterar sus reglas.

## Regla BANDEC acordada

El propietario confirmó que la tarjeta receptora es de BANDEC y señaló que un cliente puede poner el móvil de la tienda en «Móvil a confirmar» y, aun así, enviar el dinero a otra tarjeta. Por tanto, recibir un SMS en el teléfono de la tienda **no demuestra por sí solo que el dinero llegó a la tarjeta correcta**.

La acreditación automática exige todas estas condiciones:

1. La notificación procede de la aplicación SMS predeterminada, tiene título PAGOxMOVIL y llega desde el lector Android emparejado mediante un evento firmado y protegido contra repetición.
2. La tarjeta/cuenta destinataria extraída del SMS, convertida a SHA-256, coincide exactamente con la tarjeta que aparece en las instrucciones activas de «Transferencia CUP» del checkout.
3. La misma huella está registrada como receptora BANDEC autorizada en el panel de administración de pruebas.
4. El importe CUP coincide exactamente con el precio canónico del pedido.
5. El Nro. de Transacción coincide exactamente con la referencia introducida en el pedido.
6. Si el aviso incluye el móvil del ordenante y el pedido también lo tiene, deben coincidir. Si falta en el SMS o el cliente dejó vacío el dato opcional, no bloquea el cotejo.
7. Existe un único pedido compatible, con método Transferencia CUP, origen directo, estado `payment_review`, captura realmente almacenada y jugador validado.

Una tarjeta destinataria distinta queda en `manual_review_recipient_mismatch`. Un importe/referencia sin coincidencia, varios pedidos compatibles, una referencia ya consumida, un dispositivo revocado o una firma inválida no acreditan el pago. La ausencia del teléfono del ordenante **no es motivo de revisión manual**.

El número completo de la tarjeta no se almacena en Android, la API, la base privada ni el panel. Se usa SHA-256; se guardan solo huella, últimos cuatro dígitos, banco y etiqueta interna. El servidor vuelve a cotejar la tarjeta actual del checkout al conciliar y al reclamar la recarga.

Una coincidencia única y válida marca el evento como crédito verificado, vincula el evento a un solo pedido, establece `payment_confirmation_source='transfermovil'` y mueve el pedido a `processing`. La cola periódica de Central One vuelve a comprobar pago, comprobante, jugador, producto, región y clave de idempotencia. La entrega solo se considera completada cuando Central One devuelve `completed`.

## Checkout BANDEC

- «Móvil a confirmar» debe contener el móvil receptor de la tienda para que llegue el aviso.
- «El destinatario recibe mi número…» se recomienda porque añade una comparación si el SMS incluye el número del ordenante, pero no es obligatorio.
- El campo de móvil de contacto del cliente en Transferencia CUP es opcional. Si se rellena, debe ser válido; si el SMS incluye el número y el pedido también lo incluye, debe coincidir.
- El número de transacción y la captura siguen siendo obligatorios.
- Saldo móvil mantiene obligatorio el móvil desde el que se envió el saldo.

## Cubacel / ETECSA

El parser acepta únicamente notificaciones entrantes del formato observado de ETECSA y valida remitente y cantidad. La conciliación usa el móvil remitente, importe canónico, ventana temporal y pedido único; también exige captura guardada, jugador validado y ausencia de una acreditación previa.

**Corrección detectada:** el trigger de reintento de pedidos ETECSA retornaba cuando `payment_reported_amount IS NULL`, aunque el checkout actual deja ese campo precisamente en NULL. Se eliminó esa condición del guard inicial y se mantuvo en el filtro de conciliación, para permitir que un SMS recibido antes de completar/subir la captura vuelva a conciliarse cuando el pedido alcance `payment_review`. El móvil ETECSA sigue siendo obligatorio.

## Seguridad e idempotencia

- Lector Android con clave privada RSA no exportable en Android Keystore, cola local cifrada AES-GCM, firma de evento, nonce de un solo uso, control temporal y revocación de dispositivo.
- Solo se acepta el SMS de la aplicación SMS predeterminada con el título esperado.
- Se rechazan avisos salientes, textos incompletos y fuentes no autorizadas.
- Las huellas y referencias se deduplican. Un evento no puede reservar dos pedidos y un pedido no puede consumir dos eventos.
- Antes de llamar a Central One, el servidor revalida evento, cuenta actual del checkout, datos del pago, comprobante, jugador, catálogo, región y estado del proveedor.
- Las compras directas no usan reembolsos automáticos de Wallet.
- No se hacen transferencias ni recargas con dinero real para probar.

## Migraciones y desarrollo

Migraciones incorporadas en la rama de trabajo:

- `20261224223434_transfer_cup_bandec_auto_confirmation_and_dispatch`
- `20261224223939_transfer_cup_reconcile_checkout_match_result`
- `20261224225508_transfer_cup_allow_exact_match_without_sender_phone`
- `20261224230524_transfer_cup_optional_phone_and_ete_cubacel_retry_fixes`
- `20261224231142_optional_sender_phone_for_transfer_cup_checkout_rpc`

La migración de funciones de checkout se protege con `to_regprocedure`: en el staging aislado las funciones privadas de producción no existen, así que no se copiaron ni se crearon allí. Su definición futura se preparó a partir de una lectura de producción y permite teléfono opcional solo para Transferencia CUP; Saldo móvil conserva su validación obligatoria. Se comprobó su sintaxis con funciones temporales dentro de una transacción y `ROLLBACK`.

## Pruebas y entorno

- Fixtures sintéticos cubren aviso BANDEC con/sin teléfono, tarjeta equivocada, cuenta no autorizada, importe/referencia erróneos, teléfono contradictorio cuando ambos lados lo aportan, pedido ambiguo, comprobante pendiente y referencia consumida.
- Pruebas de checkout cubren CUP sin teléfono, teléfono opcional válido/ inválido y Saldo móvil sin teléfono.
- Pruebas Android cubren los dos formatos PAGOxMOVIL.
- El staging se verificó sin cuentas receptoras reales, eventos reales ni pedidos confirmados: los conteos de tablas de eventos y cuentas permanecen en cero.
- La tarjeta del checkout de staging es un marcador ficticio; la función de identificación no devuelve una cuenta válida.
- La prueba física del lector en el teléfono del propietario queda para el final. No se debe instalar el APK hasta completar las pruebas de integración y revisión.

## PR y publicación

- PR #145: https://github.com/TiendaElCastillo/tiendaelcastillo.github.io/pull/145
- Destino: `feature/ete-cubacel-backend-v1` únicamente.
- No fusionar a `main` ni desplegar Edge Functions o migraciones en producción sin autorización explícita posterior.
