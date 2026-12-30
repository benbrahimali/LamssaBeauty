import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lamssa/data/models.dart';
import 'package:lamssa/data/product.dart';
import 'package:lamssa/data/promotion.dart';
import 'package:lamssa/widgets/product_card.dart';

/// Attente de réassort et annonces, côté app (§3.9, §3.10).
///
/// Un produit épuisé n'est pas une impasse : le client demande à être prévenu
/// et voit sa demande prise en compte. Sans retour visible, il la redemande
/// dix fois.
Product produit({
  int stock = 0,
  StockState etat = StockState.outOfStock,
  bool actif = true,
  bool watching = false,
}) =>
    Product(
      id: 'p1',
      name: 'Shampoing argan',
      price: 24,
      stock: stock,
      stockState: etat,
      active: actif,
      watching: watching,
    );

Widget _hote(Widget enfant) => MaterialApp(
      home: Scaffold(body: SingleChildScrollView(child: enfant)),
    );

void main() {
  group('Quand proposer l’attente', () {
    test('un produit épuisé peut être attendu', () {
      expect(produit().canWatch, isTrue);
    });

    test('un produit disponible ne s’attend pas', () {
      // L'attente n'aurait aucun déclencheur : le client attendrait une
      // notification qui ne partirait jamais.
      expect(produit(stock: 5, etat: StockState.inStock).canWatch, isFalse);
    });

    test('un produit bientôt épuisé reste achetable, donc pas attendu', () {
      expect(produit(stock: 1, etat: StockState.low).canWatch, isFalse);
    });

    test('un produit retiré de la vente ne s’attend pas', () {
      // Le salon ne le vend plus du tout : il ne reviendra pas en rayon.
      expect(produit(actif: false).canWatch, isFalse);
    });
  });

  group('Lecture du serveur', () {
    test('le serveur dit si le client attend déjà', () {
      final p = Product.fromJson(const {
        'id': 'p1',
        'name': 'Shampoing',
        'price': 24,
        'stock_state': 'out_of_stock',
        'watching': true,
      });
      expect(p.watching, isTrue);
    });

    test('sans l’information, on ne prétend pas que le client attend', () {
      // Un serveur plus ancien ne renvoie pas le champ : mieux vaut proposer
      // le bouton que de laisser croire à une demande enregistrée.
      final p = Product.fromJson(const {'id': 'p1', 'name': 'X', 'price': 10});
      expect(p.watching, isFalse);
    });

    test('la bascule locale ne change rien d’autre', () {
      final avant = produit();
      final apres = avant.copyWith(watching: true);

      expect(apres.watching, isTrue);
      expect(apres.id, avant.id);
      expect(apres.price, avant.price);
      expect(apres.stockState, avant.stockState);
    });
  });

  group('Le bouton dans la carte produit', () {
    testWidgets('un produit épuisé propose d’être prévenu', (tester) async {
      await tester.pumpWidget(_hote(
        ProductCard(product: produit(), onWatchToggle: () {}),
      ));

      expect(find.textContaining('عيّطلي'), findsOneWidget);
    });

    testWidgets('une demande déjà faite se voit', (tester) async {
      await tester.pumpWidget(_hote(
        ProductCard(product: produit(watching: true), onWatchToggle: () {}),
      ));

      expect(find.textContaining('باش نعيّطولك'), findsOneWidget);
      expect(find.textContaining('عيّطلي كي يرجع'), findsNothing);
    });

    testWidgets('le gérant ne se voit pas proposer d’attendre', (tester) async {
      // Il réapprovisionne lui-même : le bouton n'a aucun sens de son côté.
      await tester.pumpWidget(_hote(ProductCard(product: produit())));

      expect(find.textContaining('عيّطلي'), findsNothing);
    });

    testWidgets('rien n’est proposé sur un produit disponible', (tester) async {
      await tester.pumpWidget(_hote(ProductCard(
        product: produit(stock: 5, etat: StockState.inStock),
        onWatchToggle: () {},
      )));

      expect(find.textContaining('عيّطلي'), findsNothing);
    });

    testWidgets('toucher le bouton déclenche la demande', (tester) async {
      var touches = 0;
      await tester.pumpWidget(_hote(
        ProductCard(product: produit(), onWatchToggle: () => touches++),
      ));

      await tester.tap(find.textContaining('عيّطلي'));
      expect(touches, 1);
    });

    testWidgets('l’état du rayon reste lisible sur un produit épuisé',
        (tester) async {
      // L'estompe porte sur la photo, le nom et le prix — pas sur le badge
      // ni sur le bouton, qui sont justement ce qu'il faut lire alors.
      await tester.pumpWidget(_hote(
        ProductCard(product: produit(), onWatchToggle: () {}),
      ));

      expect(
        find.ancestor(
          of: find.text(StockState.outOfStock.label),
          matching: find.byType(Opacity),
        ),
        findsNothing,
        reason: 'le badge n’est pas estompé',
      );

      final nom = tester.widget<Opacity>(find
          .ancestor(
            of: find.text('Shampoing argan'),
            matching: find.byType(Opacity),
          )
          .first);
      expect(nom.opacity, lessThan(1.0), reason: 'le nom, lui, est estompé');
    });
  });

  group('Préférence du client', () {
    test('les annonces sont actives par défaut', () {
      const user = AppUser(id: 'u1');
      expect(user.notifyPromotions, isTrue);
    });

    test('le serveur peut les dire coupées', () {
      final user = AppUser.fromJson(const {
        'id': 'u1',
        'notify_promotions': false,
      });
      expect(user.notifyPromotions, isFalse);
    });

    test('un serveur muet laisse les annonces actives', () {
      final user = AppUser.fromJson(const {'id': 'u1'});
      expect(user.notifyPromotions, isTrue);
    });
  });

  group('Annonce d’une promotion', () {
    Promotion promo(Map<String, dynamic> json) =>
        Promotion.fromJson({'id': 'x', 'target': 'product', ...json});

    test('une promotion s’annonce par défaut', () {
      expect(promo(const {}).announce, isTrue);
      expect(promo(const {}).announced, isFalse);
    });

    test('le gérant voit que l’annonce est partie', () {
      expect(promo(const {'announced': true}).announced, isTrue);
    });

    test('une promotion discrète est reconnue', () {
      expect(promo(const {'announce': false}).announce, isFalse);
    });
  });
}
