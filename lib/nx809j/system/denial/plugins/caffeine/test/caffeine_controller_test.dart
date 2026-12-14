import 'package:caffeine/src/caffeine_controller.dart';
import 'package:dbus/dbus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'private_bus.dart';

void main() {
  late PrivateBus bus;
  late DBusClient observer;

  setUp(() async {
    bus = await PrivateBus.start();
    observer = bus.connect();
  });

  tearDown(() async {
    await observer.close();
    await bus.close();
  });

  ProviderContainer shell() {
    final container = ProviderContainer(
      overrides: [caffeineBusProvider.overrideWithValue(bus.connect)],
    );
    addTearDown(container.dispose);
    return container;
  }

  test('on holds one inhibit and off returns it', () async {
    final screenSaver = RecordingScreenSaver();
    final service = await screenSaver.serve(bus);
    addTearDown(service.close);
    final container = shell();
    final caffeine = container.read(caffeineProvider.notifier);

    expect(container.read(caffeineProvider), isA<CaffeineOff>());
    await caffeine.toggle();
    expect(container.read(caffeineProvider), isA<CaffeineOn>());
    expect(screenSaver.calls, ['Inhibit(Caffeine, Keep the screen on)']);
    expect(screenSaver.held, hasLength(1));
    expect(
      container.read(caffeineProvider),
      const TypeMatcher<CaffeineOn>().having(
        (on) => on.cookie,
        'cookie',
        screenSaver.held.keys.single,
      ),
    );

    await caffeine.toggle();
    expect(container.read(caffeineProvider), isA<CaffeineOff>());
    expect(screenSaver.calls.last, 'UnInhibit(1)');
    expect(screenSaver.held, isEmpty);
  });

  test('when UnInhibit fails, Caffeine leaves the bus', () async {
    final screenSaver = RecordingScreenSaver(uninhibitFails: true);
    final service = await screenSaver.serve(bus);
    addTearDown(service.close);
    final container = shell();
    final caffeine = container.read(caffeineProvider.notifier);
    await caffeine.toggle();
    final client = screenSaver.held.values.single;

    await caffeine.toggle();

    expect(container.read(caffeineProvider), isA<CaffeineOff>());
    await eventually(() async => !await observer.nameHasOwner(client));
  });

  test('a tap while turning on asks for one inhibit only', () async {
    final screenSaver = RecordingScreenSaver();
    final service = await screenSaver.serve(bus);
    addTearDown(service.close);
    final container = shell();
    final caffeine = container.read(caffeineProvider.notifier);

    final first = caffeine.toggle();
    expect(container.read(caffeineProvider), isA<CaffeineStarting>());
    await caffeine.toggle();
    await first;

    expect(container.read(caffeineProvider), isA<CaffeineOn>());
    expect(screenSaver.calls, hasLength(1));
  });

  test('the shell going away leaves the bus', () async {
    final screenSaver = RecordingScreenSaver();
    final service = await screenSaver.serve(bus);
    addTearDown(service.close);
    final container = ProviderContainer(
      overrides: [caffeineBusProvider.overrideWithValue(bus.connect)],
    );
    await container.read(caffeineProvider.notifier).toggle();
    final client = screenSaver.held.values.single;

    container.dispose();

    await eventually(() async => !await observer.nameHasOwner(client));
  });

  test('without a screen saver service it fails, and a tap retries', () async {
    final container = shell();
    final caffeine = container.read(caffeineProvider.notifier);

    await caffeine.toggle();
    expect(container.read(caffeineProvider), isA<CaffeineFailed>());

    final screenSaver = RecordingScreenSaver();
    final service = await screenSaver.serve(bus);
    addTearDown(service.close);
    await caffeine.toggle();
    expect(container.read(caffeineProvider), isA<CaffeineOn>());
    expect(screenSaver.held, hasLength(1));
  });

  test('a new shell starts off', () async {
    final screenSaver = RecordingScreenSaver();
    final service = await screenSaver.serve(bus);
    addTearDown(service.close);
    final before = ProviderContainer(
      overrides: [caffeineBusProvider.overrideWithValue(bus.connect)],
    );
    await before.read(caffeineProvider.notifier).toggle();
    before.dispose();

    final after = shell();
    expect(after.read(caffeineProvider), isA<CaffeineOff>());
  });
}
