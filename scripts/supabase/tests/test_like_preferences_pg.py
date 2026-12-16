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
        insert = ("insert into public.page_feedback(node_id,reason,changed_at) "
                  "values ('m00-invented','wrong','2026-01-01') "
                  "on conflict(user_id,node_id) do update set reason=excluded.reason, "
                  "changed_at=excluded.changed_at")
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
        self.sql("update public.page_feedback set reason=null, changed_at='2026-02-01'")
        self.sql(insert)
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
            'revoke select on public.page_feedback from service_role',
        ):
            with self.subTest(change=change):
                # Verify in the same transaction so each failure rolls back its drift.
                with self.assertRaisesRegex(pg.SqlError, 'VERIFY FAILED: page_feedback'):
                    self.runner.psql(self.db, f'begin; {change}; {verify.read_text()}')

    def test_page_clear_after_clock_correction_and_delayed_replay(self):
        def save(reason, timestamp):
            return self.sql(
                "insert into public.page_feedback(node_id,reason,changed_at) "
                f"values ('m00-invented',{reason},{timestamp}) "
                "on conflict(user_id,node_id) do update set reason=excluded.reason, "
                "changed_at=excluded.changed_at returning coalesce(reason,'clear'),changed_at")

        fast = "'2036-01-01'::timestamptz"
        first = save("'helpful'", fast)
        self.assertTrue(first.startswith('helpful|'))
        self.assertEqual(save("null", fast), first)
        # A server representation must expose a lost race, even with HTTP success.
        self.assertEqual(save('null', "'2026-01-01'"), first)
        observed = self.sql("select changed_at from public.page_feedback")
        corrected = f"greatest('2026-01-01', '{observed}'::timestamptz + interval '1 ms')"
        cleared = save('null', corrected)
        self.assertTrue(cleared.startswith('clear|'))
        self.assertEqual(save("'helpful'", fast), cleared)
        self.assertEqual(self.sql("select count(*), count(reason) from public.page_feedback"), '1|0')
