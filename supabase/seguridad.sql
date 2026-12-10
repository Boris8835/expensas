-- SEGURIDAD de la página de propietarios. Ejecutar UNA vez en Supabase:
-- SQL Editor > New query > pegar todo > Run. (Se puede volver a ejecutar sin problema.)
-- Hace dos cosas:
--  1) Los códigos VENCEN a los 60 días de la última publicación (cada vez que publicás desde la app se renuevan).
--  2) Bloquea 15 minutos a quien se equivoque 10 veces de código (por dirección de internet).
create extension if not exists pgcrypto;

-- 1) Vencimiento ------------------------------------------------------------
alter table propietarios add column if not exists vence timestamptz;
update propietarios set vence = now() + interval '60 days' where vence is null;

create or replace function propietarios_vigencia() returns trigger
language plpgsql as $$
begin
  new.vence := now() + interval '60 days';
  return new;
end;
$$;
drop trigger if exists propietarios_vigencia_t on propietarios;
create trigger propietarios_vigencia_t before insert or update on propietarios
  for each row execute function propietarios_vigencia();

-- 2) Bloqueo por intentos fallidos -------------------------------------------
create table if not exists intentos_fallidos (
  ip text not null,
  momento timestamptz not null default now()
);
create index if not exists intentos_fallidos_ip_idx on intentos_fallidos (ip, momento);
alter table intentos_fallidos enable row level security;
revoke all on intentos_fallidos from anon, authenticated;

create or replace function ip_cliente() returns text
language sql stable as $$
  select coalesce(nullif(trim(split_part(
           coalesce((nullif(current_setting('request.headers', true), '')::json)->>'x-forwarded-for', ''), ',', 1)), ''),
         'desconocida');
$$;

-- Ver expensas: solo con código vigente y sin bloqueo --------------------------
create or replace function ver_expensas(p_codigo text)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  p propietarios%rowtype;
  v_ip text := ip_cliente();
  n int;
begin
  select count(*) into n from intentos_fallidos
   where ip = v_ip and momento > now() - interval '15 minutes';
  if n >= 10 then
    perform pg_sleep(2);
    return null;
  end if;

  select * into p from propietarios
   where codigo_hash = encode(digest(upper(trim(p_codigo)), 'sha256'), 'hex')
     and (vence is null or vence > now());
  if not found then
    insert into intentos_fallidos (ip) values (v_ip);
    delete from intentos_fallidos where momento < now() - interval '1 day';
    perform pg_sleep(1);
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

-- Ver foto de una factura: mismas reglas ------------------------------------------
create or replace function ver_foto(p_codigo text, p_ref text)
returns text
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  p propietarios%rowtype;
  r text;
  v_ip text := ip_cliente();
  n int;
begin
  select count(*) into n from intentos_fallidos
   where ip = v_ip and momento > now() - interval '15 minutes';
  if n >= 10 then
    perform pg_sleep(2);
    return null;
  end if;
  select * into p from propietarios
   where codigo_hash = encode(digest(upper(trim(p_codigo)), 'sha256'), 'hex')
     and (vence is null or vence > now());
  if not found then
    insert into intentos_fallidos (ip) values (v_ip);
    perform pg_sleep(1);
    return null;
  end if;
  select foto into r from factura_fotos where consorcio = p.consorcio and ref = p_ref;
  return r;
end;
$$;
revoke all on function ver_foto(text, text) from public;
grant execute on function ver_foto(text, text) to anon;
