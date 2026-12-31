/// AI Look Preview — avant/après, bascules par transformation, favoris (§2.4, §9).
///
/// Ce qui est vérifié ici tient en trois phrases :
///
/// - un look est un ensemble de transformations, activables une à une, et
///   chaque combinaison demande son propre rendu ;
/// - ce qui ne se voit pas sur un portrait ne s'essaie pas, et l'app ne le
///   propose donc pas ;
/// - garder un favori ne garde aucun visage.
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lamssa/core/api_client.dart';
import 'package:lamssa/core/token_store.dart';
import 'package:lamssa/data/repositories/style_dna_repository.dart';
import 'package:lamssa/widgets/style_preview_sheet.dart';
import 'package:provider/provider.dart';

class _FauxStyleDna extends StyleDnaRepository {
  _FauxStyleDna() : super(ApiClient(TokenStore()));

  /// Les demandes d'essayage reçues, dans l'ordre.
  final List<List<LookItem>> tryOnCalls = [];

  /// Ce qui a été enregistré en favori.
  List<LookItem>? savedItems;
  String? savedPreviewUrl;

  int previewCalls = 0;

  @override
  Future<String> preview({required String style, String details = ''}) async {
    previewCalls++;
    return '/media/style-preview/$style.jpg';
  }

  @override
  Future<Uint8List> tryOn({
    required File selfie,
    required List<LookItem> items,
    required bool consent,
  }) async {
    tryOnCalls.add(items);
    return Uint8List.fromList(_jpeg);
  }

  /// Les salons qui font les prestations du look, quand on les demande.
  LookOffers? offersToReturn;
  int offersCalls = 0;

  @override
  Future<LookOffers> offers({
    required List<LookItem> items,
    double? lat,
    double? lng,
  }) async {
    offersCalls++;
    return offersToReturn ?? const LookOffers();
  }

  @override
  Future<SavedLook> saveLook({
    required List<LookItem> items,
    String previewUrl = '',
    String occasion = '',
  }) async {
    savedItems = items;
    savedPreviewUrl = previewUrl;
    return SavedLook(id: 'l1', items: items, previewUrl: previewUrl);
  }
}

/// Un JPEG 1×1 réellement décodable : l'écran peint le rendu, un en-tête nu
/// ferait planter le décodeur au lieu de tester quoi que ce soit.
const _jpeg = [0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0x00, 0x01, 0x01, 0x01, 0x00, 0x60, 0x00, 0x60, 0x00, 0x00, 0xFF, 0xDB, 0x00, 0x43, 0x00, 0x08, 0x06, 0x06, 0x07, 0x06, 0x05, 0x08, 0x07, 0x07, 0x07, 0x09, 0x09, 0x08, 0x0A, 0x0C, 0x14, 0x0D, 0x0C, 0x0B, 0x0B, 0x0C, 0x19, 0x12, 0x13, 0x0F, 0x14, 0x1D, 0x1A, 0x1F, 0x1E, 0x1D, 0x1A, 0x1C, 0x1C, 0x20, 0x24, 0x2E, 0x27, 0x20, 0x22, 0x2C, 0x23, 0x1C, 0x1C, 0x28, 0x37, 0x29, 0x2C, 0x30, 0x31, 0x34, 0x34, 0x34, 0x1F, 0x27, 0x39, 0x3D, 0x38, 0x32, 0x3C, 0x2E, 0x33, 0x34, 0x32, 0xFF, 0xC0, 0x00, 0x0B, 0x08, 0x00, 0x01, 0x00, 0x01, 0x01, 0x01, 0x11, 0x00, 0xFF, 0xC4, 0x00, 0x14, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x09, 0xFF, 0xC4, 0x00, 0x14, 0x10, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xFF, 0xDA, 0x00, 0x08, 0x01, 0x01, 0x00, 0x00, 0x3F, 0x00, 0x2A, 0x9F, 0xFF, 0xD9];

const _coupe = LookItem(goal: 'haircut', name: 'Fade', nameAr: 'فايد');
const _couleur =
    LookItem(goal: 'hair_color', name: 'Honey brown', nameAr: 'بني عسلي');
const _tenue = LookItem(goal: 'fashion', name: 'Linen jacket', nameAr: 'فيست كتان');

Future<void> _open(
  WidgetTester tester,
  _FauxStyleDna repo, {
  required List<LookItem> items,
  File? selfie,
  double? lat,
  double? lng,
}) async {
  tester.view.physicalSize = const Size(1080, 2400);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);

  await tester.pumpWidget(
    Provider<StyleDnaRepository>.value(
      value: repo,
      child: MaterialApp(
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: StylePreviewSheet(
            items: items,
            selfie: selfie,
            lat: lat,
            lng: lng,
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

/// Un fichier qui existe : la bascule « avant » l'affiche avec `Image.file`.
File _selfieFactice() {
  final file = File('${Directory.systemTemp.path}/lamssa_look_test.jpg')
    ..writeAsBytesSync(_jpeg);
  addTearDown(() {
    if (file.existsSync()) file.deleteSync();
  });
  return file;
}

void main() {
  group('LookItem', () {
    test('ce qui se voit sur un portrait est essayable', () {
      expect(_coupe.isTryonable, isTrue);
      expect(_couleur.isTryonable, isTrue);
      expect(const LookItem(goal: 'makeup', name: 'Nude').isTryonable, isTrue);
    });

    test('une tenue ne s\'essaie pas sur un visage', () {
      // L'« essayer » produirait une image inventée : le serveur refuse, et
      // l'app ne doit pas proposer le bouton.
      expect(_tenue.isTryonable, isFalse);
    });

    test('les soins ne s\'essaient pas non plus', () {
      expect(const LookItem(goal: 'beauty', name: 'Sourcils').isTryonable, isFalse);
    });

    test('l\'essayage reçoit le nom en consigne, la description en précision', () {
      final envoi = const LookItem(
        goal: 'haircut',
        name: 'Fade',
        nameAr: 'فايد',
        descriptionAr: 'قصير من الجوانب',
      ).toRequest();

      expect(envoi['goal'], 'haircut');
      expect(envoi['style'], 'Fade');
      expect(envoi['details'], 'قصير من الجوانب');
    });

    test('une proposition d\'analyse devient une transformation', () {
      final item = LookItem.ofSuggestion(
        'makeup',
        const StyleSuggestion(name: 'Nude', nameAr: 'نيود'),
      );
      expect(item.goal, 'makeup');
      expect(item.label, 'نيود');
    });
  });

  group('SavedLook', () {
    test('un favori est fait de mots, pas d\'un visage', () {
      final look = SavedLook.fromJson(const {
        'id': 'l1',
        'items': [
          {'goal': 'haircut', 'name': 'Fade', 'name_ar': 'فايد'},
          {'goal': 'makeup', 'name': 'Nude', 'name_ar': 'نيود'},
        ],
        'preview_url': '/media/style-preview/abc.jpg',
        'presentation': 'feminine',
      });

      expect(look.items.length, 2);
      expect(look.label, 'فايد + نيود');
      // L'illustration gardée est celle du visage générique, en cache partagé.
      expect(look.previewUrl, startsWith('/media/style-preview/'));
    });

    test('un favori sans illustration reste lisible', () {
      final look = SavedLook.fromJson(const {
        'id': 'l1',
        'items': [
          {'goal': 'haircut', 'name': 'Fade'},
        ],
      });
      expect(look.previewUrl, isEmpty);
      expect(look.label, 'Fade');
    });
  });

  group('La feuille de look', () {
    testWidgets('une transformation seule n\'affiche aucune bascule',
        (tester) async {
      final repo = _FauxStyleDna();
      await _open(tester, repo, items: const [_coupe]);

      // Rien à activer ou désactiver : la case serait du bruit.
      expect(find.byIcon(Icons.check_circle_rounded), findsNothing);
    });

    testWidgets('un look complet part avec tout coché', (tester) async {
      final repo = _FauxStyleDna();
      await _open(tester, repo,
          items: const [_coupe, _couleur], selfie: _selfieFactice());

      expect(find.byIcon(Icons.check_circle_rounded), findsNWidgets(2));
    });

    testWidgets('décocher une transformation la retire de la demande',
        (tester) async {
      final repo = _FauxStyleDna();
      await _open(tester, repo,
          items: const [_coupe, _couleur], selfie: _selfieFactice());

      await tester.tap(find.text('🎨 بني عسلي'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      await tester.tap(find.text('جرّبها على وجهي'));
      await tester.pump();
      await tester.tap(find.text('نقبل'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(repo.tryOnCalls.single.map((i) => i.goal), ['haircut']);
    });

    testWidgets('une transformation non essayable n\'est pas cochée',
        (tester) async {
      final repo = _FauxStyleDna();
      await _open(tester, repo,
          items: const [_coupe, _tenue], selfie: _selfieFactice());

      // La tenue reste visible — grisée — mais ne part jamais à l'essayage.
      expect(find.text('👗 فيست كتان'), findsOneWidget);
      expect(find.byIcon(Icons.check_circle_rounded), findsOneWidget);
    });

    testWidgets('l\'essayage attend un accord explicite', (tester) async {
      final repo = _FauxStyleDna();
      await _open(tester, repo, items: const [_coupe], selfie: _selfieFactice());

      await tester.tap(find.text('جرّبها على وجهي'));
      await tester.pump();

      // La photo est une donnée biométrique : rien ne part avant le « oui ».
      expect(repo.tryOnCalls, isEmpty);
      expect(find.text('نبعثو تصويرتك ؟'), findsOneWidget);
    });

    testWidgets('un refus n\'envoie rien', (tester) async {
      final repo = _FauxStyleDna();
      await _open(tester, repo, items: const [_coupe], selfie: _selfieFactice());

      await tester.tap(find.text('جرّبها على وجهي'));
      await tester.pump();
      await tester.tap(find.text('لا'));
      await tester.pump();

      expect(repo.tryOnCalls, isEmpty);
    });

    testWidgets('après l\'essayage, on compare au « avant »', (tester) async {
      final repo = _FauxStyleDna();
      await _open(tester, repo, items: const [_coupe], selfie: _selfieFactice());

      await tester.tap(find.text('جرّبها على وجهي'));
      await tester.pump();
      await tester.tap(find.text('نقبل'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('قبل'), findsOneWidget);
      expect(find.text('بعد'), findsOneWidget);
    });

    testWidgets('changer la sélection prévient que le rendu est périmé',
        (tester) async {
      final repo = _FauxStyleDna();
      await _open(tester, repo,
          items: const [_coupe, _couleur], selfie: _selfieFactice());

      await tester.tap(find.text('جرّبها على وجهي'));
      await tester.pump();
      await tester.tap(find.text('نقبل'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      await tester.tap(find.text('🎨 بني عسلي'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      // Montrer l'ancienne image comme si elle répondait à la nouvelle
      // demande serait un mensonge : on le dit.
      expect(find.textContaining('عاود جرّب'), findsWidgets);
    });

    testWidgets('sans photo, l\'essayage n\'est pas proposé', (tester) async {
      final repo = _FauxStyleDna();
      await _open(tester, repo, items: const [_coupe]);

      expect(find.text('جرّبها على وجهي'), findsNothing);
      // L'illustration générique, elle, reste disponible.
      expect(repo.previewCalls, 1);
    });

    testWidgets('le favori garde les transformations et l\'illustration',
        (tester) async {
      final repo = _FauxStyleDna();
      await _open(tester, repo, items: const [_coupe]);

      await tester.tap(find.text('سجّل هالوك'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(repo.savedItems?.map((i) => i.goal), ['haircut']);
      expect(repo.savedPreviewUrl, startsWith('/media/style-preview/'));
      expect(find.text('تسجّل ✓'), findsOneWidget);
    });

    testWidgets('le favori ne garde que ce qui est coché', (tester) async {
      final repo = _FauxStyleDna();
      await _open(tester, repo, items: const [_coupe, _couleur]);

      await tester.tap(find.text('✂️ فايد'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      await tester.tap(find.text('سجّل هالوك'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(repo.savedItems?.map((i) => i.goal), ['hair_color']);
    });

    testWidgets('sans position, les salons ne sont même pas cherchés',
        (tester) async {
      final repo = _FauxStyleDna();
      await _open(tester, repo, items: const [_coupe]);

      // Les résultats d'analyse affichent déjà leurs offres carte par carte :
      // les répéter ici serait du doublon, et un appel pour rien.
      expect(repo.offersCalls, 0);
    });

    testWidgets('un look rouvert retrouve son salon et son prix',
        (tester) async {
      final repo = _FauxStyleDna()
        ..offersToReturn = const LookOffers(located: true, matches: {
          'Fade': [
            StyleMatch(
              staffId: 'c1',
              salonId: 's1',
              serviceId: 'sv1',
              staffName: 'Ahmed',
              salonName: 'Barbier El Menzah',
              serviceName: 'Skin fade',
              serviceNameAr: 'فايد',
              price: 25,
              distanceKm: 1.4,
            ),
          ],
        });

      await _open(tester, repo,
          items: const [_coupe], lat: 36.8065, lng: 10.1815);

      expect(repo.offersCalls, 1);
      expect(find.text('وين تلقاها'), findsOneWidget);
      expect(find.textContaining('Barbier El Menzah'), findsOneWidget);
      expect(find.textContaining('25'), findsOneWidget);
    });

    testWidgets('aucun salon du coin ne fait la prestation : on le dit',
        (tester) async {
      final repo = _FauxStyleDna()
        ..offersToReturn = const LookOffers(located: true);
      await _open(tester, repo, items: const [_coupe], lat: 36.8, lng: 10.18);

      expect(find.textContaining('ما لقيناش صالون قريب'), findsOneWidget);
    });

    testWidgets('ne pas savoir où est la personne n\'est pas la même chose',
        (tester) async {
      // Confondre les deux laisserait croire que la fonctionnalité est cassée
      // dans un cas, et que la prestation n'existe pas dans l'autre.
      final repo = _FauxStyleDna()
        ..offersToReturn = const LookOffers(located: false);
      await _open(tester, repo, items: const [_coupe], lat: 36.8, lng: 10.18);

      expect(find.textContaining('شارك موقعك'), findsOneWidget);
    });

    testWidgets('l\'illustration n\'est demandée que pour une transformation',
        (tester) async {
      final repo = _FauxStyleDna();
      await _open(tester, repo, items: const [_coupe, _couleur]);

      // Deux transformations : aucun visage générique ne peut les montrer
      // ensemble sans devenir un collage, donc on ne génère rien.
      expect(repo.previewCalls, 0);
      expect(find.textContaining('جرّبها على وجهك'), findsOneWidget);
    });
  });
}
