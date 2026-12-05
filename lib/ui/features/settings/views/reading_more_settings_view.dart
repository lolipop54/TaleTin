import 'package:flutter/material.dart';

import '../../../../app/di/reading_controls_providers.dart';
import '../../../core/widgets/gt_app_bar.dart';
import '../widgets/reading_controls_options.dart';
import '../widgets/settings_page.dart';
import 'reading_shortcuts_view.dart';

class ReadingMoreSettingsView extends StatelessWidget {
  const ReadingMoreSettingsView({super.key});

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: GtAppBar.settings(title: const Text('更多设置')),
    body: SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
        child: ReadingControlsOptions(
          onOpenShortcuts: () => openSettingsPage(
            context,
            const ReadingShortcutsView(),
            ready: readingControlsProvider.future,
          ),
        ),
      ),
    ),
  );
}
