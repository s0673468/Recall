-- Restore the pre-014 card -> note link (note_id only). Rows are untouched.
-- Another account can again attach a card to the owner's note; the schema
-- verifier reports this until 014 is re-applied.
begin;

alter table public.cards
  drop constraint if exists cards_note_id_fkey,
  add constraint cards_note_id_fkey foreign key (note_id)
    references public.notes (id) on delete cascade;
drop index if exists public.notes_id_user_id_key;

commit;
