-- =====================================================================
-- Facturero — esquema de base de datos para Supabase
-- Pegar completo en: Supabase Dashboard > SQL Editor > New query > Run
-- Incluye todas las migraciones de supabase/migrations (hasta la 021): con este archivo alcanza.
-- Se puede ejecutar más de una vez: si la base ya está al día, no cambia nada; si es de una
-- versión anterior, la actualiza. Los datos iniciales se cargan una sola vez.
-- Al agregar una migración nueva, sumar acá también su versión final.
-- =====================================================================

-- ---------------------------------------------------------------------
-- Tipos
-- ---------------------------------------------------------------------
do $$ begin
  create type public.grupo_comprobante as enum ('FACTURADO', 'NO_FACTURADO');
exception when duplicate_object then null; end $$;

do $$ begin
  create type public.rol_usuario as enum ('admin', 'carga', 'gerente');
exception when duplicate_object then null; end $$;
alter type public.rol_usuario add value if not exists 'gerente';

-- ---------------------------------------------------------------------
-- Tablas
-- ---------------------------------------------------------------------
create table if not exists public.sucursales (
  id          uuid primary key default gen_random_uuid(),
  nombre      text not null unique check (length(trim(nombre)) > 0),
  created_at  timestamptz not null default now()
);

-- Un perfil por usuario de Supabase Auth.
--   rol 'carga' : solo puede cargar comprobantes en SU sucursal.
--   rol 'gerente': ve listado, totales y reportes de SU sucursal; carga solo en ella, no borra.
--   rol 'admin' : ve listado, totales, reportes y puede cargar en cualquier sucursal.
create table if not exists public.perfiles (
  id           uuid primary key references auth.users (id) on delete cascade,
  email        text,
  nombre       text,
  rol          public.rol_usuario not null default 'carga',
  sucursal_id  uuid references public.sucursales (id) on delete set null,
  created_at   timestamptz not null default now()
);

create table if not exists public.proveedores (
  id          uuid primary key default gen_random_uuid(),
  nombre      text not null check (length(trim(nombre)) > 0),
  cuit        text unique check (cuit is null or cuit ~ '^\d{2}-\d{8}-\d$'),
  created_by  uuid default auth.uid() references auth.users (id) on delete set null,
  created_at  timestamptz not null default now()
);

create table if not exists public.comprobantes (
  id            uuid primary key default gen_random_uuid(),
  sucursal_id   uuid not null references public.sucursales (id) on delete restrict,
  proveedor_id  uuid not null references public.proveedores (id) on delete restrict,
  grupo         public.grupo_comprobante not null,
  fecha         date not null default current_date,
  numero        text not null check (length(trim(numero)) > 0),
  monto         numeric(14,2) not null check (monto >= 0),
  iva21         numeric(14,2) not null default 0 check (iva21  >= 0),
  iva105        numeric(14,2) not null default 0 check (iva105 >= 0),
  iva27         numeric(14,2) not null default 0 check (iva27  >= 0),
  iva5          numeric(14,2) not null default 0 check (iva5   >= 0),
  iva25         numeric(14,2) not null default 0 check (iva25  >= 0),
  iibb          numeric(14,2) not null default 0 check (iibb   >= 0),
  notas         text,
  created_by    uuid default auth.uid() references auth.users (id) on delete set null,
  created_at    timestamptz not null default now(),
  -- Evita cargar dos veces el mismo comprobante del mismo proveedor
  constraint comprobantes_unico unique (proveedor_id, grupo, numero)
);

create index if not exists comprobantes_fecha_idx          on public.comprobantes (fecha);
create index if not exists comprobantes_sucursal_fecha_idx on public.comprobantes (sucursal_id, fecha);
create index if not exists comprobantes_proveedor_idx      on public.comprobantes (proveedor_id);
create index if not exists perfiles_sucursal_idx           on public.perfiles (sucursal_id);

-- ---------------------------------------------------------------------
-- Funciones auxiliares (security definer para no recursar en RLS)
-- ---------------------------------------------------------------------
create or replace function public.es_admin()
returns boolean
language sql stable security definer set search_path = ''
as $$
  select exists (
    select 1 from public.perfiles
    where id = auth.uid() and rol = 'admin'
  );
$$;

-- rol::text: así el script corre de una sola vez aunque 'gerente' recién se haya agregado al enum
create or replace function public.es_gerente()
returns boolean
language sql stable security definer set search_path = ''
as $$
  select exists (
    select 1 from public.perfiles
    where id = auth.uid() and rol::text = 'gerente'
  );
$$;

create or replace function public.mi_sucursal()
returns uuid
language sql stable security definer set search_path = ''
as $$
  select sucursal_id from public.perfiles where id = auth.uid();
$$;

-- Crea el perfil automáticamente cuando se da de alta un usuario en Auth
create or replace function public.handle_new_user()
returns trigger
language plpgsql security definer set search_path = ''
as $$
begin
  insert into public.perfiles (id, email)
  values (new.id, new.email)
  on conflict (id) do nothing;
  return new;
end;
$$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.handle_new_user();

-- Perfiles para usuarios que ya existían antes de crear la tabla (a los nuevos se lo crea el trigger)
insert into public.perfiles (id, email)
select id, email from auth.users
where not exists (select 1 from public.perfiles)
on conflict (id) do nothing;

-- ---------------------------------------------------------------------
-- Row Level Security
-- ---------------------------------------------------------------------
alter table public.sucursales   enable row level security;
alter table public.perfiles     enable row level security;
alter table public.proveedores  enable row level security;
alter table public.comprobantes enable row level security;

-- sucursales: todos los usuarios logueados las ven; solo admin las modifica
drop policy if exists sucursales_select on public.sucursales;
create policy sucursales_select on public.sucursales
  for select to authenticated using (true);

drop policy if exists sucursales_admin_write on public.sucursales;
create policy sucursales_admin_write on public.sucursales
  for all to authenticated
  using ((select public.es_admin())) with check ((select public.es_admin()));

-- perfiles: cada uno ve el suyo; admin ve y edita todos
drop policy if exists perfiles_select on public.perfiles;
create policy perfiles_select on public.perfiles
  for select to authenticated
  using (id = (select auth.uid()) or (select public.es_admin()));

drop policy if exists perfiles_admin_update on public.perfiles;
create policy perfiles_admin_update on public.perfiles
  for update to authenticated
  using ((select public.es_admin())) with check ((select public.es_admin()));

-- proveedores: todos ven y agregan; solo admin edita o borra
drop policy if exists proveedores_select on public.proveedores;
create policy proveedores_select on public.proveedores
  for select to authenticated using (true);

drop policy if exists proveedores_insert on public.proveedores;
create policy proveedores_insert on public.proveedores
  for insert to authenticated
  with check (created_by = (select auth.uid()));

drop policy if exists proveedores_admin_update on public.proveedores;
create policy proveedores_admin_update on public.proveedores
  for update to authenticated
  using ((select public.es_admin())) with check ((select public.es_admin()));

drop policy if exists proveedores_admin_delete on public.proveedores;
create policy proveedores_admin_delete on public.proveedores
  for delete to authenticated using ((select public.es_admin()));

-- comprobantes:
--   carga  -> INSERT en su propia sucursal; ve lo cargado hoy en su sucursal (no ve listado ni totales)
--   gerente-> ve, inserta, corrige y elimina solo en su sucursal
--   admin  -> todo
drop policy if exists comprobantes_admin_select on public.comprobantes;
create policy comprobantes_admin_select on public.comprobantes
  for select to authenticated using ((select public.es_admin()));

drop policy if exists comprobantes_gerente_select on public.comprobantes;
create policy comprobantes_gerente_select on public.comprobantes
  for select to authenticated
  using ((select public.es_gerente()) and sucursal_id = (select public.mi_sucursal()));

-- cualquier usuario ve lo que él mismo cargó HOY (hora Argentina): historial del día
drop policy if exists comprobantes_propios_hoy on public.comprobantes;
create policy comprobantes_propios_hoy on public.comprobantes
  for select to authenticated
  using (
    created_by = (select auth.uid())
    and created_at >= (date_trunc('day', now() at time zone 'America/Argentina/Buenos_Aires')
                       at time zone 'America/Argentina/Buenos_Aires')
  );

-- cualquier usuario ve lo que se cargó HOY en su sucursal: "Cargados hoy" compartido
drop policy if exists comprobantes_sucursal_hoy on public.comprobantes;
create policy comprobantes_sucursal_hoy on public.comprobantes
  for select to authenticated
  using (
    sucursal_id = (select public.mi_sucursal())
    and created_at >= (date_trunc('day', now() at time zone 'America/Argentina/Buenos_Aires')
                       at time zone 'America/Argentina/Buenos_Aires')
  );

drop policy if exists comprobantes_insert on public.comprobantes;
create policy comprobantes_insert on public.comprobantes
  for insert to authenticated
  with check (
    created_by = (select auth.uid())
    and ((select public.es_admin()) or sucursal_id = (select public.mi_sucursal()))
  );

drop policy if exists comprobantes_admin_update on public.comprobantes;
create policy comprobantes_admin_update on public.comprobantes
  for update to authenticated
  using ((select public.es_admin())) with check ((select public.es_admin()));

drop policy if exists comprobantes_admin_delete on public.comprobantes;
create policy comprobantes_admin_delete on public.comprobantes
  for delete to authenticated using ((select public.es_admin()));

drop policy if exists comprobantes_gerente_update on public.comprobantes;
create policy comprobantes_gerente_update on public.comprobantes
  for update to authenticated
  using ((select public.es_gerente()) and sucursal_id = (select public.mi_sucursal()))
  with check ((select public.es_gerente()) and sucursal_id = (select public.mi_sucursal()));

drop policy if exists comprobantes_gerente_delete on public.comprobantes;
create policy comprobantes_gerente_delete on public.comprobantes
  for delete to authenticated
  using ((select public.es_gerente()) and sucursal_id = (select public.mi_sucursal()));

-- ---------------------------------------------------------------------
-- Otros tributos y tasas (lista editable por el admin; montos en comprobantes.tributos)
-- ---------------------------------------------------------------------
create table if not exists public.tributos (
  id          uuid primary key default gen_random_uuid(),
  nombre      text not null unique check (length(trim(nombre)) > 0),
  activo      boolean not null default true,   -- "quitar" lo desactiva: los comprobantes viejos conservan el nombre
  orden       int not null default 0,
  created_at  timestamptz not null default now()
);

alter table public.tributos enable row level security;

drop policy if exists tributos_select on public.tributos;
create policy tributos_select on public.tributos
  for select to authenticated using (true);

drop policy if exists tributos_admin_write on public.tributos;
create policy tributos_admin_write on public.tributos
  for all to authenticated
  using ((select public.es_admin())) with check ((select public.es_admin()));

-- Montos por comprobante: objeto { id_tributo: número >= 0 }
create or replace function public.tributos_validos(j jsonb)
returns boolean
language sql immutable set search_path = ''
as $$
  select jsonb_typeof(j) = 'object'
     and coalesce((
       select bool_and(case when jsonb_typeof(value) = 'number'
                            then (value #>> '{}')::numeric >= 0 else false end)
       from jsonb_each(j)
     ), true);
$$;

alter table public.comprobantes
  add column if not exists tributos jsonb not null default '{}'::jsonb;

alter table public.comprobantes drop constraint if exists comprobantes_tributos_validos;
alter table public.comprobantes
  add constraint comprobantes_tributos_validos check (public.tributos_validos(tributos));

-- Valores iniciales, solo con la lista vacía (el admin los puede renombrar, quitar o sumar otros desde la app)
insert into public.tributos (nombre, orden)
select * from (values
  ('Tasa municipal', 1),
  ('Otros tributos', 2)
) v (nombre, orden)
where not exists (select 1 from public.tributos)
on conflict (nombre) do nothing;

-- ---------------------------------------------------------------------
-- Realtime: el listado se actualiza solo cuando hay cambios
-- (los eventos respetan RLS: admin recibe todos, gerente los de su sucursal)
-- ---------------------------------------------------------------------
do $$ begin
  alter publication supabase_realtime add table public.comprobantes;
exception when duplicate_object then null; end $$;

do $$ begin
  alter publication supabase_realtime add table public.proveedores;
exception when duplicate_object then null; end $$;

-- ---------------------------------------------------------------------
-- Datos iniciales (solo si todavía no hay sucursales)
-- ---------------------------------------------------------------------
insert into public.sucursales (nombre)
select * from (values
  ('Farmacia Argus 1'),
  ('Farmacia Argus 2')
) v (nombre)
where not exists (select 1 from public.sucursales)
on conflict (nombre) do nothing;

-- ---------------------------------------------------------------------
-- Detección de comprobantes duplicados (migración 005)
-- ---------------------------------------------------------------------
-- Número normalizado: con guion, punto de venta a 4 dígitos + número a 8; sin guion, solo dígitos.
create or replace function public.numero_norm(n text)
returns text
language plpgsql immutable set search_path = ''
as $$
declare
  pv  text;
  num text;
  d   text;
begin
  if n like '%-%' then
    pv  := regexp_replace(split_part(n, '-', 1), '\D', '', 'g');
    num := regexp_replace(substring(n from position('-' in n) + 1), '\D', '', 'g');
    d := (case when length(pv)  < 4 then lpad(pv, 4, '0')  else pv  end)
      || (case when length(num) < 8 then lpad(num, 8, '0') else num end);
  else
    d := regexp_replace(coalesce(n, ''), '\D', '', 'g');
  end if;
  d := ltrim(d, '0');
  return case when d = '' then coalesce(n, '') else d end;
end;
$$;

create index if not exists comprobantes_prov_numnorm_idx
  on public.comprobantes (proveedor_id, public.numero_norm(numero));

-- ---------------------------------------------------------------------
-- Notas de crédito (migración 006): tipo FACTURA suma, NOTA_CREDITO resta.
-- Los importes se guardan siempre en positivo; la app resta las notas de crédito.
-- ---------------------------------------------------------------------
alter table public.comprobantes
  add column if not exists tipo text not null default 'FACTURA';

alter table public.comprobantes drop constraint if exists comprobantes_tipo_valido;
alter table public.comprobantes
  add constraint comprobantes_tipo_valido check (tipo in ('FACTURA', 'NOTA_CREDITO'));

-- Número de la factura que afecta la nota de crédito (opcional)
alter table public.comprobantes
  add column if not exists factura_ref text;

-- Las notas de crédito tienen su propia numeración: el mismo número puede existir como factura
alter table public.comprobantes drop constraint if exists comprobantes_unico;
alter table public.comprobantes
  add constraint comprobantes_unico unique (proveedor_id, grupo, tipo, numero);

-- Comprobantes del mismo proveedor con el mismo número (para avisar al cargar).
-- security definer: el usuario de carga solo ve lo suyo del día, pero igual tiene que enterarse
-- si otro ya cargó ese comprobante. Devuelve lo mínimo para identificarlo.
-- (se borra y se crea porque la versión de la migración 005 devolvía otras columnas)
drop function if exists public.comprobantes_mismo_numero(uuid, text, uuid);
create function public.comprobantes_mismo_numero(p_proveedor uuid, p_numero text, p_excluir uuid default null)
returns table (id uuid, fecha date, monto numeric, grupo text, sucursal text, numero text, tipo text)
language sql stable security definer set search_path = ''
as $$
  select c.id, c.fecha, c.monto, c.grupo::text, s.nombre, c.numero, c.tipo
  from public.comprobantes c
  left join public.sucursales s on s.id = c.sucursal_id
  where (select auth.uid()) is not null
    and c.proveedor_id = p_proveedor
    and public.numero_norm(c.numero) = public.numero_norm(p_numero)
    and (p_excluir is null or c.id <> p_excluir)
  order by c.fecha desc
  limit 5;
$$;

revoke all on function public.comprobantes_mismo_numero(uuid, text, uuid) from public, anon;
grant execute on function public.comprobantes_mismo_numero(uuid, text, uuid) to authenticated;

-- ---------------------------------------------------------------------
-- CUIT siempre con guiones (migración 007): corrige los de bases anteriores y exige el formato
-- ---------------------------------------------------------------------
update public.proveedores
  set cuit = regexp_replace(cuit, '^(\d{2})-?(\d{8})-?(\d)$', '\1-\2-\3')
  where cuit ~ '^\d{2}-?\d{8}-?\d$' and cuit !~ '^\d{2}-\d{8}-\d$';

alter table public.proveedores drop constraint if exists proveedores_cuit_check;
alter table public.proveedores
  add constraint proveedores_cuit_check check (cuit is null or cuit ~ '^\d{2}-\d{8}-\d$');

-- ---------------------------------------------------------------------
-- Fecha no posterior a hoy y sigla de quien cargó (migración 010)
-- ---------------------------------------------------------------------
-- Sigla de cada usuario: admin = AD; el resto, lo que va antes de la @ (a2@... = A2).
-- Se completa solo al crear la columna; para los usuarios nuevos, ver el final de este archivo.
do $$ begin
  if not exists (select 1 from information_schema.columns
                 where table_schema = 'public' and table_name = 'perfiles' and column_name = 'sigla') then
    alter table public.perfiles add column sigla text;
    update public.perfiles
      set sigla = case when rol::text = 'admin' then 'AD' else upper(split_part(email, '@', 1)) end;
  end if;
end $$;

-- Quién cargó cada comprobante. Lo ya cargado se completa solo al crear la columna:
-- después, cambiar una sigla no cambia lo cargado antes.
do $$ begin
  if not exists (select 1 from information_schema.columns
                 where table_schema = 'public' and table_name = 'comprobantes' and column_name = 'cargado_por') then
    alter table public.comprobantes add column cargado_por text;
    update public.comprobantes c set cargado_por = p.sigla
      from public.perfiles p where p.id = c.created_by;
  end if;
end $$;

-- Al restaurar una copia se conserva quién cargó cada comprobante; en una carga normal lo pone la base
create or replace function public.comprobantes_antes_de_guardar()
returns trigger
language plpgsql security definer set search_path = ''
as $$
begin
  if (tg_op = 'INSERT' or new.fecha is distinct from old.fecha)
     and new.fecha > (now() at time zone 'America/Argentina/Buenos_Aires')::date then
    raise exception 'La fecha no puede ser posterior a hoy.';
  end if;
  if tg_op = 'INSERT' then
    if not (coalesce(current_setting('facturero.restaurando', true), '') = '1' and new.cargado_por is not null) then
      new.cargado_por := (select p.sigla from public.perfiles p where p.id = auth.uid());
    end if;
  else
    new.cargado_por := old.cargado_por;   -- corregir no cambia quién lo cargó
  end if;
  return new;
end;
$$;

drop trigger if exists comprobantes_antes_de_guardar on public.comprobantes;
create trigger comprobantes_antes_de_guardar
  before insert or update on public.comprobantes
  for each row execute function public.comprobantes_antes_de_guardar();

-- ---------------------------------------------------------------------
-- Ventas: resumen por sucursal + día + punto de venta (migraciones 011, 012 y 013)
-- Vienen del PDF del Libro de IVA Ventas o de la carga manual. El gerente ve y carga solo su sucursal.
-- ---------------------------------------------------------------------
create table if not exists public.ventas_diarias (
  id             uuid primary key default gen_random_uuid(),
  sucursal_id    uuid not null references public.sucursales (id) on delete restrict,
  fecha          date not null,
  pv             text not null check (pv ~ '^\d{4,5}$'),
  lado           text not null check (lado in ('blanco', 'negro')),
  comprobantes   integer not null default 0,
  notas_credito  integer not null default 0,
  total          numeric(14,2) not null default 0,   -- ya con las notas de crédito restadas
  nc_total       numeric(14,2) not null default 0,   -- importe de las notas de crédito (negativo)
  neto           numeric(14,2) not null default 0,
  exento         numeric(14,2) not null default 0,
  percep         numeric(14,2) not null default 0,
  iva105         numeric(14,2) not null default 0,
  iva21          numeric(14,2) not null default 0,
  iva_otros      numeric(14,2) not null default 0,
  archivo        text,
  created_by     uuid default auth.uid() references auth.users (id) on delete set null,
  created_at     timestamptz not null default now(),
  constraint ventas_diarias_unico unique (sucursal_id, fecha, pv)
);
create index if not exists ventas_diarias_fecha_idx on public.ventas_diarias (fecha);

alter table public.ventas_diarias enable row level security;
drop policy if exists ventas_admin_all on public.ventas_diarias;
create policy ventas_admin_all on public.ventas_diarias
  for all to authenticated
  using ((select public.es_admin())) with check ((select public.es_admin()));

-- Punto de venta en blanco de cada sucursal (detecta sola la sucursal al subir el PDF).
-- Los valores iniciales se cargan solo al crear la columna.
do $$ begin
  if not exists (select 1 from information_schema.columns
                 where table_schema = 'public' and table_name = 'sucursales' and column_name = 'pv_blanco') then
    alter table public.sucursales add column pv_blanco text check (pv_blanco is null or pv_blanco ~ '^\d{4,5}$');
    update public.sucursales set pv_blanco = '0006' where nombre = 'Farmacia Argus 1';
    update public.sucursales set pv_blanco = '0007' where nombre = 'Farmacia Argus 2';
  end if;
end $$;

-- Filas manuales: pv = 'MANUAL', una para blanco y otra para negro del mismo día
alter table public.ventas_diarias add column if not exists origen text not null default 'pdf' check (origen in ('pdf', 'manual'));
alter table public.ventas_diarias drop constraint if exists ventas_diarias_pv_check;
alter table public.ventas_diarias add constraint ventas_diarias_pv_check check (pv ~ '^\d{4,5}$' or pv = 'MANUAL');
alter table public.ventas_diarias drop constraint if exists ventas_diarias_unico;
alter table public.ventas_diarias add constraint ventas_diarias_unico unique (sucursal_id, fecha, pv, lado);

-- El gerente ve, carga y borra ventas (del PDF o manuales) solo de su sucursal
drop policy if exists ventas_gerente_select on public.ventas_diarias;
create policy ventas_gerente_select on public.ventas_diarias
  for select to authenticated
  using ((select public.es_gerente()) and sucursal_id = (select public.mi_sucursal()));

drop policy if exists ventas_gerente_insert on public.ventas_diarias;
create policy ventas_gerente_insert on public.ventas_diarias
  for insert to authenticated
  with check ((select public.es_gerente()) and sucursal_id = (select public.mi_sucursal()));

drop policy if exists ventas_gerente_delete on public.ventas_diarias;
create policy ventas_gerente_delete on public.ventas_diarias
  for delete to authenticated
  using ((select public.es_gerente()) and sucursal_id = (select public.mi_sucursal()));

-- Guarda un libro de una vez: borra ese período de esa sucursal y carga las filas nuevas (todo o nada).
-- El administrador en cualquier sucursal, el gerente solo en la suya.
create or replace function public.guardar_ventas(p_sucursal uuid, p_desde date, p_hasta date, p_filas jsonb)
returns integer
language plpgsql security invoker set search_path = ''
as $$
declare n integer;
begin
  if not ((select public.es_admin()) or ((select public.es_gerente()) and p_sucursal = (select public.mi_sucursal()))) then
    raise exception 'Solo podés guardar ventas de tu sucursal.';
  end if;
  delete from public.ventas_diarias where sucursal_id = p_sucursal and fecha between p_desde and p_hasta;
  insert into public.ventas_diarias (sucursal_id, fecha, pv, lado, comprobantes, notas_credito, total, nc_total,
                                     neto, exento, percep, iva105, iva21, iva_otros, archivo)
  select p_sucursal, (f->>'fecha')::date, f->>'pv', f->>'lado', (f->>'comprobantes')::int, (f->>'notas_credito')::int,
         (f->>'total')::numeric, (f->>'nc_total')::numeric, (f->>'neto')::numeric, (f->>'exento')::numeric,
         (f->>'percep')::numeric, (f->>'iva105')::numeric, (f->>'iva21')::numeric, (f->>'iva_otros')::numeric, f->>'archivo'
  from jsonb_array_elements(p_filas) f
  where (f->>'fecha')::date between p_desde and p_hasta;
  get diagnostics n = row_count;
  return n;
end;
$$;
grant execute on function public.guardar_ventas(uuid, date, date, jsonb) to authenticated;

-- Carga manual de un día (reemplaza la carga manual anterior de ese día). Si el día ya vino del PDF, no se pisa.
create or replace function public.guardar_venta_manual(p_sucursal uuid, p_fecha date, p_blanco numeric, p_negro numeric, p_iva numeric)
returns void
language plpgsql security invoker set search_path = ''
as $$
begin
  if not ((select public.es_admin()) or ((select public.es_gerente()) and p_sucursal = (select public.mi_sucursal()))) then
    raise exception 'Solo podés cargar ventas de tu sucursal.';
  end if;
  if p_fecha > (now() at time zone 'America/Argentina/Buenos_Aires')::date then
    raise exception 'La fecha no puede ser posterior a hoy.';
  end if;
  if coalesce(p_blanco, 0) < 0 or coalesce(p_negro, 0) < 0 or coalesce(p_iva, 0) < 0 then
    raise exception 'Los importes no pueden ser negativos.';
  end if;
  if exists (select 1 from public.ventas_diarias where sucursal_id = p_sucursal and fecha = p_fecha and origen = 'pdf') then
    raise exception 'Ese día ya tiene ventas cargadas desde el PDF del sistema.';
  end if;
  delete from public.ventas_diarias where sucursal_id = p_sucursal and fecha = p_fecha and origen = 'manual';
  insert into public.ventas_diarias (sucursal_id, fecha, pv, lado, origen, comprobantes, total, iva21)
  values (p_sucursal, p_fecha, 'MANUAL', 'blanco', 'manual', 0, coalesce(p_blanco, 0), coalesce(p_iva, 0)),
         (p_sucursal, p_fecha, 'MANUAL', 'negro',  'manual', 0, coalesce(p_negro, 0), 0);
end;
$$;
grant execute on function public.guardar_venta_manual(uuid, date, numeric, numeric, numeric) to authenticated;

-- ---------------------------------------------------------------------
-- Gastos operativos (migraciones 014 a 017)
-- Cada importe es de una sucursal o general (sucursal_id vacío = compartido entre sucursales).
-- ---------------------------------------------------------------------
create table if not exists public.costos_fijos (
  id           uuid primary key default gen_random_uuid(),
  mes          date not null check (extract(day from mes) = 1),   -- primer día del mes
  sucursal_id  uuid references public.sucursales (id) on delete restrict,   -- null = general
  categoria    text not null check (length(trim(categoria)) > 0),
  concepto     text,
  monto        numeric(14,2) not null check (monto >= 0),
  created_by   uuid default auth.uid() references auth.users (id) on delete set null,
  created_at   timestamptz not null default now()
);
create index if not exists costos_fijos_mes_idx on public.costos_fijos (mes);

alter table public.costos_fijos enable row level security;
drop policy if exists costos_fijos_admin_all on public.costos_fijos;
create policy costos_fijos_admin_all on public.costos_fijos
  for all to authenticated
  using ((select public.es_admin())) with check ((select public.es_admin()));

-- Lista de conceptos (el administrador agrega, renombra, ordena o quita)
create table if not exists public.gastos_conceptos (
  id          uuid primary key default gen_random_uuid(),
  nombre      text not null unique check (length(trim(nombre)) > 0),
  activo      boolean not null default true,   -- "quitar" lo oculta de la grilla; los importes viejos se conservan
  orden       int not null default 0,
  created_at  timestamptz not null default now()
);

alter table public.gastos_conceptos enable row level security;
drop policy if exists gastos_conceptos_admin_all on public.gastos_conceptos;
create policy gastos_conceptos_admin_all on public.gastos_conceptos
  for all to authenticated
  using ((select public.es_admin())) with check ((select public.es_admin()));

-- Valores iniciales, solo con la lista vacía (así no vuelven los que se renombraron).
-- Lo que ya se haya cargado con otro nombre pasa a ser un concepto más.
insert into public.gastos_conceptos (nombre, orden)
select * from (values
  ('Alquiler', 1), ('Luz', 2), ('Impuesto Municipal', 3), ('Internet', 4), ('Plex', 5),
  ('CAPROSA', 6), ('Contador', 7), ('Limpieza', 8), ('Empleado', 9), ('Banco Macro', 10),
  ('Carga de saldo celu', 11), ('Monotributo', 12), ('Bolsas', 13), ('Colegio Farmacéutico', 14), ('Papel de la fiscal', 15)
) v (nombre, orden)
where not exists (select 1 from public.gastos_conceptos)
union all
select distinct categoria, 100 from public.costos_fijos
where not exists (select 1 from public.gastos_conceptos)
on conflict (nombre) do nothing;

-- Un importe por concepto + mes + sucursal: si había varios, se suman en uno
with g as (
  select (array_agg(id order by created_at))[1] as queda, sum(monto) as total, mes, sucursal_id, categoria
  from public.costos_fijos group by mes, sucursal_id, categoria having count(*) > 1
)
update public.costos_fijos c set monto = g.total from g where c.id = g.queda;

delete from public.costos_fijos c
using (
  select (array_agg(id order by created_at))[1] as queda, mes, sucursal_id, categoria
  from public.costos_fijos group by mes, sucursal_id, categoria having count(*) > 1
) g
where c.mes = g.mes and c.sucursal_id is not distinct from g.sucursal_id and c.categoria = g.categoria and c.id <> g.queda;

create unique index if not exists costos_fijos_unico
  on public.costos_fijos (mes, coalesce(sucursal_id, '00000000-0000-0000-0000-000000000000'::uuid), categoria);

-- Renombrar un concepto renombra también sus importes
create or replace function public.gastos_conceptos_renombrar()
returns trigger
language plpgsql security definer set search_path = ''
as $$
begin
  if new.nombre is distinct from old.nombre then
    update public.costos_fijos set categoria = new.nombre where categoria = old.nombre;
  end if;
  return new;
end;
$$;

drop trigger if exists gastos_conceptos_renombrar on public.gastos_conceptos;
create trigger gastos_conceptos_renombrar
  after update on public.gastos_conceptos
  for each row execute function public.gastos_conceptos_renombrar();

-- Lista de gastos: el gerente la lee
drop policy if exists gastos_conceptos_gerente_select on public.gastos_conceptos;
create policy gastos_conceptos_gerente_select on public.gastos_conceptos
  for select to authenticated using ((select public.es_gerente()));

-- Lista de gastos: el gerente agrega (entra activo)
drop policy if exists gastos_conceptos_gerente_insert on public.gastos_conceptos;
create policy gastos_conceptos_gerente_insert on public.gastos_conceptos
  for insert to authenticated
  with check ((select public.es_gerente()) and activo);

-- Importes de su sucursal: ver y cargar, no cambiar ni borrar
drop policy if exists costos_fijos_gerente_all on public.costos_fijos;
drop policy if exists costos_fijos_gerente_select on public.costos_fijos;
create policy costos_fijos_gerente_select on public.costos_fijos
  for select to authenticated
  using ((select public.es_gerente()) and sucursal_id = (select public.mi_sucursal()));
drop policy if exists costos_fijos_gerente_insert on public.costos_fijos;
create policy costos_fijos_gerente_insert on public.costos_fijos
  for insert to authenticated
  with check ((select public.es_gerente()) and sucursal_id = (select public.mi_sucursal()));

-- Guardar un importe: el administrador cambia o borra; el gerente solo carga lo que todavía no está
create or replace function public.guardar_gasto(p_mes date, p_sucursal uuid, p_categoria text, p_monto numeric)
returns void
language plpgsql security invoker set search_path = ''
as $$
declare v_mes date := date_trunc('month', p_mes)::date;
begin
  if coalesce(p_monto, 0) < 0 then raise exception 'El importe no puede ser negativo.'; end if;
  if (select public.es_admin()) then
    delete from public.costos_fijos
      where mes = v_mes and sucursal_id is not distinct from p_sucursal and categoria = p_categoria;
  elsif (select public.es_gerente()) and p_sucursal = (select public.mi_sucursal()) then
    if exists (select 1 from public.costos_fijos where mes = v_mes and sucursal_id = p_sucursal and categoria = p_categoria) then
      raise exception 'Ese gasto ya está cargado. Para cambiarlo, pedíselo al administrador.';
    end if;
  else
    raise exception 'Solo podés cargar gastos de tu sucursal.';
  end if;
  if coalesce(p_monto, 0) > 0 then
    insert into public.costos_fijos (mes, sucursal_id, categoria, monto)
    values (v_mes, p_sucursal, p_categoria, p_monto);
  end if;
end;
$$;
grant execute on function public.guardar_gasto(date, uuid, text, numeric) to authenticated;

-- Parte de los gastos generales que le toca a la sucursal del usuario, mes por mes:
-- lo que vendió la sucursal / lo que vendieron todas (si nadie vendió, partes iguales).
-- Devuelve solo los importes ya repartidos.
create or replace function public.mis_gastos_generales(p_desde date, p_hasta date)
returns table (mes date, monto numeric)
language sql stable security definer set search_path = ''
as $$
  with suc as (select public.mi_sucursal() as id),
  gen as (
    select c.mes, sum(c.monto) as total
    from public.costos_fijos c
    where c.sucursal_id is null
      and c.mes between date_trunc('month', p_desde)::date and date_trunc('month', p_hasta)::date
    group by c.mes
  ),
  vtas as (
    select date_trunc('month', v.fecha)::date as mes,
           coalesce(sum(v.total) filter (where v.sucursal_id = (select id from suc)), 0) as propia,
           sum(v.total) as todas
    from public.ventas_diarias v
    where v.fecha >= date_trunc('month', p_desde)::date
      and v.fecha < (date_trunc('month', p_hasta) + interval '1 month')::date
    group by 1
  )
  select g.mes,
         round(g.total * case when coalesce(v.todas, 0) > 0 then v.propia / v.todas
                              else 1.0 / greatest(1, (select count(*) from public.sucursales)) end, 2)
  from gen g left join vtas v on v.mes = g.mes
  where (select id from suc) is not null and (select public.es_gerente());
$$;
grant execute on function public.mis_gastos_generales(date, date) to authenticated;

-- ---------------------------------------------------------------------
-- Copia de respaldo y restauración (migraciones 018 y 020)
-- ---------------------------------------------------------------------
-- Todos los datos (sin usuarios ni contraseñas). Solo admin o la clave secreta del respaldo automático.
create or replace function public.respaldo_datos()
returns jsonb
language plpgsql stable security invoker set search_path = ''
as $$
begin
  if not ((select public.es_admin()) or (select auth.role()) = 'service_role') then
    raise exception 'Solo el administrador puede descargar la copia.';
  end if;
  return jsonb_build_object(
    'formato', 'facturero-respaldo-v1',
    'generado', now(),
    'sucursales',       (select coalesce(jsonb_agg(to_jsonb(t) order by t.nombre), '[]') from public.sucursales t),
    'proveedores',      (select coalesce(jsonb_agg(to_jsonb(t) order by t.nombre), '[]') from public.proveedores t),
    'tributos',         (select coalesce(jsonb_agg(to_jsonb(t) order by t.orden, t.nombre), '[]') from public.tributos t),
    'gastos_conceptos', (select coalesce(jsonb_agg(to_jsonb(t) order by t.orden, t.nombre), '[]') from public.gastos_conceptos t),
    'comprobantes',     (select coalesce(jsonb_agg(to_jsonb(t) order by t.fecha, t.created_at), '[]') from public.comprobantes t),
    'ventas_diarias',   (select coalesce(jsonb_agg(to_jsonb(t) order by t.fecha, t.pv, t.lado), '[]') from public.ventas_diarias t),
    'costos_fijos',     (select coalesce(jsonb_agg(to_jsonb(t) order by t.mes, t.categoria), '[]') from public.costos_fijos t)
  );
end;
$$;
revoke execute on function public.respaldo_datos() from public, anon;
grant execute on function public.respaldo_datos() to authenticated, service_role;

-- Restaurar. Sucursales, proveedores, tributos y gastos de la lista se reconocen por código
--    o por nombre (proveedores también por CUIT), así la copia sirve aunque la base sea otra.
create or replace function public.restaurar_respaldo(p jsonb, p_simular boolean default true)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  r jsonb;
  n_suc int; n_prov int; n_trib int; n_conc int; n_comp int; n_ven int; n_gas int;
begin
  if not (select public.es_admin()) then raise exception 'Solo el administrador puede restaurar una copia.'; end if;
  if p->>'formato' is distinct from 'facturero-respaldo-v1' then raise exception 'El archivo no es una copia de Facturero.'; end if;

  begin
    perform set_config('facturero.restaurando', '1', true);
    create temp table _m_suc  (viejo uuid primary key, nuevo uuid) on commit drop;
    create temp table _m_prov (viejo uuid primary key, nuevo uuid) on commit drop;
    create temp table _m_trib (viejo uuid primary key, nuevo uuid) on commit drop;

    -- Sucursales
    insert into _m_suc
      select b.id, coalesce(s1.id, s2.id)
      from jsonb_populate_recordset(null::public.sucursales, p->'sucursales') b
      left join public.sucursales s1 on s1.id = b.id
      left join public.sucursales s2 on lower(trim(s2.nombre)) = lower(trim(b.nombre))
      on conflict do nothing;
    insert into public.sucursales
      select b.* from jsonb_populate_recordset(null::public.sucursales, p->'sucursales') b
      join _m_suc m on m.viejo = b.id where m.nuevo is null
      on conflict do nothing;
    get diagnostics n_suc = row_count;
    update _m_suc set nuevo = viejo where nuevo is null;

    -- Proveedores
    insert into _m_prov
      select b.id, coalesce(p1.id, p2.id, p3.id)
      from jsonb_populate_recordset(null::public.proveedores, p->'proveedores') b
      left join public.proveedores p1 on p1.id = b.id
      left join public.proveedores p2 on b.cuit is not null and p2.cuit = b.cuit
      left join lateral (select x.id from public.proveedores x
                         where lower(trim(x.nombre)) = lower(trim(b.nombre)) limit 1) p3 on true
      on conflict do nothing;
    insert into public.proveedores
      select (jsonb_populate_record(null::public.proveedores, to_jsonb(b)
               || jsonb_build_object('created_by', (select u.id from auth.users u where u.id = b.created_by)))).*
      from jsonb_populate_recordset(null::public.proveedores, p->'proveedores') b
      join _m_prov m on m.viejo = b.id where m.nuevo is null
      on conflict do nothing;
    get diagnostics n_prov = row_count;
    update _m_prov set nuevo = viejo where nuevo is null;

    -- Otros tributos
    insert into _m_trib
      select b.id, coalesce(t1.id, t2.id)
      from jsonb_populate_recordset(null::public.tributos, p->'tributos') b
      left join public.tributos t1 on t1.id = b.id
      left join public.tributos t2 on lower(trim(t2.nombre)) = lower(trim(b.nombre))
      on conflict do nothing;
    insert into public.tributos
      select b.* from jsonb_populate_recordset(null::public.tributos, p->'tributos') b
      join _m_trib m on m.viejo = b.id where m.nuevo is null
      on conflict do nothing;
    get diagnostics n_trib = row_count;
    update _m_trib set nuevo = viejo where nuevo is null;

    -- Lista de gastos (los importes se guardan por nombre del gasto)
    insert into public.gastos_conceptos
      select b.* from jsonb_populate_recordset(null::public.gastos_conceptos, p->'gastos_conceptos') b
      where not exists (select 1 from public.gastos_conceptos c
                        where c.id = b.id or lower(trim(c.nombre)) = lower(trim(b.nombre)))
      on conflict do nothing;
    get diagnostics n_conc = row_count;

    -- Comprobantes (los repetidos por código o por proveedor + tipo + número se saltean)
    insert into public.comprobantes
      select (jsonb_populate_record(null::public.comprobantes, c || jsonb_build_object(
               'sucursal_id', ms.nuevo,
               'proveedor_id', mp.nuevo,
               'created_by', (select u.id from auth.users u where u.id = (c->>'created_by')::uuid),
               'tributos', (select coalesce(jsonb_object_agg(coalesce(mt.nuevo::text, e.key), e.value), '{}'::jsonb)
                            from jsonb_each(coalesce(c->'tributos', '{}'::jsonb)) e
                            left join _m_trib mt on mt.viejo::text = e.key)
             ))).*
      from jsonb_array_elements(p->'comprobantes') c
      join _m_suc ms on ms.viejo = (c->>'sucursal_id')::uuid
      join _m_prov mp on mp.viejo = (c->>'proveedor_id')::uuid
      on conflict do nothing;
    get diagnostics n_comp = row_count;

    -- Ventas: se restauran por día completo. Si ese día de esa sucursal ya tiene ventas en la base, no se toca
    -- (si no, lo cargado a mano se sumaría al PDF). Si la propia copia trae las dos cosas, vale el PDF.
    insert into public.ventas_diarias
      select (jsonb_populate_record(null::public.ventas_diarias, v || jsonb_build_object(
               'sucursal_id', ms.nuevo,
               'created_by', (select u.id from auth.users u where u.id = (v->>'created_by')::uuid)))).*
      from jsonb_array_elements(p->'ventas_diarias') v
      join _m_suc ms on ms.viejo = (v->>'sucursal_id')::uuid
      where (ms.nuevo, (v->>'fecha')::date) not in (select d.sucursal_id, d.fecha from public.ventas_diarias d)
        and not (v->>'origen' = 'manual'
                 and (v->>'sucursal_id', v->>'fecha') in
                     (select x->>'sucursal_id', x->>'fecha'
                      from jsonb_array_elements(p->'ventas_diarias') x where x->>'origen' = 'pdf'))
      on conflict do nothing;
    get diagnostics n_ven = row_count;

    -- Importes de gastos operativos (sucursal vacía = general)
    insert into public.costos_fijos
      select (jsonb_populate_record(null::public.costos_fijos, g || jsonb_build_object(
               'sucursal_id', ms.nuevo,
               'created_by', (select u.id from auth.users u where u.id = (g->>'created_by')::uuid)))).*
      from jsonb_array_elements(p->'costos_fijos') g
      left join _m_suc ms on ms.viejo = (g->>'sucursal_id')::uuid
      where g->>'sucursal_id' is null or ms.nuevo is not null
      on conflict do nothing;
    get diagnostics n_gas = row_count;

    r := jsonb_build_object(
      'agregados', jsonb_build_object('sucursales', n_suc, 'proveedores', n_prov, 'tributos', n_trib,
                                      'gastos_conceptos', n_conc, 'comprobantes', n_comp,
                                      'ventas_diarias', n_ven, 'costos_fijos', n_gas),
      'en_copia', jsonb_build_object('sucursales', jsonb_array_length(p->'sucursales'),
                                     'proveedores', jsonb_array_length(p->'proveedores'),
                                     'tributos', jsonb_array_length(p->'tributos'),
                                     'gastos_conceptos', jsonb_array_length(p->'gastos_conceptos'),
                                     'comprobantes', jsonb_array_length(p->'comprobantes'),
                                     'ventas_diarias', jsonb_array_length(p->'ventas_diarias'),
                                     'costos_fijos', jsonb_array_length(p->'costos_fijos')),
      'simulado', p_simular);

    -- Vista previa: se deshace todo lo de este bloque (los números ya quedaron en r)
    if p_simular then raise exception using errcode = 'FRSIM', message = 'simulacion'; end if;
  exception when sqlstate 'FRSIM' then
    null;
  end;
  return r;
end;
$$;
revoke execute on function public.restaurar_respaldo(jsonb, boolean) from public, anon;
grant execute on function public.restaurar_respaldo(jsonb, boolean) to authenticated;

-- =====================================================================
-- DESPUÉS DE CREAR LOS USUARIOS (Authentication > Users > Add user),
-- asignales rol, sucursal y sigla. Reemplazá los emails y ejecutá:
-- =====================================================================
-- update public.perfiles set rol = 'admin'
--   where email = 'admin@ejemplo.com';
--
-- Gerente (necesita también sucursal_id):
-- update public.perfiles set rol = 'gerente'
--   where email = 'gerente@ejemplo.com';
--
-- update public.perfiles
--   set sucursal_id = (select id from public.sucursales where nombre = 'Farmacia Argus 1')
--   where email = 'argus1@ejemplo.com';
--
-- update public.perfiles
--   set sucursal_id = (select id from public.sucursales where nombre = 'Farmacia Argus 2')
--   where email = 'argus2@ejemplo.com';
--
-- Sigla que queda en cada comprobante que carga (admin = AD; el resto, lo que va antes de la @):
-- update public.perfiles
--   set sigla = case when rol = 'admin' then 'AD' else upper(split_part(email, '@', 1)) end
--   where sigla is null;

-- ---------------------------------------------------------------------
-- Historial de 7 días en Subir: proveedor y número, sin importes (migración 019)
-- ---------------------------------------------------------------------
create or replace function public.historial_7_dias()
returns table (id uuid, fecha date, proveedor_id uuid, sucursal_id uuid, numero text, tipo text)
language sql stable security definer set search_path = ''
as $$
  select c.id, c.fecha, c.proveedor_id, c.sucursal_id, c.numero, c.tipo
  from public.comprobantes c
  where c.fecha between (now() at time zone 'America/Argentina/Buenos_Aires')::date - 6
                    and (now() at time zone 'America/Argentina/Buenos_Aires')::date
    and ((select public.es_admin()) or c.sucursal_id = (select public.mi_sucursal()))
  order by c.fecha desc, c.id;
$$;

revoke all on function public.historial_7_dias() from public, anon;
grant execute on function public.historial_7_dias() to authenticated;

-- Lo mismo por día de carga, que es lo que usa la app (migración 021)
create or replace function public.cargados_7_dias()
returns table (id uuid, dia date, fecha date, proveedor_id uuid, sucursal_id uuid, numero text, tipo text)
language sql stable security definer set search_path = ''
as $$
  select c.id, (c.created_at at time zone 'America/Argentina/Buenos_Aires')::date,
         c.fecha, c.proveedor_id, c.sucursal_id, c.numero, c.tipo
  from public.comprobantes c
  where c.created_at >= ((now() at time zone 'America/Argentina/Buenos_Aires')::date - 6)::timestamp
                        at time zone 'America/Argentina/Buenos_Aires'
    and ((select public.es_admin()) or c.sucursal_id = (select public.mi_sucursal()))
  order by c.created_at desc, c.id;
$$;

revoke all on function public.cargados_7_dias() from public, anon;
grant execute on function public.cargados_7_dias() to authenticated;
