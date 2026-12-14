import 'dart:async';

import 'package:dbus/dbus.dart';

const _service = 'org.freedesktop.ScreenSaver';
const _path = '/org/freedesktop/ScreenSaver';
const _interface = 'org.freedesktop.ScreenSaver';
const _timeout = Duration(seconds: 4);

/// The `org.freedesktop.ScreenSaver` service, reached on a bus connection
/// this object owns.
///
/// The service drops every cookie of a client that leaves the bus, so
/// [close] lets go of all inhibits taken here, and so does the shell's
/// process ending.
final class ScreenSaver {
  ScreenSaver(this._bus);

  final DBusClient _bus;

  /// Asks the service to keep the screen on; returns the cookie.
  Future<int> inhibit(String application, String reason) async {
    final reply = await _call('Inhibit', [
      DBusString(application),
      DBusString(reason),
    ], DBusSignature('u'));
    return reply.values.single.asUint32();
  }

  /// Returns [cookie].
  Future<void> uninhibit(int cookie) =>
      _call('UnInhibit', [DBusUint32(cookie)], DBusSignature.empty);

  /// Leaves the bus.
  Future<void> close() => _bus.close();

  Future<DBusMethodSuccessResponse> _call(
    String name,
    List<DBusValue> values,
    DBusSignature replySignature,
  ) => _bus
      .callMethod(
        destination: _service,
        path: DBusObjectPath(_path),
        interface: _interface,
        name: name,
        values: values,
        replySignature: replySignature,
      )
      .timeout(_timeout);
}
