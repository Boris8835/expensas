-- Ejecutar UNA vez en Supabase: SQL Editor > New query > pegar todo > Run
create extension if not exists pgcrypto;

create table if not exists consorcios (
  nombre text primary key
);

create table if not exists propietarios (
  consorcio text not null references consorcios(nombre) on delete cascade,
  unidad text not null,
  nombre text not null,
  codigo_hash text not null unique,   -- el código NO se guarda: solo su huella (SHA-256)
  primary key (consorcio, unidad)
);

create table if not exists expensas (
  consorcio text not null, unidad text not null, periodo text not null,  -- periodo = 'AAAA-MM'
  monto numeric not null default 0,
  vencimiento date,
  pagado numeric not null default 0,
  fecha_pago date,
  recibo text,
  primary key (consorcio, unidad, periodo),
  foreign key (consorcio, unidad) references propietarios(consorcio, unidad) on delete cascade
);

create table if not exists deudas (
  consorcio text not null, unidad text not null, concepto text not null,
  monto numeric not null default 0,
  periodo_origen text,
  primary key (consorcio, unidad, concepto),
  foreign key (consorcio, unidad) references propietarios(consorcio, unidad) on delete cascade
);

create table if not exists fondos (
  consorcio text not null references consorcios(nombre) on delete cascade,
  periodo text not null,
  saldo_inicial numeric not null default 0,
  expensas_ordinarias numeric not null default 0,
  deudas_convenios numeric not null default 0,
  fondo_reserva numeric not null default 0,
  resultado numeric,                  -- opcional: si lo mandás, la página lo muestra tal cual
  primary key (consorcio, periodo)
);

create table if not exists facturas (
  id bigint generated always as identity primary key,
  consorcio text not null references consorcios(nombre) on delete cascade,
  periodo text not null,
  rubro text, tipo text, numero text, proveedor text,
  monto numeric not null default 0,
  url text                            -- opcional: link a la foto/PDF de la factura
);

-- Seguridad: nadie puede leer las tablas directamente desde la página.
alter table consorcios    enable row level security;
alter table propietarios  enable row level security;
alter table expensas      enable row level security;
alter table deudas        enable row level security;
alter table fondos        enable row level security;
alter table facturas      enable row level security;
revoke all on consorcios, propietarios, expensas, deudas, fondos, facturas from anon, authenticated;

-- Única puerta de entrada pública: dado un código, devuelve SOLO los datos de ese propietario
-- y los movimientos de su consorcio.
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
