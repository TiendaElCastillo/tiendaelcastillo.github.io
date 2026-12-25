# Estado de implementación — Automatización de pagos (24-12-2026)

## Entornos y protección de producción

- Repositorio: `TiendaElCastillo/tiendaelcastillo.github.io`.
- Rama de desarrollo integrada hasta ahora: `feature/ete-cubacel-backend-v1`, commit `cf779d2c165e789837c17fca59b26b0a52f73217`.
- La rama `main` continúa en `80cd3578ab8404840977cbbf57b28cd2ea577c96`; no se ha fusionado ni desplegado esta automatización en producción.
- Supabase de pruebas: `kmotmgpzmeooznyymcxl`, PostgreSQL 17.12, estado ACTIVE_HEALTHY.
- No se han realizado transferencias de prueba, depósitos reales, compras del proveedor ni recargas reales. Los eventos ETECSA/PAGOxMOVIL y las cuentas BANDEC autorizadas en staging permanecen en cero.

## Reglas de pago acordadas y ya implementadas en desarrollo

### Saldo móvil — Cubacel / ETECSA

- El lector acepta solo avisos entrantes ETECSA desde la aplicación SMS predeterminada y descarta transferencias salientes.
- Exige el importe exacto del SMS y el teléfono remitente exacto, normalizado, contra un único pedido.
- El importe canónico es `orders.price` calculado por el servidor; `payment_reported_amount` permanece NULL por diseño.
- El SMS puede llegar antes de que exista el pedido o después de que el cliente adjunte la captura. La conciliación se reintenta en ambos sentidos.
- No se acredita hasta que el pedido esté en revisión, tenga la captura realmente almacenada y el ID de jugador validado. Los duplicados, conflictos y ambigüedades no se asignan automáticamente.

### Transferencia CUP — BANDEC / PAGOxMOVIL

- El lector reconoce los dos formatos entrantes: con móvil del ordenante y sin móvil. Rechaza avisos salientes o incompletos.
- Comprueba la tarjeta/cuenta destinataria por hash contra la tarjeta activa mostrada en el checkout y la lista interna BANDEC autorizada.
- La acreditación se basa en la coincidencia exacta del importe y el Nro. de Transacción único con un solo pedido elegible.
- El móvil del ordenante es opcional. Si aparece tanto en el aviso como en el pedido, se compara; si falta en cualquiera de los dos, no bloquea la conciliación.
- Siguen siendo obligatorios un único pedido, referencia no reutilizada, captura almacenada y jugador validado. Una tarjeta diferente, importe o referencia incorrectos, varios pedidos compatibles o un evento ya consumido no generan recarga.
- La tarjeta completa no se guarda en el lector ni en la bandeja privada; se conserva el hash y los últimos cuatro dígitos.

## Despacho a Central One y demás métodos

- La rama de desarrollo amplía `central-one-order` para despachar pedidos ya confirmados por ETECSA y PAGOxMOVIL usando reclamaciones idempotentes, las mismas validaciones de catálogo/jugador/saldo y consulta posterior del estado del proveedor.
- En producción existe un cron de sincronización cada 20 segundos que llama actualmente a la función Central One desplegada allí. Esa función de producción sigue siendo la versión anterior; el código actualizado de esta rama todavía no se ha desplegado.
- El proyecto de pruebas no tiene desplegada `central-one-order` ni su programador/credenciales de Central One. Por ello, las pruebas actuales validan el código y el contrato, pero no constituyen una recarga end-to-end real.
- Las compras pagadas con Coronas conservan su flujo automático y la recuperación existente. Las recargas de la Wallet/Coronas continúan pasando por autorización administrativa.
- USDT mantiene su flujo independiente con TxID y comprobante; esta fase no añade un observador blockchain ni cambia ese método.

## Seguridad de precios en Supabase de pruebas

- Se detectó RLS desactivado en `public.pricing_settings` y `public.pricing_rate_history` en staging.
- Se aplicaron las migraciones `20261224235416_secure_pricing_settings_admin_access` y `20261224235515_align_pricing_settings_admin_security`.
- Ambas tablas tienen RLS activo. Sus políticas y permisos quedaron alineados con el modelo de producción: lectura/escritura de configuración e historial solo para administradores autenticados; no hay acceso directo para `anon`.
- La auditoría de seguridad de staging dejó cero hallazgos críticos de RLS en esas tablas. No se modificaron tasas, márgenes, productos ni precios.
- La auditoría de seguridad de producción no reportó hallazgos críticos en esas tablas y producción no fue modificada.

## Pruebas y artefactos comprobados

- PR #145 se integró solo en la rama de desarrollo y su CI terminó correctamente:
  - parser/conciliación y pruebas de checkout;
  - comprobación Deno de `ete-cubacel-api` y `central-one-order`;
  - pruebas unitarias Android y compilación APK;
  - regresión de tienda/SEO/promociones;
  - integración de migraciones PostgreSQL 17.
- El workflow posterior al merge de desarrollo volvió a terminar con éxito en parser/conciliación, Deno y compilación/pruebas Android.
- APK de diagnóstico 0.4.0 del artefacto CI `17808890092`: SHA-256 `25e0d7b9e259553c0cb224ebc8374199f441cb1e93c75773747ef0635415009b`. Es un APK debug, no release firmado, y aún no se ha validado físicamente con notificaciones reales en el Redmi Note 13.
- No se ha marcado una recarga como completada por esta implementación. Solo el estado `completed` confirmado por Central One permite declarar entregado un pedido.

## Pendiente antes de producción

1. Instalar el APK de diagnóstico final en el Redmi Note 13, habilitar el acceso a notificaciones y comprobar con la siguiente notificación legítima que el lector captura remitente, importe, cuenta/últimos cuatro, referencia y fecha según el método. No hacer pagos artificiales.
2. Revisar el resultado real de la sincronización segura del lector y conciliar una notificación legítima con datos de un pedido de prueba, sin llamar al proveedor.
3. Completar la verificación de la ruta de despacho con credenciales de pruebas aisladas o en un entorno controlado sin compras reales.
4. Firmar el APK de distribución con una clave persistente y protegida; no distribuir una compilación debug como actualización permanente.
5. Revisar y aprobar por separado cualquier migración/despliegue/actualización de Edge Functions y cron en producción. No fusionar a `main` ni publicar hasta la autorización final del propietario.
