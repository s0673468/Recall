"""Exercise the daily review RPC using the disposable PostgreSQL harness."""
from collections import defaultdict
from datetime import date, datetime, timedelta, timezone
import random
import unittest

import test_apply_review_pg as pg


SIGNATURE = "public.daily_review_stats(date,date)"
MIGRATION = pg.SUPABASE / "migrations" / "012_daily_review_stats.sql"
ROLLBACK = pg.SUPABASE / "rollback" / "012_drop_daily_review_stats.sql"
# 015 replaces 012's body; the full contract is both, in order.
DESKTOP_HISTORY = pg.SUPABASE / "migrations" / "015_daily_review_stats_desktop_history.sql"
VERIFY = pg.SUPABASE / "verify" / "verify_schema.sql"


def _query(start, end):
    return f"select * from public.daily_review_stats({start}, {end}) order by day"


def _reference(rows, start, end):
    """Track the first and last recorded review as each card is encountered."""
    previous_states = {}
    days = defaultdict(list)
    for _, card, at, rating, state, elapsed_ms in sorted(rows, key=lambda row: row[2]):
        first = card not in previous_states
        was_relearning = previous_states.get(card) == 3
        previous_states[card] = state
        eligible = (
            state is None
            or (state == 2 and not was_relearning)
            or (state == 3 and rating == 1 and not was_relearning)
        )
        day = (at - timedelta(hours=3)).date()
        if start <= day <= end:
            days[day].append((first, elapsed_ms, rating >= 2 if eligible else None))

    result = []
    for day, reviews in sorted(days.items()):
        durations = [ms for _, ms, _ in reviews if ms is not None]
        eligible = [passed for _, _, passed in reviews if passed is not None]
        result.append((day, len(reviews), sum(first for first, _, _ in reviews),
                       sum(durations) // 1000 if durations else None,
                       sum(eligible) / len(eligible) if eligible else None))
    return result


class DailyReviewStatsPostgresTests(unittest.TestCase):
    runner = pg.ApplyReviewPostgresTests
    db = 'recall_daily_stats_test'

    @classmethod
    def setUpClass(cls):
        cls.runner.setUpClass()
        cls.addClassCleanup(cls.runner.tearDownClass)

    def setUp(self):
        self.runner.psql('postgres', f'create database {self.db} template recall_template')
        self.addCleanup(self.runner.psql, 'postgres', f'drop database {self.db}')

    def sql(self, statement, as_user=None):
        return self.runner.psql(self.db, statement, as_user=as_user)

    def stats(self, start, end, user=pg.OWNER):
        return self.sql(_query(f"'{start}'", f"'{end}'"), as_user=user)

    def insert_reviews(self, rows):
        def sql_value(value):
            return 'null' if value is None else str(value)

        values = ', '.join(
            f"('{user}', {card}, 'synthetic', '{at}', {rating}, "
            f"{sql_value(state)}, {sql_value(elapsed_ms)})"
            for user, card, at, rating, state, elapsed_ms in rows
        )
        self.sql("insert into public.review_log "
                 "(user_id, card_id, guid, rating_at, rating, state_after, elapsed_ms) "
                 f"values {values}")

    def test_study_midnight_isolation_and_unknown_values(self):
        self.insert_reviews([
            (pg.OWNER, 1, '2026-01-16 02:30Z', 3, 1, 600),  # Jan 15, 23:30
            (pg.OWNER, 1, '2026-01-16 03:30Z', 3, 2, 1900),  # Jan 16, 00:30
            (pg.OTHER, 3, '2026-01-16 03:30Z', 1, 3, None),
            (pg.OTHER, 3, '2026-01-18 03:30Z', 3, 1, None),
        ])
        start, end = "'2026-01-15'", "'2026-01-18'"
        query = _query(start, end)
        expected = '2026-01-15|1|1|0|\n2026-01-16|1|0|1|1.00000000000000000000'
        self.assertEqual(self.sql(f"set time zone 'Pacific/Auckland'; {query}", pg.OWNER), expected)
        self.assertEqual(self.stats('2026-01-15', '2026-01-18', pg.OTHER),
                         '2026-01-16|1|1||0.00000000000000000000\n2026-01-18|1|0||')
        self.assertEqual(self.sql(f'set role authenticated; {query}'), '')
        with self.assertRaisesRegex(pg.SqlError, '42501.*permission denied'):
            self.sql(f'set role anon; {query}')

        # Superuser bypasses RLS, so this checks the RPC's owner filter itself.
        self.assertEqual(self.sql(f"set request.jwt.claim.sub = '{pg.OWNER}'; {query}"), expected)
        # A stricter SELECT policy can veto rows even for their owner.
        self.sql('create policy daily_stats_test on public.review_log '
                 'as restrictive for select to authenticated using (false)')
        self.assertEqual(self.stats('2026-01-15', '2026-01-18'), '')

    def test_retention_uses_pre_window_state_and_stable_tie_order(self):
        self.insert_reviews([
            (pg.OWNER, 1, '2026-01-15 03:00Z', 3, 2, None),
            (pg.OWNER, 1, '2026-01-15 03:00Z', 1, 3, None),
            (pg.OWNER, 1, '2026-01-16 03:00Z', 3, 2, 600),  # graduate; excluded
            (pg.OWNER, 1, '2026-01-16 03:00Z', 3, 2, 600),  # eligible pass
            (pg.OWNER, 1, '2026-01-16 10:00Z', 1, 3, None), # lapse; eligible fail
            (pg.OWNER, 1, '2026-01-16 11:00Z', 1, 3, None), # repeat; excluded
            (pg.OWNER, 2, '2026-01-16 11:00Z', 2, None, None), # eligible legacy
            (pg.OWNER, 1, '2026-01-17 03:00Z', 4, 2, None), # beyond upper bound
        ])
        self.assertEqual(self.stats('2026-01-16', '2026-01-16'),
                         '2026-01-16|5|1|1|0.66666666666666666667')

    def test_study_day_matches_fixed_offset_even_during_historical_dst(self):
        self.insert_reviews([(pg.OWNER, 1, '2018-12-02 02:30Z', 3, 1, None)])
        self.assertEqual(self.stats('2018-12-01', '2018-12-02'), '2018-12-01|1|1||')

    def test_window_bounds_even_when_no_reviews_exist(self):
        self.assertEqual(self.stats('2025-01-01', '2026-02-05'), '')  # 400 days
        for start, end in (("'2025-01-01'", "'2026-02-06'"),
                           ("'2026-01-02'", "'2026-01-01'"),
                           ("null", "'2026-01-01'"),
                           ("'2026-01-01'", "'infinity'")):
            with self.subTest(start=start, end=end):
                with self.assertRaisesRegex(pg.SqlError, 'daily_review_stats requires finite dates'):
                    self.sql(_query(start, end), pg.OWNER)

    def test_200_random_reviews_match_reference(self):
        cards = [(pg.OWNER, card) for card in range(10, 20)]
        cards += [(pg.OTHER, card) for card in range(20, 24)]
        values = ', '.join(
            f"({card}, '{user}', {3 if user == pg.OTHER else 1}, 'synthetic-{card}')"
            for user, card in cards
        )
        self.sql(f'insert into public.cards (id, user_id, note_id, guid) values {values}')
        rng = random.Random(60512)
        base = datetime(2026, 1, 1, tzinfo=timezone.utc)
        rows = []
        for _ in range(200):
            user, card = rng.choice(cards)
            # Some cards debuted before the window. Others start within it.
            offset = timedelta(days=rng.randrange(0 if card % 2 else 6, 20),
                               minutes=rng.randrange(1440))
            rows.append((user, card, base + offset, rng.randint(1, 4),
                         rng.choice([None, 1, 2, 2, 3]),
                         rng.choice([None, 0, 550, 1750, 12000])))
        self.insert_reviews(rows)
        start, end = date(2026, 1, 6), date(2026, 1, 17)
        for user in (pg.OWNER, pg.OTHER):
            with self.subTest(user=user):
                result = self.stats(start, end, user).splitlines()
                expected = _reference([row for row in rows if row[0] == user], start, end)
                self.assertEqual(len(result), len(expected))
                for line, reference in zip(result, expected, strict=True):
                    day, count, introduced, seconds, retention = line.split('|')
                    self.assertEqual((date.fromisoformat(day), int(count), int(introduced),
                                      int(seconds) if seconds else None), reference[:4])
                    if reference[4] is None:
                        self.assertEqual(retention, '')
                    else:
                        self.assertAlmostEqual(float(retention), reference[4], places=14)

    def test_rollback_preserves_rows_and_reapply_removes_default_api_grants(self):
        self.insert_reviews([(pg.OWNER, 1, '2026-01-16 03:30Z', 3, 1, None)])
        before = self.stats('2026-01-16', '2026-01-16')
        self.runner.psql(self.db, file=ROLLBACK)
        self.assertEqual(self.sql(f"select to_regprocedure('{SIGNATURE}') is null"), 't')
        self.assertEqual(self.sql('select count(*) from public.review_log'), '1')
        with self.assertRaisesRegex(pg.SqlError, 'daily_review_stats.*is absent'):
            self.runner.psql(self.db, file=VERIFY)

        self.sql('alter default privileges in schema public grant execute on functions '
                 'to anon, authenticated, service_role')
        for _ in range(2):
            self.runner.psql(self.db, file=MIGRATION)
            self.runner.psql(self.db, file=DESKTOP_HISTORY)
            self.assertEqual(self.stats('2026-01-16', '2026-01-16'), before)
            self.assertIn('VERIFY OK', self.runner.psql(self.db, file=VERIFY))
        self.sql(f'grant execute on function {SIGNATURE} to public')
        with self.assertRaisesRegex(pg.SqlError, 'daily_review_stats execute grants'):
            self.runner.psql(self.db, file=VERIFY)
