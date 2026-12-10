"""Bug hunt 2026-12-10 (writes): daily_review_stats counts a migrated card as new.

A card imported from desktop Anki carries its lifetime reps in cards.reps but
has no Recall review_log rows. Health's Recall collector
(collectors/recall.py, _candidates_without_desktop_history) treats such a card
as NOT new: reps - review_log rows > 0 means desktop-era history. Recall's
daily_review_stats (012), which Track reads for its Recall tile, counts the
card's first Recall review as a new card because it looks at review_log only.

Invented data only; disposable local PostgreSQL (see test_apply_review_pg.py).
"""
import unittest

import test_apply_review_pg as pg


class MigratedCardNewCardsPostgresTests(unittest.TestCase):
    runner = pg.ApplyReviewPostgresTests
    db = 'recall_bughunt_writes_new_cards'

    @classmethod
    def setUpClass(cls):
        cls.runner.setUpClass()
        cls.addClassCleanup(cls.runner.tearDownClass)

    def setUp(self):
        self.runner.psql('postgres', f'create database {self.db} template recall_template')
        self.addCleanup(self.runner.psql, 'postgres', f'drop database {self.db}')

    def sql(self, statement, as_user=None):
        return self.runner.psql(self.db, statement, as_user=as_user)

    def test_first_recall_review_of_card_with_desktop_reps_is_not_a_new_card(self):
        # Card 1: mature card imported with 30 desktop reps. Card 2: truly new.
        self.sql("update public.cards set reps = 30, state = 2 where id = 1")
        self.sql("update public.cards set reps = 0, state = 0, last_review = null where id = 2")
        at = '2026-12-10T15:00:00Z'  # 12:00 in Sao Paulo
        self.sql(pg.review(1, 'ev-migrated', rating_at=at), as_user=pg.OWNER)
        self.sql(pg.review(2, 'ev-new', rating_at=at), as_user=pg.OWNER)
        # Sanity: the server recorded both reviews; card 1 kept its desktop reps.
        self.assertEqual(self.sql("select reps from public.cards where id = 1"), '31')

        row = self.sql(
            "select reviews, new_cards from public.daily_review_stats("
            "'2026-12-10', '2026-12-10')",
            as_user=pg.OWNER,
        )
        # Only card 2 is new, as Health's collector counts it.
        self.assertEqual(row, '2|1')

    def test_015_rollback_restores_012_counting_and_reapply_fixes_it(self):
        self.sql("update public.cards set reps = 30, state = 2 where id = 1")
        self.sql(pg.review(1, 'ev-migrated', rating_at='2026-12-10T15:00:00Z'),
                 as_user=pg.OWNER)
        query = "select reviews, new_cards from public.daily_review_stats('2026-12-10', '2026-12-10')"
        verifier = pg.SUPABASE / 'verify' / 'verify_schema.sql'
        self.assertEqual(self.sql(query, as_user=pg.OWNER), '1|0')

        self.runner.psql(self.db, file=pg.SUPABASE / 'rollback' / '015_restore_daily_review_stats_012.sql')
        self.assertEqual(self.sql(query, as_user=pg.OWNER), '1|1')
        self.assertEqual(self.sql('select count(*) from public.review_log'), '1')
        with self.assertRaisesRegex(pg.SqlError, r'apply 015'):
            self.runner.psql(self.db, file=verifier)

        for _ in range(2):
            self.runner.psql(self.db, file=pg.SUPABASE / 'migrations' / '015_daily_review_stats_desktop_history.sql')
            self.assertEqual(self.sql(query, as_user=pg.OWNER), '1|0')
            self.assertIn('VERIFY OK', self.runner.psql(self.db, file=verifier))


if __name__ == '__main__':
    unittest.main()
