-- =====================================================================
-- Historial de 7 días en la página de inicio (Subir)
-- Todos los usuarios ven qué comprobantes con fecha de los últimos 7 días
-- (hoy incluido, hora Argentina) ya están cargados: proveedor y número, SIN importes.
--  - carga y gerente: solo los de SU sucursal
--  - admin: los de todas las sucursales
-- Es una función y no una política porque una política dejaría ver la fila entera,
-- también el importe: el usuario de carga sigue viendo importes solo de lo cargado hoy.
-- Pegar en: Supabase Dashboard > SQL Editor > New query > Run
-- Se puede ejecutar más de una vez sin romper nada.
-- =====================================================================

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
