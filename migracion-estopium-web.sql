-- ============================================================
--  Estopium · visitas a estopium.com  (pestaña "Web" de la solapa Estopium)
--  Correr una vez en Supabase → SQL Editor. Se puede volver a correr sin romper nada.
--
--  Qué guarda (anónimo, sin IP ni datos personales):
--    una fila por página vista, con un id de visitante y de visita generados en el navegador,
--    provincia/ciudad (la detecta Vercel), de dónde llegó, dispositivo, segundos con la página
--    a la vista y si agregó al carrito, envió el pedido o la planilla de comercios.
--
--  Quién escribe: la función /api/track de estopium.com, con la anon key, solo vía eto_web_registrar.
--  Quién lee: admin, socios de Estopium y usuarios con eto_socio, solo vía eto_web_stats.
-- ============================================================

create table if not exists public.eto_web_visitas (
  id          uuid primary key,
  creado      timestamptz not null default now(),
  actualizado timestamptz not null default now(),
  visitante   text not null,
  sesion      text not null,
  nueva       boolean not null default false,   -- primera página del visitante
  pagina      text not null,
  titulo      text,
  origen      text,                              -- Instagram, Google, WhatsApp, Directo, Interno, dominio…
  medio       text,
  campana     text,
  referente   text,
  pais        text,
  region      text,                              -- provincia
  ciudad      text,
  dispositivo text,                              -- Celular, Tablet, Compu
  so          text,
  navegador   text,
  segundos    integer not null default 0,        -- tiempo con la página visible
  agrego      integer not null default 0,        -- veces que tocó "Agregar" / "+"
  pedido      boolean not null default false,
  planilla    boolean not null default false
);

create index if not exists eto_web_visitas_creado_idx on public.eto_web_visitas (creado);
create index if not exists eto_web_visitas_sesion_idx on public.eto_web_visitas (sesion, creado);

alter table public.eto_web_visitas enable row level security;
-- Sin políticas a propósito: nadie lee ni escribe la tabla directo. Todo pasa por las dos funciones.
revoke all on public.eto_web_visitas from anon, authenticated;


-- ---------- registrar (lo llama /api/track) ----------
create or replace function public.eto_web_registrar(p jsonb)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_id uuid;
  t    text;
begin
  begin
    v_id := (p->>'id')::uuid;
  exception when others then
    return;
  end;
  if coalesce(p->>'visitante', '') = '' or coalesce(p->>'sesion', '') = '' or coalesce(p->>'pagina', '') = '' then
    return;
  end if;

  insert into public.eto_web_visitas as w
    (id, visitante, sesion, nueva, pagina, titulo, origen, medio, campana, referente,
     pais, region, ciudad, dispositivo, so, navegador, segundos, agrego, pedido, planilla)
  values (
    v_id,
    left(p->>'visitante', 64),
    left(p->>'sesion', 64),
    coalesce((p->>'nueva')::boolean, false),
    left(p->>'pagina', 200),
    left(nullif(p->>'titulo', ''), 160),
    left(nullif(p->>'origen', ''), 60),
    left(nullif(p->>'medio', ''), 60),
    left(nullif(p->>'campana', ''), 80),
    left(nullif(p->>'referente', ''), 120),
    left(nullif(p->>'pais', ''), 4),
    left(nullif(p->>'region', ''), 60),
    left(nullif(p->>'ciudad', ''), 80),
    left(nullif(p->>'dispositivo', ''), 12),
    left(nullif(p->>'so', ''), 20),
    left(nullif(p->>'navegador', ''), 20),
    least(greatest(coalesce((p->>'segundos')::int, 0), 0), 7200),
    least(greatest(coalesce((p->>'agrego')::int, 0), 0), 200),
    coalesce((p->>'pedido')::boolean, false),
    coalesce((p->>'planilla')::boolean, false)
  )
  on conflict (id) do update set
    segundos    = greatest(w.segundos, excluded.segundos),
    agrego      = greatest(w.agrego, excluded.agrego),
    pedido      = w.pedido or excluded.pedido,
    planilla    = w.planilla or excluded.planilla,
    actualizado = now()
  -- una página vista solo se actualiza durante 3 horas y por el mismo visitante
  where w.creado > now() - interval '3 hours' and w.visitante = excluded.visitante;
exception when others then
  return;   -- la medición nunca debe romper la web
end;
$$;

revoke all on function public.eto_web_registrar(jsonb) from public;
grant execute on function public.eto_web_registrar(jsonb) to anon, authenticated;


-- ---------- estadísticas (las lee el CRM) ----------
create or replace function public.eto_web_stats(p_desde timestamptz, p_hasta timestamptz)
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  v_len interval := p_hasta - p_desde;
  r jsonb;
begin
  if not exists (
    select 1 from public.perfiles pf
    where pf.id = auth.uid()
      and coalesce(pf.activo, true)
      and (pf.rol in ('admin', 'socio_estopium') or coalesce((to_jsonb(pf)->>'eto_socio')::boolean, false))
  ) then
    raise exception 'Sin permiso para ver las visitas de Estopium';
  end if;

  with
  pv as (   -- páginas vistas del período y del período anterior (mismo largo)
    select w.*, (w.creado >= p_desde) as actual
    from public.eto_web_visitas w
    where w.creado >= p_desde - v_len and w.creado < p_hasta
  ),
  ses as (  -- una fila por visita: origen y lugar de la primera página
    select
      s.sesion,
      bool_or(s.actual)                                     as actual,
      min(s.creado)                                         as inicio,
      max(s.actualizado)                                    as fin,
      (array_agg(s.visitante order by s.creado))[1]         as visitante,
      bool_or(s.nueva)                                      as nueva,
      coalesce((array_agg(s.origen order by s.creado) filter (where s.origen is not null and s.origen <> 'Interno'))[1], 'Directo') as origen,
      (array_agg(s.region order by s.creado))[1]            as region,
      (array_agg(s.ciudad order by s.creado))[1]            as ciudad,
      (array_agg(s.pais order by s.creado))[1]              as pais,
      (array_agg(s.dispositivo order by s.creado))[1]       as dispositivo,
      (array_agg(s.pagina order by s.creado))[1]            as entrada,
      count(*)                                              as paginas,
      sum(s.segundos)                                       as segundos,
      sum(s.agrego) > 0                                     as carrito,
      bool_or(s.pedido)                                     as pedido,
      bool_or(s.planilla)                                   as planilla
    from pv s
    group by s.sesion
  ),
  cur as (select * from ses where actual and inicio >= p_desde),
  prv as (select * from ses where inicio < p_desde),
  kpi as (
    select
      count(distinct visitante)                                      as visitantes,
      count(distinct visitante) filter (where nueva)                 as nuevos,
      count(*)                                                       as visitas,
      coalesce(sum(paginas), 0)                                      as paginas,
      coalesce(round(avg(segundos)), 0)                              as seg_prom,
      coalesce(round(percentile_cont(0.5) within group (order by segundos)), 0) as seg_mediana,
      coalesce(round(100.0 * count(*) filter (where paginas = 1 and segundos < 10) / nullif(count(*), 0)), 0) as rebote,
      count(*) filter (where carrito)                                as con_carrito,
      count(*) filter (where pedido)                                 as con_pedido,
      count(*) filter (where planilla)                               as con_planilla
    from cur
  ),
  kpi_prev as (
    select
      count(distinct visitante) as visitantes,
      count(*)                  as visitas,
      coalesce(round(avg(segundos)), 0) as seg_prom,
      count(*) filter (where pedido) as con_pedido
    from prv
  )
  select jsonb_build_object(
    'desde', p_desde, 'hasta', p_hasta,
    'kpi',      (select to_jsonb(k) from kpi k),
    'anterior', (select to_jsonb(k) from kpi_prev k),
    'en_vivo',  (select count(distinct visitante) from public.eto_web_visitas where actualizado > now() - interval '5 minutes'),
    'por_dia',  coalesce((
        select jsonb_agg(jsonb_build_object('dia', dia, 'visitantes', v, 'visitas', s) order by dia)
        from (select (inicio at time zone 'America/Argentina/Buenos_Aires')::date as dia,
                     count(distinct visitante) v, count(*) s
              from cur group by 1) d), '[]'::jsonb),
    'provincias', coalesce((
        select jsonb_agg(to_jsonb(x) order by x.visitantes desc, x.visitas desc)
        from (select case when pais is not null and pais <> 'AR' then 'Fuera de Argentina (' || pais || ')' else coalesce(region, 'Sin dato') end as nombre,
                     count(distinct visitante) visitantes, count(*) visitas, round(avg(segundos)) seg_prom,
                     count(*) filter (where pedido) pedidos
              from cur group by 1) x), '[]'::jsonb),
    'ciudades', coalesce((
        select jsonb_agg(to_jsonb(x) order by x.visitantes desc, x.visitas desc)
        from (select coalesce(ciudad, 'Sin dato') as nombre, coalesce(region, '') as region,
                     count(distinct visitante) visitantes, count(*) visitas, round(avg(segundos)) seg_prom
              from cur group by 1, 2 order by 3 desc, 4 desc limit 25) x), '[]'::jsonb),
    'paises', coalesce((
        select jsonb_agg(to_jsonb(x) order by x.visitantes desc)
        from (select coalesce(pais, '—') as nombre, count(distinct visitante) visitantes, count(*) visitas
              from cur group by 1) x), '[]'::jsonb),
    'origenes', coalesce((
        select jsonb_agg(to_jsonb(x) order by x.visitas desc)
        from (select origen as nombre, count(distinct visitante) visitantes, count(*) visitas,
                     round(avg(segundos)) seg_prom, count(*) filter (where carrito) carrito,
                     count(*) filter (where pedido) pedidos
              from cur group by 1) x), '[]'::jsonb),
    'dispositivos', coalesce((
        select jsonb_agg(to_jsonb(x) order by x.visitas desc)
        from (select coalesce(dispositivo, 'Sin dato') as nombre, count(*) visitas, round(avg(segundos)) seg_prom
              from cur group by 1) x), '[]'::jsonb),
    'paginas_top', coalesce((
        select jsonb_agg(to_jsonb(x) order by x.vistas desc)
        from (select w.pagina as nombre, max(w.titulo) as titulo, count(*) vistas,
                     count(distinct w.visitante) visitantes, round(avg(w.segundos)) seg_prom
              from pv w where w.actual group by 1 order by 3 desc limit 20) x), '[]'::jsonb),
    'recientes', coalesce((
        select jsonb_agg(to_jsonb(x) order by x.inicio desc)
        from (select inicio, origen, region, ciudad, pais, dispositivo, entrada, paginas, segundos, carrito, pedido, planilla, nueva
              from cur order by inicio desc limit 30) x), '[]'::jsonb)
  ) into r;
  return r;
end;
$$;

revoke all on function public.eto_web_stats(timestamptz, timestamptz) from public;
grant execute on function public.eto_web_stats(timestamptz, timestamptz) to authenticated;
