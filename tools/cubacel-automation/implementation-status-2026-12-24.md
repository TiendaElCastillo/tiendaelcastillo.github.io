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


## Transferencia CUP — implementación inicial de PAGOxMOVIL (24-12-2026)

- Nueva rama separada: \`feature/transfermovil-cup-auto\`; no modifica \`main\`.
- Checkout actualizado para aceptar instrucciones con "Cuenta o tarjeta", mantener "Móvil a confirmar" como teléfono receptor de la tienda e informar de la casilla "El destinatario recibe mi número…". Se exige que el cliente confirme que marcará esa casilla; el servidor sigue validando el móvil real que aparece en el aviso.
- Parser JavaScript y Android para los dos formatos PAGOxMOVIL compartidos: con móvil del ordenante y sin él. El parser separa avisos entrantes de salientes y exige título PAGOxMOVIL y aplicación SMS predeterminada.
- El número completo de cuenta se convierte a SHA-256 en Android. Cola local y API solo reciben el hash, últimos cuatro dígitos, referencia, importe, fecha, móvil remitente cuando aparezca y metadatos de tiempo/paquete.
- Android firmado con RSA Android Keystore y contrato independiente \`TRANSFER_CUP_EVENT_V1\`; huella vincula paquete, hash cuenta, referencia, teléfono, importe, fecha y terminación de cuenta.
- Migración de staging \`20261224230000_transfer_cup_notification_inbox\` aplicada correctamente. Tablas privadas con RLS: cuentas receptoras permitidas, eventos Transfermóvil y auditoría. Añade \`payment_confirmation_transfer_event_id\` y permite \`payment_confirmation_source='transfermovil'\` para futura verificación; aún no se está usando para confirmar pagos.
- Función Edge \`ete-cubacel-api\` versión 5 activa en staging, con ruta \`sync_transfer_event\` y operaciones administrativas para registrar/listar/revocar cuentas receptoras y consultar eventos.
- Panel administrativo de pruebas actualizado; muestra solo etiqueta y últimos cuatro dígitos de cada cuenta y lista avisos con referencia, importe, teléfono y estado.
- Verificación SQL staging: las tres tablas existen; RLS de eventos está activo; el trigger de órdenes CUP está instalado; contadores de cuentas, eventos y auditoría siguen en cero. No se ha registrado ninguna cuenta ni notificación real.
- La lógica deja los avisos sin móvil en \`manual_review_missing_sender_phone\`; candidatos únicos con móvil quedan \`awaiting_credit_verification\`. Ningún evento PAGOxMOVIL por sí solo confirma el pedido o llama a Central One.

### Pruebas

- La suite de parser/conciliación aprobó después de corregir la comparación de mayúsculas del remitente PAGOxMOVIL.
- La suite de fiabilidad del checkout terminó con éxito después de actualizar los fixtures para simular la casilla marcada y añadir una prueba negativa para casilla no marcada (run 51671709038).
- El chequeo Deno/TypeScript de la función Edge pasó en un ciclo anterior a la última actualización de la firma; después se desplegó la versión 5. Se está ejecutando una nueva validación de CI.
- El APK 0.4.0 compiló correctamente en GitHub Actions run 51671495632 antes de la corrección final de los tests. Las modificaciones posteriores fueron pruebas/workflow, no cambios Android.
- No se ha instalado la app en el teléfono físico, por decisión del propietario: primero terminar código y validación automatizada, y probar el teléfono al final.

### Lo que falta para completar Transferencia CUP

1. Identificar banco de la cuenta receptora y encontrar la notificación bancaria independiente que confirma el abono efectivo. No usar PAGOxMOVIL como prueba bancaria definitiva.
2. Implementar parser y tabla para ese comprobante bancario independiente, incluyendo identificación de cuenta destino, referencia y monto, deduplicación y firma.
3. Añadir RPC segura que valide crédito real y solo entonces confirme el pedido y habilite el despacho automático Central One con idempotencia.
4. Registrar en el panel privado las cuentas receptoras que el propietario autorice. No guardar números completos en repositorio ni logs.
5. Completar CI, prueba final de la app y validación física al final.

