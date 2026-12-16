-- Retain all rows. Reapply 016 to restore access.
begin;
revoke all on public.page_feedback from public, anon, authenticated;
-- Whole-database backups still enumerate this retained table.
grant select on public.page_feedback to service_role;
drop policy if exists own on public.page_feedback;
commit;
