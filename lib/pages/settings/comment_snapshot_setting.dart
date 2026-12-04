import 'package:flutter/material.dart';

import '../../foundation/comment_snapshots/settings.dart';
import '../../network/network_logging.dart';
import '../../tools/translations.dart';
import '../../components/components.dart';

class CommentSnapshotSetting extends StatefulWidget {
  const CommentSnapshotSetting({super.key});
  @override
  State<CommentSnapshotSetting> createState() => _CommentSnapshotSettingState();
}

class _CommentSnapshotSettingState extends State<CommentSnapshotSetting> {
  bool _saving = false;
  @override
  Widget build(BuildContext context) => SwitchListTile(
        secondary: const Icon(Icons.comment_outlined),
        title: Text('自动保存评论'.tl),
        value: CommentSnapshotSettings.enabled,
        onChanged: _saving
            ? null
            : (value) async {
                setState(() => _saving = true);
                try {
                  await CommentSnapshotSettings.save(value);
                } catch (error) {
                  if (mounted) showToast(message: safeNetworkError(error));
                } finally {
                  if (mounted) setState(() => _saving = false);
                }
              },
      );
}
