// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 ddavef/KinteLiX retouched_flutter

part of 'game_client.dart';

extension GameClientConnection on GameClient {
  void setCapabilitiesOverride(int? mask) {
    _capabilities.setOverride(mask);
    _capabilities.get().then(_updateSessionInputs);
  }

  Future<void> connect({Duration timeout = const Duration(seconds: 5)}) async {
    _registry.registerCompleter = Completer<void>();
    _registry.listCompleter = Completer<void>();

    try {
      _socket = await Socket.connect(
        server.ip,
        server.registryPort,
        timeout: timeout,
      );
      _socket!.setOption(SocketOption.tcpNoDelay, true);

      await _initIdentity();
      final address = BMAddress(
        address: await _determineLocalHost(),
        unreliablePort: udpPort,
        reliablePort: clientPort,
      );
      final device = DeviceCore(
        deviceId: _deviceId!,
        deviceName: _deviceName!,
        deviceType: _deviceType,
        address: address,
      );
      _engine = _lib.createEngine(device);
      _assembler = _lib.createSchemeAssembler();
      _applySessionInputs(0);

      // Only now, so nothing the server says arrives before there is an
      // engine to hear it.
      _sub = _socket!.listen(
        _onData,
        onError: (e) {
          _safeCompleteError(_registry.registerCompleter, e);
          _safeComplete(_registry.listCompleter);
          _onDone();
        },
        onDone: _onDone,
      );

      _lib.emit(
        _engine!,
        PeerReachableCommand(
          device: DeviceCore(
            deviceId: serverDeviceId,
            deviceName: serverDeviceName,
            deviceType: DeviceType.server,
            address: BMAddress(
              address: server.ip,
              unreliablePort: 0,
              reliablePort: server.registryPort,
            ),
          ),
        ),
      );

      await _bindGameListeners();

      _sendRegistration(device, address);
      await _waitForRegister(timeout: timeout);

      await requestList();
      _capabilities.get().then(_updateSessionInputs);
    } catch (_) {
      await close();
      rethrow;
    }
  }

  /// The engine opens game sessions from these, so it needs them before a game
  /// connects. Sensor probing finishes later than that can be, so it is handed
  /// what is known and told again when the probe lands.
  void _applySessionInputs(int capabilities) {
    if (_engine == null) return;
    _lib.configure(
      _engine!,
      EngineConfig(
        gyroscope: (capabilities & 1) != 0,
        orientation: (capabilities & 2) != 0,
        screenWidth: _screenWidth,
        screenHeight: _screenHeight,
        datagrams: true,
      ),
    );
  }

  void _updateSessionInputs(int capabilities) {
    try {
      _applySessionInputs(capabilities);
    } on BmError catch (e) {
      _log.severe('The engine refused the session inputs: $e');
    }
  }

  Future<String> _determineLocalHost() async {
    final override = server.localIp?.trim();
    if (override != null && override.isNotEmpty && override != '0.0.0.0') {
      return override;
    }
    final local = _socket?.address.address;
    if (local != null &&
        local.isNotEmpty &&
        local != '0.0.0.0' &&
        local != server.ip) {
      return local;
    }
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      final serverParts = server.ip.split('.');
      for (final iface in interfaces) {
        for (final addr in iface.addresses) {
          final ip = addr.address;
          if (ip.isEmpty || ip.startsWith('169.254.')) continue;
          if (serverParts.length == 4) {
            final parts = ip.split('.');
            if (parts.length == 4 &&
                parts[0] == serverParts[0] &&
                parts[1] == serverParts[1] &&
                parts[2] == serverParts[2]) {
              return ip;
            }
          }
        }
      }
      for (final iface in interfaces) {
        for (final addr in iface.addresses) {
          final ip = addr.address;
          if (ip.isNotEmpty && !ip.startsWith('169.254.')) {
            return ip;
          }
        }
      }
    } catch (_) {}
    return local ?? '0.0.0.0';
  }

  Future<void> requestList() async {
    _emit(const RequestHostListCommand(target: serverDeviceId));
  }

  Future<bool> serverStillThere({
    Duration timeout = const Duration(seconds: 3),
  }) async {
    if (_socket == null) return false;
    final answered = Completer<void>();
    _registry.listCompleter = answered;
    var heard = false;
    final timer = Timer(timeout, () => _safeComplete(answered));
    try {
      await requestList();
      await answered.future;
      heard = _registry.listCompleter == answered && timer.isActive;
    } catch (_) {
      heard = false;
    }
    timer.cancel();
    _registry.listCompleter = null;
    if (!heard) {
      _onDone();
    }
    return heard;
  }

  Future<List<String>> waitForList(Duration timeout) async {
    if (_registry.games.isNotEmpty) return _registry.games;
    _registry.listCompleter ??= Completer<void>();
    final timer = Timer(timeout, () => _safeComplete(_registry.listCompleter));
    await _registry.listCompleter!.future;
    timer.cancel();
    return _registry.games;
  }

  Future<void> close() async {
    // Switching servers means unleashing the tsar bomba!
    // Kill everything, including a game session that somehow stayed open.
    await _teardownGame();
    await _sub?.cancel();
    _sub = null;
    await _socket?.close();
    _socket = null;
    await _udpSub?.cancel();
    _udpSub = null;
    _udpSocket?.close();
    _udpSocket = null;
    await _gameServer?.close();
    _gameServer = null;
    _sensors.stopAll();
    _stopEngineTimer();
    _forgetQueuedTouches();
    _registryFramerInst?.dispose();
    _registryFramerInst = null;
    _gameFramerInst?.dispose();
    _gameFramerInst = null;
    _registryHandshakerInst?.dispose();
    _registryHandshakerInst = null;
    _gameHandshakerInst?.dispose();
    _gameHandshakerInst = null;
    _gamePolicySnifferInst?.dispose();
    _gamePolicySnifferInst = null;
    if (_engine != null) {
      _lib.freeEngine(_engine!);
      _engine = null;
    }
    _assembler?.dispose();
    _assembler = null;
    if (!_gamesC.isClosed) {
      await _gamesC.close();
    }
    if (!_progressC.isClosed) {
      await _progressC.close();
    }
    if (!_schemeC.isClosed) {
      await _schemeC.close();
    }
    if (!_controlConfigC.isClosed) {
      await _controlConfigC.close();
    }
    if (!_disconnectedC.isClosed) {
      await _disconnectedC.close();
    }
  }

  Future<void> _initIdentity() async {
    if (_deviceId != null) return;
    _deviceId = _lib.generateDeviceId();
    _appId = DeviceInfo.generateAppId();
    _deviceType = DeviceInfo.platformDeviceType();
    _deviceName = await DeviceInfo().getDeviceName();
  }

  void _sendRegistration(DeviceCore device, BMAddress address) {
    final info = BMRegistryInfo(
      slotId: 0,
      appId: _appId!,
      currentPlayers: 0,
      maxPlayers: 0,
      device: device,
      deviceAddress: address,
    );
    _selfInfo = info;
    _emit(
      RegisterCommand(
        target: serverDeviceId,
        info: info,
        domain: 'retouchedflutter',
      ),
    );
  }

  void _onData(List<int> data) {
    final List<Uint8List> frames;
    try {
      frames = _registryFramer.feed(data);
    } on BmError catch (e) {
      _log.severe('Registry stream out of step: $e');
      _onDone();
      return;
    }
    for (final frame in frames) {
      switch (_registryHandshaker.onMessage(frame)) {
        case PassthroughOutcome():
          _receive(frame, source: _socket?.remoteAddress.address);
        case final ReceivedOutcome outcome:
          _answerHandshake(outcome, _socket, 'Registry');
      }
    }
  }

  void _receive(Uint8List message, {String? source, bool datagram = false}) {
    final engine = _engine;
    if (engine == null) return;
    try {
      _handleOutput(
        _lib.processIncoming(
          engine,
          message,
          Arrival(
            source: source,
            datagram: datagram,
            nowMs: DateTime.now().millisecondsSinceEpoch,
          ),
        ),
      );
    } on BmError catch (e) {
      if (e.code != ErrorCode.panicked) rethrow;
      _abandonEngine(e);
    }
  }

  void _abandonEngine(BmError reason) {
    _log.severe('Abort mission! The BMEngine was lost: $reason');
    _lib.freeEngine(_engine!);
    _engine = null;
    _assembler?.dispose();
    _assembler = null;
    unawaited(_teardownGame());
    unawaited(_sub?.cancel());
    _socket?.destroy();
    _onDone();
  }

  /// A responder answers the version exchange and never opens it.
  void _answerHandshake(ReceivedOutcome outcome, Socket? socket, String who) {
    final reply = outcome.reply;
    if (reply != null && socket != null) {
      socket.add(_lib.frame(reply));
    }
    if (outcome.check != VersionCheck.compatible) {
      _log.severe('$who version is not compatible: ${outcome.check}');
    }
  }

  void _onUdpEvent(RawSocketEvent event) {
    if (event != RawSocketEvent.read) return;
    final dg = _udpSocket?.receive();
    if (dg == null) return;
    // A datagram is already one whole message, so it needs no framer.
    _receive(dg.data, source: dg.address.address, datagram: true);
  }

  void _onGameData(List<int> data) {
    final payload = _filterPolicyRequest(data);
    if (payload == null) return;
    final List<Uint8List> frames;
    try {
      frames = _gameFramer.feed(payload);
    } on BmError catch (e) {
      _log.severe('Game stream out of step: $e');
      _onGameDone();
      return;
    }
    for (final frame in frames) {
      switch (_gameHandshaker.onMessage(frame)) {
        case PassthroughOutcome():
          _receive(frame, source: _gameSocket?.remoteAddress.address);
        case final ReceivedOutcome outcome:
          _answerHandshake(outcome, _gameSocket, 'Game');
      }
    }
  }

  void _onDone() {
    _safeCompleteError(
      _registry.registerCompleter,
      const SocketException('Connection closed by server'),
    );
    _safeComplete(_registry.listCompleter);
    _tellEnginePeerGone(serverDeviceId);
    _socket = null;
    _sub = null;
    _registry.reset();
    if (!_gamesC.isClosed) {
      _gamesC.add(const []);
    }
    if (!_disconnectedC.isClosed) {
      _disconnectedC.add(null);
    }
  }

  void _onGameDone() {
    if (_gamePolicySnifferInst?.hungUp() ?? false) {
      unawaited(_closeGameLink());
      return;
    }
    unawaited(_teardownGame());
  }
}
