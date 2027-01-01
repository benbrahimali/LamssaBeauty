import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lamssa/data/product.dart';
import 'package:lamssa/widgets/product_card.dart';

/// Ce que la carte produit montre quand la place manque (§3.9).
///
/// Sur un téléphone ordinaire, la tuile du gérant tenait sur une seule ligne :
/// photo, nom, badges, prix et trois boutons. Les badges n'y recevaient qu'une
/// soixantaine de pixels et repliaient leur libellé lettre par lettre —
/// « متو / فر » pour « متوفّر », « -2 / 0 / % » pour « -20 % ». Un badge
/// illisible ne vaut pas mieux que pas de badge.
void main() {
  /// Un produit de démonstration, réglable sur ce qui compte pour le test.
  Product produit({
    String name = 'بلسم',
    StockState etat = StockState.inStock,
    bool promotion = false,
    bool active = true,
    int stock = 30,
  }) =>
      Product(
        id: 'p1',
        name: name,
        price: 140,
        finalPrice: promotion ? 112 : 140,
        stock: stock,
        stockState: etat,
        active: active,
        onPromotion: promotion,
        savingsPct: promotion ? 20 : 0,
      );

  /// Monte un widget dans la largeur réelle d'un téléphone d'entrée de gamme,
  /// marges de la liste comprises — c'est là que la carte se cassait.
  Future<void> monter(WidgetTester tester, Widget enfant,
      {double largeur = 360}) async {
    tester.view.physicalSize = Size(largeur * 3, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(MaterialApp(
      home: Directionality(
        textDirection: TextDirection.rtl,
        child: Scaffold(
          body: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: enfant,
          ),
        ),
      ),
    ));
    await tester.pump();
  }

  /// La hauteur peinte d'un libellé, pour savoir s'il tient sur une ligne.
  double hauteurDuTexte(WidgetTester tester, String libelle) =>
      tester.getSize(find.text(libelle)).height;

  group('tuile du gérant', () {
    testWidgets('le badge « متوفّر » tient sur une seule ligne',
        (tester) async {
      await monter(
        tester,
        ManagedProductTile(
          product: produit(promotion: true),
          menu: const Icon(Icons.more_vert_rounded),
        ),
      );

      // Deux lignes de texte en taille 10 dépassent 20 px ; une seule non.
      // Le seuil porte sur ce qui se voyait à l'écran : un mot empilé.
      expect(hauteurDuTexte(tester, 'متوفّر'), lessThan(20));
      expect(hauteurDuTexte(tester, '🔥 -20 %'), lessThan(20));
    });

    testWidgets('le stock reste sur une ligne, lui aussi', (tester) async {
      await monter(
        tester,
        ManagedProductTile(
          product: produit(),
          menu: const Icon(Icons.more_vert_rounded),
        ),
      );

      expect(hauteurDuTexte(tester, '30 في المخزون'), lessThan(22));
    });

    testWidgets('rien ne déborde, même avec tous les badges à la fois',
        (tester) async {
      await monter(
        tester,
        ManagedProductTile(
          product: produit(
              name: 'شامبو أرغان للشعر الجاف',
              etat: StockState.low,
              promotion: true,
              active: false),
          menu: const Icon(Icons.more_vert_rounded),
        ),
      );

      // Un Row trop étroit lève une exception de débordement en test : son
      // absence est la preuve que la mise en page tient.
      expect(tester.takeException(), isNull);
      expect(find.text('موقّف'), findsOneWidget);
    });

    testWidgets('même à 320 px de large, les badges ne se replient pas',
        (tester) async {
      await monter(
        tester,
        ManagedProductTile(
          product: produit(etat: StockState.low, promotion: true),
          menu: const Icon(Icons.more_vert_rounded),
        ),
        largeur: 320,
      );

      expect(tester.takeException(), isNull);
      expect(hauteurDuTexte(tester, 'باقي قليل'), lessThan(20));
    });

    testWidgets('le bouton de vente disparaît sur un produit épuisé',
        (tester) async {
      await monter(
        tester,
        ManagedProductTile(
          product: produit(etat: StockState.outOfStock, stock: 0),
          menu: const Icon(Icons.more_vert_rounded),
        ),
      );

      expect(find.byTooltip('بيع'), findsNothing);
      expect(find.byTooltip('المخزون'), findsOneWidget);
      expect(find.text('ما فماش'), findsOneWidget);
    });

    testWidgets('vendre et le stock répondent au doigt', (tester) async {
      var vendu = 0;
      var stock = 0;
      await monter(
        tester,
        ManagedProductTile(
          product: produit(),
          onSell: () => vendu++,
          onStock: () => stock++,
          menu: const Icon(Icons.more_vert_rounded),
        ),
      );

      await tester.tap(find.byTooltip('بيع'));
      await tester.tap(find.byTooltip('المخزون'));
      expect(vendu, 1);
      expect(stock, 1);
    });
  });

  group('carte du client', () {
    testWidgets('les badges y tiennent aussi sur une ligne', (tester) async {
      await monter(
        tester,
        ProductCard(product: produit(etat: StockState.low, promotion: true)),
      );

      expect(tester.takeException(), isNull);
      expect(hauteurDuTexte(tester, 'باقي قليل'), lessThan(20));
    });

    testWidgets('sur un produit épuisé, « prévenez-moi » reste lisible',
        (tester) async {
      await monter(
        tester,
        ProductCard(
          product: produit(etat: StockState.outOfStock, stock: 0),
          onWatchToggle: () {},
        ),
      );

      expect(tester.takeException(), isNull);
      expect(hauteurDuTexte(tester, '🔔 عيّطلي كي يرجع'), lessThan(20));
    });
  });
}
