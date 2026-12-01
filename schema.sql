-- =====================================================================
--  Liga Pro Pádel Álava · base de datos (Supabase)
--  Pégalo entero en Supabase > SQL Editor > New query > Run.
--  Se puede ejecutar más de una vez sin romper nada.
--  Todas las tablas llevan el prefijo liga_ para convivir con otros
--  proyectos en la misma base de datos.
-- =====================================================================

create extension if not exists pgcrypto;

-- ---------- tablas ----------
create table if not exists public.liga_teams (
  id           uuid primary key default gen_random_uuid(),
  name         text not null check (char_length(name) between 2 and 40),
  captain_name text check (char_length(captain_name) <= 60),
  club         text check (char_length(club) <= 60),
  crest        text check (crest is null or (char_length(crest) < 200000 and crest ~ '^data:image/(png|jpeg|webp);base64,[A-Za-z0-9+/=]+$')),
  players      jsonb not null default '[]'::jsonb
               check (jsonb_typeof(players) = 'array' and jsonb_array_length(players) between 4 and 6),
  owner_id     uuid references auth.users(id) on delete set null,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now()
);
create unique index if not exists liga_teams_name_key  on public.liga_teams (lower(name));
create unique index if not exists liga_teams_owner_key on public.liga_teams (owner_id) where owner_id is not null;

create table if not exists public.liga_profiles (
  id          uuid primary key references auth.users(id) on delete cascade,
  name        text not null check (char_length(name) between 2 and 60),
  want        text not null default 'jugador' check (want in ('jugador','capitan')),
  want_team   uuid references public.liga_teams(id) on delete set null,
  want_player text,
  role        text not null default 'pendiente' check (role in ('pendiente','jugador','capitan','admin')),
  team_id     uuid references public.liga_teams(id) on delete set null,
  player_id   text,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);

create table if not exists public.liga_team_contacts (
  team_id uuid primary key references public.liga_teams(id) on delete cascade,
  phone   text check (char_length(phone) <= 20),
  email   text check (char_length(email) <= 80),
  players jsonb not null default '{}'::jsonb check (jsonb_typeof(players) = 'object')
);

create table if not exists public.liga_league (
  id         int primary key default 1 check (id = 1),
  closed     boolean not null default false,
  team_order uuid[] not null default '{}',
  closed_at  timestamptz
);
insert into public.liga_league (id) values (1) on conflict (id) do nothing;

create table if not exists public.liga_lineups (
  match_key text not null check (char_length(match_key) <= 120),
  team_id   uuid not null references public.liga_teams(id) on delete cascade,
  pair      text[] not null check (array_length(pair, 1) = 2),
  sub       text,
  match_at  timestamptz not null,
  sent_at   timestamptz not null default now(),
  sent_by   uuid default auth.uid(),
  primary key (match_key, team_id)
);

create table if not exists public.liga_actas (
  match_key text primary key check (char_length(match_key) <= 120),
  home      uuid not null references public.liga_teams(id) on delete cascade,
  away      uuid not null references public.liga_teams(id) on delete cascade,
  home_pair text[] not null check (array_length(home_pair, 1) = 2),
  away_pair text[] not null check (array_length(away_pair, 1) = 2),
  sets      jsonb not null check (jsonb_typeof(sets) = 'array' and jsonb_array_length(sets) between 2 and 3),
  notes     text check (char_length(notes) <= 500),
  lab       text check (char_length(lab) <= 120),
  filled_by uuid default auth.uid(),
  filled_at timestamptz not null default now()
);

create table if not exists public.liga_payments (
  team_id   uuid not null references public.liga_teams(id) on delete cascade,
  player_id text not null,
  paid_at   timestamptz not null default now(),
  primary key (team_id, player_id)
);

-- ---------- funciones de permisos ----------
create or replace function public.liga_my_role() returns text
language sql stable security definer set search_path = public as $$
  select role from public.liga_profiles where id = auth.uid()
$$;

create or replace function public.liga_is_admin() returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((select role = 'admin' from public.liga_profiles where id = auth.uid()), false)
$$;

create or replace function public.liga_is_captain_of(t uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.liga_teams tm
    join public.liga_profiles p on p.id = tm.owner_id
    where tm.id = t and tm.owner_id = auth.uid() and p.role in ('capitan','admin')
  )
$$;

create or replace function public.liga_league_closed() returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((select closed from public.liga_league where id = 1), false)
$$;

-- ---------- disparadores ----------
create or replace function public.liga_touch() returns trigger language plpgsql as $$
begin new.updated_at := now(); return new; end $$;

create or replace function public.liga_profile_guard() returns trigger
language plpgsql set search_path = public as $$
begin
  -- solo el administrador cambia roles y vinculaciones (el SQL Editor de Supabase también puede)
  if current_user in ('authenticated','anon') and not public.liga_is_admin() then
    if tg_op = 'INSERT' then
      new.role := 'pendiente'; new.team_id := null; new.player_id := null;
    else
      new.role := old.role; new.team_id := old.team_id; new.player_id := old.player_id;
    end if;
  end if;
  new.updated_at := now();
  return new;
end $$;

create or replace function public.liga_lineup_stamp() returns trigger language plpgsql as $$
begin new.sent_at := now(); new.sent_by := auth.uid(); return new; end $$;

create or replace function public.liga_acta_stamp() returns trigger language plpgsql as $$
begin new.filled_at := now(); new.filled_by := auth.uid(); return new; end $$;

drop trigger if exists liga_teams_touch on public.liga_teams;
create trigger liga_teams_touch before update on public.liga_teams for each row execute function public.liga_touch();
drop trigger if exists liga_profiles_guard on public.liga_profiles;
create trigger liga_profiles_guard before insert or update on public.liga_profiles for each row execute function public.liga_profile_guard();
drop trigger if exists liga_lineups_stamp on public.liga_lineups;
create trigger liga_lineups_stamp before insert or update on public.liga_lineups for each row execute function public.liga_lineup_stamp();
drop trigger if exists liga_actas_stamp on public.liga_actas;
create trigger liga_actas_stamp before insert or update on public.liga_actas for each row execute function public.liga_acta_stamp();

-- ---------- seguridad por filas ----------
alter table public.liga_profiles      enable row level security;
alter table public.liga_teams         enable row level security;
alter table public.liga_team_contacts enable row level security;
alter table public.liga_league        enable row level security;
alter table public.liga_lineups       enable row level security;
alter table public.liga_actas         enable row level security;
alter table public.liga_payments      enable row level security;

do $$ declare r record; begin
  for r in select policyname, tablename from pg_policies where schemaname = 'public' and tablename like 'liga\_%' loop
    execute format('drop policy %I on public.%I', r.policyname, r.tablename);
  end loop;
end $$;

-- perfiles: todos leen; cada uno crea y edita el suyo; el admin edita y borra cualquiera
create policy "perfiles lectura"  on public.liga_profiles for select using (true);
create policy "perfil propio"     on public.liga_profiles for insert to authenticated with check (id = auth.uid());
create policy "perfil editar"     on public.liga_profiles for update to authenticated using (id = auth.uid() or public.liga_is_admin()) with check (id = auth.uid() or public.liga_is_admin());
create policy "perfil borrar"     on public.liga_profiles for delete to authenticated using (public.liga_is_admin());

-- equipos: todos leen; el capitán aprobado crea y edita el suyo (mientras haya inscripciones abiertas); el admin todo
create policy "equipos lectura"   on public.liga_teams for select using (true);
create policy "equipo crear"      on public.liga_teams for insert to authenticated with check (
  public.liga_is_admin() or (owner_id = auth.uid() and public.liga_my_role() = 'capitan' and not public.liga_league_closed()));
create policy "equipo editar"     on public.liga_teams for update to authenticated
  using (public.liga_is_admin() or (owner_id = auth.uid() and public.liga_my_role() = 'capitan'))
  with check (public.liga_is_admin() or owner_id = auth.uid());
create policy "equipo borrar"     on public.liga_teams for delete to authenticated using (public.liga_is_admin());

-- contactos (teléfonos y emails): solo el admin y el capitán de ese equipo
create policy "contactos"         on public.liga_team_contacts for all to authenticated
  using (public.liga_is_admin() or public.liga_is_captain_of(team_id))
  with check (public.liga_is_admin() or public.liga_is_captain_of(team_id));

-- liga (cierre de inscripciones y orden oficial)
create policy "liga lectura"      on public.liga_league for select using (true);
create policy "liga admin"        on public.liga_league for update to authenticated using (public.liga_is_admin()) with check (public.liga_is_admin());

-- convocatorias: todos leen; el capitán de ese equipo o el admin escriben
create policy "convocatorias lectura" on public.liga_lineups for select using (true);
create policy "convocatoria crear"    on public.liga_lineups for insert to authenticated with check (public.liga_is_admin() or public.liga_is_captain_of(team_id));
create policy "convocatoria editar"   on public.liga_lineups for update to authenticated
  using (public.liga_is_admin() or public.liga_is_captain_of(team_id))
  with check (public.liga_is_admin() or public.liga_is_captain_of(team_id));
create policy "convocatoria borrar"   on public.liga_lineups for delete to authenticated using (public.liga_is_admin());

-- actas: todos leen; los capitanes de los dos equipos del partido o el admin escriben
create policy "actas lectura"     on public.liga_actas for select using (true);
create policy "acta crear"        on public.liga_actas for insert to authenticated
  with check (public.liga_is_admin() or public.liga_is_captain_of(home) or public.liga_is_captain_of(away));
create policy "acta editar"       on public.liga_actas for update to authenticated
  using (public.liga_is_admin() or public.liga_is_captain_of(home) or public.liga_is_captain_of(away))
  with check (public.liga_is_admin() or public.liga_is_captain_of(home) or public.liga_is_captain_of(away));
create policy "acta borrar"       on public.liga_actas for delete to authenticated using (public.liga_is_admin());

-- pagos: todos leen; solo el admin marca
create policy "pagos lectura"     on public.liga_payments for select using (true);
create policy "pagos admin"       on public.liga_payments for all to authenticated using (public.liga_is_admin()) with check (public.liga_is_admin());

-- ---------- tiempo real ----------
do $$ declare t text; begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    foreach t in array array['liga_profiles','liga_teams','liga_league','liga_lineups','liga_actas','liga_payments'] loop
      if not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = t) then
        execute format('alter publication supabase_realtime add table public.%I', t);
      end if;
    end loop;
  end if;
end $$;

-- ---------- permisos de la API ----------
grant usage on schema public to anon, authenticated;
grant select on public.liga_profiles, public.liga_teams, public.liga_league, public.liga_lineups, public.liga_actas, public.liga_payments to anon, authenticated;
grant insert, update, delete on public.liga_profiles, public.liga_teams, public.liga_team_contacts, public.liga_league, public.liga_lineups, public.liga_actas, public.liga_payments to authenticated;
grant select on public.liga_team_contacts to authenticated;
grant execute on function public.liga_my_role(), public.liga_is_admin(), public.liga_is_captain_of(uuid), public.liga_league_closed() to anon, authenticated;

-- =====================================================================
--  Después de crear tu cuenta en la web, hazte administrador
--  (cambia el email por el tuyo y ejecútalo una sola vez):
--
--  update public.liga_profiles set role = 'admin'
--  where id = (select id from auth.users where email = 'TU_EMAIL@ejemplo.com');
-- =====================================================================

