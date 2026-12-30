import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lamssa/data/product.dart';
import 'package:lamssa/widgets/product_card.dart';

/// Produits vendus au comptoir du salon (§3.9).
void main() {
  group('Lecture du serveur', () {
    test('un produit arrive complet', () {
      final p = Product.fromJson(const {
        'id': 'p1',
        'salon_id': 's1',
        'name': 'Shampoing argan',
        'name_ar': 'شامبو أركان',
        'price': 35,
        'stock': 12,
        'low_stock_threshold': 3,
        'stock_state': 'in_stock',
        'photos': ['https://res.cloudinary.com/x/shampoing.jpg'],
      });

      expect(p.title, 'شامبو أركان', reason: 'l’arabe prime quand il existe');
      expect(p.price, 35);
      expect(p.stockState, StockState.inStock);
      expect(p.hasPhoto, isTrue);
      expect(p.sellable, isTrue);
    });

    test('sans nom arabe, le nom saisi fait foi', () {
      final p = Product.fromJson(const {'id': 'p1', 'name': 'Cire'});
      expect(p.title, 'Cire');
    });

    test('un produit épuisé ne se vend pas', () {
      final p = Product.fromJson(
          const {'id': 'p1', 'name': 'Cire', 'stock_state': 'out_of_stock'});
      expect(p.stockState, StockState.outOfStock);
      expect(p.sellable, isFalse);
    });

    test('un produit retiré de la vente ne se vend pas non plus', () {
      final p = Product.fromJson(
          const {'id': 'p1', 'name': 'Cire', 'stock_state': 'in_stock', 'active': false});
      expect(p.sellable, isFalse);
    });

    test('un état inconnu est traité comme disponible, pas comme une panne', () {
      // Un serveur plus récent ne doit pas vider le rayon de l'app.
      expect(StockStateExt.parse('nouveau_statut'), StockState.inStock);
      expect(StockStateExt.parse(null), StockState.inStock);
    });

    test('l’état « باقي قليل » se lit', () {
      expect(StockStateExt.parse('low'), StockState.low);
      expect(StockState.low.sellable, isTrue,
          reason: 'bientôt épuisé reste achetable');
    });
  });

  group('Promotion', () {
    test('le produit porte le prix remisé et l’économie', () {
      final p = Product.fromJson(const {
        'id': 'p1',
        'name': 'Shampoing',
        'price': 35,
        'final_price': 25,
        'on_promotion': true,
        'savings_pct': 28.6,
      });

      expect(p.price, 35, reason: 'le prix barré reste visible');
      expect(p.finalPrice, 25);
      expect(p.onPromotion, isTrue);
    });

    test('sans promotion, le client paie le prix catalogue', () {
      final p = Product.fromJson(const {'id': 'p1', 'name': 'Cire', 'price': 18});
      expect(p.finalPrice, 18);
      expect(p.onPromotion, isFalse);
    });

    testWidgets('la carte montre les deux prix et le badge', (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: Scaffold(
            body: Center(
              child: SizedBox(
                width: 400,
                child: ProductCard(
                  product: Product.fromJson(const {
                    'id': 'p1',
                    'name': 'Shampoing',
                    'price': 35,
                    'final_price': 25,
                    'on_promotion': true,
                    'savings_pct': 28.6,
                  }),
                ),
              ),
            ),
          ),
        ),
      ));
      await tester.pump();

      expect(find.text('25 DT'), findsOneWidget);
      expect(find.text('35 DT'), findsOneWidget, reason: 'le prix barré');
      expect(find.text('🔥 -29 %'), findsOneWidget);
    });
  });

  group('Mouvements de stock', () {
    test('une entrée et une sortie se distinguent', () {
      final entree = StockMovement.fromJson(
          const {'id': 'm1', 'delta': 10, 'stock_after': 12, 'reason': 'restock'});
      final sortie = StockMovement.fromJson(
          const {'id': 'm2', 'delta': -2, 'stock_after': 10, 'reason': 'loss'});

      expect(entree.isEntry, isTrue);
      expect(entree.reason, StockReason.restock);
      expect(sortie.isEntry, isFalse);
      expect(sortie.reason, StockReason.loss);
    });

    test('chaque raison a sa valeur côté serveur', () {
      expect(StockReason.restock.apiValue, 'restock');
      expect(StockReason.sale.apiValue, 'sale');
      expect(StockReason.loss.apiValue, 'loss');
      expect(StockReason.correction.apiValue, 'correction');
    });
  });

  group('Carte produit', () {
    Future<void> monter(WidgetTester tester, Product produit,
        {double largeur = 400}) async {
      await tester.pumpWidget(MaterialApp(
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: Scaffold(
            body: Center(
              child: SizedBox(width: largeur, child: ProductCard(product: produit)),
            ),
          ),
        ),
      ));
      await tester.pump();
    }

    const disponible = Product(
      id: 'p1',
      name: 'Shampoing argan',
      price: 35,
      description: 'Pour cheveux secs',
      stockState: StockState.inStock,
    );

    testWidgets('montre le nom, le prix et l’état', (tester) async {
      await monter(tester, disponible);

      expect(find.text('Shampoing argan'), findsOneWidget);
      expect(find.text('35 DT'), findsOneWidget);
      expect(find.text('متوفّر'), findsOneWidget);
    });

    testWidgets('un produit épuisé l’annonce', (tester) async {
      await monter(
        tester,
        const Product(
            id: 'p2', name: 'Cire', price: 18, stockState: StockState.outOfStock),
      );

      expect(find.text('ما فماش'), findsOneWidget);
    });

    testWidgets('un nom long tient sur un écran étroit', (tester) async {
      await monter(
        tester,
        Product(
          id: 'p3',
          name: 'Shampoing à l’huile d’argan pour cheveux secs et abîmés',
          price: 1250.5,
          description: 'Une description vraiment très longue ' * 3,
        ),
        largeur: 300,
      );

      expect(tester.takeException(), isNull);
    });

    testWidgets('un prix avec centimes s’affiche au centime', (tester) async {
      await monter(
        tester,
        const Product(id: 'p4', name: 'Huile', price: 12.5),
      );

      expect(find.text('12.50 DT'), findsOneWidget);
    });
  });
}
