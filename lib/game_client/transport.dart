// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 ddavef/KinteLiX retouched_flutter

part of 'game_client.dart';

extension GameClientTransport on GameClient {
  void _emit(Command command) =>
      _sendOutgoings(_lib.emit(_engine!, command).outgoings);

  /// The payload is ready to write, so this only has to pick a path.
  void _sendOutgoings(List<Outgoing> outgoings) {
    for (final outgoing in outgoings) {
      switch (outgoing.via) {
        case final DatagramVia via:
          _sendUdp(outgoing.payload, via);
        case StreamVia():
          _resolveSocket(outgoing.targetDeviceId)?.add(outgoing.payload);
      }
    }
  }

  /// The engine has already decided these bytes go by datagram, so anything
  /// stopping that is worth saying. Input is frequent, so it is said once.
  void _sendUdp(Uint8List payload, DatagramVia via) {
    if (_udpSocket == null) {
      _warnUdpOnce('there is no socket to send from');
      return;
    }
    if (via.address.isEmpty) {
      _warnUdpOnce('nothing has observed where this game is');
      return;
    }
    final target = InternetAddress.tryParse(via.address);
    if (target == null) {
      _warnUdpOnce('"${via.address}" is not an address we can send to');
      return;
    }
    final sent = _udpSocket!.send(payload, target, via.port);
    if (sent == 0) {
      _warnUdpOnce('the socket accepted no bytes for ${via.address}');
      return;
    }
    if (!_udpConfirmed) {
      _udpConfirmed = true;
      _log.info('Datagrams are reaching ${via.address}:${via.port}');
    }
  }

  /// Records what the engine says it has owed, then wakes for whichever comes
  /// first: that, or a batch of touches waiting to be handed over. They are
  /// separate deadlines and the engine only knows about its own.
  void _armEngineTimer(int? engineDueAt) {
    _engineDueAt = engineDueAt;
    _rearmEngineTimer();
  }

  /// Rearming for a moment already pending is skipped, so a stream of input
  /// does not rebuild the timer on every event.
  void _rearmEngineTimer() {
    final queueDueAt = _touchQueue.isEmpty ? null : _touchSendDueAt;
    final dueAt = switch ((_engineDueAt, queueDueAt)) {
      (int a, int b) => a < b ? a : b,
      (int a, null) => a,
      (null, int b) => b,
      _ => null,
    };

    if (dueAt == null) {
      _engineTimer?.cancel();
      _engineTimer = null;
      _engineTimerDueAt = null;
      return;
    }
    if (_engineTimer != null && _engineTimerDueAt == dueAt) return;

    final delay = dueAt - DateTime.now().millisecondsSinceEpoch;
    _engineTimer?.cancel();
    _engineTimerDueAt = dueAt;
    _engineTimer = Timer(Duration(milliseconds: delay < 0 ? 0 : delay), () {
      _engineTimer = null;
      _engineTimerDueAt = null;
      final engine = _engine;
      if (engine == null) return;
      final now = DateTime.now().millisecondsSinceEpoch;
      if (_touchQueue.isNotEmpty) {
        _shipTouches(now);
        return;
      }
      final out = _lib.handleTime(engine, now);
      _sendOutgoings(out.outgoings);
      _armEngineTimer(out.nextTimeMs);
    });
  }

  void _stopEngineTimer() {
    _engineTimer?.cancel();
    _engineTimer = null;
    _engineTimerDueAt = null;
    _engineDueAt = null;
  }

  void _forgetQueuedTouches() {
    _touchQueue.clear();
    _touchSendDueAt = null;
  }

  /// Releases what the engine held for a peer. Its outgoings are the notices
  /// a registry owes anyone still watching, so they still have to be written.
  void _tellEnginePeerGone(String deviceId) {
    if (_engine == null || deviceId.isEmpty) return;
    _emit(PeerGoneCommand(deviceId: deviceId));
  }

  void _warnUdpOnce(String why) {
    if (_udpWarned) return;
    _udpWarned = true;
    _log.warning('Cannot send a datagram: $why');
  }

  Socket? _resolveSocket(String targetDeviceId) {
    if (targetDeviceId == serverDeviceId) return _socket;
    if (_activeGame != null && targetDeviceId == _activeGame!.device.deviceId) {
      return _gameSocket ?? _socket;
    }
    return null;
  }

  List<int>? _filterPolicyRequest(List<int> data) {
    final sniffer = _gamePolicySniffer;
    if (!sniffer.isWatching) return data;

    switch (sniffer.feed(data)) {
      case WaitSniff():
        return null;
      case PassthroughSniff(:final data):
        return data;
      case AnswerSniff():
        _answerPolicyRequest();
        return null;
    }
  }

  void _answerPolicyRequest() {
    _gameFramer.reset();
    _gameHandshakerInst?.reset();
    final socket = _gameSocket;
    if (socket == null) return;
    socket.add(_lib.policyResponse);
    socket
        .flush()
        .catchError((_) {})
        .then((_) => socket.close().catchError((_) {}));
  }
}
