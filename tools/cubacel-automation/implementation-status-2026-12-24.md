# Estado de implementación — Cubacel ETECSA (24-12-2026)

## Entornos y rama

- Rama actual de trabajo: \`feature/ete-cubacel-backend-v1\`.
- Rama base anterior: \`feature/ete-cubacel-auto-confirm\`.
- Supabase de pruebas: \`Tienda-El-Castillo-Pruebas\`, ref \`kmotmgpzmeooznyymcxl\`.
- Producción \`main\` y Supabase \`kfllglkfncebpknnugnx\`: sin cambios en esta fase.

## Ya implementado en código

- Lector Android 0.3.0: permisos y diagnóstico de lector, extracción limitada a la aplicación SMS predeterminada, reconocimiento del patrón ETECSA entrante, rechazo de transferencias salientes, cola SQLite cifrada AES-GCM, clave RSA 2048 no exportable, emparejamiento por código de un solo uso, sincronización HTTPS mediante WorkManager, reintentos y conservación de eventos rechazados.
- API Edge \`ete-cubacel-api\` desplegada en Supabase de pruebas. Verifica firma RSA, huella recalculada, nonce, fecha de firma y estado/revocación del dispositivo. La API no llama a Central One.
- Migraciones aplicadas en pruebas: tablas privadas de dispositivos, códigos, nonces, eventos y auditoría; restricciones de idempotencia; columnas de confirmación de pago automático en \`orders\`; RPCs internas de emparejamiento, conciliación, revocación y reclamación.
- Conciliación bilateral: al recibir el evento y cuando el pedido cambia/queda en \`payment_review\`, conserva los eventos que todavía no tienen pedido. Usa inicialmente ±6 minutos entre la publicación del aviso Android y \`orders.created_at\`.
- Panel HTML de administración de pruebas para generar un código de emparejamiento, listar dispositivos y revocarlos.
- Rama de código Central One extendida con una cola de despacho separada para pedidos confirmados por ETECSA. Reutiliza la misma rutina de catálogo, jugador, precio, saldo, clave de idempotencia y consulta de estado. No se ha desplegado esa extensión a ningún entorno con proveedor real.

## Corrección basada en el checkout real

La inspección de \`private.submit_payment_proof\` de producción confirmó que para \`Saldo móvil\` la tienda establece deliberadamente \`payment_reported_amount = NULL\`; para \`Transferencia CUP\` también lo deja nulo. En ambos casos, el importe esperado de pago es el precio canónico \`orders.price\`, calculado en servidor desde el producto.

Por eso la automatización Cubacel exige:
- importe SMS = \`round(orders.price, 2)\`;
- \`payment_reported_amount IS NULL\`;
- remitente móvil normalizado coincidente;
- método/origen/estado, prueba y jugador válidos.

Se corrigió tanto la función de dominio como la migración original y se aplicó una migración correctiva en Supabase de pruebas. No se ha alterado el checkout.

## Pendiente antes de considerar lista la automatización

1. Ejecutar CI del nuevo branch y corregir cualquier error de Kotlin/Gradle/Deno.
2. Realizar prueba técnica del ciclo de emparejamiento y de una notificación ETECSA real que llegue por una operación normal ya existente. No realizar transferencias artificiales.
3. Validar la conciliación con pedidos sintéticos en un entorno de pruebas controlado o con fixtures que no llamen al proveedor.
4. Confirmar el flujo de consulta cada 20 segundos en el entorno que tenga Central One real, sin activar recargas durante las pruebas.
5. Configurar firma Android persistente en secretos de GitHub antes de distribuir una versión actualizable.
6. Resolver antes de producción los hallazgos de seguridad/RLS y revisar con cuidado cualquier migración adicional.

## Hallazgo de seguridad separado

Supabase reporta RLS desactivado en \`public.pricing_settings\` y \`public.pricing_rate_history\` dentro del proyecto de pruebas, con privilegios de lectura y escritura para \`anon\` y \`authenticated\`. No se activó RLS automáticamente porque faltan políticas verificadas y podría bloquear lecturas actuales de precios. Debe corregirse antes de producción de forma coordinada y probada.

## Preparación de Transferencia CUP

Documento: \`tools/cubacel-automation/transfer-cup-design.md\`.

El checkout actual usa una referencia bancaria única normalizada, teléfono de origen, captura subida y precio CUP canónico. No requiere ni almacena importe declarado por el cliente. La futura automatización debe cotejar el importe de la notificación con \`orders.price\`, y la referencia exacta con \`orders.payment_reference\`. Antes de codificar un parser falta identificar la aplicación bancaria/notificación real, el formato de entrada, cómo se distingue la transferencia recibida de la saliente y cómo se identifica cada tarjeta/cuenta receptora.


## Transferencia CUP — avance técnico PAGOxMOVIL (24-12-2026)

- Rama de implementación: \`feature/transfermovil-cup-auto\`, basada en \`feature/ete-cubacel-backend-v1\`.
- PR #141 integra el bloque de pagos CUP hacia la rama de desarrollo; PR #142 integró el extractor que acepta \`Cuenta o tarjeta\`, \`Cuenta\` y \`Tarjeta\`.
- PR #143 añade el inbox de cuentas receptoras no registradas y protecciones idempotentes; está en revisión/CI.
- Checkout exige que el cliente confirme que activará \`El destinatario recibe mi número…\`, explica \`Móvil a confirmar\` como el teléfono receptor de la tienda y mantiene móvil del ordenante y referencia bancaria como datos de pedido.
- Android lector 0.4.0 maneja ETECSA y PAGOxMOVIL en parsers separados, firma RSA, encola datos normalizados, cifra la cola y sincroniza por HTTPS.
- Se sustituyeron los números y referencias reales compartidos en los fixtures por datos sintéticos antes de publicar la rama.
- Supabase de pruebas contiene tablas privadas con RLS para cuentas receptoras, eventos y auditoría. La FK a cuentas permitidas se retiró para que avisos no registrados también queden guardados para revisión.
- Una cuenta que se registra/reactiva reintenta los eventos pendientes de esa cuenta. Las referencias repetidas se deduplican y el pedido solo puede tener un evento candidato.
- PAGOxMOVIL con móvil y candidato único queda \`awaiting_credit_verification\`. Sin móvil queda \`manual_review_missing_sender_phone\`. No se acredita ni despacha desde el aviso PAGOxMOVIL aislado.
- Edge Function \`ete-cubacel-api\` versión 5 activa solo en staging. No se han cargado cuentas reales ni eventos; contadores siguen en cero.

### Validación

- Checkout/SEO/promociones y las 159 pruebas de fiabilidad pasan en el commit base de la fase CUP.
- Deno y parser/conciliación pasaron; el build de Android 0.4.0 ya se generó desde GitHub Actions y se verificó como APK. Hash del APK: \`0c6921cd6ae84390339f1943a0c30a78c94c3305529702ec60e4343c9ff37697\`.
- La prueba final de la corrección de cuentas no registradas, idempotencia y filtro de «Usted ha transferido» está en ejecución.
- Ningún pago, cuenta real, pedido o recarga de prueba se ha ejecutado. La app aún no se ha instalado físicamente.

### Bloqueo restante

Identificar el banco de la cuenta receptora y la notificación/servicio independiente que demuestra el crédito efectivo. Mientras no exista esta señal, la bandeja puede reconocer y vincular candidatos, pero no acreditar el pago ni iniciar automáticamente la recarga CUP.

