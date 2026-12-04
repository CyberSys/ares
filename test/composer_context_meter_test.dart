import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/composer/context_status.dart';
import 'package:hermes_android/core/widgets/composer_context_status.dart';
import 'package:hermes_android/l10n/app_localizations.dart';

void main() {
  testWidgets('context meter warns at 65% and opens its breakdown', (
    tester,
  ) async {
    const reading = UsageReading(
      contextUsed: 65000,
      contextMax: 100000,
      contextPercent: 65,
    );
    const breakdown = ContextReading(
      categories: [
        ContextCategory(id: 'system', label: 'System prompt', tokens: 2000),
      ],
      contextUsed: 65000,
      contextMax: 100000,
      contextPercent: 65,
      usable: true,
    );

    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: ComposerContextStatus(
            layout: StatusBarLayout.defaults(),
            usage: reading,
            breakdown: breakdown,
            compact: true,
            showMenu: false,
            maxHeight: 200,
            onLayout: (_) {},
          ),
        ),
      ),
    );

    expect(find.byKey(const ValueKey('composer-context-meter')), findsOneWidget);
    expect(find.text('65%'), findsOneWidget);
    expect(find.text('System prompt'), findsNothing);
    final progress = tester.widget<LinearProgressIndicator>(
      find.byType(LinearProgressIndicator),
    );
    expect(progress.value, 0.65);
    expect(progress.color, Colors.amber.shade800);

    await tester.tap(find.byKey(const ValueKey('composer-context-meter')));
    await tester.pump();
    expect(find.text('System prompt 2000'), findsOneWidget);
  });

  testWidgets('context meter stays visible when usage is not reported', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: ComposerContextStatus(
            layout: StatusBarLayout.defaults(),
            usage: const UsageReading(),
            showMenu: false,
            maxHeight: 200,
            onLayout: (_) {},
          ),
        ),
      ),
    );

    expect(find.byKey(const ValueKey('composer-context-meter')), findsOneWidget);
    expect(find.text('Context'), findsOneWidget);
    expect(find.text('—'), findsOneWidget);
  });
}
