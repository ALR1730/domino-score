import 'package:domino_score/models/game_state.dart';
import 'package:domino_score/widgets/points_dialog.dart';
import 'package:domino_score/widgets/settings_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void _configureMobileKeyboardViewport(
  WidgetTester tester, {
  double keyboardHeight = 340,
}) {
  tester.view.physicalSize = const Size(360, 640);
  tester.view.devicePixelRatio = 1.0;
  tester.view.viewInsets = FakeViewPadding(bottom: keyboardHeight);
  addTearDown(() {
    tester.view.resetViewInsets();
    tester.view.resetDevicePixelRatio();
    tester.view.resetPhysicalSize();
  });
}

Future<void> _openDialog(WidgetTester tester, Widget dialog) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => Center(
            child: ElevatedButton(
              onPressed: () {
                showDialog<void>(
                  context: context,
                  builder: (_) => dialog,
                );
              },
              child: const Text('Abrir'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.text('Abrir'));
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets(
      'PointsDialog mantiene Cancelar y Aceptar dentro del borde con teclado móvil (300px libres)',
      (WidgetTester tester) async {
    _configureMobileKeyboardViewport(tester, keyboardHeight: 340);
    final gameState = GameState(
      skipLoadFromPrefs: true,
      initialNombreE1: 'Sharleiny & Juanjo',
      initialNombreE2: 'Ana & Luis',
    );

    await _openDialog(
      tester,
      PointsDialog(equipo: 1, gameState: gameState),
    );

    expect(tester.takeException(), isNull);

    final dialogWidget = tester.widget<Dialog>(find.byType(Dialog));
    expect(dialogWidget.clipBehavior, Clip.antiAlias);

    final dialogRect = tester.getRect(
      find
          .descendant(
            of: find.byType(Dialog),
            matching: find.byType(Material),
          )
          .first,
    );
    final acceptRect = tester.getRect(
      find.widgetWithText(ElevatedButton, 'Aceptar'),
    );
    final cancelRect = tester.getRect(
      find.widgetWithText(TextButton, 'Cancelar'),
    );

    expect(acceptRect.bottom, lessThanOrEqualTo(dialogRect.bottom));
    expect(acceptRect.top, greaterThanOrEqualTo(dialogRect.top));
    expect(cancelRect.bottom, lessThanOrEqualTo(dialogRect.bottom));

    // Campo vacío muestra error sin causar overflow sobre los botones
    await tester.tap(find.widgetWithText(ElevatedButton, 'Aceptar'));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('Ingresa una cantidad de puntos válida.'), findsOneWidget);
  });

  testWidgets(
      'PointsDialog en pantalla ultra compacta (220px libres) y modo edición hace scroll sin overflow',
      (WidgetTester tester) async {
    _configureMobileKeyboardViewport(tester, keyboardHeight: 420);
    final gameState = GameState(
      skipLoadFromPrefs: true,
      initialNombreE1: 'Sharleiny & Juanjo',
      initialNombreE2: 'Ana & Luis',
    );
    gameState.agregarRonda(1, 35);

    await _openDialog(
      tester,
      PointsDialog(equipo: 1, gameState: gameState, editIndex: 0),
    );

    expect(tester.takeException(), isNull);
    expect(find.byIcon(Icons.delete_outline), findsOneWidget);
    expect(find.widgetWithText(ElevatedButton, 'Aceptar'), findsOneWidget);
  });

  testWidgets('SettingsDialog con teclado móvil abierto no genera overflow',
      (WidgetTester tester) async {
    _configureMobileKeyboardViewport(tester, keyboardHeight: 340);
    final gameState = GameState(skipLoadFromPrefs: true);

    await _openDialog(
      tester,
      SettingsDialog(gameState: gameState),
    );

    expect(tester.takeException(), isNull);
    expect(find.widgetWithText(ElevatedButton, 'Guardar'), findsOneWidget);
  });
}
