import 'package:caffeine/caffeine.dart';
import 'package:caffeine/src/caffeine_controller.dart';
import 'package:denial_flutter_sdk/dashboard.dart';
import 'package:denial_flutter_sdk/localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'private_bus.dart';

/// Hosts a quick tile as the reference desktop's shade does: it shows what
/// [ShellQuickTile.watch] returns and a tap calls [ShellQuickTile.activate].
final class QuickTileHost extends ConsumerWidget {
  const QuickTileHost(this.tile, {super.key});

  final ShellQuickTile tile;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = tile.watch(context, ref);
    if (state == null) return const SizedBox.shrink();
    return GestureDetector(
      onTap: state.enabled ? () => tile.activate(ref) : null,
      child: Column(
        children: [
          Icon(state.icon),
          Text(state.title),
          if (state.subtitle case final subtitle?) Text(subtitle),
          Text(state.active ? 'active' : 'inactive'),
        ],
      ),
    );
  }
}

void main() {
  testWidgets('the tile turns Caffeine on and off', (tester) async {
    final bus = (await tester.runAsync(PrivateBus.start))!;
    final screenSaver = RecordingScreenSaver();
    final service = (await tester.runAsync(() => screenSaver.serve(bus)))!;

    /// Lets the bus answer in real time, then rebuilds.
    Future<void> settle(bool Function() done) async {
      for (var i = 0; i < 500 && !done(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      expect(done(), isTrue);
    }

    // The test owns the container, so the shell's teardown below runs in
    // real time: closing a bus connection is socket work.
    final container = ProviderContainer(
      overrides: [caffeineBusProvider.overrideWithValue(bus.connect)],
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Center(child: QuickTileHost(CaffeineTile())),
        ),
      ),
    );

    expect(find.byIcon(Icons.coffee_rounded), findsOneWidget);
    expect(find.text('Caffeine'), findsOneWidget);
    expect(find.text('Off'), findsOneWidget);
    expect(find.text('inactive'), findsOneWidget);

    await tester.tap(find.text('Caffeine'));
    await settle(() => find.text('On').evaluate().isNotEmpty);
    expect(find.text('active'), findsOneWidget);
    expect(screenSaver.held, hasLength(1));

    await tester.tap(find.text('Caffeine'));
    await settle(() => find.text('Off').evaluate().isNotEmpty);
    expect(find.text('inactive'), findsOneWidget);
    expect(screenSaver.held, isEmpty);
    expect(screenSaver.calls, [
      'Inhibit(Caffeine, Keep the screen on)',
      'UnInhibit(1)',
    ]);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() async {
      container.dispose();
      await service.close();
      await bus.close();
    });
  });
}
