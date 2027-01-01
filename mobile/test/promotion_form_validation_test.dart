import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lamssa/core/api_client.dart';
import 'package:lamssa/core/token_store.dart';
import 'package:lamssa/data/models.dart';
import 'package:lamssa/data/product.dart';
import 'package:lamssa/data/promotion.dart';
import 'package:lamssa/data/repositories/promotion_repository.dart';
import 'package:lamssa/widgets/promotion_edit_sheet.dart';
import 'package:provider/provider.dart';

/// Ce que le formulaire de promotion dit quand il refuse (§3.10).
///
/// Il disait une seule phrase pour quatre causes différentes — « اختار الخدمة
/// ولا المنتج واكتب تخفيض صحيح » — dans un bandeau qui s'effaçait. Une remise
/// refusée sans raison se retente à l'identique.
class _FauxDepot extends PromotionRepository {
  _FauxDepot() : super(ApiClient(TokenStore()));

  final creations = <Map<String, Object?>>[];

  @override
  Future<Promotion> create(
    String salonId, {
    required PromotionTarget target,
    required String targetId,
    required DateTime startsAt,
    required DateTime endsAt,
    double? discountPct,
    double? promoPrice,
    bool announce = true,
  }) async {
    creations.add({
      'targetId': targetId,
      'discountPct': discountPct,
      'promoPrice': promoPrice,
    });
    return Promotion(
      id: 'promo1',
      target: target,
      targetId: targetId,
      startsAt: startsAt,
      endsAt: endsAt,
    );
  }
}

void main() {
  const shampoing = Product(id: 'p1', name: 'Shampoing argan', price: 40);

  Future<_FauxDepot> ouvrir(
    WidgetTester tester, {
    List<Product> produits = const [shampoing],
  }) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);

    final depot = _FauxDepot();
    await tester.pumpWidget(Provider<PromotionRepository>.value(
      value: depot,
      child: MaterialApp(
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: Scaffold(
            body: PromotionEditSheet(
              salonId: 's1',
              products: produits,
              services: const <ServiceItem>[],
            ),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    return depot;
  }

  Future<void> creer(WidgetTester tester) async {
    await tester.ensureVisible(find.text('اعمل العرض'));
    await tester.tap(find.text('اعمل العرض'));
    await tester.pumpAndSettle();
  }

  Finder champValeur() => find.ancestor(
        of: find.text('نسبة التخفيض (%) *'),
        matching: find.byType(TextField),
      );

  testWidgets('sans remise saisie, la raison s\'affiche et rien ne part',
      (tester) async {
    final depot = await ouvrir(tester);
    await creer(tester);

    expect(find.text('اكتب نسبة التخفيض'), findsOneWidget);
    expect(depot.creations, isEmpty);
  });

  testWidgets('l\'erreur ne s\'efface pas toute seule', (tester) async {
    await ouvrir(tester);
    await creer(tester);

    await tester.pump(const Duration(seconds: 8));
    expect(find.text('اكتب نسبة التخفيض'), findsOneWidget);
  });

  testWidgets('au-delà de 90%, le message dit la borne', (tester) async {
    final depot = await ouvrir(tester);
    await tester.enterText(champValeur(), '95');
    await creer(tester);

    expect(find.text('أقصى تخفيض 90%'), findsOneWidget);
    expect(depot.creations, isEmpty);
  });

  testWidgets('sans produit, le formulaire dit quoi faire d\'abord',
      (tester) async {
    // Le cas vécu : créer une promotion sur un produit jamais enregistré.
    // Sans produit ni service, l'onglet ouvert est « خدمة » — on bascule donc
    // sur « منتج » comme le gérant l'aurait fait.
    await ouvrir(tester, produits: const <Product>[]);
    await tester.tap(find.text('🧴 منتج'));
    await tester.pumpAndSettle();
    await creer(tester);

    expect(find.text('زيد منتج قبل ما تعمل عرض عليه'), findsOneWidget);
  });

  testWidgets('sans service non plus, le message vise le bon onglet',
      (tester) async {
    await ouvrir(tester, produits: const <Product>[]);
    await creer(tester);

    expect(find.text('زيد خدمة قبل ما تعمل عرض عليها'), findsOneWidget);
  });

  testWidgets('une remise en chiffres arabes est acceptée', (tester) async {
    final depot = await ouvrir(tester);
    await tester.enterText(champValeur(), '٢٥');
    await creer(tester);

    expect(depot.creations, hasLength(1));
    expect(depot.creations.first['discountPct'], 25.0);
  });

  testWidgets('une remise correcte part bien vers le serveur', (tester) async {
    final depot = await ouvrir(tester);
    await tester.enterText(champValeur(), '25');
    await creer(tester);

    expect(depot.creations, hasLength(1));
    expect(depot.creations.first['targetId'], 'p1');
    expect(depot.creations.first['promoPrice'], isNull);
  });
}
