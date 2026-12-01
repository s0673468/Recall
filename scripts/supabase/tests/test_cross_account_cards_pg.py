"""Bug hunt (rls, 2026-12-01): a card must belong to the owner of its note.

013 made review_log and note_flags reference cards by (card_id, user_id), so
another account cannot attach rows to the owner's cards. cards.note_id still
references notes(id) alone: the foreign-key check ignores row-level security,
so another account can insert its own card on the owner's note. That confirms
which note ids exist in the owner's account, and the owner's later hard delete
of that note silently cascades into the other account's card.

The shared stand-in grants only what the migrations grant. A hosted Supabase
project also gives anon/authenticated Supabase's default API grants on tables
created in public (test_daily_review_stats_pg models the same for functions),
and no migration revokes them, so this test models those grants too.
"""
import unittest

import test_apply_review_pg as pg


class CrossAccountCardTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        pg.ApplyReviewPostgresTests.setUpClass()

    @classmethod
    def tearDownClass(cls):
        pg.ApplyReviewPostgresTests.tearDownClass()

    def setUp(self):
        self.runner = pg.ApplyReviewPostgresTests
        self.db = 'recall_cross_account_cards'
        self.runner.psql('postgres', f'create database {self.db} template recall_template')
        self.addCleanup(self.runner.psql, 'postgres', f'drop database {self.db}')
        self.runner.psql(self.db, 'grant all on all tables in schema public to anon, authenticated; '
                                  'grant all on all sequences in schema public to anon, authenticated')

    def test_card_writes_require_the_note_owner(self):
        # Fixture note 1 belongs to OWNER, note 3 to OTHER.
        for card_id, account, other_note in ((900, pg.OTHER, 1), (901, pg.OWNER, 3)):
            with self.subTest(account=account):
                with self.assertRaisesRegex(pg.SqlError, '23503'):
                    self.runner.psql(
                        self.db,
                        "insert into public.cards (id, note_id, guid, state) "
                        f"values ({card_id}, {other_note}, 'invented-cross-account', 0)",
                        as_user=account)
                self.assertEqual(
                    self.runner.psql(
                        self.db,
                        "select count(*) from public.cards "
                        "where guid = 'invented-cross-account'"),
                    '0')
