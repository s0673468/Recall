-- Retain all rows. Reapply 016 to restore access.
begin;
revoke all on public.page_feedback from public, anon, authenticated, service_role;
drop policy if exists own on public.page_feedback;
commit;
