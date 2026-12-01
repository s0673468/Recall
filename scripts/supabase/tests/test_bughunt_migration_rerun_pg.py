"""Bug hunt (migrations): the README promises every migration is idempotent and
that re-running them preserves rows. Re-run the documented apply order on a
database that already holds a `like` flag (allowed since 010) and check that
the re-run succeeds and leaves the newest contracts in place."""
import unittest
import test_apply_review_pg as pg


class MigrationRerunPostgresTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        pg.ApplyReviewPostgresTests.setUpClass()

    @classmethod
    def tearDownClass(cls):
        pg.ApplyReviewPostgresTests.tearDownClass()

    def setUp(self):
        self.runner = pg.ApplyReviewPostgresTests
        self.db = 'recall_rerun_test'
        self.runner.psql('postgres', f'create database {self.db} template recall_template')
        self.addCleanup(self.runner.psql, 'postgres', f'drop database {self.db}')

    def sql(self, value):
        return self.runner.psql(self.db, value, as_user=pg.OWNER)

    def test_rerunning_documented_apply_order_with_a_like_flag_keeps_newest_contracts(self):
        self.sql("update public.cards set due = '2000-01-01T00:00:00Z' where id in (1, 2)")
        # Card 1 is hidden by an open dislike; card 2 only has a standing like.
        self.sql("insert into public.note_flags (card_id,guid,reason,flagged_at) "
                 "values (1,'synthetic','dislike',now())")
        self.sql("insert into public.note_flags (card_id,guid,reason,flagged_at,client_event_id) "
                 "values (2,'synthetic','like',now(),'synthetic-like')")
        counts_before = self.sql('select * from public.deck_counts()')
        self.assertEqual(counts_before, '1|1|0')

        failures = []
        for path in pg.MIGRATIONS:  # README "Exact apply order", stop on first error
            try:
                self.runner.psql(self.db, file=path)
            except pg.SqlError as error:
                failures.append((path.name, str(error).splitlines()[0]))
                break

        # Rows are preserved either way (each file is one transaction) ...
        self.assertEqual(self.runner.psql(
            self.db, "select count(*) from public.note_flags"), '2')
        # ... but the promised idempotent re-run must not abort part-way, and
        # must not leave 002's older deck_counts() (counts the disliked card).
        self.assertEqual(failures, [])
        self.assertEqual(self.sql('select * from public.deck_counts()'), counts_before)


if __name__ == '__main__':
    unittest.main()
