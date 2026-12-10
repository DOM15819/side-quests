-- Side Quests: Datenbank für zwei Personen. Einmal im Supabase SQL Editor ausführen.

create table public.couples (
  id uuid primary key default gen_random_uuid(),
  code text unique not null,
  created_at timestamptz not null default now()
);
create table public.members (
  user_id uuid primary key references auth.users on delete cascade,
  couple_id uuid not null references public.couples on delete cascade,
  name text not null check (char_length(name) between 1 and 20),
  created_at timestamptz not null default now()
);
create table public.quests (
  id uuid primary key default gen_random_uuid(),
  couple_id uuid not null references public.couples on delete cascade,
  from_user uuid not null,
  to_user uuid not null,
  title text not null check (char_length(title) between 1 and 60),
  descr text not null default '',
  place text,
  icon text,
  reward int not null check (reward between 1 and 10000),
  lat double precision not null,
  lng double precision not null,
  status text not null default 'open' check (status in ('open','pending','done')),
  proof text,
  note text,
  created_at timestamptz not null default now(),
  done_at timestamptz
);
create table public.offers (
  id uuid primary key default gen_random_uuid(),
  couple_id uuid not null references public.couples on delete cascade,
  owner uuid not null,
  title text not null check (char_length(title) between 1 and 60),
  descr text not null default '',
  cost int not null check (cost between 1 and 10000),
  created_at timestamptz not null default now()
);
create table public.wallet (
  id uuid primary key default gen_random_uuid(),
  couple_id uuid not null references public.couples on delete cascade,
  offer_id uuid,
  title text not null,
  owner uuid not null,
  buyer uuid not null,
  cost int not null check (cost >= 0),
  bought_at timestamptz not null default now(),
  redeemed_at timestamptz,
  delivered_at timestamptz
);
create table public.activity (
  id bigint generated always as identity primary key,
  couple_id uuid not null references public.couples on delete cascade,
  text text not null,
  created_at timestamptz not null default now()
);

-- Hilfsfunktion: zu welchem Paar gehöre ich?
create or replace function public.my_couple() returns uuid
language sql stable security definer set search_path = public as
$$ select couple_id from public.members where user_id = auth.uid() $$;

-- Paar erstellen oder per Code beitreten
create or replace function public.create_couple(p_name text) returns text
language plpgsql security definer set search_path = public as $$
declare v_id uuid; v_code text;
begin
  if auth.uid() is null then raise exception 'not signed in'; end if;
  if exists (select 1 from members where user_id = auth.uid()) then raise exception 'already in a couple'; end if;
  v_code := upper(substr(md5(random()::text || clock_timestamp()::text), 1, 6));
  insert into couples(code) values (v_code) returning id into v_id;
  insert into members(user_id, couple_id, name) values (auth.uid(), v_id, left(trim(p_name), 20));
  return v_code;
end $$;

create or replace function public.join_couple(p_code text, p_name text) returns void
language plpgsql security definer set search_path = public as $$
declare v_id uuid;
begin
  if auth.uid() is null then raise exception 'not signed in'; end if;
  if exists (select 1 from members where user_id = auth.uid()) then raise exception 'already in a couple'; end if;
  select id into v_id from couples where code = upper(trim(p_code));
  if v_id is null then raise exception 'code not found'; end if;
  if (select count(*) from members where couple_id = v_id) >= 2 then raise exception 'couple is full'; end if;
  insert into members(user_id, couple_id, name) values (auth.uid(), v_id, left(trim(p_name), 20));
end $$;

-- Zeilenschutz (RLS): jede Person sieht nur Daten des eigenen Paars
alter table public.couples  enable row level security;
alter table public.members  enable row level security;
alter table public.quests   enable row level security;
alter table public.offers   enable row level security;
alter table public.wallet   enable row level security;
alter table public.activity enable row level security;

create policy couples_read on public.couples for select to authenticated using (id = public.my_couple());
create policy members_read on public.members for select to authenticated using (couple_id = public.my_couple());
create policy members_rename on public.members for update to authenticated using (user_id = auth.uid()) with check (user_id = auth.uid() and couple_id = public.my_couple());

create policy quests_read   on public.quests for select to authenticated using (couple_id = public.my_couple());
create policy quests_insert on public.quests for insert to authenticated with check (couple_id = public.my_couple() and from_user = auth.uid());
create policy quests_update on public.quests for update to authenticated using (couple_id = public.my_couple()) with check (couple_id = public.my_couple());
create policy quests_delete on public.quests for delete to authenticated using (couple_id = public.my_couple() and from_user = auth.uid());

create policy offers_read   on public.offers for select to authenticated using (couple_id = public.my_couple());
create policy offers_insert on public.offers for insert to authenticated with check (couple_id = public.my_couple() and owner = auth.uid());
create policy offers_delete on public.offers for delete to authenticated using (couple_id = public.my_couple() and owner = auth.uid());

create policy wallet_read   on public.wallet for select to authenticated using (couple_id = public.my_couple());
create policy wallet_insert on public.wallet for insert to authenticated with check (couple_id = public.my_couple() and buyer = auth.uid());
create policy wallet_update on public.wallet for update to authenticated using (couple_id = public.my_couple()) with check (couple_id = public.my_couple());

create policy activity_read   on public.activity for select to authenticated using (couple_id = public.my_couple());
create policy activity_insert on public.activity for insert to authenticated with check (couple_id = public.my_couple());

-- Zugriff nur für eingeloggte Personen
grant usage on schema public to authenticated;
grant select on public.couples to authenticated;
grant select on public.members to authenticated;
grant update (name) on public.members to authenticated;
grant select, insert, update, delete on public.quests to authenticated;
grant select, insert, delete on public.offers to authenticated;
grant select, insert, update on public.wallet to authenticated;
grant select, insert on public.activity to authenticated;
revoke all on function public.my_couple() from public, anon;
revoke all on function public.create_couple(text) from public, anon;
revoke all on function public.join_couple(text, text) from public, anon;
grant execute on function public.my_couple() to authenticated;
grant execute on function public.create_couple(text) to authenticated;
grant execute on function public.join_couple(text, text) to authenticated;

-- Live-Updates
alter publication supabase_realtime add table public.quests, public.offers, public.wallet, public.activity, public.members;

-- Nachträglich für bestehende Datenbanken (Ort als eigene Spalte):
alter table public.quests add column if not exists place text;
alter table public.quests add column if not exists icon text;

-- Gespeicherte Orte (Zuhause, Arbeit ...) für das ganze Paar
create table if not exists public.places (
  id uuid primary key default gen_random_uuid(),
  couple_id uuid not null references public.couples on delete cascade,
  name text not null check (char_length(name) between 1 and 30),
  address text,
  lat double precision not null,
  lng double precision not null,
  created_at timestamptz not null default now()
);
alter table public.places enable row level security;
create policy places_read on public.places for select to authenticated using (couple_id = public.my_couple());
create policy places_insert on public.places for insert to authenticated with check (couple_id = public.my_couple());
create policy places_delete on public.places for delete to authenticated using (couple_id = public.my_couple());
grant select, insert, delete on public.places to authenticated;
alter publication supabase_realtime add table public.places;

-- Credits verschenken: siehe gifts.sql
