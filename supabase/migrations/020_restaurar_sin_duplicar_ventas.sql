-- =====================================================================
-- Restaurar una copia ya no duplica ventas.
-- Antes: si un día se cargó a mano, se hizo la copia y después se subió el PDF, al restaurar se sumaban las dos cargas.
-- Ahora: el día que ya tiene ventas en la base queda como está; los días que faltan se restauran completos.
-- Solo cambia la parte de ventas de restaurar_respaldo(); el resto es igual a 018.
-- Ejecutar después de 018_respaldo.sql (si volvés a ejecutar 018, ejecutá de nuevo este).
-- Pegar en: Supabase Dashboard > SQL Editor > New query > Run
-- Se puede ejecutar más de una vez sin romper nada.
-- =====================================================================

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

-- Verificación: días que ya quedaron con las dos cargas por una restauración anterior (lo normal es que no haya ninguno).
-- Esta consulta no cambia nada. Para corregir un día, borrar la carga manual o volver a subir el PDF.
select s.nombre as sucursal, v.fecha,
       sum(v.total) filter (where v.origen = 'pdf')    as total_pdf,
       sum(v.total) filter (where v.origen = 'manual') as total_manual
from public.ventas_diarias v join public.sucursales s on s.id = v.sucursal_id
group by s.nombre, v.fecha
having count(distinct v.origen) > 1
order by v.fecha, s.nombre;
