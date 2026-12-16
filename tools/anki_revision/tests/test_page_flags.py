import sys
from pathlib import Path
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import anki_flags


class PageFlagsTest(unittest.TestCase):
    @patch.object(anki_flags, 'creds', return_value=('invented', 'dummy', 'owner-a'))
    @patch.object(anki_flags, 'req')
    def test_owner_filtered_corrective_pages_across_server_caps(self, request, credentials):
        rows = [dict(node_id='one', reason='wrong'), dict(node_id='two', reason='too_long')]
        request.side_effect = [[rows[0]], [rows[1]], []]
        self.assertEqual(anki_flags.flagged_pages(), rows)
        for offset, call in enumerate(request.call_args_list):
            self.assertEqual(call.kwargs['path'], 'page_feedback')
            params = call.kwargs['params']
            self.assertEqual(params['offset'], offset)
            self.assertEqual(params['select'], 'node_id,reason,updated_at')
            self.assertEqual(params['order'], 'updated_at.asc,node_id.asc')
            self.assertEqual(params['user_id'], 'eq.owner-a')
            self.assertEqual(params['reason'], 'in.(confusing,wrong,too_long)')
