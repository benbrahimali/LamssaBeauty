import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lamssa/screens/landing_screen.dart';

/// L'écran d'accueil déborde dès que la hauteur manque (§2.1).
///
/// Reproduit depuis un vrai téléphone : « A RenderFlex overflowed by 273
/// pixels on the bottom », `landing_screen.dart:85`, sous des contraintes
/// `0.0<=w<=743.0, 0.0<=h<=336.0` — l'appareil tenu à l'horizontale.
///
/// La colonne empile un logo, une accroche, trois statistiques, deux boutons
/// et un lien invité : en portrait les `Spacer` absorbent le reste, mais dès
/// que la hauteur tombe sous la somme des morceaux, ils se réduisent à zéro
/// et le contenu sort de l'écran. Les boutons — donc toute entrée dans
/// l'application — passent sous le bord visible.

Widget _ecran() => MaterialApp(
      home: LandingScreen(
        onSignIn: () {},
        onSignUp: () {},
        onGuest: () {},
        onSignUpPro: () {},
      ),
    );

/// Impose une taille d'écran le temps d'un test, puis la rend.
Future<void> _avecTaille(
  WidgetTester tester,
  Size taille,
  Future<void> Function() corps,
) async {
  tester.view.physicalSize = taille;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await corps();
}

void main() {
  group('L\'accueil tient dans l\'écran', () {
    testWidgets('à l\'horizontale, la taille exacte du rapport', (tester) async {
      await _avecTaille(tester, const Size(791, 384), () async {
        await tester.pumpWidget(_ecran());
        await tester.pump(const Duration(seconds: 2));
        expect(tester.takeException(), isNull);
      });
    });

    testWidgets('sur un petit téléphone à l\'horizontale', (tester) async {
      await _avecTaille(tester, const Size(640, 320), () async {
        await tester.pumpWidget(_ecran());
        await tester.pump(const Duration(seconds: 2));
        expect(tester.takeException(), isNull);
      });
    });

    testWidgets('en portrait, rien ne change', (tester) async {
      await _avecTaille(tester, const Size(360, 690), () async {
        await tester.pumpWidget(_ecran());
        await tester.pump(const Duration(seconds: 2));
        expect(tester.takeException(), isNull);
      });
    });

    testWidgets('sur un très petit écran en portrait', (tester) async {
      await _avecTaille(tester, const Size(320, 480), () async {
        await tester.pumpWidget(_ecran());
        await tester.pump(const Duration(seconds: 2));
        expect(tester.takeException(), isNull);
      });
    });
  });

  group('Les entrées de l\'application restent atteignables', () {
    testWidgets('les trois chemins existent à l\'horizontale', (tester) async {
      await _avecTaille(tester, const Size(791, 384), () async {
        await tester.pumpWidget(_ecran());
        await tester.pump(const Duration(seconds: 2));

        // Le grief de fond derrière le débordement : les boutons sortaient de
        // l'écran. Présents ne suffit pas — il faut pouvoir les atteindre.
        for (final libelle in ['نحجز كحريف ✨', 'متابعة كضيف']) {
          expect(find.text(libelle), findsOneWidget, reason: libelle);
          await tester.ensureVisible(find.text(libelle));
        }
        expect(tester.takeException(), isNull);
      });
    });

    testWidgets('le bouton client reste cliquable à l\'horizontale',
        (tester) async {
      var clics = 0;
      await _avecTaille(tester, const Size(791, 384), () async {
        await tester.pumpWidget(MaterialApp(
          home: LandingScreen(
            onSignIn: () {},
            onSignUp: () => clics++,
            onGuest: () {},
            onSignUpPro: () {},
          ),
        ));
        await tester.pump(const Duration(seconds: 2));

        await tester.ensureVisible(find.text('نحجز كحريف ✨'));
        await tester.tap(find.text('نحجز كحريف ✨'));
        await tester.pump();
        expect(clics, 1);
      });
    });

    testWidgets('le mode invité répond aussi', (tester) async {
      var invites = 0;
      await _avecTaille(tester, const Size(791, 384), () async {
        await tester.pumpWidget(MaterialApp(
          home: LandingScreen(
            onSignIn: () {},
            onSignUp: () {},
            onGuest: () => invites++,
            onSignUpPro: () {},
          ),
        ));
        await tester.pump(const Duration(seconds: 2));

        await tester.ensureVisible(find.text('متابعة كضيف'));
        await tester.tap(find.text('متابعة كضيف'));
        await tester.pump();
        expect(invites, 1);
      });
    });
  });
}
