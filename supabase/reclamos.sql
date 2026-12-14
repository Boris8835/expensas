-- RECLAMOS desde la página. Ejecutar UNA vez en Supabase (SQL Editor > pegar todo > Run). Se puede repetir sin problema.
-- El propietario (o su inquilino, con el código del propietario) envía un reclamo desde la página;
-- la app del administrador lo descarga y avisa. Nadie puede leer los reclamos sin la clave de administrador.
create extension if not exists pgcrypto;

create table if not exists reclamos_web (
  id bigint generated always as identity primary key,
  consorcio text not null,
  unidad text not null,
  propietario text,
  soy text not null,          -- Propietario / Inquilino
  nombre text not null,
  telefono text,
  tipo text,
  detalle text not null,
  creado timestamptz not null default now(),
  importado boolean not null default false
);
create index if not exists reclamos_web_unidad_idx on reclamos_web (consorcio, unidad, creado);
alter table reclamos_web enable row level security;
revoke all on reclamos_web from anon, authenticated;

-- Enviar un reclamo (solo con código válido; máximo 5 por unidad por día) ---------
create or replace function enviar_reclamo(p_codigo text, p_soy text, p_nombre text, p_telefono text, p_tipo text, p_detalle text)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  p propietarios%rowtype;
  v_det text := left(trim(coalesce(p_detalle, '')), 2000);
  v_nom text := left(trim(coalesce(p_nombre, '')), 120);
begin
  select * into p from propietarios
   where codigo_hash = encode(digest(upper(trim(p_codigo)), 'sha256'), 'hex')
     and (to_jsonb(propietarios)->>'vence' is null or (to_jsonb(propietarios)->>'vence')::timestamptz > now());
  if not found then
    perform pg_sleep(1);
    return jsonb_build_object('ok', false, 'error', 'codigo');
  end if;
  if length(v_det) < 5 or length(v_nom) < 2 then
    return jsonb_build_object('ok', false, 'error', 'datos');
  end if;
  if (select count(*) from reclamos_web
       where consorcio = p.consorcio and unidad = p.unidad and creado > now() - interval '1 day') >= 5 then
    return jsonb_build_object('ok', false, 'error', 'limite');
  end if;
  insert into reclamos_web (consorcio, unidad, propietario, soy, nombre, telefono, tipo, detalle)
  values (p.consorcio, p.unidad, p.nombre,
          case when p_soy = 'Inquilino' then 'Inquilino' else 'Propietario' end,
          v_nom, left(trim(coalesce(p_telefono, '')), 40), left(trim(coalesce(p_tipo, '')), 60), v_det);
  return jsonb_build_object('ok', true);
end;
$$;
revoke all on function enviar_reclamo(text, text, text, text, text, text) from public;
grant execute on function enviar_reclamo(text, text, text, text, text, text) to anon;

-- Ver los reclamos enviados por mi unidad ---------------------------------------
create or replace function mis_reclamos(p_codigo text)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  p propietarios%rowtype;
begin
  select * into p from propietarios
   where codigo_hash = encode(digest(upper(trim(p_codigo)), 'sha256'), 'hex')
     and (to_jsonb(propietarios)->>'vence' is null or (to_jsonb(propietarios)->>'vence')::timestamptz > now());
  if not found then
    perform pg_sleep(1);
    return null;
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('creado', r.creado, 'soy', r.soy, 'nombre', r.nombre,
                                                       'tipo', r.tipo, 'detalle', r.detalle) order by r.creado desc)
                     from (select * from reclamos_web where consorcio = p.consorcio and unidad = p.unidad
                           order by creado desc limit 20) r), '[]'::jsonb);
end;
$$;
revoke all on function mis_reclamos(text) from public;
grant execute on function mis_reclamos(text) to anon;

-- Para la app: reclamos nuevos (solo con la clave de administrador) ------------------
create or replace function reclamos_nuevos(p_clave text)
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
  return coalesce((select jsonb_agg(to_jsonb(r) - 'importado' order by r.id)
                     from reclamos_web r where not r.importado), '[]'::jsonb);
end;
$$;
revoke all on function reclamos_nuevos(text) from public;
grant execute on function reclamos_nuevos(text) to anon;

create or replace function reclamos_marcar(p_clave text, p_ids bigint[])
returns void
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
  update reclamos_web set importado = true where id = any(p_ids);
  delete from reclamos_web where importado and creado < now() - interval '180 days';
end;
$$;
revoke all on function reclamos_marcar(text, bigint[]) from public;
grant execute on function reclamos_marcar(text, bigint[]) to anon;
