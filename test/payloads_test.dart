// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 ddavef/KinteLiX retouched_flutter

// Reads and writes the sample payloads of the bronze-monkey checkout named in
// pubspec.yaml. Needs the library built for your computer:
//
//   cargo build --release --target <triple>
//   flutter test

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:msgpack_dart/msgpack_dart.dart' as mp;
import 'package:retouched/bmlib/bm_lib.dart';
import 'package:yaml/yaml.dart';

final _throughDart = <String, Object? Function(dynamic)>{
  'DeviceCore': (m) => DeviceCore.fromMap(m).toMap(),
  'EngineConfig': (m) => EngineConfig.fromMap(m).toMap(),
  'Arrival': (m) => Arrival.fromMap(m).toMap(),
  'Command': (m) => Command.fromMap(m).toMap(),
  'WireView': (m) => WireView.fromMap(m).toMap(),
  'LinkRole': (code) => LinkRole.fromValue(code).value,
  'LogLevel': (code) => LogLevel.fromValue(code).value,
  'ProcessOutput': (m) => ProcessOutput.fromMap(m).toMap(),
  'DeviceRecord': (m) => DeviceRecord.fromMap(m).toMap(),
  'SchemeOffer': (m) => SchemeOffer.fromMap(m).toMap(),
  'HandshakeOutcome': (m) => HandshakeOutcome.fromMap(m).toMap(),
  'Sniff': (m) => Sniff.fromMap(m).toMap(),
  'LogDrain': (m) => LogDrain.fromMap(m).toMap(),
  'VersionInfo': (m) => VersionInfo.fromMap(m).toMap(),
  'ErrorCode': (code) => ErrorCode.fromValue(code).value,
};

Map _payloads() {
  final pubspec = loadYaml(File('pubspec.yaml').readAsStringSync());
  final checkout =
      pubspec['hooks']['user_defines']['retouched']['bronze_monkey_dir'];
  final file = File('$checkout/tests/payloads/payloads.msgpack');
  return mp.deserialize(file.readAsBytesSync()) as Map;
}

void main() {
  final payloads = _payloads();

  test('every payload has a class here', () {
    expect(payloads.keys, unorderedEquals(_throughDart.keys));
  });

  for (final MapEntry(key: name, value: samples) in payloads.entries) {
    test('$name comes back as it went in', () {
      for (final sample in samples as List) {
        final back = mp.serialize(_throughDart[name]!(sample));
        expect(mp.deserialize(back), sample);
      }
    });
  }

  test('the library understands every command', () {
    final lib = BmLib.instance;
    final engine = lib.createEngine(
      const DeviceCore(
        deviceId: 'pad',
        deviceName: 'Pad',
        deviceType: DeviceType.palm,
      ),
    );
    // Most samples make no sense as a request, so being refused is fine.
    const notUnderstood = [
      ErrorCode.invalidArgument,
      ErrorCode.invalidPayload,
      ErrorCode.panicked,
    ];
    for (final sample in payloads['Command'] as List) {
      try {
        lib.emit(engine, Command.fromMap(sample));
      } on BmError catch (e) {
        expect(notUnderstood, isNot(contains(e.code)), reason: '$sample: $e');
      }
    }
    lib.freeEngine(engine);
  });
}
