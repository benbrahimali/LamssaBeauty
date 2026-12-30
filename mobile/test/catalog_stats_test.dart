import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lamssa/core/api_client.dart';
import 'package:lamssa/core/token_store.dart';
import 'package:lamssa/data/repositories/cash_repository.dart';
import 'package:lamssa/screens/finance_screen.dart';
import 'package:provider/provider.dart';

/// Ce que le rayon et les promotions ont pesé, dans « الميزانية » (§3.4).
///
/// Le compte de résultat dit combien le salon a gagné ; il ne dit pas quel
/// produit se vend, ni si une remise a fait vendre ou seulement coûté de la
/// marge.
class _FauxDepot extends CashRepository {
  _FauxDepot(this.catalogue) : super(ApiClient(TokenStore()));

  final CatalogStats catalogue;
  final periodesCatalogue = <(DateTime?, DateTime?)>[];
  final periodesPnl = <(DateTime?, DateTime?)>[];

  @override
  Future<Pilot> pilot(String salonId, {DateTime? start, DateTime? end}) async {
    periodesPnl.add((start, end));
    return const Pilot(pnl: Pnl(revenue: 1000, result: 250));
  }

  @override
  Future<({List<RecurringCharge> charges, double monthlyEquivalent})> charges(
          String salonId,
          {bool includeInactive = false}) async =>
      (charges: const <RecurringCharge>[], monthlyEquivalent: 0.0);

  @override
  Future<CatalogStats> catalogStats(
    String salonId, {
    DateTime? start,
    DateTime? end,
  }) async {
    periodesCatalogue.add((start, end));
    return catalogue;
  }
}

CatalogStats stats({
  List<ProductSalesRow> top = const [],
  List<PromotionResult> promotions = const [],
  double productRevenue = 0,
  int productUnits = 0,
  int productsSold = 0,
  double productDiscount = 0,
  double serviceDiscount = 0,
}) =>
    CatalogStats(
      top: top,
      promotions: promotions,
      productRevenue: productRevenue,
      productUnits: productUnits,
      productsSold: productsSold,
      productDiscount: productDiscount,
      serviceDiscount: serviceDiscount,
    );

void main() {
  group('Lecture du serveur', () {
    test('le rayon et les promotions se lisent ensemble', () {
      final c = CatalogStats.fromJson(const {
        'products': {
          'revenue': 240.0,
          'units': 18,
          'sales': 12,
          'discount': 30.0,
          'products_sold': 9,
          'top': [
            {
              'product_id': 'p1',
              'name': 'Shampoing',
              'units': 6,
              'revenue': 120.0,
              'discount': 20.0,
              'sales': 4,
            }
          ],
        },
        'services': {
          'revenue': 1200.0,
          'discount': 55.0,
          'bookings': 40,
          'discounted_bookings': 7,
        },
        'promotions': [
          {
            'id': 'pr1',
            'name': 'Shampoing',
            'target': 'product',
            'live': true,
            'units': 6,
            'revenue': 120.0,
            'discount': 20.0,
          }
        ],
      });

      expect(c.productRevenue, 240.0);
      expect(c.productsSold, 9);
      expect(c.top.single.name, 'Shampoing');
      expect(c.top.single.sales, 4, reason: 'passages en caisse');
      expect(c.top.single.units, 6, reason: 'pièces vendues');
      expect(c.serviceRevenue, 1200.0);
      expect(c.discountedBookings, 7);
      expect(c.promotions.single.isProduct, isTrue);
      expect(c.promotions.single.live, isTrue);
    });

    test('une réponse vide ne plante pas', () {
      // Un salon qui ne vend pas de produits reçoit des sections vides, pas
      // une erreur.
      final c = CatalogStats.fromJson(const {});

      expect(c.isEmpty, isTrue);
      expect(c.top, isEmpty);
      expect(c.promotions, isEmpty);
    });

    test('une promotion sur une prestation est reconnue', () {
      final p = PromotionResult.fromJson(const {
        'id': 'pr2',
        'name': 'Coupe',
        'target': 'service',
        'units': 3,
      });
      expect(p.isProduct, isFalse);
    });

    test('la remise totale additionne produits et prestations', () {
      final c = stats(productDiscount: 30, serviceDiscount: 55.5);
      expect(c.totalDiscount, 85.5);
    });
  });

  group('Une promotion stérile', () {
    test('une remise qui n’a rien vendu est repérée', () {
      // C'est précisément celle qu'il ne faut pas reconduire.
      const p = PromotionResult(id: 'x', name: 'Soin', units: 0, revenue: 0);
      expect(p.sterile, isTrue);
    });

    test('une remise qui a vendu ne l’est pas', () {
      const p = PromotionResult(id: 'x', name: 'Soin', units: 2, revenue: 40);
      expect(p.sterile, isFalse);
    });
  });

  group('Écran « الميزانية »', () {
    Future<_FauxDepot> monter(WidgetTester tester, CatalogStats c) async {
      tester.view.physicalSize = const Size(720, 1612);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);

      final depot = _FauxDepot(c);
      await tester.pumpWidget(Provider<CashRepository>.value(
        value: depot,
        child: const MaterialApp(home: FinanceScreen(salonId: 's1')),
      ));
      await tester.pumpAndSettle();
      return depot;
    }

    /// Les sections du rayon arrivent après le compte de résultat : hors de
    /// l'écran au premier rendu, et donc pas encore construites.
    Future<void> defiler(WidgetTester tester, Finder cible) =>
        tester.scrollUntilVisible(cible, 250,
            scrollable: find.byType(Scrollable).first);

    testWidgets('le rayon et les promotions suivent la même période',
        (tester) async {
      // Deux périodes différentes rendraient les chiffres incomparables.
      final depot = await monter(tester, stats());

      expect(depot.periodesCatalogue.last, depot.periodesPnl.last);
    });

    testWidgets('sans vente ni remise, rien ne s’affiche', (tester) async {
      // Une colonne de zéros n'apprend rien au gérant d'un salon qui ne vend
      // pas de produits.
      await monter(tester, stats());
      await tester.drag(find.byType(Scrollable).first, const Offset(0, -2000));
      await tester.pumpAndSettle();

      expect(find.text('المنتجات اللي تبيع'), findsNothing);
      expect(find.text('واش عملو العروض'), findsNothing);
    });

    testWidgets('le classement des produits s’affiche', (tester) async {
      await monter(
        tester,
        stats(
          productRevenue: 120,
          productUnits: 6,
          productsSold: 1,
          top: const [
            ProductSalesRow(
              productId: 'p1',
              name: 'Shampoing argan',
              units: 6,
              revenue: 120,
            ),
          ],
        ),
      );

      await defiler(tester, find.text('Shampoing argan · 6×'));

      expect(find.text('المنتجات اللي تبيع'), findsOneWidget);
      expect(find.text('Shampoing argan · 6×'), findsOneWidget);
    });

    testWidgets('le bilan d’une promotion s’affiche', (tester) async {
      await monter(
        tester,
        stats(
          productDiscount: 20,
          promotions: const [
            PromotionResult(
              id: 'pr1',
              name: 'Shampoing argan',
              units: 6,
              revenue: 120,
              discount: 20,
              live: true,
            ),
          ],
        ),
      );

      await defiler(tester, find.text('واش عملو العروض'));

      expect(find.text('واش عملو العروض'), findsOneWidget);
      expect(find.text('Shampoing argan'), findsOneWidget);
      expect(find.textContaining('6×'), findsOneWidget);
      expect(find.text('جارية'), findsOneWidget);
    });

    testWidgets('une promotion terminée sans vente est signalée',
        (tester) async {
      await monter(
        tester,
        stats(
          promotions: const [
            PromotionResult(id: 'pr1', name: 'Soin', units: 0, revenue: 0),
          ],
        ),
      );

      await defiler(tester, find.text('ما باع شيء'));

      expect(find.text('ما باع شيء'), findsOneWidget);
    });

    testWidgets('une promotion en cours sans vente n’est pas condamnée',
        (tester) async {
      // Elle vient de commencer : lui reprocher de n'avoir rien vendu serait
      // injuste, et pousserait le gérant à l'arrêter trop tôt.
      await monter(
        tester,
        stats(
          promotions: const [
            PromotionResult(
                id: 'pr1', name: 'Soin', units: 0, revenue: 0, live: true),
          ],
        ),
      );

      await defiler(tester, find.text('مازال ما باعش'));

      expect(find.text('مازال ما باعش'), findsOneWidget);
      expect(find.text('ما باع شيء'), findsNothing);
    });

    testWidgets('les sections tiennent sur un écran étroit', (tester) async {
      await monter(
        tester,
        stats(
          productRevenue: 120,
          productUnits: 6,
          productsSold: 1,
          top: const [
            ProductSalesRow(
              productId: 'p1',
              name: 'Shampoing à l’argan bio du Sud tunisien, grand format',
              units: 6,
              revenue: 120,
            ),
          ],
          promotions: const [
            PromotionResult(
              id: 'pr1',
              name: 'Shampoing à l’argan bio du Sud tunisien, grand format',
              units: 6,
              revenue: 120,
              discount: 20,
              live: true,
            ),
          ],
        ),
      );

      await defiler(tester, find.text('واش عملو العروض'));

      expect(tester.takeException(), isNull);
    });
  });
}
