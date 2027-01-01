import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:lamssa/core/api_client.dart';
import 'package:lamssa/core/api_exception.dart';
import 'package:lamssa/core/token_store.dart';
import 'package:lamssa/data/product.dart';
import 'package:lamssa/data/repositories/product_repository.dart';
import 'package:lamssa/widgets/product_edit_sheet.dart';
import 'package:provider/provider.dart';

/// La photo d'un produit au moment où on le crée (§3.9).
///
/// Le bloc photos n'apparaissait qu'en modification : à la création il n'y a
/// pas encore d'identifiant à qui envoyer un fichier, alors il était purement
/// caché. Le gérant enregistrait donc une fiche sans image, et il aurait
/// fallu qu'il pense à la rouvrir pour l'illustrer. Les photos choisies
/// attendent maintenant l'enregistrement, puis partent d'elles-mêmes.

/// Un appareil photo qui rend toujours le même fichier.
class _FauxPicker extends ImagePickerPlatform {
  _FauxPicker(this.fichier);

  final File fichier;
  final sources = <ImageSource>[];

  @override
  Future<XFile?> getImageFromSource({
    required ImageSource source,
    ImagePickerOptions options = const ImagePickerOptions(),
  }) async {
    sources.add(source);
    return XFile(fichier.path);
  }
}

/// Un appareil photo que l'utilisateur referme sans rien choisir.
class _PickerVide extends ImagePickerPlatform {
  @override
  Future<XFile?> getImageFromSource({
    required ImageSource source,
    ImagePickerOptions options = const ImagePickerOptions(),
  }) async =>
      null;
}

class _FauxDepot extends ProductRepository {
  _FauxDepot({this.refuseLesPhotos = false}) : super(ApiClient(TokenStore()));

  /// Pour vérifier qu'un envoi raté ne fait pas perdre la fiche.
  final bool refuseLesPhotos;

  final creations = <String>[];
  final envois = <String>[];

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
    creations.add(name);
    return Product(id: 'p-neuf', name: name, price: price);
  }

  @override
  Future<Product> uploadPhoto(String productId, File image) async {
    if (refuseLesPhotos) {
      throw const ApiException(413, 'التصويرة كبيرة برشة');
    }
    envois.add(productId);
    return Product(
      id: productId,
      name: 'بلسم',
      price: 140,
      photos: List.generate(envois.length, (i) => '/media/p$i.jpg'),
    );
  }
}

void main() {
  late File image;

  setUpAll(() {
    // Un vrai fichier : la vignette locale le lit pour s'afficher.
    image = File('${Directory.systemTemp.path}/lamssa_test_produit.png')
      ..writeAsBytesSync(_pngMinimal);
  });

  tearDownAll(() {
    if (image.existsSync()) image.deleteSync();
  });

  Future<_FauxDepot> ouvrir(
    WidgetTester tester, {
    ImagePickerPlatform? picker,
    bool refuseLesPhotos = false,
    Product? produit,
  }) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);

    ImagePickerPlatform.instance = picker ?? _FauxPicker(image);

    final depot = _FauxDepot(refuseLesPhotos: refuseLesPhotos);
    await tester.pumpWidget(Provider<ProductRepository>.value(
      value: depot,
      child: MaterialApp(
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: Scaffold(
            body: ProductEditSheet(salonId: 's1', product: produit),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    return depot;
  }

  /// Remplit le minimum pour que l'enregistrement parte.
  Future<void> remplir(WidgetTester tester) async {
    await tester.enterText(find.byType(TextField).at(0), 'بلسم');
    await tester.enterText(find.byType(TextField).at(2), '140');
  }

  /// Appuie sur « سجّل ». Les vignettes allongent la feuille : le bouton
  /// passe sous le bord de l'écran, il faut l'y ramener d'abord.
  Future<void> enregistrer(WidgetTester tester) async {
    await tester.ensureVisible(find.text('سجّل'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('سجّل'));
  }

  testWidgets('le bloc photos est là dès la création', (tester) async {
    await ouvrir(tester);

    expect(find.text('📸 التصاور'), findsOneWidget);
    expect(find.text('بلا تصويرة، المنتج ما يبانش مليح عند الحرفاء'),
        findsOneWidget);
    expect(find.text('صوّر'), findsOneWidget);
    expect(find.text('من الغاليري'), findsOneWidget);
  });

  testWidgets('une photo choisie avant enregistrement se voit et s\'annonce',
      (tester) async {
    await ouvrir(tester);

    await tester.tap(find.text('من الغاليري'));
    await tester.pumpAndSettle();

    expect(find.byType(Image), findsWidgets);
    expect(find.text('التصاور يتبعثو كي تسجّل المنتج'), findsOneWidget);
    // Le repli « pas de photo » a cédé la place à la vignette.
    expect(find.text('بلا تصويرة، المنتج ما يبانش مليح عند الحرفاء'),
        findsNothing);
  });

  testWidgets('la photo part juste après la création du produit',
      (tester) async {
    final depot = await ouvrir(tester);

    await remplir(tester);
    await tester.tap(find.text('صوّر'));
    await tester.pumpAndSettle();
    await enregistrer(tester);
    await tester.pumpAndSettle();

    expect(depot.creations, ['بلسم']);
    // L'identifiant ne pouvait pas être connu avant la création : c'est bien
    // celui que le serveur vient de rendre.
    expect(depot.envois, ['p-neuf']);
  });

  testWidgets('deux photos partent toutes les deux', (tester) async {
    final depot = await ouvrir(tester);

    await remplir(tester);
    await tester.tap(find.text('صوّر'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('من الغاليري'));
    await tester.pumpAndSettle();
    await enregistrer(tester);
    await tester.pumpAndSettle();

    expect(depot.envois, ['p-neuf', 'p-neuf']);
  });

  testWidgets('une photo retirée avant enregistrement ne part pas',
      (tester) async {
    final depot = await ouvrir(tester);

    await remplir(tester);
    await tester.tap(find.text('صوّر'));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.close_rounded));
    await tester.pumpAndSettle();

    expect(find.text('التصاور يتبعثو كي تسجّل المنتج'), findsNothing);

    await enregistrer(tester);
    await tester.pumpAndSettle();
    expect(depot.envois, isEmpty);
    expect(depot.creations, ['بلسم']);
  });

  testWidgets('un envoi refusé ne fait pas perdre la fiche', (tester) async {
    final depot = await ouvrir(tester, refuseLesPhotos: true);

    await remplir(tester);
    await tester.tap(find.text('صوّر'));
    await tester.pumpAndSettle();
    await enregistrer(tester);
    await tester.pump();

    // Le produit est créé : le refuser maintenant perdrait la saisie. Le
    // message dit ce qui manque plutôt que de faire comme si tout allait.
    expect(depot.creations, ['بلسم']);
    expect(
        find.textContaining('ما تبعثتش', findRichText: true), findsOneWidget);
  });

  testWidgets('refermer l\'appareil sans choisir ne laisse rien',
      (tester) async {
    final depot = await ouvrir(tester, picker: _PickerVide());

    await remplir(tester);
    await tester.tap(find.text('صوّر'));
    await tester.pumpAndSettle();

    expect(find.text('بلا تصويرة، المنتج ما يبانش مليح عند الحرفاء'),
        findsOneWidget);

    await enregistrer(tester);
    await tester.pumpAndSettle();
    expect(depot.envois, isEmpty);
  });

  testWidgets('en modification, la photo part tout de suite', (tester) async {
    final depot = await ouvrir(
      tester,
      produit: const Product(id: 'p-ancien', name: 'بلسم', price: 140),
    );

    await tester.tap(find.text('من الغاليري'));
    await tester.pumpAndSettle();

    // Le produit existe déjà : rien n'attend l'enregistrement.
    expect(depot.envois, ['p-ancien']);
    expect(find.text('التصاور يتبعثو كي تسجّل المنتج'), findsNothing);
  });
}

/// Le plus petit PNG valide : un pixel transparent.
const List<int> _pngMinimal = [
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, //
  0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
  0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
  0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
  0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
  0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
  0x42, 0x60, 0x82,
];
