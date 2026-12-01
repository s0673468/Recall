-- A card must belong to the account that owns its note.
--
-- cards.note_id referenced notes(id) alone. Foreign-key checks ignore row-level
-- security, so a signed-in account could insert its own card on another
-- account's note: that confirmed which note ids exist there, and the owner's
-- later hard delete of the note cascaded into the other account's card. 013
-- closed the same gap for review_log and note_flags; this follows its pattern
-- with a composite link (note_id, user_id) -> notes (id, user_id).
--
-- The constraint keeps its name and ON DELETE CASCADE, so existing PostgREST
-- embeds (cards -> notes!inner) and note deletes behave as before. No row is
-- changed. Re-running is harmless.

begin;
-- Fail fast instead of queueing app reads behind an open sync transaction; retry if it times out.
set local lock_timeout = '5s';

-- Refuse, rather than fail part-way, when any existing card already belongs
-- to a different account than its note. Nothing is changed in that case.
do $precheck$
declare
  v_mismatched bigint;
  v_sample text;
begin
  select count(*), string_agg(id::text, ', ' order by id) filter (where rn <= 10)
    into v_mismatched, v_sample
    from (
      select c.id, row_number() over (order by c.id) as rn
        from public.cards c
        join public.notes n on n.id = c.note_id
       where c.user_id <> n.user_id
    ) mismatched;
  if v_mismatched > 0 then
    raise exception
      '014 refused: % card(s) belong to a different account than their note (first card ids: %); no rows changed',
      v_mismatched, v_sample;
  end if;
end
$precheck$;

create unique index if not exists notes_id_user_id_key on public.notes (id, user_id);

alter table public.cards
  drop constraint if exists cards_note_id_fkey,
  add constraint cards_note_id_fkey foreign key (note_id, user_id)
    references public.notes (id, user_id) on delete cascade;

commit;
