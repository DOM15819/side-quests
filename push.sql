-- Side Quests: Push-Benachrichtigungen. Einmal im Supabase SQL Editor ausführen (gefahrlos wiederholbar).

-- 1) Wer hat die Aktion ausgelöst? (damit man sich nicht selbst benachrichtigt)
alter table public.activity add column if not exists actor uuid default auth.uid();

-- 2) Geräte, die Nachrichten empfangen wollen
create table if not exists public.push_subs (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users on delete cascade,
  endpoint text not null unique,
  sub jsonb not null,
  created_at timestamptz not null default now()
);
alter table public.push_subs enable row level security;
drop policy if exists push_subs_own on public.push_subs;
create policy push_subs_own on public.push_subs for all to authenticated
  using (user_id = auth.uid()) with check (user_id = auth.uid());
grant select, insert, update, delete on public.push_subs to authenticated;

-- 3) Geheime Einstellungen (Schlüssel). Für die App nicht lesbar, nur für die Funktion.
create table if not exists public.push_config (k text primary key, v text not null);
alter table public.push_config enable row level security;
revoke all on public.push_config from anon, authenticated;
insert into public.push_config (k, v) values ('hook_secret', replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', ''))
  on conflict (k) do nothing;

-- 4) Die Funktion darf lesen und aufräumen
grant usage on schema public to service_role;
grant select, insert, update on public.push_config to service_role;
grant select, delete on public.push_subs to service_role;
grant select on public.members to service_role;

-- 5) Bei jedem neuen Eintrag im Verlauf die Funktion „push“ anstoßen
create extension if not exists pg_net with schema extensions;

create or replace function public.notify_push() returns trigger
language plpgsql security definer set search_path = public, extensions as $$
declare s text;
begin
  select v into s from public.push_config where k = 'hook_secret';
  perform net.http_post(
    url := 'https://tbamqkvqxbtxnvyynkso.supabase.co/functions/v1/push',
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-push-secret', s),
    body := jsonb_build_object('record', to_jsonb(new))
  );
  return new;
exception when others then
  return new;   -- ein Push-Fehler darf nie das Speichern verhindern
end $$;

drop trigger if exists activity_push on public.activity;
create trigger activity_push after insert on public.activity
  for each row execute function public.notify_push();

-- 6) Anzeige in der App: Hat mein Partner Benachrichtigungen eingeschaltet?
create or replace function public.partner_push_count() returns int
language sql stable security definer set search_path = public as $$
  select count(*)::int from public.push_subs ps
  join public.members m on m.user_id = ps.user_id
  where m.couple_id = public.my_couple() and ps.user_id <> auth.uid()
$$;
grant execute on function public.partner_push_count() to authenticated;
