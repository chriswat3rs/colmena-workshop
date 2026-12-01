-- Colmena v2.13 · Tablero libre, etapa 2: la sala (el grupo participa desde su celular o computadora)
-- Córrela en Supabase → SQL Editor después de la v2.12 (migracion-v2-12-tablero.sql). Se puede repetir sin problema.
-- Qué agrega:
-- 1) ws_board_room: lo que la sala puede ver de un tablero. Lo escribe quien facilita al abrir la sala y al lanzar o
--    cerrar un reto: {"v":1,"open":true,"ended":false,"frames":[retos lanzados, con su pregunta y sus tarjetas]}.
--    La sala no lee la tabla: la consulta con ws_board_room_get(código), igual que entra con el código del taller.
-- 2) ws_board_answers: lo que responde cada participante en cada reto (su orden en una Escala, sus notas en un Muro).
--    Cada quien escribe y ve solo lo suyo, y solo mientras el reto está lanzado; quien facilita ve todo.
-- Después de correrla, actualiza la app (viene en esta misma versión). No cambia ninguna función de Supabase.
-- Al final sale una fila: tablas = 2, reglas = 6, funciones = 2, version = 2.13.0
-- ------------------------------------------------------------

do $$
declare v text;
begin
  if to_regclass('public.ws_schema_version') is null
     or not exists (select 1 from ws_schema_version where version = '2.12.0') then
    raise exception 'Primero corre migracion-v2-12-tablero.sql (v2.12) y después esta migración.';
  end if;
  select version into v from ws_schema_version order by string_to_array(version, '.')::int[] desc limit 1;
  if v is not null and string_to_array(v, '.')::int[] > array[2,13,0] then
    raise exception 'Tu base ya está en la versión %; no corras una migración anterior.', v;
  end if;
end $$;

-- ------------------------------------------------------------
-- 1) Lo que ve la sala
-- ------------------------------------------------------------
create table if not exists ws_board_room (
  session_id uuid primary key references ws_sessions(id) on delete cascade,
  data jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now()
);
alter table ws_board_room drop constraint if exists ws_board_room_data_check;
alter table ws_board_room add constraint ws_board_room_data_check
  check (jsonb_typeof(data) = 'object' and pg_column_size(data) < 200000);
alter table ws_board_room enable row level security;
drop policy if exists ws_board_room_select on ws_board_room;
create policy ws_board_room_select on ws_board_room for select to authenticated
  using (ws_can_view(session_id));
drop policy if exists ws_board_room_insert on ws_board_room;
create policy ws_board_room_insert on ws_board_room for insert to authenticated
  with check (ws_is_owner(session_id));
drop policy if exists ws_board_room_update on ws_board_room;
create policy ws_board_room_update on ws_board_room for update to authenticated
  using (ws_is_owner(session_id))
  with check (ws_is_owner(session_id));
revoke all on ws_board_room from anon, authenticated;
grant select, insert, update on ws_board_room to authenticated;

create or replace function ws_board_room_stamp() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from ws_sessions s where s.id = new.session_id and s.kind = 'tablero') then
    raise exception 'Solo los talleres de tipo tablero tienen sala de tablero.';
  end if;
  new.updated_at := now();
  return new;
end $$;
revoke execute on function ws_board_room_stamp() from public, anon, authenticated;
drop trigger if exists ws_board_room_stamp on ws_board_room;
create trigger ws_board_room_stamp before insert or update on ws_board_room
  for each row execute function ws_board_room_stamp();

-- La sala pregunta con el código del taller (quien no lo tiene no puede listar salas)
create or replace function ws_board_room_get(p_code text) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('data', r.data, 'updated_at', r.updated_at, 'phase', s.phase)
  from ws_sessions s left join ws_board_room r on r.session_id = s.id
  where s.code = upper(trim(p_code)) and s.kind = 'tablero';
$$;
revoke execute on function ws_board_room_get(text) from public, anon;
grant execute on function ws_board_room_get(text) to authenticated;

-- ¿Ese reto está lanzado ahora? (la sala abierta, el taller sin terminar y el reto entre los lanzados)
create or replace function ws_board_frame_live(p_session uuid, p_frame text) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from ws_board_room r, jsonb_array_elements(case when jsonb_typeof(r.data->'frames') = 'array' then r.data->'frames' else '[]'::jsonb end) f
    where r.session_id = p_session and coalesce(r.data->>'open', 'false') = 'true' and coalesce(r.data->>'ended', 'false') <> 'true'
      and f->>'id' = p_frame)
    and coalesce(ws_session_phase(p_session), 'closed') <> 'closed';
$$;
revoke execute on function ws_board_frame_live(uuid, text) from public, anon;
grant execute on function ws_board_frame_live(uuid, text) to authenticated;

-- ------------------------------------------------------------
-- 2) Lo que responde cada participante
--   Escala: {"order":["k1","k2",…]} (de la punta izquierda a la derecha) · Muro: {"notes":[{"id":"n1","t":"…"}]}
-- ------------------------------------------------------------
create table if not exists ws_board_answers (
  session_id uuid not null references ws_sessions(id) on delete cascade,
  frame_id text not null check (char_length(frame_id) between 1 and 24),
  participant_id uuid not null references ws_participants(id) on delete cascade,
  data jsonb not null default '{}'::jsonb,
  done boolean not null default false,
  updated_at timestamptz not null default now(),
  primary key (session_id, frame_id, participant_id)
);
alter table ws_board_answers drop constraint if exists ws_board_answers_data_check;
alter table ws_board_answers add constraint ws_board_answers_data_check
  check (jsonb_typeof(data) = 'object' and pg_column_size(data) < 8000);
alter table ws_board_answers enable row level security;
drop policy if exists ws_board_answers_select on ws_board_answers;
create policy ws_board_answers_select on ws_board_answers for select to authenticated
  using (participant_id = ws_my_participant(session_id) or ws_can_view(session_id));
drop policy if exists ws_board_answers_insert on ws_board_answers;
create policy ws_board_answers_insert on ws_board_answers for insert to authenticated
  with check (participant_id = ws_my_participant(session_id) and ws_board_frame_live(session_id, frame_id));
drop policy if exists ws_board_answers_update on ws_board_answers;
create policy ws_board_answers_update on ws_board_answers for update to authenticated
  using (participant_id = ws_my_participant(session_id))
  with check (participant_id = ws_my_participant(session_id) and ws_board_frame_live(session_id, frame_id));
revoke all on ws_board_answers from anon, authenticated;
grant select, insert, update on ws_board_answers to authenticated;

create or replace function ws_board_answers_stamp() returns trigger
language plpgsql set search_path = public as $$
begin
  new.updated_at := now();
  return new;
end $$;
revoke execute on function ws_board_answers_stamp() from public, anon, authenticated;
drop trigger if exists ws_board_answers_stamp on ws_board_answers;
create trigger ws_board_answers_stamp before insert or update on ws_board_answers
  for each row execute function ws_board_answers_stamp();

insert into ws_schema_version(version) values ('2.13.0') on conflict (version) do nothing;

select
  (select count(*) from pg_class c join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'public' and c.relname in ('ws_board_room','ws_board_answers') and c.relrowsecurity) as tablas,
  (select count(*) from pg_policies where schemaname = 'public' and tablename in ('ws_board_room','ws_board_answers')) as reglas,
  (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public' and p.proname in ('ws_board_room_get','ws_board_frame_live')) as funciones,
  (select version from ws_schema_version order by string_to_array(version,'.')::int[] desc limit 1) as version;
