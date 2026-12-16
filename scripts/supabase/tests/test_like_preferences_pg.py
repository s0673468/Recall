"""Synthetic like/count/rollback contracts in the existing disposable PG harness."""
import unittest
import test_apply_review_pg as pg


class LikePreferencesPostgresTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        pg.ApplyReviewPostgresTests.setUpClass()

    @classmethod
    def tearDownClass(cls):
        pg.ApplyReviewPostgresTests.tearDownClass()

    def setUp(self):
        self.runner = pg.ApplyReviewPostgresTests
        self.db = 'recall_likes_test'
        self.runner.psql('postgres', f'create database {self.db} template recall_template')
        self.addCleanup(self.runner.psql, 'postgres', f'drop database {self.db}')

    def sql(self, value):
        return self.runner.psql(self.db, value, as_user=pg.OWNER)

    def test_likes_leave_counts_unchanged_and_dislikes_still_hide(self):
        # The shared fixture has NULL due dates; make this card count as due.
        self.sql("update public.cards set due = '2000-01-01T00:00:00Z' where id = 1")
        before = self.sql('select * from public.deck_counts()')
        self.sql("insert into public.note_flags (card_id,guid,reason,flagged_at,client_event_id) "
                 "values (1,'synthetic','like',now(),'synthetic-like')")
        self.assertEqual(self.sql('select * from public.deck_counts()'), before)
        self.sql("insert into public.note_flags (card_id,guid,reason,flagged_at) "
                 "values (1,'synthetic','dislike',now())")
        self.assertNotEqual(self.sql('select * from public.deck_counts()'), before)
        self.sql("update public.note_flags set status='dismissed' where reason='dislike'")
        self.assertEqual(self.sql('select * from public.deck_counts()'), before)

    def test_rollback_refuses_all_like_history_without_deleting_rows(self):
        rollback = pg.SUPABASE / 'rollback' / '010_restore_flag_reasons.sql'
        self.sql("insert into public.note_flags (card_id,guid,reason,flagged_at,status) "
                 "values (1,'synthetic','like',now(),'dismissed')")
        with self.assertRaisesRegex(pg.SqlError, 'like flags exist'):
            self.runner.psql(self.db, file=rollback)
        self.assertEqual(self.sql("select count(*) from public.note_flags where reason='like'"), '1')

    def test_rollback_without_likes_restores_the_previous_reason_set(self):
        rollback = pg.SUPABASE / 'rollback' / '010_restore_flag_reasons.sql'
        self.runner.psql(self.db, file=rollback)
        self.sql("insert into public.note_flags (card_id,guid,reason,flagged_at) "
                 "values (1,'synthetic','dislike',now())")
        with self.assertRaisesRegex(pg.SqlError, 'note_flags_reason_check'):
            self.sql("insert into public.note_flags (card_id,guid,reason,flagged_at) "
                     "values (1,'synthetic','like',now())")

    def test_page_owner_isolation_clear_replay_and_rollback(self):
        insert = ("insert into public.page_feedback(node_id,reason) "
                  "values ('m00-invented','wrong') "
                  "on conflict(user_id,node_id) do update set reason=excluded.reason")
        self.sql(insert)
        read = "select reason from public.page_feedback"
        self.assertEqual(self.runner.psql(self.db, read, as_user=pg.OTHER), '')
        self.runner.psql(self.db, "update public.page_feedback set reason=null", as_user=pg.OTHER)
        self.assertEqual(self.sql(read), 'wrong')
        with self.assertRaisesRegex(pg.SqlError, 'row-level security'):
            self.sql(f"update public.page_feedback set user_id='{pg.OTHER}'")
        with self.assertRaisesRegex(pg.SqlError, 'row-level security'):
            self.runner.psql(self.db, insert.replace('(node_id', '(user_id,node_id')
                             .replace("values (", f"values ('{pg.OWNER}',"), as_user=pg.OTHER)
        self.runner.psql(self.db, insert.replace('wrong', 'helpful'), as_user=pg.OTHER)
        self.sql(insert.replace("'wrong'", "null"))
        self.assertEqual(self.sql("select count(reason) from public.page_feedback"), '0')
        self.assertEqual(self.runner.psql(self.db, read, as_user=pg.OTHER), 'helpful')
        self.runner.psql(self.db, file=pg.SUPABASE / 'rollback/016_disable_page_feedback.sql')
        with self.assertRaisesRegex(pg.SqlError, 'permission denied'):
            self.sql(read)
        with self.assertRaisesRegex(pg.SqlError, 'permission denied'):
            self.runner.psql(self.db, 'set role anon; ' + read)
        self.assertEqual(self.runner.psql(
            self.db, "set role service_role; select count(*), count(reason) "
                     "from public.page_feedback"), '2|1')
        self.runner.psql(self.db, file=pg.SUPABASE / 'migrations/016_page_feedback.sql')
        self.assertEqual(self.runner.psql(self.db, read, as_user=pg.OTHER), 'helpful')

    def test_page_feedback_verifier_rejects_schema_drift(self):
        verify = pg.SUPABASE / 'verify/verify_schema.sql'
        self.assertIn('VERIFY OK', self.runner.psql(self.db, file=verify))
        for change in (
            'alter table public.page_feedback drop constraint page_feedback_pkey, '
            'add primary key (node_id)',
            'alter table public.page_feedback drop constraint page_feedback_reason_check, '
            "add check (reason in ('helpful','confusing','wrong','too_long','extra'))",
            'alter table public.page_feedback disable trigger stamp_page_feedback',
            'grant insert on public.page_feedback to anon',
            'revoke select on public.page_feedback from service_role',
        ):
            with self.subTest(change=change):
                # Verify in the same transaction so each failure rolls back its drift.
                with self.assertRaisesRegex(pg.SqlError, 'VERIFY FAILED: page_feedback'):
                    self.runner.psql(self.db, f'begin; {change}; {verify.read_text()}')

    def test_page_last_write_wins_and_database_owns_time(self):
        for reason in ("'helpful'", "null", "'wrong'"):
            result = self.sql(
                "insert into public.page_feedback(node_id,reason) "
                f"values ('m00-invented',{reason}) "
                "on conflict(user_id,node_id) do update set reason=excluded.reason "
                "returning coalesce(reason,'clear'), updated_at = now()")
            self.assertEqual(result, (reason.strip("'") if reason != 'null' else 'clear') + '|t')
        self.assertEqual(self.sql("select count(*), min(reason) from public.page_feedback"), '1|wrong')
        # Even explicit attempts to override the database clock are ignored.
        self.assertEqual(self.sql(
            "update public.page_feedback set updated_at='infinity' returning updated_at=now()"), 't')
        with self.assertRaisesRegex(pg.SqlError, 'permission denied'):
            self.sql("delete from public.page_feedback")
