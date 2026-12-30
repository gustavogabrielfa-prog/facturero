-- =====================================================================
-- Historial de 7 días en Subir, por DÍA DE CARGA (antes iba por fecha de la factura)
-- Devuelve qué se cargó en los últimos 7 días (hoy incluido, hora Argentina): día de carga,
-- fecha de la factura, proveedor y número, SIN importes.
--  - carga y gerente: solo los de SU sucursal
--  - admin: los de todas las sucursales
-- Reemplaza a historial_7_dias() (019), que queda en la base por si alguien tiene abierta la versión anterior.
-- Pegar en: Supabase Dashboard > SQL Editor > New query > Run
-- Se puede ejecutar más de una vez sin romper nada.
-- =====================================================================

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
