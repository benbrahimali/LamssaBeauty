import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lamssa/data/models.dart';
import 'package:lamssa/widgets/bottom_nav.dart';
import 'package:lamssa/widgets/swipe_pager.dart';

/// Les reels dans la barre, et le glissement du doigt depuis l'accueil (§3.8).
///
/// Les reels étaient derrière un bouton du fil « موضة » et une ligne du profil :
/// personne ne les trouvait, alors que c'est le levier d'acquisition (§8.3).
/// L'app est écrite en arabe : le sens de lecture est celui de la production.
/// En testant en LTR, le sens du glissement serait l'inverse du vrai.
Widget _hote(Widget enfant) => MaterialApp(
      home: Directionality(
        textDirection: TextDirection.rtl,
        child: Scaffold(body: enfant),
      ),
    );

void main() {
  group('Les reels sont dans la barre', () {
    test('les trois rôles y accèdent', () {
      // Le client les regarde, le coiffeur et le gérant les publient : aucun
      // des trois ne doit aller les chercher dans un sous-menu.
      for (final role in AppRole.values) {
        expect(tabsFor(role), contains(LamssaTab.reels), reason: '$role');
      }
    });

    test('aucun doublon introduit', () {
      for (final role in AppRole.values) {
        final tabs = tabsFor(role);
        expect(tabs.toSet().length, tabs.length, reason: '$role');
      }
    });

    test('le gérant les trouve à côté de son tableau de bord', () {
      final tabs = tabsFor(AppRole.owner);
      expect(tabs.indexOf(LamssaTab.reels),
          tabs.indexOf(LamssaTab.dashboard) + 1);
    });

    test('chaque rôle a un écran de départ distinct des reels', () {
      // C'est de son premier onglet qu'on glisse vers les reels : si les reels
      // étaient eux-mêmes ce premier onglet, le glisseur n'irait nulle part.
      for (final role in AppRole.values) {
        expect(tabsFor(role).first, isNot(LamssaTab.reels), reason: '$role');
      }
    });

    test('un onglet reste retrouvé par son identité après bascule', () {
      // Les reels existent dans les trois barres : on y reste en basculant,
      // même si leur position change.
      expect(tabAfterRoleChange(LamssaTab.reels, AppRole.owner),
          LamssaTab.reels);
      expect(tabAfterRoleChange(LamssaTab.reels, AppRole.coiffeur),
          LamssaTab.reels);
    });
  });

  group('La barre tient à six onglets', () {
    Future<void> monter(WidgetTester tester, AppRole role) async {
      tester.view.physicalSize = const Size(720, 1612);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(_hote(Align(
        alignment: Alignment.bottomCenter,
        child: LamssaBottomNav(
          currentIndex: 0,
          role: role,
          badgeCount: 3,
          onTap: (_) {},
        ),
      )));
      await tester.pump();
    }

    testWidgets('la barre du client ne déborde pas', (tester) async {
      await monter(tester, AppRole.client);
      expect(tester.takeException(), isNull);
      expect(find.text('ريلز'), findsOneWidget);
    });

    for (final role in AppRole.values) {
      testWidgets('la barre du rôle $role ne déborde pas', (tester) async {
        await monter(tester, role);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('une police système agrandie ne la fait pas déborder',
        (tester) async {
      tester.view.physicalSize = const Size(720, 1612);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(_hote(MediaQuery(
        data: const MediaQueryData(textScaler: TextScaler.linear(1.6)),
        child: Align(
          alignment: Alignment.bottomCenter,
          child: LamssaBottomNav(
            currentIndex: 0,
            role: AppRole.client,
            onTap: (_) {},
          ),
        ),
      )));
      await tester.pump();

      expect(tester.takeException(), isNull);
    });
  });

  group('Glisser de l’accueil aux reels', () {
    Widget pager({
      required int index,
      required ValueChanged<int> onChanged,
    }) =>
        _hote(SwipePager(
          index: index,
          onIndexChanged: onChanged,
          builders: [
            (_) => const Center(child: Text('ACCUEIL')),
            (_) => const Center(child: Text('REELS')),
          ],
        ));

    testWidgets('l’accueil s’affiche en premier', (tester) async {
      await tester.pumpWidget(pager(index: 0, onChanged: (_) {}));

      expect(find.text('ACCUEIL'), findsOneWidget);
      expect(find.text('REELS'), findsNothing);
    });

    testWidgets('un glissement du doigt amène les reels', (tester) async {
      var vu = 0;
      await tester.pumpWidget(pager(index: 0, onChanged: (i) => vu = i));

      // En arabe, la page suivante est à gauche : le sens vient de la locale,
      // il n'est pas écrit dans le glisseur.
      await tester.fling(find.text('ACCUEIL'), const Offset(300, 0), 800);
      await tester.pumpAndSettle();

      expect(find.text('REELS'), findsOneWidget);
      expect(vu, 1, reason: 'la barre d’onglets est prévenue');
    });

    testWidgets('on revient à l’accueil en glissant en sens inverse',
        (tester) async {
      var vu = 1;
      await tester.pumpWidget(pager(index: 1, onChanged: (i) => vu = i));
      await tester.pumpAndSettle();

      await tester.fling(find.text('REELS'), const Offset(-300, 0), 800);
      await tester.pumpAndSettle();

      expect(find.text('ACCUEIL'), findsOneWidget);
      expect(vu, 0);
    });

    testWidgets('toucher l’onglet mène au même endroit que le doigt',
        (tester) async {
      // Les deux gestes doivent coïncider, sinon la barre ment sur ce qu'on
      // regarde.
      await tester.pumpWidget(pager(index: 0, onChanged: (_) {}));
      expect(find.text('ACCUEIL'), findsOneWidget);

      // La barre d'onglets pousse le nouvel index : le glisseur y va en animé.
      await tester.pumpWidget(pager(index: 1, onChanged: (_) {}));
      await tester.pumpAndSettle();

      expect(find.text('REELS'), findsOneWidget);
      expect(find.text('ACCUEIL'), findsNothing);
    });

    testWidgets('un index inchangé ne relance pas l’animation',
        (tester) async {
      // La barre renvoie l'index que le doigt vient d'atteindre : le relancer
      // saccaderait l'animation en cours.
      await tester.pumpWidget(pager(index: 0, onChanged: (_) {}));
      await tester.pumpWidget(pager(index: 0, onChanged: (_) {}));
      await tester.pumpAndSettle();

      expect(find.text('ACCUEIL'), findsOneWidget);
    });

    testWidgets('le voisin n’est pas construit tant qu’on ne glisse pas',
        (tester) async {
      // Sinon les reels se chargeraient à chaque ouverture de l'app, pour un
      // écran que l'utilisateur ne regarde pas.
      await tester.pumpWidget(pager(index: 0, onChanged: (_) {}));

      expect(find.text('REELS'), findsNothing);
    });
  });
}
