-- Colmena v2.16 · El nombre de un taller se puede cambiar en cualquier momento
-- Córrela en Supabase → SQL Editor después de la v2.13 (migracion-v2-13-sala-tablero.sql). Se puede repetir sin problema.
-- Qué cambia:
-- El candado de configuración (ws_sessions_config_guard, v2.2) bloqueaba TODO el recorrido en cuanto entraba la primera
-- persona o empezaba el taller, incluido el nombre. El nombre no cambia lo que vive la sala, así que sale del candado:
-- quien es dueña del taller puede renombrarlo cuando quiera (también con el taller en curso o terminado).
-- Lo demás (preguntas, áreas, etapas, votos, tipo, minutos…) sigue bloqueado igual que antes.
-- Después de correrla, actualiza la app (viene en esta misma versión).
-- Al final sale una fila: candado = 1, version = 2.16.0
-- ------------------------------------------------------------

do $$
declare v text;
begin
  if to_regclass('public.ws_schema_version') is null
     or not exists (select 1 from ws_schema_version where version = '2.13.0') then
    raise exception 'Primero corre migracion-v2-13-sala-tablero.sql (v2.13) y después esta migración.';
  end if;
  select version into v from ws_schema_version order by string_to_array(version, '.')::int[] desc limit 1;
  if v is not null and string_to_array(v, '.')::int[] > array[2,16,0] then
    raise exception 'Tu base ya está en la versión %; no corras una migración anterior.', v;
  end if;
end $$;

-- Solo estas columnas forman la configuración del recorrido (v2.16: ya sin el nombre).
create or replace function ws_sessions_config_guard() returns trigger
language plpgsql security definer set search_path = public, pg_temp as $$
begin
  if old.config_locked and not new.config_locked then
    raise exception 'La configuración bloqueada no puede volver a abrirse.';
  end if;
  if row(new.facilitator, new.votes_per_user, new.areas, new.stages,
         new.roles, new.tools, new.tasks, new.quickwins, new.q_checkin, new.q_expect,
         new.q_pain, new.q_idea, new.idea_votes, new.idea_top, new.brand, new.caso,
         new.kind, new.mins)
     is distinct from
     row(old.facilitator, old.votes_per_user, old.areas, old.stages,
         old.roles, old.tools, old.tasks, old.quickwins, old.q_checkin, old.q_expect,
         old.q_pain, old.q_idea, old.idea_votes, old.idea_top, old.brand, old.caso,
         old.kind, old.mins) then
    perform pg_advisory_xact_lock(2201, hashtext(old.id::text));
    if old.phase <> 'lobby' then
      raise exception 'La sala ya comenzó. La configuración quedó bloqueada para no cambiar el recorrido del grupo.';
    end if;
    if old.config_locked or exists (select 1 from ws_participants p where p.session_id = old.id) then
      raise exception 'Ya entraron personas a la sala. La configuración quedó bloqueada para no cambiarles el recorrido.';
    end if;
  end if;
  return new;
end $$;
revoke execute on function ws_sessions_config_guard() from public, anon, authenticated;

insert into ws_schema_version(version) values ('2.16.0') on conflict (version) do nothing;

select
  (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public' and p.proname = 'ws_sessions_config_guard' and pg_get_functiondef(p.oid) not like '%row(new.name%') as candado,
  (select version from ws_schema_version order by string_to_array(version,'.')::int[] desc limit 1) as version;
