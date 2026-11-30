-- Use the signed-in owner for new rows and keep the sync owner for no-JWT writes.
begin;

alter table public.decks
  alter column user_id set default coalesce(auth.uid(), 'a0000000-0000-4000-8000-000000000001'::uuid);
alter table public.notes
  alter column user_id set default coalesce(auth.uid(), 'a0000000-0000-4000-8000-000000000001'::uuid);
alter table public.cards
  alter column user_id set default coalesce(auth.uid(), 'a0000000-0000-4000-8000-000000000001'::uuid);
alter table public.review_log
  alter column user_id set default coalesce(auth.uid(), 'a0000000-0000-4000-8000-000000000001'::uuid);
alter table public.note_flags
  alter column user_id set default coalesce(auth.uid(), 'a0000000-0000-4000-8000-000000000001'::uuid);
alter table public.user_settings
  alter column user_id set default coalesce(auth.uid(), 'a0000000-0000-4000-8000-000000000001'::uuid);

-- Keep one card relationship per table for existing PostgREST embeds.
create unique index if not exists cards_id_user_id_key on public.cards (id, user_id);
alter table public.review_log
  drop constraint if exists review_log_card_id_fkey,
  add constraint review_log_card_id_fkey foreign key (card_id, user_id)
    references public.cards (id, user_id) on delete cascade;
alter table public.note_flags
  drop constraint if exists note_flags_card_id_fkey,
  add constraint note_flags_card_id_fkey foreign key (card_id, user_id)
    references public.cards (id, user_id) on delete cascade;

create or replace function public.apply_review(
  p_card_id bigint,
  p_guid text,
  p_rating smallint,
  p_rating_at timestamptz,
  p_stability real,
  p_difficulty real,
  p_due timestamptz,
  p_state smallint,
  p_lapsed boolean,
  p_elapsed_ms integer,
  p_device text,
  p_client_event_id text
) returns bigint
language plpgsql
security invoker
set search_path = public, pg_temp
as $$
declare
  v_owner_id uuid := coalesce(auth.uid(), 'a0000000-0000-4000-8000-000000000001'::uuid);
  v_log_id bigint;
  v_reps integer;
  v_lapses integer;
  v_last timestamptz;
begin
  -- NULLs are distinct in a unique index, so NULL would defeat idempotency.
  if p_client_event_id is null then
    raise exception 'apply_review requires a client_event_id';
  end if;

  -- Apply the same owner check to signed-in and no-JWT maintenance calls.
  select reps, lapses, last_review
    into v_reps, v_lapses, v_last
    from public.cards
   where id = p_card_id
     and user_id = v_owner_id
   for update;

  -- Acknowledge deleted cards and cards outside the resolved owner's account
  -- without reserving an event or modifying any row.
  if not found then
    return 0;
  end if;

  insert into public.review_log (
    user_id, card_id, guid, rating, rating_at, stability_after,
    difficulty_after, due_after, state_after, elapsed_ms, device, client_event_id
  )
  values (
    v_owner_id, p_card_id, p_guid, p_rating, p_rating_at, p_stability,
    p_difficulty, p_due, p_state, p_elapsed_ms, p_device, p_client_event_id
  )
  on conflict (card_id, client_event_id) do nothing
  returning id into v_log_id;

  -- A committed log row implies a committed merge because both happen in this
  -- function transaction. Do not wrap the merge in a caught EXCEPTION block or
  -- insert client_event_id review rows through another path.
  if v_log_id is null then
    select id into v_log_id
      from public.review_log
     where card_id = p_card_id
       and client_event_id = p_client_event_id;
    return v_log_id;
  end if;

  if v_last is null or p_rating_at > v_last then
    update public.cards
       set reps = v_reps + 1,
           lapses = v_lapses + (case when p_lapsed then 1 else 0 end),
           cloud_seen = true,
           stability = p_stability,
           difficulty = p_difficulty,
           due = p_due,
           state = p_state,
           last_review = p_rating_at
     where id = p_card_id;
  else
    update public.cards
       set reps = v_reps + 1,
           lapses = v_lapses + (case when p_lapsed then 1 else 0 end),
           cloud_seen = true
     where id = p_card_id;
  end if;

  return v_log_id;
end;
$$;

commit;
