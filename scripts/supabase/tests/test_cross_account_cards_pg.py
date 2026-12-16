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

        # 016 explicitly revokes those creation-time defaults for page feedback.
        self.runner.psql(self.db, file=pg.SUPABASE / 'migrations/016_page_feedback.sql')
        with self.assertRaisesRegex(pg.SqlError, 'permission denied'):
            self.runner.psql(self.db, 'set role anon; select * from public.page_feedback')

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

    def test_card_links_keep_working_for_the_owner(self):
        self.runner.psql(self.db, "insert into public.cards (id, note_id, guid, state) "
                                  "values (902, 2, 'invented-own-note', 0)", as_user=pg.OWNER)
        self.assertEqual(self.runner.psql(
            self.db, "select count(*) from public.cards c join public.notes n "
                     "on n.id = c.note_id where c.id = 902", as_user=pg.OWNER), '1')
        # Hard-deleting a note still removes its cards.
        self.runner.psql(self.db, "delete from public.notes where id = 2")
        self.assertEqual(self.runner.psql(
            self.db, "select count(*) from public.cards where note_id = 2"), '0')

    def test_014_refuses_mismatched_cards_then_applies_rolls_back_and_reapplies(self):
        migration = pg.SUPABASE / 'migrations' / '014_card_note_owner.sql'
        rollback = pg.SUPABASE / 'rollback' / '014_restore_card_note_link.sql'
        verifier = pg.SUPABASE / 'verify' / 'verify_schema.sql'
        link = ("select pg_get_constraintdef(oid) from pg_constraint "
                "where conname = 'cards_note_id_fkey'")
        rows = "select row_to_json(c)::text from public.cards c order by id"
        self.runner.psql(self.db, file=rollback)
        old_link = self.runner.psql(self.db, link)
        self.assertEqual(old_link,
                         'FOREIGN KEY (note_id) REFERENCES notes(id) ON DELETE CASCADE')
        with self.assertRaisesRegex(pg.SqlError, r'apply 014'):
            self.runner.psql(self.db, file=verifier)
        # A pre-014 project could hold a card on another account's note.
        self.runner.psql(self.db, "insert into public.cards (id, user_id, note_id, guid) "
                                  f"values (903, '{pg.OTHER}', 1, 'invented-mismatch')")
        before = self.runner.psql(self.db, rows)
        with self.assertRaisesRegex(pg.SqlError, r'014 refused: 1 card\(s\).*first card ids: 903'):
            self.runner.psql(self.db, file=migration)
        self.assertEqual(self.runner.psql(self.db, link), old_link)
        self.assertEqual(self.runner.psql(self.db, rows), before)
        # Once the data is consistent, 014 applies, re-applies and verifies.
        self.runner.psql(self.db, "delete from public.cards where id = 903")
        before = self.runner.psql(self.db, rows)
        for _ in range(2):
            self.runner.psql(self.db, file=migration)
        self.assertEqual(self.runner.psql(self.db, rows), before)
        self.assertEqual(
            self.runner.psql(self.db, link),
            'FOREIGN KEY (note_id, user_id) REFERENCES notes(id, user_id) ON DELETE CASCADE')
        self.assertIn('VERIFY OK: Recall schema contract', self.runner.psql(self.db, file=verifier))
        # Rollback is repeatable and keeps rows.
        for _ in range(2):
            self.runner.psql(self.db, file=rollback)
        self.assertEqual(self.runner.psql(self.db, link), old_link)
        self.assertEqual(self.runner.psql(self.db, rows), before)
        self.assertEqual(self.runner.psql(
            self.db, "select to_regclass('public.notes_id_user_id_key') is null"), 't')
