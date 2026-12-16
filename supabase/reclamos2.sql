-- RESPUESTAS en los reclamos (administrador <-> propietario). Ejecutar UNA vez en Supabase, DESPUÉS de reclamos.sql.
alter table reclamos_web add column if not exists estado text not null default 'Abierto';

create table if not exists reclamos_msgs (
  id bigint generated always as identity primary key,
  reclamo_id bigint not null references reclamos_web(id) on delete cascade,
  autor text not null,            -- 'Administración' o 'Vecino'
  texto text not null,
  creado timestamptz not null default now(),
  importado boolean not null default false
);
create index if not exists reclamos_msgs_idx on reclamos_msgs (reclamo_id, creado);
alter table reclamos_msgs enable row level security;
revoke all on reclamos_msgs from anon, authenticated;

-- El propietario ve sus reclamos con estado y conversación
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
  return coalesce((select jsonb_agg(jsonb_build_object(
            'id', r.id, 'creado', r.creado, 'soy', r.soy, 'nombre', r.nombre, 'tipo', r.tipo,
            'detalle', r.detalle, 'estado', r.estado,
            'mensajes', coalesce((select jsonb_agg(jsonb_build_object('autor', m.autor, 'texto', m.texto, 'creado', m.creado)
                                                   order by m.creado, m.id)
                                    from reclamos_msgs m where m.reclamo_id = r.id), '[]'::jsonb))
            order by r.creado desc)
          from (select * from reclamos_web where consorcio = p.consorcio and unidad = p.unidad
                order by creado desc limit 20) r), '[]'::jsonb);
end;
$$;
revoke all on function mis_reclamos(text) from public;
grant execute on function mis_reclamos(text) to anon;

-- El propietario (o inquilino) responde dentro de su reclamo
create or replace function responder_reclamo(p_codigo text, p_id bigint, p_texto text)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  p propietarios%rowtype;
  v_txt text := left(trim(coalesce(p_texto, '')), 2000);
begin
  select * into p from propietarios
   where codigo_hash = encode(digest(upper(trim(p_codigo)), 'sha256'), 'hex')
     and (to_jsonb(propietarios)->>'vence' is null or (to_jsonb(propietarios)->>'vence')::timestamptz > now());
  if not found then
    perform pg_sleep(1);
    return jsonb_build_object('ok', false, 'error', 'codigo');
  end if;
  if length(v_txt) < 2 then
    return jsonb_build_object('ok', false, 'error', 'datos');
  end if;
  if not exists (select 1 from reclamos_web where id = p_id and consorcio = p.consorcio and unidad = p.unidad) then
    return jsonb_build_object('ok', false, 'error', 'reclamo');
  end if;
  if (select count(*) from reclamos_msgs m join reclamos_web r on r.id = m.reclamo_id
       where r.consorcio = p.consorcio and r.unidad = p.unidad and m.autor = 'Vecino'
         and m.creado > now() - interval '1 day') >= 20 then
    return jsonb_build_object('ok', false, 'error', 'limite');
  end if;
  insert into reclamos_msgs (reclamo_id, autor, texto) values (p_id, 'Vecino', v_txt);
  return jsonb_build_object('ok', true);
end;
$$;
revoke all on function responder_reclamo(text, bigint, text) from public;
grant execute on function responder_reclamo(text, bigint, text) to anon;

-- Para la app: respuestas nuevas de los vecinos
create or replace function respuestas_nuevas(p_clave text)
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
  return coalesce((select jsonb_agg(jsonb_build_object('id', m.id, 'reclamo_id', m.reclamo_id, 'texto', m.texto, 'creado', m.creado)
                                    order by m.id)
                     from reclamos_msgs m where m.autor = 'Vecino' and not m.importado), '[]'::jsonb);
end;
$$;
revoke all on function respuestas_nuevas(text) from public;
grant execute on function respuestas_nuevas(text) to anon;

create or replace function respuestas_marcar(p_clave text, p_ids bigint[])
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
  update reclamos_msgs set importado = true where id = any(p_ids);
end;
$$;
revoke all on function respuestas_marcar(text, bigint[]) from public;
grant execute on function respuestas_marcar(text, bigint[]) to anon;

-- Para la app: publica el estado y las respuestas del administrador (se puede repetir sin duplicar)
-- p_datos = [{"id":1,"estado":"En gestión","mensajes":[{"texto":"...","creado":"2026-12-14T21:00:00Z"}]}]
create or replace function reclamos_sync(p_clave text, p_datos jsonb)
returns void
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  it jsonb;
  m jsonb;
  v_id bigint;
begin
  if not exists (select 1 from admin_claves
                  where hash = encode(digest(trim(coalesce(p_clave, '')), 'sha256'), 'hex')) then
    perform pg_sleep(2);
    raise exception 'Clave de administrador incorrecta' using errcode = '28000';
  end if;
  for it in select * from jsonb_array_elements(coalesce(p_datos, '[]'::jsonb)) loop
    v_id := (it->>'id')::bigint;
    if not exists (select 1 from reclamos_web where id = v_id) then continue; end if;
    update reclamos_web set estado = case when it->>'estado' in ('Abierto','En gestión','Resuelto') then it->>'estado' else estado end
     where id = v_id;
    delete from reclamos_msgs where reclamo_id = v_id and autor = 'Administración';
    for m in select * from jsonb_array_elements(coalesce(it->'mensajes', '[]'::jsonb)) loop
      insert into reclamos_msgs (reclamo_id, autor, texto, creado, importado)
      values (v_id, 'Administración', left(coalesce(m->>'texto', ''), 2000),
              coalesce((m->>'creado')::timestamptz, now()), true);
    end loop;
  end loop;
end;
$$;
revoke all on function reclamos_sync(text, jsonb) from public;
grant execute on function reclamos_sync(text, jsonb) to anon;

-- Borrar reclamos (solo con la clave de administrador)
create or replace function reclamos_borrar(p_clave text, p_ids bigint[])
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
  delete from reclamos_web where id = any(p_ids);
end;
$$;
revoke all on function reclamos_borrar(text, bigint[]) from public;
grant execute on function reclamos_borrar(text, bigint[]) to anon;
