import 'dart:convert';

import 'package:domino_score/models/game_state.dart';
import 'package:domino_score/screens/domino_game_screen.dart';
import 'package:domino_score/screens/league/match_setup_screen.dart';
import 'package:domino_score/services/leaderboard_service.dart';
import 'package:domino_score/services/league_service.dart';
import 'package:domino_score/widgets/points_dialog.dart';
import 'package:domino_score/widgets/winner_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await LeaderboardService().resetLeaderboard();
  });

  testWidgets(
      'DominoGameScreen registra 2 partidas consecutivas al reiniciar desde WinnerDialog',
      (WidgetTester tester) async {
    final gameState = GameState(
      skipLoadFromPrefs: true,
      initialMetaPuntos: 50,
    );

    await tester.pumpWidget(
      MaterialApp(
        home: DominoGameScreen(
          gameState: gameState,
          ownsGameState: true,
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Partida 1
    await tester.tap(find.text('Sumar').first);
    await tester.pumpAndSettle();

    await tester.enterText(
      find.descendant(
        of: find.byType(PointsDialog),
        matching: find.byType(TextField),
      ),
      '50',
    );
    await tester.tap(find.text('Aceptar'));
    await tester.pumpAndSettle();

    expect(find.byType(WinnerDialog), findsOneWidget);
    expect(
      find.text('Guardado en este dispositivo (no afecta ligas)'),
      findsOneWidget,
    );
    expect(LeaderboardService().teams.length, 2);
    expect(
      LeaderboardService()
          .teams
          .firstWhere((t) => t.key == 'nosotros')
          .matchesPlayed,
      1,
    );
    expect(LeaderboardService().teams.first.matchesPlayed, 1);

    // Iniciar Nueva Partida desde WinnerDialog
    await tester.tap(find.text('Iniciar Nueva Partida'));
    await tester.pumpAndSettle();

    // Partida 2
    await tester.tap(find.text('Sumar').first);
    await tester.pumpAndSettle();

    await tester.enterText(
      find.descendant(
        of: find.byType(PointsDialog),
        matching: find.byType(TextField),
      ),
      '50',
    );
    await tester.tap(find.text('Aceptar'));
    await tester.pumpAndSettle();

    expect(find.byType(WinnerDialog), findsOneWidget);
    final nosotros =
        LeaderboardService().teams.firstWhere((t) => t.key == 'nosotros');
    expect(nosotros.matchesPlayed, 2);
    expect(nosotros.wins, 2);
  });

  testWidgets(
      'Flujo completo MatchSetupScreen -> DominoGameScreen guarda partida en Leaderboard, Liga local y servidor con PIN',
      (WidgetTester tester) async {
    final seededLeague = [
      {
        'id': 'LIG-E2E1',
        'name': 'Liga Fin De Semana',
        'pin': '4829',
        'createdAt': DateTime(2026, 11, 1).toIso8601String(),
        'participants': ['Ana', 'Luis', 'Pedro', 'Marcos'],
        'teams': <String, dynamic>{},
        'players': <String, dynamic>{},
        'matches': <dynamic>[],
      }
    ];
    SharedPreferences.setMockInitialValues({
      'domino_leagues_registry_v1': jsonEncode(seededLeague),
      'domino_active_league_id_v1': 'LIG-E2E1',
    });

    final leagueService = LeagueService.isolated();
    await leagueService.ensureLoaded();
    final leaderboardService = LeaderboardService.isolated();
    await leaderboardService.ensureLoaded();

    final postedMatches = <Map<String, dynamic>>[];
    final client = MockClient((request) async {
      if (request.url.path == '/api/leagues/LIG-E2E1/matches' &&
          request.method == 'POST') {
        final decoded = jsonDecode(request.body) as Map<String, dynamic>;
        postedMatches.add(decoded);
        return http.Response(
          jsonEncode({'success': true, 'match': decoded}),
          201,
          headers: {'content-type': 'application/json'},
        );
      }
      return http.Response(
        jsonEncode({'success': false}),
        404,
        headers: {'content-type': 'application/json'},
      );
    });

    await http.runWithClient(() async {
      await tester.pumpWidget(
        MaterialApp(
          home: MatchSetupScreen(
            league: leagueService.getLeague('LIG-E2E1')!,
            leagueService: leagueService,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.text('Comenzar Partida Oficial'));
      await tester.tap(find.text('Comenzar Partida Oficial'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Sumar').first);
      await tester.pumpAndSettle();

      await tester.enterText(
        find.descendant(
          of: find.byType(PointsDialog),
          matching: find.byType(TextField),
        ),
        '200',
      );
      await tester.tap(find.text('Aceptar'));
      await tester.pumpAndSettle();

      expect(find.byType(WinnerDialog), findsOneWidget);
      expect(find.text('Guardado en Ranking de Liga'), findsOneWidget);

      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
    }, () => client);

    expect(leagueService.getLeague('LIG-E2E1')!.matches.length, 1);
    expect(leagueService.hasPendingSync('LIG-E2E1'), isFalse);
    expect(postedMatches.length, 1);
    expect(postedMatches.first['pin'], '4829');
    expect(postedMatches.first['score1'], 200);
    expect(postedMatches.first['winnerTeam'], 1);
  });
}
