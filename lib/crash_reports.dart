import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'sample_requests.dart';

void enableCrashReports() {
  if (!const bool.fromEnvironment('SCENTLY_CRASH_REPORTS') ||
      !apiBase.startsWith('https://')) {
    return;
  }
  final previousFlutterHandler = FlutterError.onError;
  FlutterError.onError = (details) {
    previousFlutterHandler?.call(details);
    _report(details.exception, details.stack);
  };
  final previousPlatformHandler = PlatformDispatcher.instance.onError;
  PlatformDispatcher.instance.onError = (error, stack) {
    _report(error, stack);
    return previousPlatformHandler?.call(error, stack) ?? false;
  };
}

DateTime? _lastReport;

void _report(Object error, StackTrace? stack) {
  final now = DateTime.now();
  if (_lastReport != null &&
      now.difference(_lastReport!) < const Duration(seconds: 15)) {
    return;
  }
  _lastReport = now;
  final type = error.runtimeType.toString().replaceAll(
    RegExp('[^a-zA-Z0-9_]'),
    '',
  );
  if (type.isEmpty) return;
  var fingerprint = 0x811c9dc5;
  for (final digit in '$type\n${stack ?? ''}'.codeUnits) {
    fingerprint = ((fingerprint ^ digit) * 0x01000193) & 0xffffffff;
  }
  unawaited(_send(type, fingerprint.toRadixString(16)));
}

Future<void> _send(String type, String fingerprint) async {
  try {
    await http
        .post(
          apiEndpoint('diagnostics'),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({'type': type, 'fingerprint': fingerprint}),
        )
        .timeout(const Duration(seconds: 5));
  } catch (_) {
    // Diagnostics must never interrupt the app.
  }
}
