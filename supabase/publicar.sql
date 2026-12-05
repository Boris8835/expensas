-- Ejecutar UNA vez en Supabase (SQL Editor), DESPUÉS de schema.sql.
-- Permite que la app "Consorcio Field" publique los datos con una clave de administrador.

-- 1) Columnas nuevas que usa la app
alter table fondos   add column if not exists otros_ingresos   numeric not null default 0;
alter table fondos   add column if not exists reserva_apartada boolean not null default true;
alter table facturas add column if not exists concepto text;

-- 2) Clave de administrador (solo se guarda su huella)
create table if not exists admin_claves (hash text primary key);
alter table admin_claves enable row level security;
revoke all on admin_claves from anon, authenticated;

-- 3) Función que recibe todo el consorcio y lo reemplaza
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

  insert into facturas (consorcio, periodo, rubro, concepto, tipo, numero, proveedor, monto, url)
  select c, x.periodo, x.rubro, x.concepto, x.tipo, x.numero, x.proveedor, coalesce(x.monto, 0), x.url
    from jsonb_to_recordset(coalesce(p_datos->'facturas', '[]'::jsonb))
         as x(periodo text, rubro text, concepto text, tipo text, numero text, proveedor text, monto numeric, url text);

  select count(*) into n_prop from propietarios where consorcio = c;
  return jsonb_build_object('ok', true, 'propietarios', n_prop, 'expensas', n_exp);
end;
$$;

revoke all on function publicar(text, jsonb) from public;
grant execute on function publicar(text, jsonb) to anon;
