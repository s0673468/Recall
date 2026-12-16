import 'package:supabase_flutter/supabase_flutter.dart';

class PageFeedbackApi {
  final SupabaseClient client;
  const PageFeedbackApi(this.client);

  String? _feedbackRow(Map<String, dynamic> row) {
    if (!row.containsKey('reason') ||
        !const {
          null,
          'helpful',
          'confusing',
          'wrong',
          'too_long',
        }.contains(row['reason'])) {
      throw const FormatException('Invalid page feedback receipt');
    }
    return row['reason'] as String?;
  }

  Future<String?> read(String owner, String node) async {
    final row = await client
        .from('page_feedback')
        .select('reason')
        .eq('user_id', owner)
        .eq('node_id', node)
        .maybeSingle();
    return row == null ? null : _feedbackRow(row);
  }

  Future<String?> save(String owner, String node, String? reason) async {
    final row = await client
        .from('page_feedback')
        .upsert({
          'user_id': owner,
          'node_id': node,
          'reason': reason,
        }, onConflict: 'user_id,node_id')
        .select('reason')
        .single();
    return _feedbackRow(row);
  }
}
