import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lamssa/core/api_client.dart';
import 'package:lamssa/core/api_exception.dart';
import 'package:lamssa/core/token_store.dart';
import 'package:lamssa/data/product.dart';
import 'package:lamssa/data/repositories/product_repository.dart';
import 'package:lamssa/widgets/sell_product_sheet.dart';
import 'package:provider/provider.dart';

/// Vente d'un produit au comptoir (§3.9).
class _FauxDepot extends ProductRepository {
  _FauxDepot({this.refuse = false}) : super(ApiClient(TokenStore()));

  final bool refuse;
  final ventes = <(String, int, String)>[];

  @override
  Future<Product> sell(String productId,
      {int quantity = 1, String method = 'cash'}) async {
    if (refuse) throw const ApiException(409, 'Ce produit est en rupture de stock.');
    ventes.add((productId, quantity, method));
    return const Product(id: 'p1', name: 'Shampoing', price: 35);
  }
}

void main() {
  const shampoing = Product(
    id: 'p1',
    name: 'Shampoing argan',
    price: 35,
    stock: 3,
    stockState: StockState.inStock,
  );

  Future<_FauxDepot> ouvrir(WidgetTester tester, Product produit,
      {bool refuse = false}) async {
    tester.view.physicalSize = const Size(720, 1612);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);

    final depot = _FauxDepot(refuse: refuse);
    await tester.pumpWidget(Provider<ProductRepository>.value(
      value: depot,
      child: MaterialApp(
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: SellProductSheet(product: produit),
            ),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    return depot;
  }

  testWidgets('une unité en espèces par défaut', (tester) async {
    final depot = await ouvrir(tester, shampoing);

    expect(find.text('خلّص 35 DT'), findsOneWidget);
    await tester.tap(find.text('خلّص 35 DT'));
    await tester.pumpAndSettle();

    expect(depot.ventes, [('p1', 1, 'cash')]);
  });

  testWidgets('le total suit la quantité', (tester) async {
    await ouvrir(tester, shampoing);

    await tester.tap(find.byIcon(Icons.add_rounded));
    await tester.pump();

    expect(find.text('خلّص 70 DT'), findsOneWidget);
  });

  testWidgets('on ne vend jamais plus que le stock', (tester) async {
    final depot = await ouvrir(tester, shampoing);

    // Le rayon n'en compte que trois : le quatrième appui ne fait rien.
    for (var i = 0; i < 6; i++) {
      await tester.tap(find.byIcon(Icons.add_rounded));
      await tester.pump();
    }
    await tester.tap(find.text('خلّص 105 DT'));
    await tester.pumpAndSettle();

    expect(depot.ventes, [('p1', 3, 'cash')]);
  });

  testWidgets('la carte est un autre moyen de paiement', (tester) async {
    final depot = await ouvrir(tester, shampoing);

    await tester.tap(find.text('💳 كارط'));
    await tester.pump();
    await tester.tap(find.text('خلّص 35 DT'));
    await tester.pumpAndSettle();

    expect(depot.ventes, [('p1', 1, 'card')]);
  });

  testWidgets('un refus du serveur est expliqué, la feuille reste ouverte',
      (tester) async {
    await ouvrir(tester, shampoing, refuse: true);

    await tester.tap(find.text('خلّص 35 DT'));
    await tester.pumpAndSettle();

    expect(find.textContaining('rupture'), findsOneWidget);
    expect(find.text('بيع منتج'), findsOneWidget);
  });
}
