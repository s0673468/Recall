-- Restore the deployed pre-013 owner defaults and the 008 review function.
begin;

alter table public.decks
  alter column user_id set default 'a0000000-0000-4000-8000-000000000001'::uuid;
alter table public.notes
  alter column user_id set default 'a0000000-0000-4000-8000-000000000001'::uuid;
alter table public.cards
  alter column user_id set default 'a0000000-0000-4000-8000-000000000001'::uuid;
alter table public.review_log
  alter column user_id set default 'a0000000-0000-4000-8000-000000000001'::uuid;
alter table public.note_flags
  alter column user_id set default 'a0000000-0000-4000-8000-000000000001'::uuid;
alter table public.user_settings
  alter column user_id set default 'a0000000-0000-4000-8000-000000000001'::uuid;

alter table public.review_log
  drop constraint if exists review_log_card_id_fkey,
  add constraint review_log_card_id_fkey foreign key (card_id)
    references public.cards (id) on delete cascade;
alter table public.note_flags
  drop constraint if exists note_flags_card_id_fkey,
  add constraint note_flags_card_id_fkey foreign key (card_id)
    references public.cards (id) on delete cascade;
drop index if exists public.cards_id_user_id_key;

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
  v_log_id bigint;
  v_reps integer;
  v_lapses integer;
  v_last timestamptz;
  v_card_found boolean;
  v_constraint text;
begin
  -- NULLs are distinct in a unique index, so NULL would defeat idempotency.
  if p_client_event_id is null then
    raise exception 'apply_review requires a client_event_id';
  end if;

  -- Ownership is enforced by RLS on this SELECT and the surrounding writes.
  -- An explicit user_id=auth.uid() predicate would make service-role/SQL-editor
  -- repair calls silently skip the merge while retaining the log row.
  select reps, lapses, last_review
    into v_reps, v_lapses, v_last
    from public.cards
   where id = p_card_id
   for update;
  v_card_found := found;

  if not v_card_found then
    -- Absent or hidden by RLS; this SECURITY INVOKER function cannot tell
    -- which without the FK. Only this branch catches an error, and it never
    -- merges: the subtransaction undoes nothing but the failed insert.
    begin
      insert into public.review_log (
        card_id, guid, rating, rating_at, stability_after, difficulty_after,
        due_after, state_after, elapsed_ms, device, client_event_id
      )
      values (
        p_card_id, p_guid, p_rating, p_rating_at, p_stability, p_difficulty,
        p_due, p_state, p_elapsed_ms, p_device, p_client_event_id
      )
      on conflict (card_id, client_event_id) do nothing
      returning id into v_log_id;
    exception when foreign_key_violation then
      get stacked diagnostics v_constraint = constraint_name;
      -- Any other foreign key (for example the owner) is still an error.
      if not exists (
        select 1
          from pg_catalog.pg_constraint
         where conname = v_constraint
           and conrelid = 'public.review_log'::regclass
           and confrelid = 'public.cards'::regclass
      ) then
        raise;
      end if;
      -- A card hard-deleted while its review was queued: acknowledge the
      -- event without a log row so later reviews are not held behind it.
      return 0;
    end;
  else
    insert into public.review_log (
      card_id, guid, rating, rating_at, stability_after, difficulty_after,
      due_after, state_after, elapsed_ms, device, client_event_id
    )
    values (
      p_card_id, p_guid, p_rating, p_rating_at, p_stability, p_difficulty,
      p_due, p_state, p_elapsed_ms, p_device, p_client_event_id
    )
    on conflict (card_id, client_event_id) do nothing
    returning id into v_log_id;
  end if;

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

  -- A card hidden by RLS keeps 006's behaviour: the log row, no merge.
  if not v_card_found then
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
