-- Side Quests: Credits verschenken. Einmal im Supabase SQL Editor ausführen (gefahrlos wiederholbar).

create table if not exists public.gifts (
  id uuid primary key default gen_random_uuid(),
  couple_id uuid not null references public.couples on delete cascade,
  from_user uuid not null references auth.users on delete cascade,
  to_user uuid not null references auth.users on delete cascade,
  amount int not null check (amount between 1 and 1000),
  note text check (note is null or char_length(note) <= 120),
  created_at timestamptz not null default now()
);
alter table public.gifts enable row level security;
drop policy if exists gifts_read on public.gifts;
create policy gifts_read on public.gifts for select to authenticated
  using (couple_id = public.my_couple());
grant select on public.gifts to authenticated;   -- Schreiben nur über send_gift()

-- Überweisung: prüft Paar, Empfänger und Guthaben in der Datenbank
create or replace function public.send_gift(p_to uuid, p_amount int, p_note text default null)
returns void language plpgsql security definer set search_path = public as $$
declare v_couple uuid := public.my_couple(); v_bal int;
begin
  if v_couple is null then raise exception 'Kein Paar gefunden'; end if;
  if p_to = auth.uid() or not exists (select 1 from public.members where user_id = p_to and couple_id = v_couple) then
    raise exception 'Empfänger ungültig';
  end if;
  if p_amount is null or p_amount < 1 or p_amount > 1000 then raise exception 'Betrag ungültig'; end if;
  select coalesce((select sum(reward) from public.quests where couple_id = v_couple and status = 'done' and to_user = auth.uid()), 0)
       - coalesce((select sum(cost) from public.wallet where couple_id = v_couple and buyer = auth.uid()), 0)
       + coalesce((select sum(amount) from public.gifts where couple_id = v_couple and to_user = auth.uid()), 0)
       - coalesce((select sum(amount) from public.gifts where couple_id = v_couple and from_user = auth.uid()), 0)
  into v_bal;
  if v_bal < p_amount then raise exception 'Nicht genug Credits'; end if;
  insert into public.gifts (couple_id, from_user, to_user, amount, note)
  values (v_couple, auth.uid(), p_to, p_amount, nullif(trim(p_note), ''));
end $$;
grant execute on function public.send_gift(uuid, int, text) to authenticated;

-- Live-Sync auf beiden Handys
do $$ begin
  alter publication supabase_realtime add table public.gifts;
exception when duplicate_object then null; end $$;
