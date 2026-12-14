import 'dart:async';
import 'dart:io';

import 'package:dbus/dbus.dart';

/// A D-Bus message bus of the test's own, on a socket in a temporary folder.
final class PrivateBus {
  PrivateBus._(this._server, this._folder, this.address);

  static Future<PrivateBus> start() async {
    final folder = await Directory.systemTemp.createTemp('caffeine-bus-');
    final server = DBusServer();
    final address = await server.listenAddress(DBusAddress.unix(dir: folder));
    return PrivateBus._(server, folder, address);
  }

  final DBusServer _server;
  final Directory _folder;
  final DBusAddress address;

  DBusClient connect() => DBusClient(address);

  Future<void> close() async {
    await _server.close();
    await _folder.delete(recursive: true);
  }
}

/// `org.freedesktop.ScreenSaver` with deniald's cookie rules
/// (compositor/src/bin/deniald/screen_saver.rs): a cookie per `Inhibit`,
/// returned by `UnInhibit` from the client that holds it. It records every
/// call.
///
/// deniald also returns every cookie of a client that leaves the bus. This
/// bus (package:dbus's DBusServer) signals no departure of a unique name, so
/// tests check that the client left instead.
final class RecordingScreenSaver extends DBusObject {
  /// With [uninhibitFails], every `UnInhibit` answers an error and returns
  /// nothing.
  RecordingScreenSaver({this.uninhibitFails = false})
    : super(DBusObjectPath('/org/freedesktop/ScreenSaver'));

  final bool uninhibitFails;

  static const name = 'org.freedesktop.ScreenSaver';

  /// Held cookies, each with the unique bus name of its client.
  final Map<int, String> held = {};
  final List<String> calls = [];
  int _lastCookie = 0;

  /// Serves this object under [name] on a connection of its own.
  Future<DBusClient> serve(PrivateBus bus) async {
    final client = bus.connect();
    await client.registerObject(this);
    await client.requestName(name);
    return client;
  }

  @override
  Future<DBusMethodResponse> handleMethodCall(DBusMethodCall methodCall) async {
    if (methodCall.interface != name) {
      return DBusMethodErrorResponse.unknownInterface();
    }
    final sender = methodCall.sender ?? '';
    switch (methodCall.name) {
      case 'Inhibit':
        final [application, reason] = methodCall.values;
        calls.add('Inhibit(${application.asString()}, ${reason.asString()})');
        held[++_lastCookie] = sender;
        return DBusMethodSuccessResponse([DBusUint32(_lastCookie)]);
      case 'UnInhibit':
        final cookie = methodCall.values.single.asUint32();
        calls.add('UnInhibit($cookie)');
        if (uninhibitFails) return DBusMethodErrorResponse.failed('refused');
        if (held[cookie] == sender) held.remove(cookie);
        return DBusMethodSuccessResponse();
      default:
        return DBusMethodErrorResponse.unknownMethod();
    }
  }
}

/// Waits, in real time, until [done] holds; fails after [limit].
Future<void> eventually(
  FutureOr<bool> Function() done, {
  Duration limit = const Duration(seconds: 5),
}) async {
  final deadline = DateTime.now().add(limit);
  while (!await done()) {
    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException('condition not met', limit);
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}
