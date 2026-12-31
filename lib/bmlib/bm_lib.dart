// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 ddavef/KinteLiX retouched_flutter

import 'dart:convert';
import 'dart:ffi' as ffi;
import 'dart:typed_data';
import 'package:ffi/ffi.dart';
import 'package:msgpack_dart/msgpack_dart.dart' as mp;
import 'bronze_monkey.g.dart' as bm;
import 'bronze_monkey.g.dart' show Engine;
import 'bronze_monkey_types.g.dart';

export 'bronze_monkey.g.dart' show Engine;
export 'bronze_monkey_types.g.dart';

class BmLib {
  BmLib._();

  static final BmLib instance = BmLib._();

  /// The engine for this device. The device's type decides what the engine
  /// does, so a device whose type is [DeviceType.Any] is refused.
  ffi.Pointer<Engine> createEngine(DeviceCore device) {
    ffi.Pointer<Engine> engine = ffi.nullptr;
    _callIn(mp.serialize(device.toMap()), (ptr, len) {
      engine = bm.bm_engine_new(ptr, len);
      return engine != ffi.nullptr;
    });
    return _made(engine);
  }

  void freeEngine(ffi.Pointer<Engine> engine) => bm.bm_engine_free(engine);

  BmSchemeAssembler createSchemeAssembler() =>
      BmSchemeAssembler._(this, _made(bm.bm_scheme_assembler_new()));

  /// Tracks the version exchange for one connection. A controller waits for
  /// the other side and answers, so [LinkRole.Responder] should be used.
  BmHandshaker createHandshaker(LinkRole role) =>
      BmHandshaker._(this, _made(bm.bm_handshaker_new(role.value)));

  /// Rejects messages longer than [maxLen], or the library ceiling by default.
  BmFramer createFramer({int? maxLen}) => BmFramer._(
    this,
    _made(bm.bm_framer_new(maxLen ?? bm.bm_max_message_len())),
  );

  BmPolicySniffer createPolicySniffer() =>
      BmPolicySniffer._(this, _made(bm.bm_policy_sniffer_new()));

  late final Uint8List policyResponse = _readOutOnly(bm.bm_policy_response);

  int get maxMessageLen => bm.bm_max_message_len();

  /// Adds the length prefix a stream transport needs. Datagrams send the
  /// message as it is.
  Uint8List frame(Uint8List message) => _checked(
    _callOut(message, (ptr, len, op, ol) => bm.bm_frame(ptr, len, op, ol)),
  );

  bool configureLogging(LogLevel level, int capacity) =>
      bm.bm_log_configure(level.value, capacity);

  bool setLogLevel(LogLevel level) => bm.bm_log_set_level(level.value);

  LogDrain takeLogs() {
    final bytes = _readOutOnly(bm.bm_log_take);
    if (bytes.isEmpty) return const LogDrain(records: [], dropped: 0);
    return LogDrain.fromMap(mp.deserialize(bytes) as Map);
  }

  String generateDeviceId() => _readIdString(bm.bm_generate_device_id);

  String generateAppId() => _readIdString(bm.bm_generate_app_id);

  String _readIdString(
    bool Function(ffi.Pointer<ffi.Pointer<ffi.Uint8>>, ffi.Pointer<ffi.UintPtr>)
    call,
  ) => String.fromCharCodes(_readOutOnly(call));

  Uint8List _readOutOnly(
    bool Function(ffi.Pointer<ffi.Pointer<ffi.Uint8>>, ffi.Pointer<ffi.UintPtr>)
    call,
  ) {
    final outPtr = calloc<ffi.Pointer<ffi.Uint8>>();
    final outLen = calloc<ffi.UintPtr>();
    final ok = call(outPtr, outLen);
    final bytes = _readOut(ok, outPtr, outLen);
    calloc.free(outPtr);
    calloc.free(outLen);
    return bytes;
  }

  Uint8List _readOut(
    bool ok,
    ffi.Pointer<ffi.Pointer<ffi.Uint8>> outPtr,
    ffi.Pointer<ffi.UintPtr> outLen,
  ) {
    var result = Uint8List(0);
    if (ok && outPtr.value != ffi.nullptr && outLen.value > 0) {
      result = Uint8List.fromList(outPtr.value.asTypedList(outLen.value));
      bm.bm_buffer_free(outPtr.value, outLen.value);
    }
    return result;
  }

  /// Null means the call itself was refused; the library said why and
  /// [_lastError] has it. Empty bytes are a successful call with nothing
  /// to say, which some calls legitimately have.
  Uint8List? _callOut(
    Uint8List input,
    bool Function(
      ffi.Pointer<ffi.Uint8>,
      int,
      ffi.Pointer<ffi.Pointer<ffi.Uint8>>,
      ffi.Pointer<ffi.UintPtr>,
    )
    call,
  ) {
    final inPtr = calloc<ffi.Uint8>(input.isEmpty ? 1 : input.length);
    if (input.isNotEmpty) {
      inPtr.asTypedList(input.length).setAll(0, input);
    }
    final outPtr = calloc<ffi.Pointer<ffi.Uint8>>();
    final outLen = calloc<ffi.UintPtr>();
    final ok = call(inPtr, input.length, outPtr, outLen);
    final out = _readOut(ok, outPtr, outLen);
    calloc.free(inPtr);
    calloc.free(outPtr);
    calloc.free(outLen);
    return ok ? out : null;
  }

  Uint8List _checked(Uint8List? out) {
    if (out == null) throw _lastError();
    return out;
  }

  ffi.Pointer<T> _made<T extends ffi.NativeType>(ffi.Pointer<T> handle) =>
      handle == ffi.nullptr ? throw _lastError() : handle;

  /// Why the call before this one was refused. The next call forgets it.
  BmError _lastError() => BmError(
    ErrorCode.fromValue(bm.bm_last_error_code()),
    utf8.decode(_readOutOnly(bm.bm_last_error_message)),
  );

  bool _callIn(
    Uint8List input,
    bool Function(ffi.Pointer<ffi.Uint8>, int) call,
  ) {
    final inPtr = calloc<ffi.Uint8>(input.isEmpty ? 1 : input.length);
    if (input.isNotEmpty) {
      inPtr.asTypedList(input.length).setAll(0, input);
    }
    final ok = call(inPtr, input.length);
    calloc.free(inPtr);
    return ok;
  }

  /// Everything the engine is told about itself. Pass the whole of it whenever
  /// any of it changes; the engine holds nothing over from a previous call.
  ///
  /// A controller that opens its own sessions needs a screen, since it asks a
  /// game for a scheme to fit it.
  void configure(ffi.Pointer<Engine> engine, EngineConfig config) {
    final ok = _callIn(
      mp.serialize(config.toMap()),
      (ptr, len) => bm.bm_engine_configure(engine, ptr, len),
    );
    if (!ok) throw _lastError();
  }

  Uint8List handshakeBytes() {
    final out = calloc<ffi.Uint8>(12);
    bm.bm_engine_handshake(out, 12);
    final bytes = Uint8List.fromList(out.asTypedList(12));
    calloc.free(out);
    return bytes;
  }

  /// [arrival] is what the transport knows about the bytes. One that carries no
  /// addressing leaves the source out and the engine invents none.
  ProcessOutput processIncoming(
    ffi.Pointer<Engine> engine,
    Uint8List data, [
    Arrival arrival = const Arrival(),
  ]) {
    final packed = mp.serialize(arrival.toMap());
    final arrivalPtr = calloc<ffi.Uint8>(packed.length);
    arrivalPtr.asTypedList(packed.length).setAll(0, packed);
    final out = _callOut(
      data,
      (ptr, len, op, ol) => bm.bm_engine_process_incoming(
        engine,
        ptr,
        len,
        arrivalPtr,
        packed.length,
        op,
        ol,
      ),
    );
    calloc.free(arrivalPtr);
    return _processOutput(_checked(out));
  }

  /// Tells the engine what time it is, in milliseconds on any monotonic
  /// clock. Anything due fires, and the output names the next wanted moment.
  ProcessOutput handleTime(ffi.Pointer<Engine> engine, int nowMs) {
    final outPtr = calloc<ffi.Pointer<ffi.Uint8>>();
    final outLen = calloc<ffi.UintPtr>();
    final ok = bm.bm_engine_handle_time(engine, nowMs, outPtr, outLen);
    final out = _readOut(ok, outPtr, outLen);
    calloc.free(outPtr);
    calloc.free(outLen);
    if (!ok) throw _lastError();
    return _processOutput(out);
  }

  /// Throws [BmError] when the command itself was wrong. A send to a peer
  /// that has since left is not an error and comes back empty.
  ///
  /// [nowMs] is a reading of any monotonic clock. Passing one lets the engine
  /// hold a paced command back until its turn; passing none never holds
  /// anything back.
  ProcessOutput emit(
    ffi.Pointer<Engine> engine,
    Command command, {
    int? nowMs,
  }) {
    final out = _callOut(
      mp.serialize(command.toMap()),
      (ptr, len, op, ol) => bm.bm_engine_emit(
        engine,
        ptr,
        len,
        nowMs ?? 0,
        nowMs != null,
        op,
        ol,
      ),
    );
    return _processOutput(_checked(out));
  }

  ProcessOutput _processOutput(Uint8List bytes) =>
      ProcessOutput.fromMap(mp.deserialize(bytes) as Map);
}

/// The library refused a call: [code] for the app to act on, [message] to read.
class BmError implements Exception {
  final ErrorCode code;
  final String message;
  const BmError(this.code, this.message);
  @override
  String toString() => 'BmError ${code.name}: $message';
}

/// Tracks the version exchange for one connection.
class BmHandshaker {
  final BmLib _lib;
  ffi.Pointer<bm.Handshaker> _ptr;

  BmHandshaker._(this._lib, this._ptr);

  /// What to send now the connection is up. A responder sends nothing.
  Uint8List? onConnect() {
    if (_ptr == ffi.nullptr) return null;
    final outPtr = calloc<ffi.Pointer<ffi.Uint8>>();
    final outLen = calloc<ffi.UintPtr>();
    final ok = bm.bm_handshaker_on_connect(_ptr, outPtr, outLen);
    final bytes = _lib._readOut(ok, outPtr, outLen);
    calloc.free(outPtr);
    calloc.free(outLen);
    if (!ok) throw _lib._lastError();
    return bytes.isEmpty ? null : bytes;
  }

  /// Offers one message. A [PassthroughOutcome] means it was not a version
  /// exchange, so it belongs to the engine.
  HandshakeOutcome onMessage(Uint8List message) {
    if (_ptr == ffi.nullptr) return const PassthroughOutcome();
    final out = _lib._checked(
      _lib._callOut(
        message,
        (ptr, len, op, ol) =>
            bm.bm_handshaker_on_message(_ptr, ptr, len, op, ol),
      ),
    );
    return HandshakeOutcome.fromMap(mp.deserialize(out) as Map);
  }

  /// Forgets the exchange so a reconnect starts over. A handshaker that still
  /// thinks it has spoken will never answer the next connection.
  void reset() {
    if (_ptr != ffi.nullptr) bm.bm_handshaker_reset(_ptr);
  }

  void dispose() {
    if (_ptr != ffi.nullptr) {
      bm.bm_handshaker_free(_ptr);
      _ptr = ffi.nullptr;
    }
  }
}

class BmPolicySniffer {
  final BmLib _lib;
  ffi.Pointer<bm.Sniffer> _ptr;

  BmPolicySniffer._(this._lib, this._ptr);

  bool get isWatching =>
      _ptr != ffi.nullptr && bm.bm_policy_sniffer_is_watching(_ptr);

  bool hungUp() => _ptr != ffi.nullptr && bm.bm_policy_sniffer_hung_up(_ptr);

  Sniff feed(List<int> data) {
    final bytes = data is Uint8List ? data : Uint8List.fromList(data);
    if (_ptr == ffi.nullptr) return PassthroughSniff(data: bytes);
    final out = _lib._checked(
      _lib._callOut(
        bytes,
        (ptr, len, op, ol) => bm.bm_policy_sniffer_feed(_ptr, ptr, len, op, ol),
      ),
    );
    return Sniff.fromMap(mp.deserialize(out) as Map);
  }

  /// Starts over, so the next connection is watched from its first byte.
  void reset() {
    if (_ptr != ffi.nullptr) bm.bm_policy_sniffer_reset(_ptr);
  }

  void dispose() {
    if (_ptr != ffi.nullptr) {
      bm.bm_policy_sniffer_free(_ptr);
      _ptr = ffi.nullptr;
    }
  }
}

/// Reassembles messages from a stream that arrives in arbitrary pieces.
class BmFramer {
  final BmLib _lib;
  ffi.Pointer<bm.Framer> _ptr;

  BmFramer._(this._lib, this._ptr);

  /// Adds bytes and returns every message they completed, which is often none
  /// while one is still arriving. Throws a [BmError] when the stream
  /// is out of step, since there is no way to find the next boundary again.
  List<Uint8List> feed(List<int> data) {
    if (_ptr == ffi.nullptr) return const [];
    final bytes = data is Uint8List ? data : Uint8List.fromList(data);
    final out = _lib._checked(
      _lib._callOut(
        bytes,
        (ptr, len, op, ol) => bm.bm_framer_feed(_ptr, ptr, len, op, ol),
      ),
    );
    final decoded = mp.deserialize(out) as List;
    return decoded.map((m) => Uint8List.fromList(List<int>.from(m))).toList();
  }

  /// Drops anything half read, for when a connection restarts.
  void reset() {
    if (_ptr != ffi.nullptr) bm.bm_framer_reset(_ptr);
  }

  void dispose() {
    if (_ptr != ffi.nullptr) {
      bm.bm_framer_free(_ptr);
      _ptr = ffi.nullptr;
    }
  }
}

class BmSchemeAssembler {
  final BmLib _lib;
  ffi.Pointer<bm.SchemeAssembler> _ptr;

  BmSchemeAssembler._(this._lib, this._ptr);

  SchemeOffer offer(String setId, Uint8List blob) {
    final setIdBytes = utf8.encode(setId);
    final setIdPtr = calloc<ffi.Uint8>(
      setIdBytes.isEmpty ? 1 : setIdBytes.length,
    );
    if (setIdBytes.isNotEmpty) {
      setIdPtr.asTypedList(setIdBytes.length).setAll(0, setIdBytes);
    }
    final blobPtr = calloc<ffi.Uint8>(blob.isEmpty ? 1 : blob.length);
    if (blob.isNotEmpty) {
      blobPtr.asTypedList(blob.length).setAll(0, blob);
    }
    final outScheme = calloc<ffi.Pointer<ffi.Uint8>>();
    final outLen = calloc<ffi.UintPtr>();
    final outInitial = calloc<ffi.Bool>();

    final kind = bm.bm_scheme_assembler_offer(
      _ptr,
      setIdPtr,
      setIdBytes.length,
      blobPtr,
      blob.length,
      outScheme,
      outLen,
      outInitial,
    );

    final scheme = _lib._readOut(kind == 2, outScheme, outLen);
    final initial = outInitial.value;

    calloc.free(setIdPtr);
    calloc.free(blobPtr);
    calloc.free(outScheme);
    calloc.free(outLen);
    calloc.free(outInitial);
    return switch (kind) {
      2 => UpdatedOffer(scheme: scheme, initial: initial),
      1 => const ConsumedOffer(),
      0 => const NotSchemeOffer(),
      _ => throw _lib._lastError(),
    };
  }

  Uint8List? current() {
    final outPtr = calloc<ffi.Pointer<ffi.Uint8>>();
    final outLen = calloc<ffi.UintPtr>();
    final ok = bm.bm_scheme_assembler_current(_ptr, outPtr, outLen);
    Uint8List? result;
    if (ok && outPtr.value != ffi.nullptr && outLen.value > 0) {
      result = Uint8List.fromList(outPtr.value.asTypedList(outLen.value));
      bm.bm_buffer_free(outPtr.value, outLen.value);
    }
    calloc.free(outPtr);
    calloc.free(outLen);
    // Having no scheme yet is a plain no, with no error behind it.
    if (!ok && bm.bm_last_error_code() != 0) throw _lib._lastError();
    return result;
  }

  void reset() => bm.bm_scheme_assembler_reset(_ptr);

  void dispose() {
    if (_ptr != ffi.nullptr) {
      bm.bm_scheme_assembler_free(_ptr);
      _ptr = ffi.nullptr;
    }
  }
}
