# Auditoría visual de Tienda El Castillo

Auditoría automática con Playwright que inspecciona las 13 rutas públicas, recorre el checkout real del código con cuentas y datos sintéticos, navega por las áreas del cliente y recorre el panel administrativo en modo solo lectura.

El resultado es **un solo PDF consolidado** con capítulos temáticos, capturas etiquetadas como ANTES (main) y DESPUÉS (candidato), además de `resumen-visual.json`. Los capítulos pueden crecer según las pantallas y acciones que incorporemos, sin exigir seis archivos separados.

## Qué puede inspeccionar ChatGPT

- Las 13 rutas públicas, escritorio 1365 × 900 y móvil 390 × 844, con capturas a lo largo del scroll.
- Comparación visual antes/después de las 13 rutas: el ANTES se sirve desde una copia local efímera de `main`; el DESPUÉS desde la rama candidata. Se conserva el mismo viewport y URL pública de referencia.
- En una ejecución de PR se esperan 13 rutas × 2 viewports × 2 snapshots = 52 vistas públicas, además de los recorridos interactivos de cliente y administración.
- Inicio de sesión con una cuenta cliente ficticia y navegación por el catálogo.
- Free Fire, selección de paquete, validación de jugador simulada y checkout.
- Formularios de Transferencia CUP, USDT y Saldo móvil, incluyendo instrucciones, referencia, teléfono, captura y consentimiento.
- Subida ficticia del comprobante, creación de un pedido temporal en memoria y la vista «Mis pedidos» con estado `payment_review`.
- Cartera Coronas, perfil, notificaciones, centro de ayuda, guías, preguntas frecuentes, soporte (sin enviar el formulario), información legal, términos y privacidad.
- Inicio de sesión con una cuenta administrativa ficticia.
- Los ocho apartados administrativos: resumen, pedidos, wallet, productos, pagos, precios, Central One y soporte.
- Las subsecciones de wallet: depósitos, invitaciones, compras y configuración, solo para observar su estado visual.
- Los controles de lectura de Central One (ping, catálogo y balance) con respuestas de prueba locales, nunca con conexión al proveedor.
- Comparación de los mismos pasos en el snapshot de `main` y la versión candidata, en escritorio y móvil.

No se utiliza una cuenta real. Las credenciales, los jugadores, el pago, el comprobante, el pedido y todas las respuestas de backend son ficticios.

## Modelo de aislamiento

Las dos versiones se sirven desde servidores locales efímeros. Todas las solicitudes al host de Supabase de la aplicación se interceptan antes de salir del navegador y reciben respuestas de fixtures en memoria.

El simulador admite únicamente las operaciones sintéticas incluidas en una lista explícita:
- Crear una sesión Auth ficticia y devolver perfil cliente o administrador de pruebas.
- Devolver catálogo, métodos de pago, perfil y datos de ejemplo.
- Simular validación del ID de jugador.
- Simular preparación y subida de un comprobante local que indica claramente que no es un recibo real.
- Simular `create_direct_order_with_payment_proof`, que crea en memoria un pedido directo con estado `payment_review`.
- Responder localmente los RPC de lectura usados por el área administrativa.
- Simular `central-one-read` para las acciones ping, catálogo y balance.
- Simular en memoria la copia histórica de catálogo que la pantalla administrativa guarda tras la consulta; esa solicitud no se envía a Supabase.

El pedido existe solo en la memoria del proceso de prueba. Se descarta al cerrar el navegador y el servidor temporal. Nunca se mueve saldo, se efectúa una transferencia ni se crea una fila en la base real.

## Bloqueos absolutos y comprobables

- Bloquear cualquier petición dirigida a `centraloneglobal.com`.
- Bloquear las rutas `central-one-order` y `central-one-sync`, así como `create_wallet_order`, `claim_central_one_order`, `claim_central_one_wallet_order` y `finish_central_one_order`.
- No seleccionar Coronas ni ejecutar una compra desde la cartera.
- No autorizar ni rechazar pagos, aprobar depósitos, cambiar precios o productos, editar métodos, responder tickets ni publicar avisos.
- No enviar el formulario de soporte.
- Denegar cualquier mutación de Supabase que no esté explícitamente interceptada como fixture temporal.
- Denegar peticiones mutadoras a otros dominios y navegación principal fuera del servidor local.
- Bloquear endpoints de PostHog y Google Analytics para no registrar las sesiones sintéticas.

La auditoría falla si detecta un intento de despacho a Central One, una escritura real no permitida, una mutación externa o una navegación externa. La lectura de Central One visible en la interfaz también es una respuesta simulada localmente y se contabiliza en el resumen como tal.

## Capítulos del PDF consolidado

1. Portada y catálogo.
2. Free Fire y Pase Booyah.
3. Mobile Legends.
4. Otros juegos.
5. Pagos, checkout y seguimiento de pedidos.
6. Marca y canales.
7. Cuenta del cliente: pedidos, wallet, perfil, avisos, ayuda, guías, preguntas, soporte, legal, términos y privacidad.
8. Administración: resumen y todas las pestañas, con controles de lectura Central One simulados.
9. Fichas de juego: familias, categorías y paquetes de Free Fire, Mobile Legends, Blood Strike, PUBG Mobile y Arena Breakout, en cada snapshot y viewport.


El capítulo 9 toma 19 estados de categoría por snapshot y viewport (76 capturas en la comparación completa). Las vistas usan productos sintéticos y solo permiten seleccionar categorías; no crean pedidos, no confirman pagos ni llaman a Central One.
Cada captura queda rotulada con snapshot ANTES/DESPUÉS, viewport, sección y tamaño de pantalla. El archivo JSON enumera cobertura, acciones simuladas, intentos bloqueados, errores y límites.

## Ejecución

El workflow se ejecuta:
- En push a `feature/visual-audit-pdf` cuando cambian los archivos de la auditoría.
- En los cambios de la PR hacia `main`.
- Manualmente con `workflow_dispatch`.
- Semanalmente cada lunes a las 10:00 UTC después de integrar el workflow en la rama por defecto.

En PR o push, Actions descarga el snapshot de `origin/main` para el ANTES y utiliza la revisión candidata para el DESPUÉS. Ambos se sirven localmente; no se modifica GitHub Pages ni se escribe en Supabase.

El workflow todavía no debe integrarse a `main` hasta que el propietario autorice expresamente la PR.

## Obtener el informe desde ChatGPT

1. Consultar las ejecuciones de `Auditoría visual - informe comparativo`.
2. Elegir la ejecución más reciente que haya terminado correctamente.
3. Descargar el artefacto `visual-audit-pdf-<número>` mediante el conector GitHub.
4. Leer el PDF completo con imágenes y el `resumen-visual.json`.
5. Al cambiar el diseño, comparar las capturas de la misma pantalla, estado, viewport y recorrido ANTES/DESPUÉS.

No se necesitan capturas ni vídeos manuales del propietario para los recorridos cubiertos.

## Coste y almacenamiento

- Runner estándar `ubuntu-latest` de GitHub Actions en repositorio público.
- Sin Browserless, SaaS de pago, API keys nuevas ni cuentas externas.
- Artefactos retenidos durante 14 días.
- Capturas JPEG incrustadas directamente en un PDF; no se suben imágenes independientes.
- Límite estricto de 40 MiB para PDF y JSON.

## Límites de la prueba

- Cuentas, perfil, productos demo, ID de jugador, instrucciones de pago, referencias, comprobante, validación, pedido y datos de administrador son ficticios; no prueban que un pago real o la entrega real funcionen.
- Se crea un pedido por sesión de cliente sintética, pero solo en memoria y en estado `payment_review`; no se confirma el pago ni se entrega el contenido.
- Las acciones administrativas de cambio y autorización se fotografían como controles, pero no se pulsan. Las tres lecturas Central One (ping, catálogo, balance) reciben respuestas sintéticas.
- No se compra con Coronas ni se inicia ninguna operación que pueda despachar al proveedor.
- El snapshot ANTES es una copia del código de `main`; el DESPUÉS es la revisión candidata. Ambos usan el mismo navegador, datos ficticios y secuencia de acciones.
- La auditoría visual y de interacción no certifica por sí sola accesibilidad total, seguridad del backend ni funcionamiento de pagos reales.
- Las imágenes y fuentes externas pueden variar según la conectividad del runner.

## Desarrollo local

Instalar dependencias y Chromium:

```bash
python -m pip install -r visual_audit/requirements.txt
python -m playwright install chromium
python -m pytest -q tests/visual_audit
```

Para la comparación interactiva se necesita un directorio con un snapshot completo de `main`:

```bash
git fetch origin main
mkdir -p /tmp/visual-audit-baseline
git archive FETCH_HEAD | tar -x -C /tmp/visual-audit-baseline
python -m visual_audit.run_audit \
  --baseline /tmp/visual-audit-baseline \
  --output visual-audit-output
```


## Refresco de capturas — 29-12-2026

La rama de este auditor se ha actualizado sobre el snapshot productivo `main` `38ac17254e3510b3c7e83468715b6ba5d1d33500` para que la siguiente ejecución represente el código vigente. Este cambio documental no modifica el sitio ni la lógica de negocio.


## Modo de mantenimiento durante la simulación local

Las capturas públicas conservan el comportamiento real de producción: la portada muestra el aviso de mantenimiento cuando está activado. Para inspeccionar la tienda detrás del aviso, el servidor efímero de Playwright sirve una transformación en memoria de `index.html` que retira el bloque `#castleMaintenanceScreen`, su hoja CSS y la referencia al script `assets/maintenance-mode.js`. La transformación solo se aplica a respuestas del servidor local `127.0.0.1`; no escribe archivos en el snapshot ni modifica `main`. El código, el archivo de mantenimiento, la configuración productiva y la página pública siguen intactos. Las llamadas a Supabase siguen interceptadas por fixtures; no se contacta la base real ni se ejecutan acciones financieras o despachos.


## Captura candidata móvil — 30-12-2026

Se está preparando una variante CSS-only sobre la rama aislada del auditor para medir el impacto de una composición más compacta en pantallas pequeñas. Los ajustes se limitan a tamaños, márgenes, padding, tipografía y dimensiones de imagen en el acceso, hero de inicio, carrusel Coronas e historial real de entregas. No se cambian los textos, los porcentajes 3 %/5 %, el valor del historial, los enlaces, precios, juegos, campos, IDs ni handlers. Esta rama contiene también los archivos del auditor y sirve únicamente como entorno de comparación; no se debe fusionar como rama de producto.


### Actualización de caché PWA para la propuesta móvil

La hoja `brand-identity.css` pasa a `?v=6` tanto en `index.html` como en el precaché de `sw.js`; el nombre del shell cambia de `shell-v247` a `shell-v248`. Esta invalidación permite que clientes móviles existentes reciban la hoja actualizada. Los tests de versión de estilos, precaché y guías CUP se ajustaron a las nuevas referencias; no cambia la lógica ni el listado de otros recursos.


## Expectativas de pruebas actualizadas para shell-v248 — 30-12-2026

Se actualizaron las referencias históricas `shell-v247` a `shell-v248` en:
- `tests/checkout-reliability.test.cjs`
- `tests/direct-proof-staging.test.cjs`
- `tests/maintenance-mode.test.cjs`
- `tests/payment-operations-controls.test.cjs`
- `tests/seo-cuba-pages.test.cjs`
- `tests/turnstile-mobile-performance.test.cjs`

Motivo: la propuesta móvil entrega `brand-identity.css?v=6` a clientes PWA mediante `shell-v248`. Las pruebas deben exigir la versión que se está publicando en la rama candidata; no se modifican aserciones de lógica de pago, validación o despacho.
