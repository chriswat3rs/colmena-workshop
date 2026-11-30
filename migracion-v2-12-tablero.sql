-- Colmena v2.12 · Tablero libre (etapa 1: el tablero de quien facilita, todavía sin sala)
-- Córrela en Supabase → SQL Editor después de la v2.11.1 (migracion-v2-11-1-ia-y-entregable.sql). Se puede repetir sin problema.
-- Qué agrega:
-- 1) Un tipo de taller nuevo, «tablero»: un lienzo libre donde quien facilita arma sus retos (escala, muro) con tarjetas.
--    Los cinco tipos de siempre no cambian.
-- 2) La tabla ws_boards: una fila por taller de tipo tablero, con los retos, las tarjetas y los grupos que arma
--    quien facilita. No viaja por tiempo real y los celulares de la sala no la pueden leer (la sala llega en la etapa 2).
--    La ve quien facilita el taller (y una persona admin, en solo lectura); solo quien facilita la edita.
-- Después de correrla, actualiza la app (viene en esta misma versión). No cambia ninguna función de Supabase.
-- Al final sale una fila: tipo = 1, tabla = 1, reglas = 3, version = 2.12.0
-- ------------------------------------------------------------

do $$
declare v text;
begin
  if to_regclass('public.ws_schema_version') is null
     or not exists (select 1 from ws_schema_version where version = '2.11.1') then
    raise exception 'Primero corre migracion-v2-11-1-ia-y-entregable.sql (v2.11.1) y después esta migración.';
  end if;
  select version into v from ws_schema_version order by string_to_array(version, '.')::int[] desc limit 1;
  if v is not null and string_to_array(v, '.')::int[] > array[2,12,0] then
    raise exception 'Tu base ya está en la versión %; no corras una migración anterior.', v;
  end if;
end $$;

-- ------------------------------------------------------------
-- 1) El tipo «tablero» entra a la lista de tipos de taller
-- ------------------------------------------------------------
alter table ws_sessions drop constraint if exists ws_sessions_kind_check;
alter table ws_sessions add constraint ws_sessions_kind_check
  check (kind in ('dt','comp','diag','ideas','retro','tablero'));

-- ------------------------------------------------------------
-- 2) El tablero de cada taller. «data» lleva lo que arma quien facilita:
--   {"v":1, "n":123,
--    "frames":[{"id":"f1","type":"escala"|"muro","x":0,"y":0,"w":1240,"h":560,"q":"…","noun":"criterios","who":"yo"|"sala","lo":"…","hi":"…"}],
--    "cards":[{"id":"k1","f":"f1","x":0,"y":0,"t":"…","color":"#…","icon":"users","ax":true} | {"id":"k2","f":"f2","note":true,"tint":0,"x":0,"y":0,"t":"…"}],
--    "groups":[{"id":"g1","f":"f2","x":0,"y":0,"w":300,"h":200,"t":"…"}]}
-- ------------------------------------------------------------
create table if not exists ws_boards (
  session_id uuid primary key references ws_sessions(id) on delete cascade,
  data jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now(),
  updated_by uuid
);
alter table ws_boards drop constraint if exists ws_boards_data_check;
alter table ws_boards add constraint ws_boards_data_check
  check (jsonb_typeof(data) = 'object' and pg_column_size(data) < 400000);
alter table ws_boards enable row level security;

drop policy if exists ws_boards_select on ws_boards;
create policy ws_boards_select on ws_boards for select to authenticated
  using (ws_can_view(session_id));
drop policy if exists ws_boards_insert on ws_boards;
create policy ws_boards_insert on ws_boards for insert to authenticated
  with check (ws_is_owner(session_id));
drop policy if exists ws_boards_update on ws_boards;
create policy ws_boards_update on ws_boards for update to authenticated
  using (ws_is_owner(session_id))
  with check (ws_is_owner(session_id));
revoke all on ws_boards from anon, authenticated;
grant select, insert, update on ws_boards to authenticated;

-- Fecha y autor de cada cambio los pone la base (la página no los puede alterar).
-- Un tablero solo existe para un taller de tipo «tablero»: los otros tipos guardan lo suyo en sus tablas de siempre.
create or replace function ws_boards_stamp() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from ws_sessions s where s.id = new.session_id and s.kind = 'tablero') then
    raise exception 'Solo los talleres de tipo tablero guardan un tablero.';
  end if;
  new.updated_at := now();
  new.updated_by := coalesce(auth.uid(), new.updated_by);
  return new;
end $$;
revoke execute on function ws_boards_stamp() from public, anon, authenticated;
drop trigger if exists ws_boards_stamp on ws_boards;
create trigger ws_boards_stamp before insert or update on ws_boards
  for each row execute function ws_boards_stamp();

insert into ws_schema_version(version) values ('2.12.0') on conflict (version) do nothing;

select
  (select count(*) from pg_constraint where conname = 'ws_sessions_kind_check' and pg_get_constraintdef(oid) like '%tablero%') as tipo,
  (select count(*) from pg_class c join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'public' and c.relname = 'ws_boards' and c.relrowsecurity) as tabla,
  (select count(*) from pg_policies where schemaname = 'public' and tablename = 'ws_boards') as reglas,
  (select version from ws_schema_version order by string_to_array(version,'.')::int[] desc limit 1) as version;
