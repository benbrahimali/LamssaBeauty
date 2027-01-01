import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lamssa/core/api_client.dart';
import 'package:lamssa/core/token_store.dart';
import 'package:lamssa/data/product.dart';
import 'package:lamssa/data/repositories/product_repository.dart';
import 'package:lamssa/widgets/product_edit_sheet.dart';
import 'package:provider/provider.dart';

/// Ce que le formulaire dit quand il refuse d'enregistrer (§3.9).
///
/// Il ne disait rien de durable : un bandeau s'affichait trois secondes,
/// derrière le clavier, puis disparaissait. Le gérant voyait un bouton sans
/// effet et une fiche qui ne partait pas — aucune requête n'atteignait le
/// serveur, et rien à l'écran n'expliquait pourquoi.
class _FauxDepot extends ProductRepository {
  _FauxDepot() : super(ApiClient(TokenStore()));

  final creations = <Map<String, Object?>>[];

  @override
  Future<Product> create(
    String salonId, {
    required String name,
    required double price,
    String nameAr = '',
    String description = '',
    String category = '',
    int stock = 0,
    int lowStockThreshold = 0,
  }) async {
    creations.add({
      'name': name,
      'price': price,
      'stock': stock,
      'seuil': lowStockThreshold,
    });
    return Product(id: 'p1', name: name, price: price);
  }
}

void main() {
  Future<_FauxDepot> ouvrir(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);

    final depot = _FauxDepot();
    await tester.pumpWidget(Provider<ProductRepository>.value(
      value: depot,
      child: const MaterialApp(
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: Scaffold(body: ProductEditSheet(salonId: 's1')),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    return depot;
  }

  Finder champ(String libelle) => find.ancestor(
        of: find.text(libelle),
        matching: find.byType(TextField),
      );

  Future<void> enregistrer(WidgetTester tester) async {
    await tester.ensureVisible(find.text('سجّل'));
    await tester.tap(find.text('سجّل'));
    await tester.pumpAndSettle();
  }

  testWidgets('les libellés restent lisibles une fois les champs remplis',
      (tester) async {
    await ouvrir(tester);
    await tester.enterText(champ('الثمن (DT) *'), '140');
    await tester.enterText(champ('نبّهني كي يوصل لـ'), '5');
    await tester.pumpAndSettle();

    // C'est tout le problème d'origine : un hintText disparaît à la première
    // frappe, et plus rien ne dit laquelle des deux cases est le prix.
    // L'étoile fait partie du libellé : elle distingue le champ obligatoire
    // du seuil de stock, qui ne l'est pas.
    expect(find.text('الثمن (DT) *'), findsOneWidget);
    expect(find.text('نبّهني كي يوصل لـ'), findsOneWidget);
  });

  testWidgets('sans prix, l\'erreur s\'affiche et rien n\'est envoyé',
      (tester) async {
    final depot = await ouvrir(tester);
    await tester.enterText(champ('الاسم *'), 'shampooing kriatine');
    await enregistrer(tester);

    expect(find.text('الثمن ضروري'), findsOneWidget);
    expect(depot.creations, isEmpty, reason: 'aucune requête ne doit partir');
  });

  testWidgets('l\'erreur ne s\'efface pas toute seule', (tester) async {
    await ouvrir(tester);
    await tester.enterText(champ('الاسم *'), 'shampooing kriatine');
    await enregistrer(tester);

    // Un SnackBar aurait disparu ici. L'erreur doit tenir.
    await tester.pump(const Duration(seconds: 8));
    expect(find.text('الثمن ضروري'), findsOneWidget);
  });

  testWidgets('l\'erreur part dès que le prix devient valide', (tester) async {
    await ouvrir(tester);
    await tester.enterText(champ('الاسم *'), 'shampooing kriatine');
    await enregistrer(tester);
    expect(find.text('الثمن ضروري'), findsOneWidget);

    await tester.enterText(champ('الثمن (DT) *'), '140');
    await tester.pumpAndSettle();
    expect(find.text('الثمن ضروري'), findsNothing);
  });

  testWidgets('un nom trop court est signalé sur son propre champ',
      (tester) async {
    await ouvrir(tester);
    await tester.enterText(champ('الثمن (DT) *'), '140');
    await enregistrer(tester);

    expect(find.text('الاسم لازم على الأقل حرفين'), findsOneWidget);
  });

  testWidgets('un prix nul est refusé avec sa raison', (tester) async {
    await ouvrir(tester);
    await tester.enterText(champ('الاسم *'), 'shampooing kriatine');
    await tester.enterText(champ('الثمن (DT) *'), '0');
    await enregistrer(tester);

    expect(find.text('الثمن لازم يكون أكبر من صفر'), findsOneWidget);
  });

  testWidgets('un prix en chiffres arabes est accepté', (tester) async {
    final depot = await ouvrir(tester);
    await tester.enterText(champ('الاسم *'), 'shampooing kriatine');
    await tester.enterText(champ('الثمن (DT) *'), '١٤٠');
    await tester.enterText(champ('الكمية الموجودة توّا'), '٥٠');
    await enregistrer(tester);

    expect(depot.creations, hasLength(1));
    expect(depot.creations.first['price'], 140.0);
    expect(depot.creations.first['stock'], 50);
  });

  testWidgets('un formulaire complet part bien vers le serveur',
      (tester) async {
    final depot = await ouvrir(tester);
    await tester.enterText(champ('الاسم *'), 'shampooing kriatine');
    await tester.enterText(champ('الثمن (DT) *'), '140');
    await tester.enterText(champ('نبّهني كي يوصل لـ'), '5');
    await tester.enterText(champ('الكمية الموجودة توّا'), '50');
    await enregistrer(tester);

    expect(depot.creations, hasLength(1));
    expect(depot.creations.first,
        {'name': 'shampooing kriatine', 'price': 140.0, 'stock': 50, 'seuil': 5});
  });
}
