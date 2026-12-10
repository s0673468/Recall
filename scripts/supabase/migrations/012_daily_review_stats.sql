-- Daily study activity for the signed-in owner.
begin;

-- Never replace a newer daily_review_stats on a re-run: 015's body is the
-- only one with desktop_history. The function text below is unchanged, so a
-- fresh install still gets this body until 015 replaces it.
do $replace$
begin
  if not exists (
    select 1 from pg_catalog.pg_proc
     where oid = to_regprocedure('public.daily_review_stats(date,date)')
       and prosrc like '%desktop_history%'
  ) then
create or replace function public.daily_review_stats(p_from date, p_to date)
returns table (
  day date,
  reviews integer,
  new_cards integer,
  study_seconds integer,
  retention numeric
)
language sql
stable
security invoker
set search_path = public, pg_temp
as $function$
  -- SQL functions have no RAISE. A separate statement makes validation run
  -- even when the aggregate would find no reviews.
  select case
    when valid_window then true
    else format(
      'daily_review_stats requires finite dates 0 to 400 days apart in ascending order (from %s, to %s)',
      p_from, p_to
    )::boolean
  end
  from (
    select case when isfinite(p_from) and isfinite(p_to)
                then p_to - p_from between 0 and 400
           end as valid_window
  ) checked;

  -- StudyDay uses a fixed UTC-03:00, including for historical data.
  with bounds as (
    select p_from::timestamp at time zone interval '-03:00' as start_at,
           (p_to::timestamp + interval '1 day') at time zone interval '-03:00' as end_at
  ), window_reviews as (
    select r.id, r.card_id, r.rating_at, r.rating, r.state_after, r.elapsed_ms
    from public.review_log r cross join bounds b
    where r.user_id = (select auth.uid())
      and r.rating_at >= b.start_at and r.rating_at < b.end_at
  ), previous_reviews as (
    -- Only the latest pre-window row for each active card is needed. Its
    -- presence also tells us the card was introduced before the window.
    select distinct on (r.card_id)
      r.id, r.card_id, r.rating_at, r.rating, r.state_after, r.elapsed_ms
    from public.review_log r
    join (select distinct card_id from window_reviews) active using (card_id)
    cross join bounds b
    where r.user_id = (select auth.uid()) and r.rating_at < b.start_at
    order by r.card_id, r.rating_at desc, r.id desc
  ), timeline as (
    select * from previous_reviews
    union all
    select * from window_reviews
  ), classified as (
    select t.*,
           lag(t.id) over card_timeline is null as first_review,
           lag(t.state_after) over card_timeline as previous_state
    from timeline t
    window card_timeline as (partition by t.card_id order by t.rating_at, t.id)
  )
  select (r.rating_at at time zone interval '-03:00')::date as day,
         count(*)::integer as reviews,
         (count(*) filter (where r.first_review))::integer as new_cards,
         (sum(r.elapsed_ms) / 1000)::integer as study_seconds,
         avg((r.rating >= 2)::integer) filter (
           where r.state_after is null
              or (r.previous_state is distinct from 3
                  and (r.state_after = 2 or (r.state_after = 3 and r.rating = 1)))
         ) as retention
  from classified r cross join bounds b
  where r.rating_at >= b.start_at
  group by 1
  order by 1;
$function$;
  end if;
end
$replace$;

revoke execute on function public.daily_review_stats(date, date) from public, anon, service_role;
grant execute on function public.daily_review_stats(date, date) to authenticated;

commit;
