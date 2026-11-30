import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../domain/repositories/league_repository.dart';
import '../infrastructure/repositories/league_repository_impl.dart';
import '../models/leaderboard_entry.dart';
import '../models/league.dart';
import 'ranking_calculator.dart';

class LeagueService extends ChangeNotifier {
  static final LeagueService _instance =
      LeagueService.withRepository(LeagueRepositoryImpl());
  factory LeagueService() => _instance;

  LeagueService.withRepository(this._repository) {
    _loadFuture = loadData();
  }

  factory LeagueService.isolated({ILeagueRepository? repository}) {
    return LeagueService.withRepository(repository ?? LeagueRepositoryImpl());
  }

  final ILeagueRepository _repository;
  final Map<String, League> _leagues = {};
  final Set<String> _pendingSyncLeagueIds = {};
  final Map<String, String> _syncErrors = {};
  final Set<String> _authErrorLeagueIds = {};
  late Future<void> _loadFuture;
  String? _activeLeagueId;
  bool _isLoaded = false;
  bool _isSyncingServer =
      false; // Semáforo: evita syncs concurrentes con el servidor

  bool get isLoaded => _isLoaded;
  List<League> get allLeagues => _leagues.values.toList();
  String? get activeLeagueId => _activeLeagueId;

  League? get activeLeague {
    if (_activeLeagueId == null) return null;
    return _leagues[_activeLeagueId];
  }

  League? getLeague(String id) => _leagues[id];

  bool hasPendingSync(String leagueId) =>
      _pendingSyncLeagueIds.contains(leagueId);

  String? lastSyncErrorFor(String leagueId) => _syncErrors[leagueId];

  bool needsPinUpdate(String leagueId) =>
      _authErrorLeagueIds.contains(leagueId) ||
      (_leagues[leagueId]?.pin.trim().isEmpty ?? false);

  Future<void> ensureLoaded() async {
    if (!_isLoaded) {
      await _loadFuture;
    }
  }

  /// Genera un PIN de 4 dígitos usando RNG criptográfico, evitando `'1234'`.
  static String generateSecurePin() {
    final rng = Random.secure();
    var pin = '1234';
    while (pin == '1234') {
      pin = (1000 + rng.nextInt(9000)).toString();
    }
    return pin;
  }

  // --- Operaciones remotas delegadas al repositorio ---

  Future<bool> isServerAvailable() => _repository.isServerAvailable();

  Future<List<Map<String, dynamic>>?> fetchServerLeagues() =>
      _repository.fetchServerLeagues();

  Future<String?> deleteServerLeague(String id, {required String pin}) async {
    final res = await _repository.deleteRemoteLeague(id, pin: pin.trim());
    if (!res.success) {
      return res.error ?? 'PIN incorrecto o error al eliminar';
    }
    // Quitar también la copia local (si existe) sin repetir la llamada al server
    await deleteLeague(id, deleteOnServer: false);
    return null;
  }

  Future<RankingSnapshot?> fetchRankings({
    String? leagueId,
    int? year,
    int? month,
    int? tzOffsetMinutes,
  }) {
    if (leagueId != null) {
      return _repository.fetchLeagueRankings(
        leagueId,
        year: year,
        month: month,
        tzOffsetMinutes: tzOffsetMinutes,
      );
    }
    return _repository.fetchGlobalRankings(
      year: year,
      month: month,
      tzOffsetMinutes: tzOffsetMinutes,
    );
  }

  // --- Operaciones de Liga ---

  Future<League> createLeague({
    required String name,
    required String pin,
    required List<String> initialParticipants,
  }) async {
    await ensureLoaded();

    final cleanName = name.trim();
    final cleanPin = pin.trim();

    // ID amigable: ej. LIG-4821
    final randomDigits = (1000 + Random.secure().nextInt(9000)).toString();
    final id = 'LIG-$randomDigits';

    // PIN aleatorio seguro si no se especifica: nunca "1234" adivinable.
    final resolvedPin = cleanPin.isNotEmpty ? cleanPin : generateSecurePin();

    final cleanParticipants = <String>[];
    final seenKeys = <String>{};
    for (final raw in initialParticipants) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty) continue;
      final key = NameParser.removeDiacritics(trimmed.toLowerCase());
      if (key.isEmpty || !seenKeys.add(key)) continue;
      cleanParticipants.add(trimmed);
    }

    var league = League(
      id: id,
      name: cleanName.isNotEmpty ? cleanName : 'Liga $randomDigits',
      pin: resolvedPin,
      createdAt: DateTime.now(),
      participants: cleanParticipants,
    );

    // Inicializar estadísticas individuales para los participantes
    for (final p in cleanParticipants) {
      final key = NameParser.removeDiacritics(p.toLowerCase());
      league.players.putIfAbsent(key, () => PlayerStats(key: key, name: p));
    }

    // Intentar registrar en el servidor REST con timeout resiliente
    var createdOnServer = false;
    try {
      final serverLeague = await _repository.createRemoteLeague(
        id: league.id,
        name: league.name,
        pin: league.pin,
        initialParticipants: cleanParticipants,
      );

      if (serverLeague != null) {
        // El servidor nunca devuelve el PIN en el objeto `league`: conservar
        // el que eligió el usuario en este dispositivo.
        league = serverLeague;
        league.pin = resolvedPin;
        createdOnServer = true;
      }
    } catch (_) {}

    // Eliminar cualquier duplicado accidental previo con el mismo nombre y PIN sin partidas
    _leagues.removeWhere(
      (key, existing) =>
          existing.id != league.id &&
          existing.name.trim().toLowerCase() ==
              league.name.trim().toLowerCase() &&
          existing.pin.trim() == league.pin.trim() &&
          existing.matches.isEmpty,
    );

    _leagues[league.id] = league;
    _activeLeagueId = league.id;
    if (!createdOnServer) {
      _pendingSyncLeagueIds.add(league.id);
    } else {
      _pendingSyncLeagueIds.remove(league.id);
    }
    await _saveData();
    notifyListeners();

    return league;
  }

  /// Intenta unirse a una liga existente usando su Nombre/ID y la Clave/PIN
  /// Busca primero en la memoria local y luego en el servidor REST
  Future<String?> joinLeague({
    required String nameOrId,
    required String pin,
  }) async {
    await ensureLoaded();

    final search = NameParser.removeDiacritics(nameOrId.trim().toLowerCase());
    final enteredPin = pin.trim();

    final match = _leagues.values.firstWhere(
      (l) =>
          l.id.toLowerCase() == search ||
          NameParser.removeDiacritics(l.name.trim().toLowerCase()) == search,
      orElse: () =>
          League(id: '', name: '', pin: '', createdAt: DateTime.now()),
    );

    if (match.id.isNotEmpty) {
      if (match.pin != enteredPin) {
        return 'La clave de acceso para "${match.name}" es incorrecta.';
      }
      _activeLeagueId = match.id;
      await _saveData();
      notifyListeners();
      return null; // éxito local
    }

    // Si no está en caché local, intentar consultar al servidor REST
    try {
      final res = await _repository.joinRemoteLeague(
        nameOrId: nameOrId,
        pin: pin,
      );
      if (res.league != null) {
        final serverLeague = res.league!;
        if (serverLeague.pin.trim().isEmpty) {
          serverLeague.pin = enteredPin;
        }
        _leagues[serverLeague.id] = serverLeague;
        _pendingSyncLeagueIds.remove(serverLeague.id);
        _syncErrors.remove(serverLeague.id);
        _authErrorLeagueIds.remove(serverLeague.id);
        _activeLeagueId = serverLeague.id;
        await _saveData();
        notifyListeners();
        return null; // éxito servidor
      } else if (res.isConnectionError) {
        return 'No se encontró la liga "$nameOrId" en este dispositivo.\n(Tip: prueba buscando por su código exacto ej. LIG-9872)';
      } else if (res.error != null) {
        return res.error!;
      }
    } catch (_) {}

    return 'No se encontró ninguna liga con el nombre o código ingresado.\n(Tip: verifica que esté bien escrito o usa el código ID)';
  }

  Future<void> setActiveLeague(String? leagueId) async {
    await ensureLoaded();
    _activeLeagueId = leagueId;
    await _saveData();
    notifyListeners();
  }

  Future<bool> updateLeaguePinAndSync(String leagueId, String newPin) async {
    await ensureLoaded();
    final league = _leagues[leagueId];
    if (league == null) return false;

    league.pin = newPin.trim();
    _authErrorLeagueIds.remove(leagueId);
    _syncErrors.remove(leagueId);
    await _saveData();
    notifyListeners();

    return await _syncLeagueWithServer(league);
  }

  /// Elimina una liga del dispositivo y opcionalmente del servidor si se provee el PIN
  Future<String?> deleteLeague(
    String id, {
    String? pin,
    bool deleteOnServer = true,
  }) async {
    await ensureLoaded();

    if (deleteOnServer && pin != null && pin.trim().isNotEmpty) {
      final res = await _repository.deleteRemoteLeague(id, pin: pin.trim());
      if (!res.success) {
        return res.error ?? 'Error al eliminar la liga en el servidor.';
      }
    }

    _leagues.remove(id);
    _pendingSyncLeagueIds.remove(id);
    _syncErrors.remove(id);
    _authErrorLeagueIds.remove(id);
    if (_activeLeagueId == id) {
      _activeLeagueId = _leagues.isNotEmpty ? _leagues.keys.first : null;
    }
    await _saveData();
    notifyListeners();
    return null; // éxito
  }

  Future<void> addParticipantToLeague(String leagueId, String name) async {
    await ensureLoaded();
    final clean = name.trim();
    if (clean.isEmpty) return;
    final league = _leagues[leagueId];
    if (league == null) return;
    league.addParticipant(clean);
    await _saveData();
    notifyListeners();

    if (league.pin.trim().isNotEmpty) {
      unawaited(_syncAddParticipantToServer(league, clean));
    } else {
      _pendingSyncLeagueIds.add(league.id);
      _authErrorLeagueIds.add(league.id);
      await _saveData();
      notifyListeners();
    }
  }

  Future<void> _syncAddParticipantToServer(League league, String name) async {
    try {
      final serverParticipants = await _repository.addRemoteParticipant(
        leagueId: league.id,
        name: name,
        pin: league.pin,
      );
      if (serverParticipants == null) {
        _pendingSyncLeagueIds.add(league.id);
        await _saveData();
        notifyListeners();
        return;
      }
      final prevLength = league.participants.length;
      for (final p in serverParticipants) {
        league.addParticipant(p);
      }
      if (league.participants.length != prevLength) {
        await _saveData();
        notifyListeners();
      }
    } catch (e) {
      _pendingSyncLeagueIds.add(league.id);
      debugPrint('Error sincronizando participante agregado: $e');
    }
  }

  Future<void> addParticipantToActiveLeague(String name) async {
    await ensureLoaded();
    final id = _activeLeagueId;
    if (id == null) return;
    await addParticipantToLeague(id, name);
  }

  Future<void> removeParticipantFromLeague(String leagueId, String name) async {
    await ensureLoaded();
    final clean = name.trim();
    if (clean.isEmpty) return;
    final league = _leagues[leagueId];
    if (league == null) return;
    league.removeParticipant(clean);
    await _saveData();
    notifyListeners();

    if (league.pin.trim().isNotEmpty) {
      unawaited(_syncRemoveParticipantToServer(league, clean));
    }
  }

  Future<void> _syncRemoveParticipantToServer(
    League league,
    String name,
  ) async {
    try {
      await _repository.removeRemoteParticipant(
        leagueId: league.id,
        name: name,
        pin: league.pin,
      );
    } catch (e) {
      debugPrint('Error sincronizando eliminación de participante: $e');
    }
  }

  Future<void> removeParticipantFromActiveLeague(String name) async {
    await ensureLoaded();
    final id = _activeLeagueId;
    if (id == null) return;
    await removeParticipantFromLeague(id, name);
  }

  /// Registra [match] en la liga con id [leagueId] — capturada al inicio de
  /// la partida — y no en "la liga activa", que pudo cambiar durante el juego.
  /// Devuelve `false` si la liga ya no existe en el dispositivo.
  Future<bool> recordMatchToLeague(String leagueId, LeagueMatch match) async {
    await ensureLoaded();
    final league = _leagues[leagueId];
    if (league == null) return false;

    final hadPreviousPending = _pendingSyncLeagueIds.contains(league.id);

    // 1. Guardar la partida localmente PRIMERO y marcar pendiente en disco.
    league.recordMatch(match);
    _pendingSyncLeagueIds.add(league.id);
    await _saveData();
    notifyListeners();

    // 2. Sincronizar con servidor en background sin sobrescribir datos locales.
    unawaited(
      _syncMatchToServer(
        league,
        match,
        hadPreviousPending: hadPreviousPending,
      ),
    );
    return true;
  }

  void _drainPendingSync() {
    while (_pendingSyncLeagueIds.isNotEmpty) {
      final nextId = _pendingSyncLeagueIds.first;
      if (_authErrorLeagueIds.contains(nextId)) {
        return;
      }
      _pendingSyncLeagueIds.remove(nextId);
      final nextLeague = _leagues[nextId];
      if (nextLeague != null) {
        unawaited(_syncLeagueWithServer(nextLeague));
        return;
      }
    }
  }

  bool _mergeServerLeagueInto(League local, League server) {
    final localMatchIds = local.matches.map((m) => m.id).toSet();
    var mergedAny = false;
    for (final serverMatch in server.matches) {
      if (!localMatchIds.contains(serverMatch.id)) {
        local.matches.insert(0, serverMatch);
        mergedAny = true;
      }
    }
    if (mergedAny) {
      local.sortMatchesByDate();
    }

    final prevParticipantsCount = local.participants.length;
    for (final serverParticipant in server.participants) {
      local.addParticipant(serverParticipant);
    }
    if (local.participants.length != prevParticipantsCount) {
      mergedAny = true;
    }

    final serverName = server.name.trim();
    if (serverName.isNotEmpty && serverName != local.name.trim()) {
      local.name = serverName;
      mergedAny = true;
    }

    return mergedAny;
  }

  /// Envía la partida al servidor en background; conserva error/pendiente si falla.
  Future<void> _syncMatchToServer(
    League league,
    LeagueMatch match, {
    bool hadPreviousPending = false,
  }) async {
    if (_isSyncingServer) {
      _pendingSyncLeagueIds.add(league.id);
      return;
    }
    _isSyncingServer = true;
    var sent = false;
    try {
      final res = await _repository.recordRemoteMatchDetailed(
        leagueId: league.id,
        match: match,
        leagueName: league.name,
        pin: league.pin,
      );
      sent = res.ok;
      if (res.ok) {
        _syncErrors.remove(league.id);
        _authErrorLeagueIds.remove(league.id);
        if (!hadPreviousPending) {
          _pendingSyncLeagueIds.remove(league.id);
        } else {
          _pendingSyncLeagueIds.add(league.id);
        }
      } else {
        _pendingSyncLeagueIds.add(league.id);
        _syncErrors[league.id] =
            res.error ?? 'No se pudo subir la partida al servidor.';
        if (res.isAuthError) {
          _authErrorLeagueIds.add(league.id);
        }
      }
      await _saveData();
      notifyListeners();
    } catch (e) {
      _pendingSyncLeagueIds.add(league.id);
      _syncErrors[league.id] = 'No se pudo conectar al servidor.';
      debugPrint('Error enviando partida al servidor: $e');
      await _saveData();
      notifyListeners();
    } finally {
      _isSyncingServer = false;
      if (sent) _drainPendingSync();
    }
  }

  /// Sincroniza la liga con el servidor usando merge inteligente.
  /// Nunca reporta éxito con un GET de respaldo si el POST de escritura falló.
  Future<bool> _syncLeagueWithServer(League? league) async {
    if (league == null) return false;
    if (_isSyncingServer) {
      _pendingSyncLeagueIds.add(league.id);
      debugPrint('Sync diferido: ya hay una sincronización en curso.');
      return false;
    }
    _isSyncingServer = true;
    var ok = false;
    try {
      // Quitar antes del await para que cualquier escritura concurrente que
      // llegue mientras este sync está en vuelo vuelva a encolar la liga.
      _pendingSyncLeagueIds.remove(league.id);
      final res = await _repository.syncRemoteLeagueDetailed(league);
      if (res.ok && res.league != null) {
        _mergeServerLeagueInto(league, res.league!);
        _leagues[league.id] = league;
        _syncErrors.remove(league.id);
        _authErrorLeagueIds.remove(league.id);
        await _saveData();
        notifyListeners();
        ok = true;
        return true;
      }

      _pendingSyncLeagueIds.add(league.id);
      _syncErrors[league.id] =
          res.error ?? 'No se pudo sincronizar la liga con el servidor.';
      if (res.isAuthError) {
        _authErrorLeagueIds.add(league.id);
      }
      await _saveData();
      notifyListeners();
      return false;
    } catch (e) {
      _pendingSyncLeagueIds.add(league.id);
      _syncErrors[league.id] = 'Error de conexión al sincronizar.';
      debugPrint('Error en sync con servidor: $e');
      await _saveData();
      notifyListeners();
      return false;
    } finally {
      _isSyncingServer = false;
      if (ok) _drainPendingSync();
    }
  }

  Future<bool> syncActiveLeagueWithServer() async {
    await ensureLoaded();
    final league = activeLeague;
    if (league == null) return false;
    return await _syncLeagueWithServer(league);
  }

  Future<bool> syncAllLeaguesWithServer({bool skipAuthErrored = false}) async {
    await ensureLoaded();
    if (_isSyncingServer) return false;
    _isSyncingServer = true;
    var allSucceeded = true;
    try {
      final snapshot = List<League>.of(_leagues.values);
      for (final league in snapshot) {
        if (skipAuthErrored && _authErrorLeagueIds.contains(league.id)) {
          allSucceeded = false;
          continue;
        }
        _pendingSyncLeagueIds.remove(league.id);
        final res = await _repository.syncRemoteLeagueDetailed(league);
        if (!res.ok || res.league == null) {
          allSucceeded = false;
          _pendingSyncLeagueIds.add(league.id);
          _syncErrors[league.id] =
              res.error ?? 'No se pudo sincronizar la liga.';
          if (res.isAuthError) {
            _authErrorLeagueIds.add(league.id);
          }
          continue;
        }
        _mergeServerLeagueInto(league, res.league!);
        _leagues[league.id] = league;
        _syncErrors.remove(league.id);
        _authErrorLeagueIds.remove(league.id);
      }
      await _saveData();
      notifyListeners();
      return allSucceeded;
    } catch (e) {
      debugPrint('Error en syncAllLeaguesWithServer: $e');
      return false;
    } finally {
      _isSyncingServer = false;
      if (allSucceeded) _drainPendingSync();
    }
  }

  // --- Rankings Globales y Mensuales (Agregado de todas las ligas locales) ---

  List<DateTime> getAvailableMonths({String? leagueId}) {
    final set = <String, DateTime>{};
    final sourceLeagues = leagueId != null
        ? (_leagues.containsKey(leagueId) ? [_leagues[leagueId]!] : <League>[])
        : _leagues.values;

    for (final league in sourceLeagues) {
      for (final m in league.matches) {
        final key = '${m.date.year}-${m.date.month.toString().padLeft(2, '0')}';
        if (!set.containsKey(key)) {
          set[key] = DateTime(m.date.year, m.date.month);
        }
      }
    }
    final list = set.values.toList();
    list.sort((a, b) => b.compareTo(a));
    return list;
  }

  List<TeamStats> getGlobalTeamsRanked({int? year, int? month}) {
    final aggregate = <String, TeamStats>{};

    for (final league in _leagues.values) {
      final filtered = league.matchesForMonth(year, month);
      if (filtered.isNotEmpty) {
        RankingCalculator.aggregateTeamsInto(aggregate, filtered);
      } else if (year == null || month == null) {
        // Liga sin partidas: fusionar sus estadísticas ya agregadas
        RankingCalculator.mergeTeamsInto(aggregate, league.teams);
      }
    }

    return RankingCalculator.sortTeams(aggregate.values);
  }

  List<PlayerStats> getGlobalPlayersRanked({int? year, int? month}) {
    final aggregate = <String, PlayerStats>{};

    for (final league in _leagues.values) {
      final filtered = league.matchesForMonth(year, month);
      if (filtered.isNotEmpty) {
        RankingCalculator.aggregatePlayersInto(aggregate, filtered);
      } else if (year == null || month == null) {
        RankingCalculator.mergePlayersInto(aggregate, league.players);
      }
    }

    return RankingCalculator.sortPlayers(aggregate.values);
  }

  // --- Persistencia delegada al repositorio ---

  Future<void> loadData() async {
    try {
      final state = await _repository.loadLocalState();
      _activeLeagueId = state.activeLeagueId;
      _leagues.clear();
      for (final league in state.leagues) {
        league.sortMatchesByDate();
        _leagues[league.id] = league;
      }

      // Limpieza automática de ligas duplicadas accidentales (mismo nombre y PIN con 0 partidas)
      final seen = <String, String>{};
      final toRemove = <String>[];
      for (final l in _leagues.values) {
        if (l.matches.isNotEmpty) continue;
        final key = '${l.name.trim().toLowerCase()}__${l.pin.trim()}';
        if (seen.containsKey(key)) {
          final prevId = seen[key]!;
          if (l.id == _activeLeagueId) {
            toRemove.add(prevId);
            seen[key] = l.id;
          } else {
            toRemove.add(l.id);
          }
        } else {
          seen[key] = l.id;
        }
      }
      for (final id in toRemove) {
        _leagues.remove(id);
      }
      if (_activeLeagueId != null && !_leagues.containsKey(_activeLeagueId)) {
        _activeLeagueId = _leagues.isNotEmpty ? _leagues.keys.first : null;
      }

      _pendingSyncLeagueIds
        ..clear()
        ..addAll(state.pendingSyncLeagueIds.where(_leagues.containsKey));

      if (toRemove.isNotEmpty) {
        await _saveData();
      }
    } catch (e) {
      debugPrint('Error loading leagues: $e');
    } finally {
      _isLoaded = true;
      notifyListeners();
    }
  }

  Future<void> _saveData() async {
    await _repository.saveLocalState(
      leagues: _leagues.values,
      activeLeagueId: _activeLeagueId,
      pendingSyncLeagueIds: _pendingSyncLeagueIds,
    );
  }
}
