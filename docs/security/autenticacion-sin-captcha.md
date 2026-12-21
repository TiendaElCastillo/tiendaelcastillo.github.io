# Autenticación sin CAPTCHA visible — estado de producción

## Objetivo del negocio

Que clientes nuevos y existentes entren sin resolver CAPTCHA, sin esperar comprobaciones de Cloudflare y sin tener que abrir Gmail para activar su cuenta. El formulario seguirá pidiendo nombre, correo y contraseña.

## Trabajo implementado

- Frontend de la rama de trabajo: quita Turnstile de registro, inicio de sesión, recuperación y reenvío.
- Honeypot invisible para detectar formularios automatizados.
- Identificador aleatorio persistente del dispositivo y tiempo de interacción como señales secundarias. No se consideran identidad fuerte porque se pueden falsificar o borrar.
- Hook PostgreSQL `private.guard_customer_signup(jsonb)` con HMAC para huellas de IP, dispositivo y correo.
- Una cuenta distinta por dispositivo cada 10 minutos; un reintento del mismo correo se permite.
- Una IP compartida nunca bloquea por sí sola a los clientes.
- Retención de huellas de 30 días.
- El hook falla abierto si tiene un error interno; los límites nativos de Supabase Auth deben mantenerse activos.
- Service worker actualizado a `shell-v226`.

## Estado de la base de datos de producción

Proyecto Supabase: `Tienda-El-Castillo` (`kfllglkfncebpknnugnx`).

La migración `20261221203946_silent_signup_bot_protection.sql` ya fue aplicada directamente en producción y quedó registrada en Supabase como versión `20261221203946`. El archivo de la migración quedó incorporado a `main` mediante PR #129.

Comprobaciones posteriores:
- La función `private.guard_customer_signup(jsonb)` existe.
- Las tablas privadas de intentos y clave HMAC existen.
- Hay una clave HMAC generada.
- `supabase_auth_admin` tiene permiso de uso del esquema privado y ejecución de la función.
- La función es `SECURITY DEFINER` y tiene `search_path` vacío.
- Se verificaron 86 cuentas de usuario y ninguna cuenta email pendiente de confirmación. No se necesita ni se ejecutó un backfill de cuentas antiguas.

La función todavía no está activada como Auth Hook en el servicio de Supabase Auth.

## Ajustes de Auth que siguen pendientes

En el proyecto de producción deben quedar:

- Protección CAPTCHA: desactivada (`security_captcha_enabled = false`).
- Confirmación por correo: desactivada (`mailer_autoconfirm = true`).
- Hook Before User Created: activado (`hook_before_user_created_enabled = true`).
- URI del hook: `pg-functions://postgres/private.guard_customer_signup`.

La Management API de Supabase documenta el cambio de configuración en `PATCH /v1/projects/{ref}/config/auth`. La conexión Supabase disponible en esta sesión permite SQL y migraciones, pero no proporciona una acción de escritura para la configuración del servicio Auth. No se ha podido activar el hook ni apagar CAPTCHA/Confirm email desde esa conexión. No se debe publicar el frontend hasta realizar esos tres cambios.

## Pruebas

GitHub Actions, commit más reciente de la rama:
- 149 pruebas de tienda, SEO y promociones: aprobadas.
- 3 scripts JavaScript incrustados: sintaxis válida.
- Integración SQL en PostgreSQL 17: aprobada para primera alta, límite de 10 minutos, reintento del mismo correo, IP compartida y honeypot.

Estas pruebas validan el código y el comportamiento de las migraciones; no simulan la configuración real de Auth en el proyecto alojado.

## Transición final pendiente

1. En Supabase Dashboard, abrir el proyecto `Tienda-El-Castillo`.
2. Authentication → Hooks: activar **Before User Created** y seleccionar `private.guard_customer_signup`.
3. Authentication → Bot and Abuse Protection: apagar **Enable CAPTCHA protection**.
4. Authentication → Providers → Email: apagar **Confirm email** / activar auto-confirm.
5. Confirmar los límites nativos de Auth y las restricciones de contraseña.
6. Fusionar PR #128 y verificar la publicación de GitHub Pages.
7. Probar en Android: nuevo registro con sesión inmediata sin correo, inicio de sesión de cuenta existente, recuperación de contraseña, segundo alta en el mismo dispositivo antes de 10 minutos, reintento con el mismo correo y dos dispositivos que comparten IP.

Hasta realizar los pasos 2–4, el frontend sin CAPTCHA debe permanecer en la rama de trabajo: si se publica antes, Supabase podría seguir exigiendo un token y rechazar los accesos.
