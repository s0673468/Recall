-- One current choice per reader and page. Keep clears as tombstones so
-- a delayed offline write cannot undo a newer choice on another device.
begin;
create table if not exists public.page_feedback (
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  node_id text not null references public.concept_pages(node_id) on delete cascade,
  reason text check (reason in ('helpful','confusing','wrong','too_long')),
  changed_at timestamptz not null,
  primary key (user_id,node_id)
);
alter table public.page_feedback enable row level security;
drop policy if exists own on public.page_feedback;
create policy own on public.page_feedback for all to authenticated
  using (auth.uid() = user_id) with check (auth.uid() = user_id);
revoke all on public.page_feedback from public, anon, authenticated;
grant select, insert, update on public.page_feedback to authenticated;
grant select on public.page_feedback to service_role;

create or replace function public.keep_newer_page_feedback()
returns trigger language plpgsql set search_path = pg_catalog as $$
begin
  if new.changed_at < old.changed_at then return old; end if;
  return new;
end;
$$;
drop trigger if exists keep_newer on public.page_feedback;
create trigger keep_newer before update on public.page_feedback
  for each row execute function public.keep_newer_page_feedback();
commit;
