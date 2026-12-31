// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 ddavef/KinteLiX retouched_flutter

part of 'game_client.dart';

extension GameClientEvents on GameClient {
  void _handleOutput(ProcessOutput output) {
    _sendOutgoings(output.outgoings);
    _armEngineTimer(output.nextTimeMs);
    for (final event in output.events) {
      _handleEvent(event);
    }
  }

  void _handleEvent(Event event) {
    switch (event) {
      case RegistrationResultEvent():
        _registry.onRegistrationResult();
      case HostListEvent(:final infos):
        _registry.onHostList(infos);
      case HostConnectedEvent(:final info) || HostUpdatedEvent(:final info):
        _registry.onHostUpsert(info);
      case HostDisconnectedEvent(:final info):
        _registry.onHostDisconnected(info);
      case ControlConfigEvent():
        _handleControlConfig(event);
      case ChunkProgressEvent():
        _handleChunkProgress(event);
      case ChunkCompleteEvent():
        _handleChunkComplete(event);
      case VibrateEvent():
        _doVibrate();
      case InvokeEvent():
        _handleInvoke(event);
      case PeerConnectedEvent():
        _handlePeerConnected(event);
      case ConnectionFailedEvent():
        _handleConnectionFailed(event);
      default:
        _log.finest('Unhandled event: ${event.runtimeType}');
    }
  }

  void _handlePeerConnected(PeerConnectedEvent event) {
    // Where the game takes datagrams is the engine's to know: it hears the
    // port in the ack and sees the host on every packet.
    _log.info(
      'Game ${event.record.core.deviceId} is ready, '
      'datagram port ${event.udpPort}',
    );
  }

  void _handleConnectionFailed(ConnectionFailedEvent event) {
    final failed = event.deviceId;
    _log.warning('Game reported connection failed: $failed');
    if (failed.isNotEmpty && failed == _activeGame?.device.deviceId) {
      unawaited(disconnectGame());
    }
  }

  void _handleInvoke(InvokeEvent invoke) {
    switch (invoke.method) {
      case 'vibrate':
        _doVibrate();
        break;
      default:
        _log.warning('Unhandled invoke: ${invoke.method}');
        break;
    }
  }

  Future<void> _doVibrate() async {
    final hasVibrator = await Vibration.hasVibrator();
    if (hasVibrator) {
      Vibration.vibrate(duration: 1000);
    }
  }

  void _handleControlConfig(ControlConfigEvent cfg) {
    if (cfg.controlMode != null) {
      // startString is the keyboard's initial text; only Text mode sends it.
      _lastControlConfig = GameControlConfig(
        cfg.controlMode!,
        cfg.startString ?? '',
      );
      _controlConfigC.add(_lastControlConfig!);
    }
    if (cfg.touchEnabled != null) {
      enableTouch(cfg.touchEnabled!);
    }
    if (cfg.accelEnabled != null) {
      _sensors.enableAccelerometer(cfg.accelEnabled!);
    }
    if (cfg.gyroEnabled != null) {
      _sensors.enableGyro(cfg.gyroEnabled!);
    }
    if (cfg.orientationEnabled != null) {
      enableOrientation(cfg.orientationEnabled!);
    }
    if (cfg.orientationIntervalMs != null) {
      _sensors.setOrientationIntervalMs(cfg.orientationIntervalMs!);
    }
  }

  Future<void> _waitForRegister({
    Duration timeout = const Duration(seconds: 5),
  }) async {
    _registry.registerCompleter ??= Completer<void>();
    final timer = Timer(
      timeout,
      () => _safeCompleteError(
        _registry.registerCompleter,
        TimeoutException('Server did not respond in time', timeout),
      ),
    );
    try {
      await _registry.registerCompleter!.future;
    } finally {
      timer.cancel();
    }
  }

  void _handleChunkProgress(ChunkProgressEvent action) {
    if (action.total <= 0) return;
    final progress = action.current / action.total;
    _lastProgress = progress.clamp(0.0, 1.0);
    _progressC.add(_lastProgress!);
  }

  void _handleChunkComplete(ChunkCompleteEvent action) {
    unawaited(
      SchemeDumper.instance.save(
        action.setId,
        action.blob,
        _activeGame?.appId ?? '',
        _activeGame?.device.deviceName ?? '',
      ),
    );
    final assembler = _assembler;
    if (assembler == null) return;
    final result = assembler.offer(action.setId, action.blob);
    if (result is! UpdatedOffer) return;
    final scheme = ControlScheme.fromBuffer(result.scheme);
    _lib.emit(
      _engine!,
      DeclareTouchCommand(enabled: scheme.isTouchEnabled()),
      nowMs: DateTime.now().millisecondsSinceEpoch,
    );
    _currentScheme = scheme;
    if (result.initial) {
      final game = _activeGame;
      if (game != null) {
        _emit(ControlSchemeParsedCommand(target: game.device.deviceId));
      }
      if (scheme.isAccelerometerEnabled()) {
        _sensors.startAccel();
      }
    }
    _schemeC.add(scheme);
  }
}
