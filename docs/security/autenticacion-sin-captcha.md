# Autenticación sin CAPTCHA visible — plan de activación

## Objetivo del producto

Los clientes nuevos y existentes deben poder registrarse e iniciar sesión sin resolver una prueba visual, sin esperar una validación de Cloudflare y sin tener que abrir Gmail para activar la cuenta.

El formulario del cliente sigue pidiendo solamente nombre (registro), correo y contraseña.

## Implementación preparada

- El frontend deja de cargar el script de Turnstile y no envía `captchaToken` en registro, inicio de sesión, recuperación ni reenvío.
- Se añade un campo honeypot invisible al formulario.
- El registro envía un identificador aleatorio guardado localmente y el tiempo aproximado de interacción.
- La migración `20261221190000_silent_signup_bot_protection.sql` crea almacenamiento privado de huellas HMAC y el Auth Hook `private.guard_customer_signup(jsonb)`.
- El hook registra actividad por IP como huella HMAC, pero no bloquea una IP por sí sola: muchos clientes pueden compartir una IP móvil.
- El hook bloquea el honeypot y limita una nueva cuenta distinta desde el mismo identificador de dispositivo durante 10 minutos. Un reintento para el mismo correo no consume otro cupo.
- Los datos de huellas se limpian después de 30 días.
- El hook falla abierto ante un error interno para evitar que una avería de la defensa deje sin registro a los clientes; los límites nativos de Supabase siguen activos.

## Limitaciones conocidas

El identificador del navegador y el tiempo de interacción proceden del cliente y se pueden falsificar o borrar. Sirven como señales antiabuso, no como identidad fuerte. Un bot avanzado puede rotarlos. Por ese motivo:

- Nunca se bloquea únicamente por IP.
- El hook no se utiliza para conceder permisos ni tomar decisiones de saldo.
- Deben mantenerse activos los límites nativos de Auth.
- Hay que vigilar los registros de alta actividad y ajustar umbrales con datos reales antes de añadir bloqueos adicionales.

## Configuración obligatoria en Supabase de pruebas

Los ajustes de Auth se pueden administrar desde el Dashboard o mediante la [Management API de Supabase](https://supabase.com/docs/reference/api/v1-update-auth-service-config). Para una transición sin CAPTCHA y sin confirmación por Gmail, el proyecto debe quedar con:

- `security_captcha_enabled = false`
- `mailer_autoconfirm = true`
- `hook_before_user_created_enabled = true`
- `hook_before_user_created_uri = pg-functions://postgres/private.guard_customer_signup`

La configuración de Auth exige permisos de administración de Auth en la Management API; no basta con la clave pública anon/publishable del proyecto.

Antes de integrar el frontend:


1. Aplicar la migración en el proyecto Supabase de pruebas.
2. En Authentication → Hooks, seleccionar **Before User Created** y elegir la función Postgres `private.guard_customer_signup` (URI `pg-functions://postgres/private.guard_customer_signup`).
3. En Authentication → Bot and Abuse Protection, desactivar **Enable CAPTCHA protection**.
4. En Authentication → Providers → Email, activar auto-confirm/desactivar **Confirm email** para que `signUp` devuelva una sesión y el cliente entre directamente. Esta opción no debe sustituirse por un flujo de enlace mágico o confirmación.
5. Aplicar la migración de cuentas antiguas para que usuarios que se registraron antes y quedaron sin confirmar también puedan iniciar sesión. La migración guarda primero las marcas anteriores en una tabla privada de auditoría.
6. Mantener activas las restricciones de contraseña y los límites nativos de solicitudes de Auth.

El proyecto gratuito de pruebas había entrado en hibernación por inactividad. La restauración de Supabase informa que ya figura ACTIVE_HEALTHY, pero las conexiones SQL siguen terminando por timeout y el panel de incidencias continúa informando que está hibernado. Por tanto, las migraciones todavía no se han aplicado ni el hook se ha activado en Supabase. No dar por completada esta fase hasta verificar ambas acciones en el proyecto de pruebas.

Las migraciones sí pasan una integración aislada en PostgreSQL 17 dentro de GitHub Actions. Esa prueba comprueba el comportamiento SQL, pero no reemplaza la validación del proyecto alojado de Supabase ni el cambio de su configuración Auth.

## Pruebas obligatorias en pruebas

- Registro normal: debe crear la cuenta y abrir la tienda sin enviar correo de confirmación.
- Registro desde un segundo dispositivo/IP: debe funcionar inmediatamente.
- Dos cuentas distintas desde el mismo dispositivo dentro de 10 minutos: la segunda debe recibir un mensaje sencillo y no crear la cuenta.
- Reintento con el mismo correo/dispositivo después de un error de red: debe poder continuar.
- Campo honeypot rellenado: debe rechazar el intento.
- Varios dispositivos desde una IP compartida: deben poder registrarse; la IP nunca es motivo único de bloqueo.
- Inicio de sesión de cuentas antiguas: debe funcionar sin CAPTCHA.
- Recuperación de contraseña y reenvío: no deben exigir CAPTCHA.
- Confirmar que no se modifica el perfil, las Coronas, los referidos, el catálogo ni los pedidos.
- Ejecutar pruebas automatizadas y verificar el flujo en Android con conexión móvil lenta.

## Orden de paso a producción

No retirar Turnstile de producción hasta completar las pruebas anteriores. La transición debe ser coordinada:

1. Aplicar y activar primero el Auth Hook en producción.
2. Desactivar la confirmación de correo y la protección CAPTCHA de Supabase Auth en producción, de forma controlada.
3. Publicar el frontend sin Turnstile y el service worker con caché nueva.
4. Comprobar inmediatamente registro, inicio de sesión, recuperación y actividad anti-bots.
5. Si algún flujo falla, restaurar la configuración anterior y revertir el despliegue de frontend.

No cambiar las protecciones de producción mientras el proyecto de pruebas no haya pasado todas las pruebas.
