-- One choice per reader and page. A null reason clears it.
begin;
create table if not exists public.page_feedback (
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  node_id text not null references public.concept_pages(node_id) on delete cascade,
  reason text check (reason in ('helpful','confusing','wrong','too_long')),
  updated_at timestamptz not null,
  primary key (user_id,node_id)
);
alter table public.page_feedback enable row level security;
drop policy if exists own on public.page_feedback;
create policy own on public.page_feedback for all to authenticated
  using (auth.uid() = user_id) with check (auth.uid() = user_id);
revoke all on public.page_feedback from public, anon, authenticated;
grant select, insert, update on public.page_feedback to authenticated;
grant select on public.page_feedback to service_role;

create or replace function public.stamp_page_feedback()
returns trigger language plpgsql set search_path = pg_catalog as $$
begin
  new.updated_at := now();
  return new;
end;
$$;
revoke all on function public.stamp_page_feedback() from public, anon, authenticated;
drop trigger if exists stamp_page_feedback on public.page_feedback;
create trigger stamp_page_feedback before insert or update on public.page_feedback
  for each row execute function public.stamp_page_feedback();
commit;
