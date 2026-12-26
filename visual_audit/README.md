# Auditoría visual de Tienda El Castillo

Sistema de capturas automáticas de las 13 páginas públicas, en escritorio y móvil, agrupadas en seis documentos PDF.

## Estado

- Primera fase: solo páginas públicas, visitante sin autenticar.
- No crea usuarios, pedidos, pagos, depósitos, recargas ni escrituras en Supabase.
- Solo permite HTTP GET, HEAD y OPTIONS. Bloquea POST, PUT, PATCH y DELETE a cualquier host.
- Bloquea los endpoints de eventos de PostHog y Google Analytics para no registrar visitas sintéticas; puede cargar los scripts estáticos necesarios para renderizar la interfaz.
- No accede al panel de administración.
- No toca GitHub Pages ni archivos productivos; el workflow solo lee las páginas publicadas.
- Informes: seis PDF agrupados y `resumen-visual.json`.
- Runner: `ubuntu-latest` estándar en repositorio público.
- Artefacto Actions: retención de 14 días.
- Límite máximo de la salida: 40 MiB.

## Ejecución

En esta fase de prueba, el workflow se ejecuta al recibir cambios en la rama `feature/visual-audit-pdf` dentro de las rutas especificadas.

Después de integrar el workflow en la rama por defecto (solo con aprobación del propietario), se podrá:
- Ejecutar manualmente desde GitHub Actions con `workflow_dispatch`.
- Ejecutar automáticamente cada lunes a las 10:00 UTC.

No hacer merge a main hasta que la primera ejecución se haya comprobado y el propietario lo autorice.

## Obtener los informes desde ChatGPT

1. Consultar las ejecuciones del workflow `Auditoría visual - informes PDF` en el repositorio.
2. Seleccionar la ejecución más reciente con estado completado.
3. Enumerar sus artefactos y localizar `visual-audit-pdf-<número>`.
4. Descargar el ZIP mediante el conector GitHub y materializar su archivo mediante Files.
5. Extraer los seis PDF y el resumen JSON.
6. Leer las páginas del PDF mediante Files con imágenes incluidas. Cada PDF se lee como documento con páginas, no como imágenes sueltas.
7. Revisar los seis documentos y sus observaciones. Evitar solicitar capturas manuales al propietario para páginas públicas.

## Grupos

1. Portada y catálogo.
2. Free Fire y Booyah.
3. Mobile Legends.
4. Otros juegos.
5. Pagos y seguimiento.
6. Marca y canales.

Cada grupo tiene página de portada con el número de capturas, problemas de carga y páginas cuyo scroll se ha truncado. Las páginas de captura identifican URL, viewport, fecha y posición del scroll.

## Costes y almacenamiento

El repositorio es público, por lo que los runners estándar de GitHub Actions no consumen minutos facturables. El almacenamiento de artefactos en GitHub Free es limitado y compartido; por eso:
- Retención del artefacto: 14 días.
- Imágenes JPEG comprimidas incrustadas en PDF.
- No subir imágenes sueltas.
- Límite estricto de 40 MiB para todos los informes y resumen.
- No usar runners de pago, Browserless ni otros servicios externos.

## Privacidad

- Solo host HTTPS `tiendaelcastillo.github.io`.
- No persistir query strings, fragmentos, headers, cookies, cuerpos de solicitudes, tokens o credenciales.
- Se bloquea navegación principal hacia dominios externos.
- Se bloquean todos los métodos HTTP mutadores y los endpoints de tracking de PostHog/Google Analytics.
- Los informes JSON/PDF declaran que la revisión se ejecutó sin autenticación, sin operaciones financieras, sin escrituras de Supabase y sin administración.
- Los PDF se guardan como artefactos de ejecución con acceso autenticado, no en el hosting público.
- Una captura puede reflejar contenido visible públicamente. No se realizan interacciones que accedan a cuentas ni datos privados.

## Límites de la primera fase

- No comprueba contenido tras iniciar sesión ni el panel administrativo.
- No ejecuta pruebas de compra o pago.
- Las capturas visuales no certifican accesibilidad completa, funcionamiento de backend ni seguridad.
- El contenido que se carga externamente puede variar o bloquearse según la región y conectividad del runner.
- Una página con más de 12 capturas por viewport queda marcada como parcial; el informe no oculta la truncación.

## Desarrollo local

Instalar dependencias fijadas y Chromium:
```bash
python -m pip install -r visual_audit/requirements.txt
python -m playwright install chromium
python -m pytest -q tests/visual_audit
python -m visual_audit.run_audit --output visual-audit-output
```


El límite es de 16 capturas por ruta y viewport. Los abortos intencionales por el bloqueo de analítica o métodos mutadores no se reportan como errores reales de la web.
