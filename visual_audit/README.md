# Auditoría visual de Tienda El Castillo

Auditoría automática con Playwright que captura las 13 páginas públicas en escritorio y móvil y recorre interactivamente el checkout real del código con una cuenta, un pago y un pedido completamente simulados.

El resultado es **un solo PDF consolidado** con seis capítulos temáticos, capturas etiquetadas como ANTES (main) y DESPUÉS (candidato), además de un archivo `resumen-visual.json`.

## Qué puede inspeccionar ChatGPT

- Las 13 páginas públicas, a tamaño escritorio 1365 × 900 y móvil 390 × 844, con capturas a lo largo del scroll.
- La apertura de sesión de prueba, navegación entre apartados y catálogo.
- Free Fire, selección de paquetes y métodos de pago.
- Validación del ID del jugador (respuesta simulada).
- Los formularios de Transferencia CUP, USDT y Saldo móvil.
- Vista previa y subida ficticia de un comprobante local.
- Creación de un pedido de prueba en memoria y presentación en «Mis pedidos», con estado `payment_review`.
- Comparación de las mismas acciones en el snapshot de `main` y en el código candidato de la PR.

No se utiliza un usuario real ni se contacta el backend real.

## Modelo de aislamiento

La prueba interactiva sirve ambas versiones desde servidores locales efímeros. Todas las solicitudes de la aplicación al host de Supabase se interceptan y reciben respuestas de fixtures en memoria.

El simulador permite exclusivamente los endpoints sintéticos necesarios para:
- Crear una sesión ficticia de Auth.
- Devolver el perfil, catálogo y métodos de pago demo.
- Simular la respuesta de validación del ID.
- Simular la preparación y subida del archivo de comprobante.
- Simular la RPC `create_direct_order_with_payment_proof`, que devuelve un único pedido temporal en estado `payment_review`.

El pedido se guarda en memoria dentro del proceso del test; no se inserta ninguna fila real. El navegador se cierra y el servidor temporal desaparece al terminar. No se usa saldo ni se realiza ninguna transferencia.

### Bloqueos absolutos

- Bloquear cualquier petición dirigida a `centraloneglobal.com`.
- Bloquear `central-one-order`, `create_wallet_order`, `claim_central_one_order`, `claim_central_one_wallet_order` y otras operaciones de despacho.
- No seleccionar el método Coronas en la prueba ni ejecutar RPC de compra de cartera.
- Cualquier escritura de Supabase no incluida en la lista de simulaciones se deniega y hace fallar la auditoría.
- Cualquier mutación externa no simulada también se bloquea.
- Los endpoints de analítica se bloquean para no registrar sesiones ficticias.
- Las pruebas fallan si aparece un intento de despacho a Central One o una escritura no autorizada.

Las únicas escrituras que se observan en los logs de Playwright son operaciones sintéticas interceptadas localmente. No salen del navegador de prueba.

## Los seis capítulos del PDF

1. Portada y catálogo.
2. Free Fire y Pase Booyah.
3. Mobile Legends.
4. Otros juegos.
5. Pagos, checkout y seguimiento de pedidos.
6. Marca y canales.

Las capturas interactivas se incluyen dentro de los capítulos correspondientes y se marcan como `ANTES · main` o `DESPUÉS · candidato`, con tamaño de pantalla y sección de checkout.

## Ejecución

El workflow se ejecuta:
- En push a `feature/visual-audit-pdf` cuando cambian los archivos de la auditoría.
- En los cambios de la PR hacia `main`.
- Manualmente con `workflow_dispatch`.
- Semanalmente cada lunes a las 10:00 UTC después de integrar el workflow en la rama por defecto.

En PR o push, Actions descarga el snapshot de `origin/main` para el ANTES y utiliza la revisión candidata para el DESPUÉS. Ambos se sirven localmente; no se modifica GitHub Pages ni se escribe en Supabase.

El workflow aún no debe integrarse a `main` hasta que el propietario autorice expresamente la PR.

## Obtener el informe desde ChatGPT

1. Consultar las ejecuciones del workflow `Auditoría visual - informe comparativo`.
2. Elegir la ejecución más reciente que haya terminado correctamente.
3. Descargar el artefacto `visual-audit-pdf-<número>` mediante el conector GitHub.
4. Leer el PDF completo con imágenes y el `resumen-visual.json`.
5. Para una modificación visual, comparar las capturas de la misma sección, vista y estado ANTES/DESPUÉS.

No se necesitan capturas ni vídeos manuales del propietario para recorrer los escenarios automatizados que están cubiertos.

## Coste y almacenamiento

- Runner estándar `ubuntu-latest` de GitHub Actions en repositorio público.
- Sin Browserless, servicios de pago, API keys nuevas o cuentas externas.
- Artefactos retenidos durante 14 días.
- Capturas JPEG incrustadas en un PDF, sin subir imágenes independientes.
- Límite estricto de 40 MiB para PDF y JSON.

## Límites de la prueba

- La identidad, los métodos, los importes, el jugador, la validación, el comprobante y el pedido del checkout son datos sintéticos; no se deben interpretar como una transacción ni como evidencia de que los pagos o la entrega real funcionan.
- El pedido demo termina en `payment_review`. No se simula una autorización administrativa ni una entrega por Central One.
- No incluye la vista administrativa, recargas de cartera ni compra con Coronas, precisamente porque tienen acciones que pueden alterar datos o disparar el proveedor.
- El snapshot ANTES es una copia del código de `main`; el DESPUÉS es la revisión candidata de la PR. Ambos usan el mismo entorno local, fixtures, dispositivo y secuencia de clics.
- La auditoría visual no certifica accesibilidad total, seguridad ni comportamiento real del backend.
- Las cargas externas de imágenes o fuentes pueden variar por la conectividad de GitHub Actions.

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
