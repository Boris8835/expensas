-- Ejecutar UNA vez en Supabase (SQL Editor), DESPUÉS de schema.sql, publicar.sql y accesos.sql.
-- Permite publicar la foto de cada factura y que el propietario la vea con el botón "VER FACTURA".
-- Reemplaza las funciones publicar y ver_expensas por versiones que conocen las fotos.

alter table facturas add column if not exists ref text;   -- identificador de la factura en la app

create table if not exists factura_fotos (
  consorcio text not null references consorcios(nombre) on delete cascade,
  ref text not null,
  hash text,
  foto text not null,                 -- imagen JPEG en base64 (reducida por la app)
  primary key (consorcio, ref)
);
alter table factura_fotos enable row level security;
revoke all on factura_fotos from anon, authenticated;

create or replace function publicar(p_clave text, p_datos jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  c text := nullif(trim(p_datos->>'consorcio'), '');
  n_prop int;
  n_exp int;
begin
  if not exists (select 1 from admin_claves
                  where hash = encode(digest(trim(coalesce(p_clave, '')), 'sha256'), 'hex')) then
    perform pg_sleep(2);                          -- frena intentos de adivinar la clave
    raise exception 'Clave de administrador incorrecta' using errcode = '28000';
  end if;
  if c is null then
    raise exception 'Falta el nombre del consorcio';
  end if;

  insert into consorcios (nombre) values (c) on conflict do nothing;

  -- Propietarios: se actualizan; los que ya no están en la app se eliminan.
  insert into propietarios (consorcio, unidad, nombre, codigo_hash)
  select c, x.unidad, x.nombre, x.codigo_hash
    from jsonb_to_recordset(coalesce(p_datos->'propietarios', '[]'::jsonb))
         as x(unidad text, nombre text, codigo_hash text)
  on conflict (consorcio, unidad)
  do update set nombre = excluded.nombre, codigo_hash = excluded.codigo_hash;

  delete from propietarios
   where consorcio = c
     and unidad not in (select x.unidad
                          from jsonb_to_recordset(coalesce(p_datos->'propietarios', '[]'::jsonb))
                               as x(unidad text));

  -- Lo demás se reemplaza completo
  delete from expensas where consorcio = c;
  delete from deudas   where consorcio = c;
  delete from fondos   where consorcio = c;
  delete from facturas where consorcio = c;

  insert into expensas (consorcio, unidad, periodo, monto, vencimiento, pagado, fecha_pago, recibo)
  select c, x.unidad, x.periodo, coalesce(x.monto, 0), x.vencimiento, coalesce(x.pagado, 0), x.fecha_pago, x.recibo
    from jsonb_to_recordset(coalesce(p_datos->'expensas', '[]'::jsonb))
         as x(unidad text, periodo text, monto numeric, vencimiento date, pagado numeric, fecha_pago date, recibo text)
   where exists (select 1 from propietarios p where p.consorcio = c and p.unidad = x.unidad);
  get diagnostics n_exp = row_count;

  insert into deudas (consorcio, unidad, concepto, monto, periodo_origen)
  select c, x.unidad, x.concepto, coalesce(x.monto, 0), x.periodo_origen
    from jsonb_to_recordset(coalesce(p_datos->'deudas', '[]'::jsonb))
         as x(unidad text, concepto text, monto numeric, periodo_origen text)
   where exists (select 1 from propietarios p where p.consorcio = c and p.unidad = x.unidad)
  on conflict do nothing;

  insert into fondos (consorcio, periodo, saldo_inicial, expensas_ordinarias, deudas_convenios,
                      fondo_reserva, otros_ingresos, reserva_apartada, resultado)
  select c, x.periodo, coalesce(x.saldo_inicial, 0), coalesce(x.expensas_ordinarias, 0),
         coalesce(x.deudas_convenios, 0), coalesce(x.fondo_reserva, 0), coalesce(x.otros_ingresos, 0),
         coalesce(x.reserva_apartada, true), x.resultado
    from jsonb_to_recordset(coalesce(p_datos->'fondos', '[]'::jsonb))
         as x(periodo text, saldo_inicial numeric, expensas_ordinarias numeric, deudas_convenios numeric,
              fondo_reserva numeric, otros_ingresos numeric, reserva_apartada boolean, resultado numeric)
  on conflict do nothing;

  insert into facturas (consorcio, periodo, rubro, concepto, tipo, numero, proveedor, monto, url, ref)
  select c, x.periodo, x.rubro, x.concepto, x.tipo, x.numero, x.proveedor, coalesce(x.monto, 0), x.url, x.ref
    from jsonb_to_recordset(coalesce(p_datos->'facturas', '[]'::jsonb))
         as x(periodo text, rubro text, concepto text, tipo text, numero text, proveedor text, monto numeric, url text, ref text);

  -- Fotos de facturas que ya no están publicadas: se borran
  delete from factura_fotos
   where consorcio = c
     and ref not in (select ref from facturas where consorcio = c and ref is not null);

  select count(*) into n_prop from propietarios where consorcio = c;
  return jsonb_build_object('ok', true, 'propietarios', n_prop, 'expensas', n_exp);
end;
$$;


revoke all on function publicar(text, jsonb) from public;
grant execute on function publicar(text, jsonb) to anon;

create or replace function ver_expensas(p_codigo text)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  p propietarios%rowtype;
begin
  select * into p from propietarios
   where codigo_hash = encode(digest(upper(trim(p_codigo)), 'sha256'), 'hex');
  if not found then
    perform pg_sleep(1);              -- frena intentos de adivinar códigos
    return null;
  end if;

  insert into accesos (consorcio, unidad, veces, primer_acceso, ultimo_acceso)
  values (p.consorcio, p.unidad, 1, now(), now())
  on conflict (consorcio, unidad)
  do update set veces = accesos.veces + 1, ultimo_acceso = now();

  return jsonb_build_object(
    'consorcio', p.consorcio,
    'unidad', p.unidad,
    'nombre', p.nombre,
    'expensas', coalesce((select jsonb_agg(to_jsonb(e) - 'consorcio' - 'unidad' order by e.periodo desc)
                          from expensas e where e.consorcio = p.consorcio and e.unidad = p.unidad), '[]'::jsonb),
    'deudas',   coalesce((select jsonb_agg(to_jsonb(d) - 'consorcio' - 'unidad')
                          from deudas d where d.consorcio = p.consorcio and d.unidad = p.unidad), '[]'::jsonb),
    'fondos',   coalesce((select jsonb_agg(to_jsonb(f) - 'consorcio' order by f.periodo desc)
                          from fondos f where f.consorcio = p.consorcio), '[]'::jsonb),
    'facturas', coalesce((select jsonb_agg((to_jsonb(x) - 'consorcio' - 'id' - 'ref')
                                            || jsonb_build_object('foto_ref',
                                                 case when exists (select 1 from factura_fotos ff
                                                                    where ff.consorcio = x.consorcio and ff.ref = x.ref)
                                                      then x.ref end)
                                            order by x.periodo desc, x.id)
                          from facturas x where x.consorcio = p.consorcio), '[]'::jsonb)
  );
end;
$$;

revoke all on function ver_expensas(text) from public;
grant execute on function ver_expensas(text) to anon;

-- El propietario pide la foto de UNA factura de su consorcio (solo con su código).
create or replace function ver_foto(p_codigo text, p_ref text)
returns text
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  p propietarios%rowtype;
  r text;
begin
  select * into p from propietarios
   where codigo_hash = encode(digest(upper(trim(p_codigo)), 'sha256'), 'hex');
  if not found then
    perform pg_sleep(1);
    return null;
  end if;
  select foto into r from factura_fotos where consorcio = p.consorcio and ref = p_ref;
  return r;
end;
$$;
revoke all on function ver_foto(text, text) from public;
grant execute on function ver_foto(text, text) to anon;

-- La app consulta qué fotos ya están subidas (ref -> hash) para no repetirlas.
create or replace function fotos_publicadas(p_clave text, p_consorcio text)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
begin
  if not exists (select 1 from admin_claves
                  where hash = encode(digest(trim(coalesce(p_clave, '')), 'sha256'), 'hex')) then
    perform pg_sleep(2);
    raise exception 'Clave de administrador incorrecta' using errcode = '28000';
  end if;
  return coalesce((select jsonb_object_agg(ref, coalesce(hash, ''))
                     from factura_fotos where consorcio = p_consorcio), '{}'::jsonb);
end;
$$;
revoke all on function fotos_publicadas(text, text) from public;
grant execute on function fotos_publicadas(text, text) to anon;

-- La app sube la foto de una factura (ya publicada).
create or replace function subir_foto(p_clave text, p_consorcio text, p_ref text, p_hash text, p_foto text)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
begin
  if not exists (select 1 from admin_claves
                  where hash = encode(digest(trim(coalesce(p_clave, '')), 'sha256'), 'hex')) then
    perform pg_sleep(2);
    raise exception 'Clave de administrador incorrecta' using errcode = '28000';
  end if;
  if length(coalesce(p_foto, '')) > 900000 then
    raise exception 'La foto es demasiado grande';
  end if;
  if not exists (select 1 from facturas where consorcio = p_consorcio and ref = p_ref) then
    raise exception 'La factura no está publicada';
  end if;
  insert into factura_fotos (consorcio, ref, hash, foto)
  values (p_consorcio, p_ref, p_hash, p_foto)
  on conflict (consorcio, ref) do update set hash = excluded.hash, foto = excluded.foto;
  return jsonb_build_object('ok', true);
end;
$$;
revoke all on function subir_foto(text, text, text, text, text) from public;
grant execute on function subir_foto(text, text, text, text, text) to anon;
