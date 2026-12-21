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

El propietario confirmó que el Hook **Before User Created** ya está habilitado en el Dashboard y la captura muestra su estado ENABLED.

## Ajustes de Auth que siguen pendientes

En el proyecto de producción deben quedar:

- Protección CAPTCHA: desactivada por el propietario en el Dashboard.
- Confirmación por correo: ya estaba desactivada antes de este cambio; el propietario confirmó que los usuarios siempre han podido entrar sin abrir Gmail.
- Hook Before User Created: activado en el Dashboard; la captura compartida muestra el estado ENABLED.
- Función seleccionada: `private.guard_customer_signup`.
- Permisos de `supabase_auth_admin` verificados directamente en la base de datos.

Estos tres requisitos ya están cubiertos. La migración SQL y el ajuste del Hook están listos para el despliegue del frontend.

## Pruebas

GitHub Actions, commit más reciente de la rama:
- 149 pruebas de tienda, SEO y promociones: aprobadas.
- 3 scripts JavaScript incrustados: sintaxis válida.
- Integración SQL en PostgreSQL 17: aprobada para primera alta, límite de 10 minutos, reintento del mismo correo, IP compartida y honeypot.

Estas pruebas validan el código y el comportamiento de las migraciones; no simulan la configuración real de Auth en el proyecto alojado.

## Transición final

1. Hook Before User Created: habilitado en Supabase.
2. CAPTCHA de Supabase Auth: desactivado.
3. Confirmación de Email: ya desactivada antes del cambio.
4. Integrar PR #128 y verificar publicación de GitHub Pages.
5. Probar en Android: nuevo registro con sesión inmediata sin correo, inicio de sesión de cuenta existente, recuperación de contraseña, segundo alta en el mismo dispositivo antes de 10 minutos, reintento con el mismo correo y dos dispositivos que comparten IP.
