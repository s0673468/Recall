-- daily_review_stats: a card with desktop-era reps is not a new card.
--
-- 012 called a card new on the day of its first review_log row. A card
-- imported from desktop Anki has its lifetime reps in cards.reps but no Recall
-- review_log rows, so its first Recall review counted as a new card and
-- Track's Recall tile showed more new cards than German learned. Health's
-- Recall collector already treats reps minus the card's Recall review_log
-- rows above zero as desktop history, not new.
--
-- Only the new_cards rule changes. The signature, owner filter, fixed
-- UTC-03:00 study day, 0-400 day range check, SQL STABLE SECURITY INVOKER,
-- search_path and authenticated-only execute grant are 012's. The
-- desktop_history name marks this body; 012 never replaces it on a re-run.
-- Roll back with rollback/015_restore_daily_review_stats_012.sql.

begin;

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
  ), desktop_history as (
    -- A card imported from desktop Anki keeps its lifetime reps but has no
    -- Recall review_log rows. Each Recall review adds one row and one rep, so
    -- reps minus the card's Recall rows is its desktop-era rep count. Above
    -- zero, its first Recall review is not a new card (Health's collector
    -- counts the same way).
    select c.id as card_id
    from public.cards c
    join (
      select r.card_id, count(*) as recall_reviews
      from public.review_log r
      join (select distinct card_id from window_reviews) active using (card_id)
      where r.user_id = (select auth.uid())
      group by r.card_id
    ) logged on logged.card_id = c.id
    where c.user_id = (select auth.uid())
      and c.reps - logged.recall_reviews > 0
  ), timeline as (
    select * from previous_reviews
    union all
    select * from window_reviews
  ), classified as (
    select t.*,
           lag(t.id) over card_timeline is null
             and not exists (
               select 1 from desktop_history d where d.card_id = t.card_id
             ) as first_review,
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

revoke execute on function public.daily_review_stats(date, date) from public, anon, service_role;
grant execute on function public.daily_review_stats(date, date) to authenticated;

commit;
