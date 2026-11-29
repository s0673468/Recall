-- Remove the daily stats endpoint without changing review history.
begin;

drop function if exists public.daily_review_stats(date, date);

commit;
