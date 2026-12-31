// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 ddavef/KinteLiX retouched_flutter

import 'dart:async';
import '../bmlib/bm_lib.dart';

/// Keeps the host list the engine hands us, for the UI to read. The engine
/// records the hosts themselves as it parses them.
class RegistryClient {
  List<String> games = const [];
  List<BMRegistryInfo> gameInfos = const [];
  Completer<void>? registerCompleter;
  Completer<void>? listCompleter;

  void Function(List<String>)? onGamesChanged;

  void onRegistrationResult() {
    _safeComplete(registerCompleter);
  }

  void onHostList(List<BMRegistryInfo> infos) {
    _replaceGameInfos(infos);
    _safeComplete(listCompleter);
  }

  void onHostUpsert(BMRegistryInfo info) {
    _updateGameInfos([info]);
  }

  void onHostDisconnected(BMRegistryInfo info) {
    _removeGameInfos([info]);
  }

  void _replaceGameInfos(List<BMRegistryInfo> infos) {
    // The engine parsed this list and recorded every host in it.
    gameInfos = infos.toList(growable: false);
    games = gameInfos.map((g) => g.device.deviceName).toList(growable: false);
    onGamesChanged?.call(List.unmodifiable(games));
  }

  void _updateGameInfos(List<BMRegistryInfo> infos) {
    if (infos.isEmpty) return;
    final map = {for (final g in gameInfos) g.device.deviceId: g};
    for (final g in infos) {
      map[g.device.deviceId] = g;
    }
    gameInfos = map.values.toList(growable: false);
    games = gameInfos.map((g) => g.device.deviceName).toList(growable: false);
    onGamesChanged?.call(List.unmodifiable(games));
  }

  void _removeGameInfos(List<BMRegistryInfo> infos) {
    if (infos.isEmpty) return;
    final removeIds = infos.map((i) => i.device.deviceId).toSet();
    gameInfos = gameInfos
        .where((g) => !removeIds.contains(g.device.deviceId))
        .toList(growable: false);
    games = gameInfos.map((g) => g.device.deviceName).toList(growable: false);
    onGamesChanged?.call(List.unmodifiable(games));
  }

  void reset() {
    games = const [];
    gameInfos = const [];
  }

  static void _safeComplete(Completer<void>? completer) {
    if (completer != null && !completer.isCompleted) {
      completer.complete();
    }
  }
}
