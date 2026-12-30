-- =====================================================================
-- CAJA DIARIA — apertura y cierre del efectivo del local (dic 2026)
-- Usa la caja de efectivo que ya existe en Finanzas (fin_cuentas) y lee
-- sus movimientos (fin_movimientos): no crea ni duplica movimientos.
-- Todo pasa por funciones SECURITY DEFINER: los vendedores con acceso a
-- la caja ven SOLO esa caja y sus movimientos del día, nada más de Finanzas.
-- Idempotente: se puede volver a correr.
-- =====================================================================

-- Quién puede usar la solapa Caja (los admin siempre pueden)
alter table perfiles add column if not exists caja_acceso boolean not null default false;
update perfiles set caja_acceso = true
 where rol = 'vendedor' and lower(nombre) in ('sol', 'cristian') and not caja_acceso
   and not exists (select 1 from perfiles where caja_acceso);

-- Qué cuenta de Finanzas es la caja del local (por defecto, la asignada a "efectivo" en ARS)
alter table fin_config add column if not exists caja_cuenta_id uuid references fin_cuentas(id);
update fin_config
   set caja_cuenta_id = (select d.cuenta_id from fin_destinos d where d.metodo = 'efectivo' and d.moneda = 'ARS' limit 1)
 where id = 1 and caja_cuenta_id is null;

create table if not exists caja_dias (
  fecha           date primary key,
  cuenta_id       uuid not null references fin_cuentas(id),
  estado          text not null default 'abierta' check (estado in ('abierta','cerrada')),
  inicio          numeric not null check (inicio >= 0),
  fecha_anterior  date,          -- último día de caja antes de este
  cierre_anterior numeric,       -- lo contado al cerrar ese día (null si quedó sin cerrar)
  nota_apertura   text,
  abrio_id        uuid,
  abrio_nombre    text,
  abierto_at      timestamptz not null default now(),
  entradas        numeric,       -- foto al cierre
  salidas         numeric,
  esperado        numeric,
  contado         numeric,
  diferencia      numeric,       -- contado − esperado (negativo = faltante)
  nota_cierre     text,
  cerro_id        uuid,
  cerro_nombre    text,
  cerrado_at      timestamptz,
  movimientos     jsonb,         -- foto de los movimientos al cierre
  eventos         jsonb not null default '[]'::jsonb   -- bitácora: apertura, cierre, reapertura, corrección
);
alter table caja_dias enable row level security;   -- sin políticas: solo por las funciones de abajo
revoke all on caja_dias from anon, authenticated;

create or replace function caja_hoy() returns date
language sql stable as $$ select (now() at time zone 'America/Argentina/Buenos_Aires')::date $$;

create or replace function caja_pesos(n numeric) returns text
language sql immutable as $$ select '$' || replace(to_char(abs(round(coalesce(n, 0))), 'FM999,999,999,990'), ',', '.') $$;

create or replace function caja_puede() returns boolean
language sql stable security definer set search_path to 'public' as $$
  select coalesce(auth.jwt()->'app_metadata'->>'app_origin', '') <> 'el_estuario'
     and exists (select 1 from perfiles
                  where id = auth.uid() and coalesce(activo, true)
                    and (rol = 'admin' or (rol = 'vendedor' and caja_acceso)));
$$;

create or replace function caja_cuenta() returns uuid
language sql stable security definer set search_path to 'public' as $$
  select coalesce(
    (select f.caja_cuenta_id from fin_config f where f.id = 1),
    (select d.cuenta_id from fin_destinos d where d.metodo = 'efectivo' and d.moneda = 'ARS' limit 1));
$$;

-- Movimientos de efectivo de un día en la caja (con signo). Interna.
-- Cuenta lo fechado ese día y no anulado. Los ajustes de arqueo no mueven billetes: no entran.
create or replace function caja_movs(p_cuenta uuid, p_fecha date)
returns table (id uuid, hora timestamptz, clase text, concepto text, contraparte text, monto numeric, por text)
language sql stable security definer set search_path to 'public' as $$
  select m.id, m.created_at,
         case
           when m.tipo = 'transferencia' and m.cuenta_id = p_cuenta then 'retiro'
           when m.tipo = 'transferencia' then 'ingreso'
           when m.tipo = 'gasto' then 'gasto'
           when m.tipo = 'pago_proveedor' then 'pago'
           when m.tipo = 'ingreso' then 'ingreso'
           when m.origen = 'venta' and exists (
                  select 1 from ventas v where v.id::text = m.origen_id and fin_dia(v.created_at) = p_fecha) then 'venta'
           else 'cobro'
         end,
         m.concepto, m.contraparte,
         round(case
           when m.tipo = 'transferencia' and m.cuenta_id = p_cuenta then -m.monto
           when m.tipo = 'transferencia' then coalesce(m.monto_destino, 0)
           when m.tipo in ('cobro_cliente','ingreso') then m.monto
           else -m.monto
         end, 2),
         regexp_replace(coalesce(m.creado_por_nombre, ''), '^Auto · ', '')
    from fin_movimientos m
   where not m.anulado
     and m.tipo <> 'ajuste'
     and (m.cuenta_id = p_cuenta or (m.tipo = 'transferencia' and m.cuenta_destino_id = p_cuenta))
     and m.fecha >= (p_fecha::timestamp at time zone 'America/Argentina/Buenos_Aires')
     and m.fecha <  ((p_fecha + 1)::timestamp at time zone 'America/Argentina/Buenos_Aires')
   order by m.created_at, m.id;
$$;
revoke all on function caja_movs(uuid, date) from public, anon, authenticated;

create or replace function caja_totales(p_cuenta uuid, p_fecha date, out entradas numeric, out salidas numeric, out movs jsonb)
language sql stable security definer set search_path to 'public' as $$
  select coalesce(sum(x.monto) filter (where x.monto > 0), 0),
         coalesce(-sum(x.monto) filter (where x.monto < 0), 0),
         coalesce(jsonb_agg(to_jsonb(x) order by x.hora, x.id), '[]'::jsonb)
    from caja_movs(p_cuenta, p_fecha) x;
$$;
revoke all on function caja_totales(uuid, date) from public, anon, authenticated;

-- Estado completo para la solapa: día de hoy, movimientos, día anterior, pendientes e historial
create or replace function caja_estado(p_dias integer default 45) returns jsonb
language plpgsql security definer set search_path to 'public' as $$
declare
  v_hoy date := caja_hoy();
  v_cta fin_cuentas%rowtype;
  d caja_dias%rowtype;
  t record;
  v_ant jsonb; v_pend jsonb; v_hist jsonb;
  v_res jsonb;
begin
  if not caja_puede() then raise exception 'No tenés acceso a la caja.' using errcode = '42501'; end if;
  select * into v_cta from fin_cuentas where id = caja_cuenta();
  v_res := jsonb_build_object(
    'hoy', v_hoy, 'admin', fin_es_admin(),
    'cuenta', case when v_cta.id is null then null else jsonb_build_object('id', v_cta.id, 'nombre', v_cta.nombre, 'moneda', v_cta.moneda) end);

  select * into d from caja_dias where fecha = v_hoy;
  if found then
    select * into t from caja_totales(d.cuenta_id, d.fecha);
    v_res := v_res || jsonb_build_object(
      'dia', to_jsonb(d) - 'movimientos',
      'movs', case when d.estado = 'cerrada' then coalesce(d.movimientos, '[]'::jsonb) else t.movs end,
      'entradas', case when d.estado = 'cerrada' then d.entradas else t.entradas end,
      'salidas',  case when d.estado = 'cerrada' then d.salidas  else t.salidas  end,
      'esperado', case when d.estado = 'cerrada' then d.esperado else d.inicio + t.entradas - t.salidas end,
      'esperado_actual', d.inicio + t.entradas - t.salidas);
  else
    -- sin abrir: igual se ve lo que ya se movió hoy en efectivo
    select * into t from caja_totales(v_cta.id, v_hoy);
    v_res := v_res || jsonb_build_object('dia', null, 'movs', t.movs, 'entradas', t.entradas, 'salidas', t.salidas);
  end if;

  select jsonb_build_object('fecha', a.fecha, 'estado', a.estado, 'contado', a.contado,
                            'cerro_nombre', a.cerro_nombre, 'abrio_nombre', a.abrio_nombre)
    into v_ant from caja_dias a where a.fecha < v_hoy order by a.fecha desc limit 1;

  select coalesce(jsonb_agg(jsonb_build_object('fecha', p.fecha, 'inicio', p.inicio, 'abrio_nombre', p.abrio_nombre) order by p.fecha), '[]'::jsonb)
    into v_pend from caja_dias p where p.fecha < v_hoy and p.estado = 'abierta';

  select coalesce(jsonb_agg(h.j order by h.fecha desc), '[]'::jsonb) into v_hist from (
    select c.fecha,
           (to_jsonb(c) - 'movimientos' - 'eventos') || jsonb_build_object(
             'n_eventos', jsonb_array_length(c.eventos),
             'entradas', case when c.estado = 'cerrada' then c.entradas else x.entradas end,
             'salidas',  case when c.estado = 'cerrada' then c.salidas  else x.salidas  end,
             'esperado', case when c.estado = 'cerrada' then c.esperado else c.inicio + x.entradas - x.salidas end,
             'esperado_actual', c.inicio + x.entradas - x.salidas) as j
      from caja_dias c, lateral caja_totales(c.cuenta_id, c.fecha) x
     where c.fecha >= v_hoy - greatest(coalesce(p_dias, 45), 1)
  ) h;

  return v_res || jsonb_build_object('anterior', v_ant, 'sin_cerrar', v_pend, 'historial', v_hist);
end $$;

-- Detalle de un día (movimientos + bitácora)
create or replace function caja_dia(p_fecha date) returns jsonb
language plpgsql security definer set search_path to 'public' as $$
declare d caja_dias%rowtype; t record;
begin
  if not caja_puede() then raise exception 'No tenés acceso a la caja.' using errcode = '42501'; end if;
  select * into d from caja_dias where fecha = p_fecha;
  if not found then raise exception 'Ese día no tiene caja registrada.'; end if;
  select * into t from caja_totales(d.cuenta_id, d.fecha);
  return jsonb_build_object(
    'dia', to_jsonb(d) - 'movimientos',
    'movs', case when d.estado = 'cerrada' then coalesce(d.movimientos, '[]'::jsonb) else t.movs end,
    'movs_actual', t.movs,
    'entradas', case when d.estado = 'cerrada' then d.entradas else t.entradas end,
    'salidas',  case when d.estado = 'cerrada' then d.salidas  else t.salidas  end,
    'esperado', case when d.estado = 'cerrada' then d.esperado else d.inicio + t.entradas - t.salidas end,
    'esperado_actual', d.inicio + t.entradas - t.salidas);
end $$;

-- Apertura: una sola por día, la hace cualquiera con acceso
create or replace function caja_abrir(p_contado numeric, p_nota text default null) returns jsonb
language plpgsql security definer set search_path to 'public' as $$
declare
  v_hoy date := caja_hoy();
  v_cta uuid := caja_cuenta();
  d caja_dias%rowtype; a caja_dias%rowtype;
  v_quien text := coalesce(fin_nombre_actual(), 'Usuario');
begin
  if not caja_puede() then raise exception 'No tenés acceso a la caja.' using errcode = '42501'; end if;
  if p_contado is null or p_contado < 0 then raise exception 'Cargá el efectivo contado (0 o más).'; end if;
  if v_cta is null then raise exception 'Falta definir cuál es la caja de efectivo (lo configura un administrador).'; end if;
  perform pg_advisory_xact_lock(hashtext('caja_dias'));
  select * into d from caja_dias where fecha = v_hoy;
  if found then
    raise exception 'La caja de hoy ya la abrió % a las % con %.', coalesce(d.abrio_nombre, 'alguien'),
      to_char(d.abierto_at at time zone 'America/Argentina/Buenos_Aires', 'HH24:MI'),
      caja_pesos(d.inicio);
  end if;
  select * into a from caja_dias where fecha < v_hoy order by fecha desc limit 1;
  insert into caja_dias (fecha, cuenta_id, inicio, fecha_anterior, cierre_anterior, nota_apertura, abrio_id, abrio_nombre, eventos)
  values (v_hoy, v_cta, round(p_contado, 2), a.fecha,
          case when a.estado = 'cerrada' then a.contado end,
          nullif(btrim(coalesce(p_nota, '')), ''), auth.uid(), v_quien,
          jsonb_build_array(jsonb_build_object('tipo', 'apertura', 'por', v_quien, 'at', now(), 'monto', round(p_contado, 2))));
  perform aud_log('caja_apertura', 'caja', v_hoy::text,
    'Apertura de caja: ' || caja_pesos(p_contado),
    jsonb_build_object('inicio', p_contado, 'cierre_anterior', case when a.estado = 'cerrada' then a.contado end));
  return caja_estado();
end $$;

-- Cierre: cuenta el efectivo, guarda esperado y diferencia. Con diferencia exige nota.
-- Los vendedores cierran solo el día de hoy; un día anterior que quedó abierto lo cierra un admin.
create or replace function caja_cerrar(p_contado numeric, p_nota text default null, p_fecha date default null) returns jsonb
language plpgsql security definer set search_path to 'public' as $$
declare
  v_fecha date := coalesce(p_fecha, caja_hoy());
  d caja_dias%rowtype; t record;
  v_esp numeric; v_dif numeric;
  v_nota text := nullif(btrim(coalesce(p_nota, '')), '');
  v_quien text := coalesce(fin_nombre_actual(), 'Usuario');
begin
  if not caja_puede() then raise exception 'No tenés acceso a la caja.' using errcode = '42501'; end if;
  if p_contado is null or p_contado < 0 then raise exception 'Cargá el efectivo contado (0 o más).'; end if;
  if v_fecha <> caja_hoy() and not fin_es_admin() then
    raise exception 'Un día anterior sin cerrar lo cierra un administrador.';
  end if;
  select * into d from caja_dias where fecha = v_fecha for update;
  if not found then raise exception 'La caja de ese día no se abrió.'; end if;
  if d.estado = 'cerrada' then
    raise exception 'La caja ya la cerró %. Solo un administrador puede reabrirla.', coalesce(d.cerro_nombre, 'alguien');
  end if;
  select * into t from caja_totales(d.cuenta_id, d.fecha);
  v_esp := round(d.inicio + t.entradas - t.salidas, 2);
  v_dif := round(p_contado - v_esp, 2);
  if abs(v_dif) >= 1 and v_nota is null then
    raise exception 'Hay una diferencia de % contra lo esperado: escribí una nota explicando qué pasó.',
      (case when v_dif < 0 then '-' else '+' end) || caja_pesos(v_dif);
  end if;
  update caja_dias set
    estado = 'cerrada', entradas = t.entradas, salidas = t.salidas, esperado = v_esp,
    contado = round(p_contado, 2), diferencia = v_dif, nota_cierre = v_nota,
    cerro_id = auth.uid(), cerro_nombre = v_quien, cerrado_at = now(), movimientos = t.movs,
    eventos = eventos || jsonb_build_object('tipo', 'cierre', 'por', v_quien, 'at', now(),
                'esperado', v_esp, 'contado', round(p_contado, 2), 'diferencia', v_dif, 'nota', v_nota)
  where fecha = v_fecha;
  perform aud_log('caja_cierre', 'caja', v_fecha::text,
    'Cierre de caja: contado ' || caja_pesos(p_contado) || ' · esperado ' || caja_pesos(v_esp)
      || case when abs(v_dif) >= 1 then ' · diferencia ' || (case when v_dif < 0 then '-' else '+' end) || caja_pesos(v_dif) else '' end,
    jsonb_build_object('esperado', v_esp, 'contado', p_contado, 'diferencia', v_dif, 'nota', v_nota));
  return caja_estado();
end $$;

-- Solo admin: reabrir un día cerrado (queda en la bitácora con el cierre que tenía)
create or replace function caja_reabrir(p_fecha date, p_motivo text) returns jsonb
language plpgsql security definer set search_path to 'public' as $$
declare d caja_dias%rowtype; v_quien text := coalesce(fin_nombre_actual(), 'Admin');
begin
  if not (caja_puede() and fin_es_admin()) then raise exception 'Solo un administrador puede reabrir la caja.' using errcode = '42501'; end if;
  if nullif(btrim(coalesce(p_motivo, '')), '') is null then raise exception 'Escribí el motivo de la reapertura.'; end if;
  select * into d from caja_dias where fecha = p_fecha for update;
  if not found then raise exception 'Ese día no tiene caja registrada.'; end if;
  if d.estado <> 'cerrada' then raise exception 'Ese día no está cerrado.'; end if;
  update caja_dias set
    estado = 'abierta', entradas = null, salidas = null, esperado = null, contado = null, diferencia = null,
    nota_cierre = null, cerro_id = null, cerro_nombre = null, cerrado_at = null, movimientos = null,
    eventos = eventos || jsonb_build_object('tipo', 'reapertura', 'por', v_quien, 'at', now(), 'motivo', btrim(p_motivo),
                'cierre_previo', jsonb_build_object('contado', d.contado, 'esperado', d.esperado, 'diferencia', d.diferencia,
                                                    'cerro', d.cerro_nombre, 'nota', d.nota_cierre))
  where fecha = p_fecha;
  perform aud_log('caja_reapertura', 'caja', p_fecha::text, 'Reapertura de caja: ' || btrim(p_motivo),
    jsonb_build_object('contado', d.contado, 'esperado', d.esperado, 'diferencia', d.diferencia));
  return caja_estado();
end $$;

-- Solo admin: corregir el inicio y/o lo contado al cierre de un día (queda en la bitácora)
create or replace function caja_corregir(p_fecha date, p_inicio numeric, p_contado numeric, p_motivo text) returns jsonb
language plpgsql security definer set search_path to 'public' as $$
declare
  d caja_dias%rowtype; t record;
  v_ini numeric; v_cont numeric; v_esp numeric;
  v_quien text := coalesce(fin_nombre_actual(), 'Admin');
begin
  if not (caja_puede() and fin_es_admin()) then raise exception 'Solo un administrador puede corregir la caja.' using errcode = '42501'; end if;
  if nullif(btrim(coalesce(p_motivo, '')), '') is null then raise exception 'Escribí el motivo de la corrección.'; end if;
  select * into d from caja_dias where fecha = p_fecha for update;
  if not found then raise exception 'Ese día no tiene caja registrada.'; end if;
  v_ini := round(coalesce(p_inicio, d.inicio), 2);
  if v_ini < 0 then raise exception 'El inicio no puede ser negativo.'; end if;
  if d.estado = 'cerrada' then
    v_cont := round(coalesce(p_contado, d.contado), 2);
    if v_cont < 0 then raise exception 'Lo contado no puede ser negativo.'; end if;
    select * into t from caja_totales(d.cuenta_id, d.fecha);
    v_esp := round(v_ini + t.entradas - t.salidas, 2);
    update caja_dias set inicio = v_ini, entradas = t.entradas, salidas = t.salidas, esperado = v_esp,
           contado = v_cont, diferencia = round(v_cont - v_esp, 2), movimientos = t.movs
     where fecha = p_fecha;
  else
    update caja_dias set inicio = v_ini where fecha = p_fecha;
  end if;
  update caja_dias set eventos = eventos || jsonb_build_object('tipo', 'correccion', 'por', v_quien, 'at', now(),
      'motivo', btrim(p_motivo),
      'antes', jsonb_build_object('inicio', d.inicio, 'contado', d.contado, 'esperado', d.esperado, 'diferencia', d.diferencia),
      'despues', jsonb_build_object('inicio', v_ini, 'contado', v_cont, 'esperado', v_esp,
                                    'diferencia', case when v_cont is not null then round(v_cont - v_esp, 2) end))
   where fecha = p_fecha;
  -- si el día siguiente tomó como referencia este cierre, se actualiza la referencia
  if d.estado = 'cerrada' then
    update caja_dias set cierre_anterior = v_cont where fecha_anterior = p_fecha;
  end if;
  perform aud_log('caja_correccion', 'caja', p_fecha::text, 'Corrección de caja: ' || btrim(p_motivo),
    jsonb_build_object('inicio_antes', d.inicio, 'inicio', v_ini, 'contado_antes', d.contado, 'contado', v_cont));
  return caja_estado();
end $$;

-- Solo admin: elegir qué cuenta de Finanzas es la caja del local (efectivo en pesos)
create or replace function caja_set_cuenta(p_cuenta uuid) returns void
language plpgsql security definer set search_path to 'public' as $$
declare c fin_cuentas%rowtype;
begin
  if not (caja_puede() and fin_es_admin()) then raise exception 'Solo administradores.' using errcode = '42501'; end if;
  select * into c from fin_cuentas where id = p_cuenta;
  if not found or not c.activa then raise exception 'Cuenta inexistente o desactivada.'; end if;
  if c.moneda <> 'ARS' then raise exception 'La caja diaria se lleva en pesos.'; end if;
  update fin_config set caja_cuenta_id = p_cuenta, updated_at = now() where id = 1;
  perform aud_log('caja_config', 'caja', p_cuenta::text, 'Caja diaria: ahora usa la cuenta ' || c.nombre, null);
end $$;

do $$
declare f text;
begin
  foreach f in array array[
    'caja_hoy()', 'caja_puede()', 'caja_cuenta()', 'caja_estado(integer)', 'caja_dia(date)',
    'caja_abrir(numeric, text)', 'caja_cerrar(numeric, text, date)', 'caja_reabrir(date, text)',
    'caja_corregir(date, numeric, numeric, text)', 'caja_set_cuenta(uuid)'] loop
    execute format('revoke all on function %s from public, anon', f);
    execute format('grant execute on function %s to authenticated', f);
  end loop;
end $$;
