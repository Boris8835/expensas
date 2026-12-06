# Expensas online para propietarios (100 % gratis)

La página (`index.html`) se publica gratis en **GitHub Pages**. Los datos viven en **Supabase** (plan gratuito).
Cada propietario entra con **su código personal** y ve solo lo suyo.

## Puesta en marcha (una sola vez)

1. **Supabase**: creá una cuenta en supabase.com > New project (plan Free).
   - SQL Editor > New query > pegá todo `supabase/schema.sql` > Run.
   - Project Settings > API: copiá la **Project URL** y la clave **anon public**.
2. **config.js**: pegá esos dos datos en `SUPABASE_URL` y `SUPABASE_ANON_KEY`.
3. **GitHub Pages**: subí estos archivos a un repositorio > Settings > Pages > Deploy from a branch > `main` / carpeta raíz.
   La página queda en `https://TU-USUARIO.github.io/NOMBRE-REPO/`.
4. **Sincronizar** (desde tu PC, cada vez que cargás recibos):
   - Copiá `sync/.env.ejemplo` a `sync/.env` y pegá la clave **service_role** (Project Settings > API). Es SECRETA.
   - `pip install requests`
   - `python sincronizar.py datos.json` (formato en `datos_ejemplo.json`).
   - Los códigos de propietarios nuevos quedan en `codigos_nuevos.csv`. Entregá cada uno a su dueño.

## Notas
- Probala sin configurar nada: abrí `index.html` y usá el código `DEMO1234`.
- Los códigos no se guardan: solo su huella. Si alguien lo pierde, `--regenerar "3° B"` le da uno nuevo.
- Link directo para mandar por WhatsApp: `https://.../index.html#codigo=ABCD1234`.
- Nunca subas `sync/.env` ni `codigos_nuevos.csv` a GitHub (ya están en `.gitignore`).

## Publicar desde la app Consorcio Field
1. En Supabase > SQL Editor ejecutá `supabase/publicar.sql` (después de `schema.sql`).
2. Elegí tu clave de administrador y ejecutá (cambiá TU-CLAVE por la tuya):
   `insert into admin_claves values (encode(digest('TU-CLAVE','sha256'),'hex'));`
3. En la app: **Publicar para propietarios** > elegí el consorcio > escribí esa clave > **PUBLICAR AHORA**.
4. Mandá a cada propietario su código desde la misma pantalla (botón de enviar).

## Contador de ingresos de propietarios
Ejecutá `supabase/accesos.sql` en el SQL Editor (después de `publicar.sql`). Desde ese momento la página cuenta cada
propietario que entra con su código correcto, y la app lo muestra en **Publicar para propietarios** (necesita tu clave de administrador).

## Fotos de facturas (botón "VER FACTURA")

1. En Supabase → SQL Editor → pegar y ejecutar el contenido de `supabase/fotos.sql` (después de los otros tres archivos SQL).
2. En la app: abrir "Publicar para propietarios" y publicar de nuevo. Las fotos se achican (1280 px, JPEG) y se suben solo las nuevas o cambiadas.
3. En la página, las facturas con foto muestran el botón **VER FACTURA**. Solo el propietario con su código puede pedirla.

Ojo con el espacio: el plan gratis de Supabase tiene 500 MB. Cada foto ocupa unos 100–200 KB y solo se guardan las de los últimos 6 meses.
