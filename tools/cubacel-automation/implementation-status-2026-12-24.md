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
