import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lamssa/data/product.dart';
import 'package:lamssa/widgets/live_product_card.dart';

/// Voir ce qu'un salon vend sans avoir choisi le salon (§3.9).
///
/// La bande « عروض اليوم » ne montrait que les articles remisés. Un produit
/// ordinaire n'avait nulle part où s'afficher : pour le découvrir, il fallait
/// déjà connaître le salon — exactement le problème qu'on venait de régler
/// pour les remises.
void main() {
  LiveProduct article({
    String nom = 'Shampooing',
    String nomAr = 'شامبو',
    double prix = 25,
    int stock = 5,
    String etat = 'in_stock',
    String salon = 'Rania Beauty Lounge',
    List<String> photos = const [],
    String? photoSalon,
  }) =>
      LiveProduct.fromJson({
        'id': 'p1',
        'salon_id': 's1',
        'name': nom,
        'name_ar': nomAr,
        'description': '',
        'photos': photos,
        'price': prix,
        'category': '',
        'stock': stock,
        'low_stock_threshold': 2,
        'stock_state': etat,
        'active': true,
        'final_price': prix,
        'on_promotion': false,
        'savings_pct': 0,
        'watching': false,
        'salon': {
          'id': 's1',
          'name': salon,
          'city': 'Tunis',
          'photo': photoSalon,
          'rating_avg': 4.5,
        },
      });

  Future<void> monter(WidgetTester tester, Widget enfant) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: Directionality(
        textDirection: TextDirection.rtl,
        child: Scaffold(body: Center(child: enfant)),
      ),
    ));
    await tester.pump();
  }

  group('La carte dit quoi, combien et où', () {
    testWidgets('le nom arabe l\'emporte sur le nom saisi', (tester) async {
      await monter(tester, LiveProductCard(article: article()));
      expect(find.text('شامبو'), findsOneWidget);
      expect(find.text('Shampooing'), findsNothing);
    });

    testWidgets('sans nom arabe, celui du gérant s\'affiche', (tester) async {
      await monter(tester, LiveProductCard(article: article(nomAr: '')));
      expect(find.text('Shampooing'), findsOneWidget);
    });

    testWidgets('un nom arabe tout en espaces ne vide pas la carte',
        (tester) async {
      await monter(tester, LiveProductCard(article: article(nomAr: '   ')));
      expect(find.text('Shampooing'), findsOneWidget);
    });

    testWidgets('le prix est affiché', (tester) async {
      await monter(tester, LiveProductCard(article: article(prix: 25)));
      expect(find.textContaining('25'), findsWidgets);
    });

    testWidgets('le salon est nommé', (tester) async {
      await monter(tester, LiveProductCard(article: article()));
      expect(find.text('Rania Beauty Lounge'), findsOneWidget);
    });

    testWidgets('aucun prix barré : un produit sans remise n\'a rien à crier',
        (tester) async {
      await monter(tester, LiveProductCard(article: article()));
      final barres = tester
          .widgetList<Text>(find.byType(Text))
          .where((t) => t.style?.decoration == TextDecoration.lineThrough);
      expect(barres, isEmpty);
    });
  });

  group('Rien ne déborde', () {
    for (final prix in [9.5, 139.5, 1499.99, 12345.5]) {
      testWidgets('à $prix DT', (tester) async {
        await monter(tester, LiveProductCard(article: article(prix: prix)));
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('avec un nom de produit très long', (tester) async {
      await monter(
        tester,
        LiveProductCard(
          article: article(nomAr: 'شامبو مرطب بزيت الأرغان للشعر الجاف جدا'),
        ),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('avec un nom de salon très long', (tester) async {
      await monter(
        tester,
        LiveProductCard(
          article: article(salon: 'Institut de Beauté et Spa du Lac 2 Tunis'),
        ),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('la carte garde sa taille quel que soit le contenu',
        (tester) async {
      await monter(
        tester,
        LiveProductCard(article: article(nomAr: 'شامبو مرطب جدا جدا جدا')),
      );
      final taille = tester.getSize(find.byType(LiveProductCard));
      expect(taille.width, LiveProductCard.largeur);
      expect(taille.height, LiveProductCard.hauteur);
    });

    testWidgets('elle s\'aligne sur la carte promotion', (tester) async {
      // Les deux bandes se suivent à l'accueil : deux hauteurs différentes
      // donneraient l'impression de deux applications cousues ensemble.
      expect(LiveProductCard.hauteur, 252);
      expect(LiveProductCard.largeur, 168);
    });
  });

  group('Le stock bas se dit sans donner le chiffre', () {
    testWidgets('un dernier lot porte sa mention', (tester) async {
      await monter(
        tester,
        LiveProductCard(article: article(etat: 'low', stock: 2)),
      );
      expect(find.textContaining('آخر قطع'), findsOneWidget);
    });

    testWidgets('un stock normal ne porte rien', (tester) async {
      await monter(tester, LiveProductCard(article: article(stock: 40)));
      expect(find.textContaining('آخر قطع'), findsNothing);
    });

    testWidgets('le chiffre exact ne sort jamais', (tester) async {
      // Il ne regarde que le salon, et « 2 » se lit comme une pénurie alors
      // que c'est parfois son rythme normal.
      await monter(
        tester,
        LiveProductCard(article: article(etat: 'low', stock: 2, prix: 25)),
      );
      expect(find.text('2'), findsNothing);
    });
  });

  group('La photo, et son absence', () {
    testWidgets('sans photo, un repli plutôt qu\'un carré vide',
        (tester) async {
      await monter(tester, LiveProductCard(article: article()));
      expect(find.text('🧴'), findsOneWidget);
    });

    testWidgets('la photo du salon prend le relais de celle du produit',
        (tester) async {
      final a = article(photos: const [], photoSalon: 'https://x/salon.jpg');
      expect(a.photo, 'https://x/salon.jpg');
    });

    testWidgets('celle du produit passe avant', (tester) async {
      final a = article(
        photos: const ['https://x/produit.jpg'],
        photoSalon: 'https://x/salon.jpg',
      );
      expect(a.photo, 'https://x/produit.jpg');
    });

    testWidgets('sans aucune des deux, rien n\'est promis', (tester) async {
      expect(article().photo, isNull);
    });
  });

  group('La carte mène au salon', () {
    testWidgets('elle répond au toucher', (tester) async {
      var touches = 0;
      await monter(
        tester,
        LiveProductCard(article: article(), onTap: () => touches++),
      );
      await tester.tap(find.byType(LiveProductCard));
      await tester.pump();
      expect(touches, 1);
    });

    testWidgets('sans action, elle ne casse rien', (tester) async {
      await monter(tester, LiveProductCard(article: article()));
      await tester.tap(find.byType(LiveProductCard));
      await tester.pump();
      expect(tester.takeException(), isNull);
    });
  });

  group('La page et son curseur', () {
    test('une page sans suite ne promet rien', () {
      final page = PageProduits.fromJson({'items': [], 'next_cursor': null});
      expect(page.items, isEmpty);
      expect(page.aUneSuite, isFalse);
    });

    test('un curseur vide vaut absence de suite', () {
      // Un client qui repartirait de zéro boucherait indéfiniment.
      final page = PageProduits.fromJson({'items': [], 'next_cursor': ''});
      expect(page.nextCursor, isNull);
      expect(page.aUneSuite, isFalse);
    });

    test('un curseur présent annonce la suite', () {
      final page = PageProduits.fromJson({
        'items': [],
        'next_cursor': '2027-01-01T12:00:00+00:00|507f1f77bcf86cd799439011',
      });
      expect(page.aUneSuite, isTrue);
    });

    test('les articles sont lus avec leur salon', () {
      final page = PageProduits.fromJson({
        'items': [
          {
            'id': 'p1',
            'name': 'Cire',
            'price': 12.0,
            'photos': <String>[],
            'salon': {'id': 's9', 'name': 'Berber King', 'city': 'Ariana'},
          }
        ],
        'next_cursor': null,
      });
      expect(page.items.single.salonName, 'Berber King');
      expect(page.items.single.salonId, 's9');
      expect(page.items.single.product.price, 12.0);
    });

    test('une réponse sans items ne casse pas', () {
      final page = PageProduits.fromJson({});
      expect(page.items, isEmpty);
      expect(page.aUneSuite, isFalse);
    });
  });
}
