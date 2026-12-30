import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lamssa/core/api_client.dart';
import 'package:lamssa/core/token_store.dart';
import 'package:lamssa/data/models.dart';
import 'package:lamssa/data/product.dart';
import 'package:lamssa/data/promotion.dart';
import 'package:lamssa/data/repositories/product_repository.dart';
import 'package:lamssa/data/repositories/promotion_repository.dart';
import 'package:lamssa/data/repositories/salon_admin_repository.dart';
import 'package:lamssa/screens/promotions_screen.dart';
import 'package:provider/provider.dart';

/// Promotions du salon (§3.10) : ce que le gérant voit et peut annuler.
class _FauxPromos extends PromotionRepository {
  _FauxPromos(this._promos) : super(ApiClient(TokenStore()));

  final List<Promotion> _promos;
  final annulees = <String>[];

  @override
  Future<List<Promotion>> ofSalon(String salonId, {bool onlyLive = true}) async =>
      _promos;

  @override
  Future<void> cancel(String promotionId) async => annulees.add(promotionId);
}

class _FauxProduits extends ProductRepository {
  _FauxProduits() : super(ApiClient(TokenStore()));

  @override
  Future<List<Product>> ofSalon(String salonId,
          {bool includeInactive = false}) async =>
      const [Product(id: 'p1', name: 'Shampoing argan', price: 35)];
}

class _FauxAdmin extends SalonAdminRepository {
  _FauxAdmin() : super(ApiClient(TokenStore()));

  @override
  Future<List<ServiceItem>> services(String salonId,
          {bool includeInactive = false}) async =>
      const [ServiceItem(id: 's1', name: 'Brushing', price: 30, duration: 30)];
}

void main() {
  Promotion promo({
    String id = 'pr1',
    PromotionTarget target = PromotionTarget.product,
    String targetId = 'p1',
    bool live = true,
    bool expired = false,
    bool active = true,
    double? pct = 30,
    double? prix,
  }) =>
      Promotion(
        id: id,
        target: target,
        targetId: targetId,
        discountPct: pct,
        promoPrice: prix,
        live: live,
        expired: expired,
        active: active,
        basePrice: 35,
        finalPrice: prix ?? 24.5,
        startsAt: DateTime(2026, 12, 1),
        endsAt: DateTime(2026, 12, 31),
      );

  group('Lecture', () {
    test('la promotion arrive complète', () {
      final p = Promotion.fromJson(const {
        'id': 'pr1',
        'target': 'product',
        'target_id': 'p1',
        'discount_pct': 30,
        'live': true,
        'base_price': 35,
        'final_price': 24.5,
        'savings': 10.5,
        'savings_pct': 30.0,
      });

      expect(p.target, PromotionTarget.product);
      expect(p.live, isTrue);
      expect(p.finalPrice, 24.5);
      expect(p.label, '-30 %');
    });

    test('une remise dite en prix s’affiche en dinars', () {
      expect(promo(pct: null, prix: 25).label, '25 DT');
    });

    test('une cible inconnue est traitée comme un produit', () {
      // Un serveur plus récent ne doit pas faire planter la page.
      expect(PromotionTargetExt.parse('autre'), PromotionTarget.product);
    });
  });

  group('Phase', () {
    test('en cours', () {
      expect(promo().phase, PromotionPhase.live);
    });

    test('à venir', () {
      expect(promo(live: false).phase, PromotionPhase.upcoming);
    });

    test('terminée quand la date est passée', () {
      expect(promo(live: false, expired: true).phase, PromotionPhase.finished);
    });

    test('terminée aussi quand le gérant l’a annulée', () {
      // Annulée, elle ne reviendra pas : la ranger dans « à venir » ferait
      // croire le contraire.
      expect(promo(live: false, active: false).phase, PromotionPhase.finished);
    });
  });

  group('Page des promotions', () {
    Future<_FauxPromos> monter(WidgetTester tester, List<Promotion> promos) async {
      tester.view.physicalSize = const Size(720, 1612);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);

      final depot = _FauxPromos(promos);
      await tester.pumpWidget(MultiProvider(
        providers: [
          Provider<PromotionRepository>.value(value: depot),
          Provider<ProductRepository>.value(value: _FauxProduits()),
          Provider<SalonAdminRepository>.value(value: _FauxAdmin()),
        ],
        child: const MaterialApp(
          home: Directionality(
            textDirection: TextDirection.rtl,
            child: PromotionsScreen(salonId: 's1'),
          ),
        ),
      ));
      await tester.pumpAndSettle();
      return depot;
    }

    testWidgets('les promotions sont groupées par phase', (tester) async {
      await monter(tester, [
        promo(),
        promo(id: 'pr2', live: false),
        promo(id: 'pr3', live: false, expired: true),
      ]);

      expect(find.text('🔥 جارية توّا'), findsOneWidget);
      expect(find.text('⏳ جايّة'), findsOneWidget);
      expect(find.text('✅ سالات'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('le nom de l’article visé est affiché', (tester) async {
      await monter(tester, [promo()]);

      expect(find.text('Shampoing argan'), findsOneWidget);
      expect(find.text('-30 %'), findsOneWidget);
    });

    testWidgets('une promotion sur une prestation montre son nom', (tester) async {
      await monter(tester,
          [promo(target: PromotionTarget.service, targetId: 's1')]);

      expect(find.text('Brushing'), findsOneWidget);
    });

    testWidgets('sans promotion, la page explique quoi faire', (tester) async {
      await monter(tester, const []);

      expect(find.text('ما فماش عروض'), findsOneWidget);
    });

    testWidgets('annuler demande confirmation', (tester) async {
      final depot = await monter(tester, [promo()]);

      await tester.tap(find.byTooltip('بطّل'));
      await tester.pumpAndSettle();
      expect(depot.annulees, isEmpty, reason: 'rien tant que ce n’est pas confirmé');

      await tester.tap(find.text('نعم'));
      await tester.pumpAndSettle();

      expect(depot.annulees, ['pr1']);
    });

    testWidgets('une promotion terminée ne s’annule plus', (tester) async {
      await monter(tester, [promo(live: false, expired: true)]);

      expect(find.byTooltip('بطّل'), findsNothing);
    });
  });
}
