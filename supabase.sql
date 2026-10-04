-- BRADEM - SQL unico para Supabase
-- Ejecutar completo en Supabase SQL Editor.
-- Incluye tablas, migraciones, RLS, realtime y datos iniciales.

create extension if not exists "pgcrypto";

-- 1) Tablas
create table if not exists bw_roles (
  id integer generated always as identity primary key,
  email text not null unique,
  rol text not null check (rol in ('admin','empleado'))
);

create table if not exists bw_bonos (
  id integer primary key,
  name text,
  descripcion text,
  porc numeric default 0,
  tipo text default 'porcentaje' check (tipo in ('porcentaje','fijo')),
  valor numeric default 0
);

create table if not exists bw_config (
  key text primary key,
  value numeric default 0
);

create table if not exists bw_meses (
  mes text not null,
  email text not null,
  anio integer not null default 2026,
  hrs_oficina numeric default 0,
  hrs_evento numeric default 0,
  gastos numeric default 0,
  adelantos numeric default 0,
  dias jsonb default '[]'::jsonb,
  bonos_sel jsonb default '[]'::jsonb,
  tarifa_oficina numeric default 7000,
  tarifa_evento numeric default 7000,
  primary key (email, anio, mes)
);

create table if not exists bw_solicitudes (
  id uuid default gen_random_uuid() primary key,
  empleado_email text not null,
  anio integer not null default 2026,
  mes text not null,
  fecha text not null,
  dia text not null,
  tipo text not null,
  hora_inicio text default '',
  hora_fin text default '',
  horas numeric not null,
  descripcion text default '',
  gastos numeric default 0,
  det_gastos text default '',
  adelanto numeric default 0,
  estado text default 'pendiente',
  created_at timestamptz default now()
);

create table if not exists bw_sueldos (
  id uuid default gen_random_uuid() primary key,
  email text not null,
  anio integer not null default 2026,
  mes text not null,
  fecha_pago date not null default current_date,
  monto numeric not null check (monto > 0),
  metodo text not null default 'transferencia',
  estado text not null default 'parcial',
  nota text default '',
  created_by text default auth.email(),
  created_at timestamptz default now()
);

create table if not exists bw_audit_log (
  id bigint generated always as identity primary key,
  changed_at timestamptz not null default now(),
  changed_by text not null default 'desconocido',
  table_name text not null,
  operation text not null check (operation in ('INSERT','UPDATE','DELETE')),
  record_key text,
  old_data jsonb,
  new_data jsonb
);

create index if not exists bw_audit_log_changed_at_idx on bw_audit_log (changed_at desc);

-- Borrar logs: descomenta y ejecuta esta linea manualmente cuando quieras vaciar el historial.
-- delete from public.bw_audit_log;

create table if not exists bw_backup_snapshots (
  id bigint generated always as identity primary key,
  snapshot_date date not null unique default current_date,
  created_at timestamptz not null default now(),
  payload jsonb not null
);

-- 2) Migraciones idempotentes
insert into bw_config (key, value) values
  ('tarifa_oficina', 7000),
  ('tarifa_evento', 7000),
  ('porc_extra', 50)
on conflict (key) do nothing;

alter table bw_roles add column if not exists email text;
alter table bw_roles add column if not exists rol text;
create unique index if not exists bw_roles_email_unique_idx on bw_roles (email);

alter table bw_meses add column if not exists email text;
alter table bw_meses add column if not exists anio integer;
update bw_meses set anio = 2026 where anio is null;
alter table bw_meses alter column anio set default 2026;
alter table bw_meses alter column anio set not null;
alter table bw_meses drop constraint if exists bw_meses_pkey;
alter table bw_meses add constraint bw_meses_pkey primary key (email, anio, mes);
alter table bw_meses add column if not exists tarifa_oficina numeric default 7000;
alter table bw_meses add column if not exists tarifa_evento numeric default 7000;

alter table bw_bonos add column if not exists tipo text default 'porcentaje';
alter table bw_bonos add column if not exists valor numeric default 0;
alter table bw_bonos drop constraint if exists bw_bonos_tipo_check;
update bw_bonos set valor = coalesce(valor, porc, 0), tipo = coalesce(tipo, 'porcentaje');
alter table bw_bonos add constraint bw_bonos_tipo_check check (tipo in ('porcentaje','fijo'));

alter table bw_solicitudes add column if not exists hora_inicio text default '';
alter table bw_solicitudes add column if not exists hora_fin text default '';
alter table bw_solicitudes add column if not exists anio integer;
update bw_solicitudes set anio = 2026 where anio is null;
alter table bw_solicitudes alter column anio set default 2026;
alter table bw_solicitudes alter column anio set not null;
create index if not exists bw_solicitudes_anio_idx on bw_solicitudes (anio);

-- Normaliza campos opcionales heredados y valida solicitudes nuevas.
update bw_solicitudes set gastos = 0 where gastos is null;
update bw_solicitudes set adelanto = 0 where adelanto is null;
update bw_solicitudes
set estado = 'pendiente'
where estado is null or estado not in ('pendiente', 'aprobada', 'rechazada');
alter table bw_solicitudes
  alter column gastos set default 0,
  alter column gastos set not null,
  alter column adelanto set default 0,
  alter column adelanto set not null,
  alter column estado set default 'pendiente',
  alter column estado set not null;

-- Valida fecha DD/MM/YYYY y que coincidan el mes, año y día de semana enviados.
create or replace function public.bw_solicitud_fecha_valida(
  p_fecha text,
  p_dia text,
  p_mes text,
  p_anio integer
)
returns boolean
language plpgsql
immutable
set search_path = pg_catalog
as $$
declare
  v_fecha date;
  v_mes integer;
  v_dia text;
begin
  if p_anio is null or p_anio < 2025 or p_anio > 2100 then return false; end if;
  if coalesce(p_fecha, '') !~ '^[0-9]{2}/[0-9]{2}/[0-9]{4}$' then return false; end if;

  v_mes := case p_mes
    when 'Enero' then 1 when 'Febrero' then 2 when 'Marzo' then 3
    when 'Abril' then 4 when 'Mayo' then 5 when 'Junio' then 6
    when 'Julio' then 7 when 'Agosto' then 8 when 'Septiembre' then 9
    when 'Octubre' then 10 when 'Noviembre' then 11 when 'Diciembre' then 12
    else null
  end;
  if v_mes is null then return false; end if;

  v_fecha := make_date(
    substring(p_fecha from 7 for 4)::integer,
    substring(p_fecha from 4 for 2)::integer,
    substring(p_fecha from 1 for 2)::integer
  );
  v_dia := case extract(dow from v_fecha)::integer
    when 0 then 'DOM' when 1 then 'LUN' when 2 then 'MAR' when 3 then 'MIÉ'
    when 4 then 'JUE' when 5 then 'VIE' when 6 then 'SÁB'
  end;

  return extract(year from v_fecha)::integer = p_anio
    and extract(month from v_fecha)::integer = v_mes
    and coalesce(p_dia, '') = v_dia;
exception when others then
  return false;
end;
$$;

alter table bw_solicitudes drop constraint if exists bw_solicitudes_horas_nonnegative;
alter table bw_solicitudes add constraint bw_solicitudes_horas_nonnegative check (horas >= 0) not valid;
alter table bw_solicitudes drop constraint if exists bw_solicitudes_gastos_nonnegative;
alter table bw_solicitudes add constraint bw_solicitudes_gastos_nonnegative check (gastos >= 0) not valid;
alter table bw_solicitudes drop constraint if exists bw_solicitudes_adelanto_nonnegative;
alter table bw_solicitudes add constraint bw_solicitudes_adelanto_nonnegative check (adelanto >= 0) not valid;
alter table bw_solicitudes drop constraint if exists bw_solicitudes_horas_max_24;
alter table bw_solicitudes add constraint bw_solicitudes_horas_max_24 check (horas <= 24) not valid;
alter table bw_solicitudes drop constraint if exists bw_solicitudes_gastos_max;
alter table bw_solicitudes add constraint bw_solicitudes_gastos_max check (gastos <= 1000000000) not valid;
alter table bw_solicitudes drop constraint if exists bw_solicitudes_adelanto_max;
alter table bw_solicitudes add constraint bw_solicitudes_adelanto_max check (adelanto <= 1000000000) not valid;
alter table bw_solicitudes drop constraint if exists bw_solicitudes_tipo_valid;
alter table bw_solicitudes add constraint bw_solicitudes_tipo_valid check (tipo in ('Oficina', 'Evento')) not valid;
alter table bw_solicitudes drop constraint if exists bw_solicitudes_estado_valid;
alter table bw_solicitudes add constraint bw_solicitudes_estado_valid check (estado in ('pendiente', 'aprobada', 'rechazada')) not valid;
alter table bw_solicitudes drop constraint if exists bw_solicitudes_periodo_fecha_valid;
alter table bw_solicitudes add constraint bw_solicitudes_periodo_fecha_valid
  check (public.bw_solicitud_fecha_valida(fecha, dia, mes, anio)) not valid;
alter table bw_solicitudes drop constraint if exists bw_solicitudes_text_lengths_valid;
alter table bw_solicitudes add constraint bw_solicitudes_text_lengths_valid
  check (char_length(coalesce(descripcion, '')) <= 1000 and char_length(coalesce(det_gastos, '')) <= 1000) not valid;
alter table bw_solicitudes drop constraint if exists bw_solicitudes_times_valid;
alter table bw_solicitudes add constraint bw_solicitudes_times_valid
  check (
    (hora_inicio = '' or hora_inicio ~ '^([01][0-9]|2[0-3]):[0-5][0-9]$')
    and (hora_fin = '' or hora_fin ~ '^([01][0-9]|2[0-3]):[0-5][0-9]$')
  ) not valid;

alter table bw_sueldos add column if not exists metodo text default 'transferencia';
alter table bw_sueldos add column if not exists estado text default 'parcial';
alter table bw_sueldos add column if not exists nota text default '';
alter table bw_sueldos add column if not exists created_by text default auth.email();
alter table bw_sueldos add column if not exists anio integer;
update bw_sueldos set anio = 2026 where anio is null;
alter table bw_sueldos alter column anio set default 2026;
alter table bw_sueldos alter column anio set not null;
create index if not exists bw_sueldos_email_anio_mes_idx on bw_sueldos (email, anio, mes);
alter table bw_sueldos alter column estado set default 'parcial';
update bw_sueldos
set metodo = 'transferencia'
where metodo is null
   or metodo not in ('efectivo','transferencia','mercado_pago','otro');
alter table bw_sueldos drop constraint if exists bw_sueldos_metodo_check;
alter table bw_sueldos add constraint bw_sueldos_metodo_check check (metodo in ('efectivo','transferencia','mercado_pago','otro'));
alter table bw_sueldos drop constraint if exists bw_sueldos_estado_check;
do $$
declare
  con record;
begin
  for con in
    select c.conname
    from pg_constraint c
    join pg_class t on t.oid = c.conrelid
    join pg_namespace n on n.oid = t.relnamespace
    where n.nspname = 'public'
      and t.relname = 'bw_sueldos'
      and c.contype = 'c'
      and pg_get_constraintdef(c.oid) ilike '%estado%'
  loop
    execute format('alter table public.bw_sueldos drop constraint if exists %I', con.conname);
  end loop;
end $$;
update bw_sueldos
set estado = 'parcial'
where estado is null
   or estado not in ('parcial','completo','falta_pagar');
alter table bw_sueldos add constraint bw_sueldos_estado_check check (estado in ('parcial','completo','falta_pagar'));

-- Historial de cambios y copias diarias (la copia JSON también se puede descargar desde Configuración).
-- Aprobación atómica: actualiza el mes y consume la solicitud en una sola transacción.
create or replace function bw_approve_solicitud(p_solicitud_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_solicitud public.bw_solicitudes%rowtype;
  v_mes public.bw_meses%rowtype;
  v_guardado public.bw_meses%rowtype;
  v_dias jsonb;
  v_nuevo_dia jsonb;
  v_anterior jsonb;
  v_item record;
  v_encontrado boolean := false;
  v_tiene_horas boolean;
  v_bono_explicito boolean := false;
  v_bono_id text := '';
  v_detalle text;
  v_bono_domingo text := '';
  v_horas_oficina numeric := 0;
  v_horas_evento numeric := 0;
  v_gastos numeric := 0;
  v_adelantos numeric := 0;
  v_tarifa_oficina numeric := 7000;
  v_tarifa_evento numeric := 7000;
begin
  if not exists (
    select 1 from public.bw_roles
    where lower(email) = lower(auth.email()) and rol = 'admin'
  ) then
    raise exception 'Solo un administrador puede aprobar solicitudes.' using errcode = '42501';
  end if;

  select * into v_solicitud
  from public.bw_solicitudes
  where id = p_solicitud_id and estado = 'pendiente'
  for update;
  if not found then
    raise exception 'La solicitud no existe o ya fue procesada.' using errcode = 'P0002';
  end if;

  -- Revalida al aprobar para proteger también registros antiguos insertados antes de estas reglas.
  if not public.bw_solicitud_fecha_valida(
       v_solicitud.fecha, v_solicitud.dia, v_solicitud.mes, v_solicitud.anio
     )
     or v_solicitud.tipo not in ('Oficina', 'Evento')
     or coalesce(v_solicitud.horas, -1) not between 0 and 24
     or coalesce(v_solicitud.gastos, -1) not between 0 and 1000000000
     or coalesce(v_solicitud.adelanto, -1) not between 0 and 1000000000
     or char_length(coalesce(v_solicitud.descripcion, '')) > 1000
     or char_length(coalesce(v_solicitud.det_gastos, '')) > 1000
     or (coalesce(v_solicitud.hora_inicio, '') <> '' and v_solicitud.hora_inicio !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$')
     or (coalesce(v_solicitud.hora_fin, '') <> '' and v_solicitud.hora_fin !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$') then
    raise exception 'La solicitud tiene fecha o valores inválidos; no puede aprobarse.' using errcode = '22023';
  end if;

  -- Serializa aprobaciones concurrentes del mismo empleado y mes, incluso si la fila aún no existe.
  perform pg_advisory_xact_lock(hashtextextended(
    concat_ws(':', lower(v_solicitud.empleado_email), v_solicitud.anio, v_solicitud.mes), 0
  ));

  select * into v_mes
  from public.bw_meses
  where lower(email) = lower(v_solicitud.empleado_email)
    and anio = v_solicitud.anio and mes = v_solicitud.mes
  for update;
  if found then
    v_dias := case when jsonb_typeof(v_mes.dias) = 'array' then v_mes.dias else '[]'::jsonb end;
    v_tarifa_oficina := coalesce(v_mes.tarifa_oficina, 7000);
    v_tarifa_evento := coalesce(v_mes.tarifa_evento, 7000);
  else
    v_dias := '[]'::jsonb;
    select coalesce(max(value), 7000) into v_tarifa_oficina
    from public.bw_config where key = 'tarifa_oficina';
    select coalesce(max(value), 7000) into v_tarifa_evento
    from public.bw_config where key = 'tarifa_evento';
  end if;

  v_tiene_horas := coalesce(v_solicitud.horas, 0) > 0
    or (coalesce(v_solicitud.hora_inicio, '') <> '' and coalesce(v_solicitud.hora_fin, '') <> '');
  v_detalle := btrim(regexp_replace(coalesce(v_solicitud.det_gastos, ''),
    '\[\[BRADEM_BONO:[0-9]+\]\]', '', 'g'));
  if regexp_match(coalesce(v_solicitud.det_gastos, ''), '\[\[BRADEM_BONO:([0-9]+)\]\]') is not null then
    v_bono_explicito := true;
    v_bono_id := nullif((regexp_match(coalesce(v_solicitud.det_gastos, ''),
      '\[\[BRADEM_BONO:([0-9]+)\]\]'))[1], '0');
  elsif v_solicitud.dia = 'DOM' then
    select b.id::text into v_bono_domingo
    from public.bw_bonos b
    where translate(lower(coalesce(b.name, '') || ' ' || coalesce(b.descripcion, '')),
      'áéíóúüñ', 'aeiouun') like '%domingo%'
    order by b.id limit 1;
  end if;

  v_dias := '[]'::jsonb;
  for v_item in select value from jsonb_array_elements(
    case when jsonb_typeof(v_mes.dias) = 'array' then v_mes.dias else '[]'::jsonb end
  ) as items(value)
  loop
    if not v_encontrado and v_item.value->>'fecha' = v_solicitud.fecha then
      v_anterior := v_item.value;
      v_nuevo_dia := v_anterior || jsonb_build_object(
        'fecha', v_solicitud.fecha,
        'dia', v_solicitud.dia,
        'tipo', case when v_tiene_horas then v_solicitud.tipo else coalesce(nullif(v_anterior->>'tipo', ''), v_solicitud.tipo, '') end,
        'horaInicio', case when v_tiene_horas then coalesce(v_solicitud.hora_inicio, '') else coalesce(v_anterior->>'horaInicio', '') end,
        'horaFin', case when v_tiene_horas then coalesce(v_solicitud.hora_fin, '') else coalesce(v_anterior->>'horaFin', '') end,
        'horas', case when v_tiene_horas then coalesce(v_solicitud.horas, 0)::text else coalesce(nullif(v_anterior->>'horas', '0'), v_anterior->>'horas', '') end,
        'desc', coalesce(nullif(btrim(coalesce(v_solicitud.descripcion, '')), ''), v_anterior->>'desc', ''),
        'gastos', case when coalesce(v_solicitud.gastos, 0) > 0 then v_solicitud.gastos::text else coalesce(v_anterior->>'gastos', '0') end,
        'detGastos', coalesce(nullif(v_detalle, ''), v_anterior->>'detGastos', ''),
        'adelanto', case when coalesce(v_solicitud.adelanto, 0) > 0 then v_solicitud.adelanto::text else coalesce(v_anterior->>'adelanto', '0') end,
        'bono', case when v_bono_explicito then coalesce(v_bono_id, '')
          else coalesce(nullif(v_bono_domingo, ''), v_anterior->>'bono', '') end
      );
      v_encontrado := true;
      v_dias := v_dias || jsonb_build_array(v_nuevo_dia);
    else
      v_dias := v_dias || jsonb_build_array(v_item.value);
    end if;
  end loop;

  if not v_encontrado then
    v_nuevo_dia := jsonb_build_object(
      'fecha', v_solicitud.fecha,
      'dia', v_solicitud.dia,
      'tipo', v_solicitud.tipo,
      'horaInicio', case when v_tiene_horas then coalesce(v_solicitud.hora_inicio, '') else '' end,
      'horaFin', case when v_tiene_horas then coalesce(v_solicitud.hora_fin, '') else '' end,
      'horas', case when v_tiene_horas then coalesce(v_solicitud.horas, 0)::text else '' end,
      'desc', btrim(coalesce(v_solicitud.descripcion, '')),
      'gastos', coalesce(v_solicitud.gastos, 0)::text,
      'detGastos', v_detalle,
      'adelanto', coalesce(v_solicitud.adelanto, 0)::text,
      'bono', case when v_bono_explicito then coalesce(v_bono_id, '') else v_bono_domingo end
    );
    v_dias := v_dias || jsonb_build_array(v_nuevo_dia);
  end if;

  select coalesce(jsonb_agg(day order by day->>'fecha'), '[]'::jsonb) into v_dias
  from jsonb_array_elements(v_dias) as days(day);

  select
    coalesce(sum(case when day->>'tipo' = 'Oficina' then
      case when coalesce(day->>'horas', '') ~ '^-?[0-9]+(\.[0-9]+)?$' then (day->>'horas')::numeric else 0 end
      else 0 end), 0),
    coalesce(sum(case when day->>'tipo' = 'Evento' then
      case when coalesce(day->>'horas', '') ~ '^-?[0-9]+(\.[0-9]+)?$' then (day->>'horas')::numeric else 0 end
      else 0 end), 0),
    coalesce(sum(case when coalesce(day->>'gastos', '') ~ '^-?[0-9]+(\.[0-9]+)?$' then (day->>'gastos')::numeric else 0 end), 0),
    coalesce(sum(case when coalesce(day->>'adelanto', '') ~ '^-?[0-9]+(\.[0-9]+)?$' then (day->>'adelanto')::numeric else 0 end), 0)
  into v_horas_oficina, v_horas_evento, v_gastos, v_adelantos
  from jsonb_array_elements(v_dias) as days(day);

  insert into public.bw_meses
    (email, anio, mes, hrs_oficina, hrs_evento, gastos, adelantos, dias, tarifa_oficina, tarifa_evento)
  values
    (v_solicitud.empleado_email, v_solicitud.anio, v_solicitud.mes,
     v_horas_oficina, v_horas_evento, v_gastos, v_adelantos, v_dias,
     v_tarifa_oficina, v_tarifa_evento)
  on conflict (email, anio, mes) do update set
    hrs_oficina = excluded.hrs_oficina,
    hrs_evento = excluded.hrs_evento,
    gastos = excluded.gastos,
    adelantos = excluded.adelantos,
    dias = excluded.dias
  returning * into v_guardado;

  delete from public.bw_solicitudes where id = v_solicitud.id and estado = 'pendiente';
  if not found then
    raise exception 'No se pudo cerrar la solicitud; la aprobación fue revertida.';
  end if;
  return to_jsonb(v_guardado);
end;
$$;

revoke all on function bw_approve_solicitud(uuid) from public, anon;
grant execute on function bw_approve_solicitud(uuid) to authenticated;

create or replace function bw_log_row_change()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  before_row jsonb;
  after_row jsonb;
  row_data jsonb;
  row_key text;
begin
  before_row := case when tg_op = 'INSERT' then null else to_jsonb(old) end;
  after_row := case when tg_op = 'DELETE' then null else to_jsonb(new) end;
  row_data := coalesce(after_row, before_row);
  row_key := coalesce(
    row_data->>'id',
    case when row_data ? 'email' and row_data ? 'anio' and row_data ? 'mes'
      then concat_ws(':', row_data->>'email', row_data->>'anio', row_data->>'mes') end,
    row_data->>'email', row_data->>'key'
  );
  insert into public.bw_audit_log (changed_by, table_name, operation, record_key, old_data, new_data)
  values (coalesce(auth.email(), session_user), tg_table_name, tg_op, row_key, before_row, after_row);
  if tg_op = 'DELETE' then return old; end if;
  return new;
end;
$$;

drop trigger if exists bw_meses_audit on bw_meses;
create trigger bw_meses_audit after insert or update or delete on bw_meses
for each row execute function bw_log_row_change();
drop trigger if exists bw_solicitudes_audit on bw_solicitudes;
create trigger bw_solicitudes_audit after insert or update or delete on bw_solicitudes
for each row execute function bw_log_row_change();
drop trigger if exists bw_sueldos_audit on bw_sueldos;
create trigger bw_sueldos_audit after insert or update or delete on bw_sueldos
for each row execute function bw_log_row_change();
drop trigger if exists bw_roles_audit on bw_roles;
create trigger bw_roles_audit after insert or update or delete on bw_roles
for each row execute function bw_log_row_change();
drop trigger if exists bw_bonos_audit on bw_bonos;
create trigger bw_bonos_audit after insert or update or delete on bw_bonos
for each row execute function bw_log_row_change();
drop trigger if exists bw_config_audit on bw_config;
create trigger bw_config_audit after insert or update or delete on bw_config
for each row execute function bw_log_row_change();

create or replace function bw_create_daily_backup()
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  insert into public.bw_backup_snapshots (snapshot_date, payload)
  values (current_date, jsonb_build_object(
    'created_at', now(),
    'bw_roles', coalesce((select jsonb_agg(to_jsonb(t)) from public.bw_roles t), '[]'::jsonb),
    'bw_bonos', coalesce((select jsonb_agg(to_jsonb(t)) from public.bw_bonos t), '[]'::jsonb),
    'bw_config', coalesce((select jsonb_agg(to_jsonb(t)) from public.bw_config t), '[]'::jsonb),
    'bw_meses', coalesce((select jsonb_agg(to_jsonb(t)) from public.bw_meses t), '[]'::jsonb),
    'bw_solicitudes', coalesce((select jsonb_agg(to_jsonb(t)) from public.bw_solicitudes t), '[]'::jsonb),
    'bw_sueldos', coalesce((select jsonb_agg(to_jsonb(t)) from public.bw_sueldos t), '[]'::jsonb)
  ))
  on conflict (snapshot_date) do update
    set created_at = excluded.created_at, payload = excluded.payload;

  delete from public.bw_backup_snapshots
  where snapshot_date < (current_date - interval '2 months')::date;
  delete from public.bw_audit_log where changed_at < now() - interval '2 years';
end;
$$;

revoke all on function bw_log_row_change() from public, anon, authenticated;
revoke all on function bw_create_daily_backup() from public, anon, authenticated;
grant execute on function bw_log_row_change() to authenticated;

-- 3) RLS
alter table bw_roles enable row level security;
alter table bw_bonos enable row level security;
alter table bw_config enable row level security;
alter table bw_meses enable row level security;
alter table bw_solicitudes enable row level security;
alter table bw_sueldos enable row level security;
alter table bw_audit_log enable row level security;
alter table bw_backup_snapshots enable row level security;

drop policy if exists "admin select bw_audit_log" on bw_audit_log;
create policy "admin select bw_audit_log" on bw_audit_log for select to authenticated
  using (exists (select 1 from bw_roles where email = auth.email() and rol = 'admin'));
drop policy if exists "admin select bw_backup_snapshots" on bw_backup_snapshots;
create policy "admin select bw_backup_snapshots" on bw_backup_snapshots for select to authenticated
  using (exists (select 1 from bw_roles where email = auth.email() and rol = 'admin'));
revoke insert, update, delete, truncate, references, trigger on bw_audit_log from anon, authenticated;
revoke insert, update, delete, truncate, references, trigger on bw_backup_snapshots from anon, authenticated;
grant select on bw_audit_log, bw_backup_snapshots to authenticated;
grant usage, select on sequence bw_audit_log_id_seq, bw_backup_snapshots_id_seq to postgres;

drop policy if exists "authenticated can select bw_roles" on bw_roles;
create policy "authenticated can select bw_roles"
  on bw_roles for select to authenticated using (true);

drop policy if exists "authenticated can select bw_bonos" on bw_bonos;
create policy "authenticated can select bw_bonos"
  on bw_bonos for select to authenticated using (true);

drop policy if exists "admin manage bw_bonos" on bw_bonos;
create policy "admin manage bw_bonos"
  on bw_bonos for all to authenticated
  using (exists (select 1 from bw_roles where email = auth.email() and rol = 'admin'))
  with check (exists (select 1 from bw_roles where email = auth.email() and rol = 'admin'));

drop policy if exists "authenticated can select bw_config" on bw_config;
create policy "authenticated can select bw_config"
  on bw_config for select to authenticated using (true);

drop policy if exists "admin manage bw_config" on bw_config;
create policy "admin manage bw_config"
  on bw_config for all to authenticated
  using (exists (select 1 from bw_roles where email = auth.email() and rol = 'admin'))
  with check (exists (select 1 from bw_roles where email = auth.email() and rol = 'admin'));

-- Elimina políticas previas desconocidas para que no quede ningún permiso de escritura permisivo.
do $$
declare
  existing_policy record;
begin
  for existing_policy in
    select policyname from pg_policies
    where schemaname = 'public' and tablename = 'bw_meses'
  loop
    execute format('drop policy if exists %I on public.bw_meses', existing_policy.policyname);
  end loop;
end $$;

create policy "select own or admin bw_meses"
  on bw_meses for select to authenticated
  using (
    email = auth.email()
    or exists (select 1 from bw_roles where email = auth.email() and rol = 'admin')
  );

drop policy if exists "owner insert bw_meses" on bw_meses;
create policy "owner insert bw_meses"
  on bw_meses for insert to authenticated
  with check (
    exists (select 1 from bw_roles where email = auth.email() and rol = 'admin')
  );

drop policy if exists "owner update bw_meses" on bw_meses;
create policy "owner update bw_meses"
  on bw_meses for update to authenticated
  using (
    exists (select 1 from bw_roles where email = auth.email() and rol = 'admin')
  )
  with check (
    exists (select 1 from bw_roles where email = auth.email() and rol = 'admin')
  );

drop policy if exists "empleado insert" on bw_solicitudes;
create policy "empleado insert"
  on bw_solicitudes for insert to authenticated
  with check (empleado_email = auth.email() and estado = 'pendiente');

drop policy if exists "select solicitudes" on bw_solicitudes;
create policy "select solicitudes"
  on bw_solicitudes for select to authenticated
  using (
    empleado_email = auth.email()
    or exists (select 1 from bw_roles where email = auth.email() and rol = 'admin')
  );

drop policy if exists "admin update" on bw_solicitudes;
create policy "admin update"
  on bw_solicitudes for update to authenticated
  using (exists (select 1 from bw_roles where email = auth.email() and rol = 'admin'));

drop policy if exists "admin delete" on bw_solicitudes;
create policy "admin delete"
  on bw_solicitudes for delete to authenticated
  using (exists (select 1 from bw_roles where email = auth.email() and rol = 'admin'));

drop policy if exists "select sueldos" on bw_sueldos;
create policy "select sueldos"
  on bw_sueldos for select to authenticated
  using (
    email = auth.email()
    or exists (select 1 from bw_roles where email = auth.email() and rol = 'admin')
  );

drop policy if exists "insert sueldos" on bw_sueldos;
create policy "insert sueldos"
  on bw_sueldos for insert to authenticated
  with check (exists (select 1 from bw_roles where email = auth.email() and rol = 'admin'));

drop policy if exists "update sueldos" on bw_sueldos;
create policy "update sueldos"
  on bw_sueldos for update to authenticated
  using (exists (select 1 from bw_roles where email = auth.email() and rol = 'admin'))
  with check (exists (select 1 from bw_roles where email = auth.email() and rol = 'admin'));

drop policy if exists "delete sueldos" on bw_sueldos;
create policy "delete sueldos"
  on bw_sueldos for delete to authenticated
  using (exists (select 1 from bw_roles where email = auth.email() and rol = 'admin'));

-- 4) Realtime
alter table bw_meses replica identity full;
alter table bw_solicitudes replica identity full;
alter table bw_config replica identity full;
alter table bw_sueldos replica identity full;

do $$
declare
  tbl text;
begin
  if not exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    create publication supabase_realtime;
  end if;

  foreach tbl in array array['bw_meses', 'bw_solicitudes', 'bw_config', 'bw_sueldos']
  loop
    begin
      execute format('alter publication supabase_realtime add table %I', tbl);
    exception
      when duplicate_object then null;
      when undefined_table then null;
    end;
  end loop;
end $$;

-- 5) Datos iniciales
insert into bw_roles (email, rol) values
  ('bradem@gmail.com', 'admin'),
  ('neienowo@gmail.com', 'empleado')
on conflict (email) do update set rol = excluded.rol;

insert into bw_bonos (id, name, descripcion, porc, tipo, valor) values
  (1, 'Bono 1 - Presentismo', 'Sin ausencias en el mes', 10, 'porcentaje', 10),
  (2, 'Bono 2 - Evento Especial', 'Participacion en evento especial', 15, 'porcentaje', 15),
  (3, 'Bono 3 - Horas Extra', 'Superar 160 hrs en el mes', 20, 'porcentaje', 20),
  (4, 'Bono 4 - Productividad', 'Objetivos del mes cumplidos', 25, 'porcentaje', 25)
on conflict (id) do nothing;

-- Crea el primer respaldo y programa uno diario a las 07:00 UTC (04:00 Argentina).
select public.bw_create_daily_backup();

do $$
begin
  if to_regclass('cron.job') is not null then
    execute $schedule$
      select cron.unschedule(jobid)
      from cron.job
      where jobname = 'bradem-daily-backup'
    $schedule$;
    execute $schedule$
      select cron.schedule(
        'bradem-daily-backup',
        '0 7 * * *',
        'select public.bw_create_daily_backup();'
      )
    $schedule$;
  else
    raise notice 'Cron no esta habilitado. Activa pg_cron en Supabase Dashboard > Integrations > Cron y vuelve a ejecutar este SQL para programar copias diarias.';
  end if;
end $$;
