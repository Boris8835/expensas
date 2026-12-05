-- Ejecutar UNA vez en Supabase (SQL Editor), DESPUÉS de schema.sql y publicar.sql.
-- Cuenta cuántos propietarios entraron a ver sus expensas, y deja que la app lo consulte con la clave de administrador.

create table if not exists accesos (
  consorcio text not null,
  unidad text not null,
  veces int not null default 0,
  primer_acceso timestamptz,
  ultimo_acceso timestamptz,
  primary key (consorcio, unidad),
  foreign key (consorcio, unidad) references propietarios(consorcio, unidad) on delete cascade
);
alter table accesos enable row level security;
revoke all on accesos from anon, authenticated;

-- ver_expensas ahora también registra el ingreso (solo cuando el código es correcto)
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
    'facturas', coalesce((select jsonb_agg(to_jsonb(x) - 'consorcio' - 'id' order by x.periodo desc, x.id)
                          from facturas x where x.consorcio = p.consorcio), '[]'::jsonb)
  );
end;
$$;

revoke all on function ver_expensas(text) from public;
grant execute on function ver_expensas(text) to anon;

-- Para la app: estado de ingreso de todos los propietarios (solo con la clave de administrador)
create or replace function accesos_admin(p_clave text)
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
  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'consorcio', p.consorcio,
             'unidad', p.unidad,
             'veces', coalesce(a.veces, 0),
             'ultimo_acceso', a.ultimo_acceso))
      from propietarios p
      left join accesos a on a.consorcio = p.consorcio and a.unidad = p.unidad
  ), '[]'::jsonb);
end;
$$;

revoke all on function accesos_admin(text) from public;
grant execute on function accesos_admin(text) to anon;
