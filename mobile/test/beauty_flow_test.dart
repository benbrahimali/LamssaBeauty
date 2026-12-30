/// Le parcours AI Beauty & Style — ce qu'on demande avant d'analyser (§2.4, §9).
///
/// Trois garanties sont vérifiées ici, parce qu'elles décrivent exactement ce
/// que l'écran faisait mal :
///
/// 1. Le style de présentation est **demandé**. L'app ne l'envoyait jamais et
///    le serveur retombait sur « un homme tunisien » : une cliente recevait
///    l'illustration d'un homme.
/// 2. La personne dit ce qu'elle veut essayer. Sans ça, brushing, maquillage et
///    coloration ressortaient tous en conseils de coupe.
/// 3. On ne pose que les questions utiles aux objectifs cochés.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lamssa/core/api_client.dart';
import 'package:lamssa/core/token_store.dart';
import 'package:lamssa/data/repositories/salon_repository.dart';
import 'package:lamssa/data/repositories/style_dna_repository.dart';
import 'package:lamssa/screens/style_dna_screen.dart';
import 'package:lamssa/state/salons_controller.dart';
import 'package:provider/provider.dart';

class _FauxStyleDna extends StyleDnaRepository {
  _FauxStyleDna({this.stored}) : super(ApiClient(TokenStore()));

  /// Le profil déjà enregistré, ou `null` pour une première visite.
  BeautyProfile? stored;

  /// Ce qui a été envoyé au serveur — on vérifie qu'aucun défaut ne s'y glisse.
  String? savedPresentation;
  String? savedCustomLabel;
  List<String> askedFor = const [];

  @override
  Future<BeautyProfile?> profile() async => stored;

  @override
  Future<BeautyProfile> setProfile({
    required String presentation,
    String customLabel = '',
  }) async {
    savedPresentation = presentation;
    savedCustomLabel = customLabel;
    stored = BeautyProfile(presentation: presentation, customLabel: customLabel);
    return stored!;
  }

  @override
  Future<List<BeautyGoal>> goals() async => const [
        BeautyGoal(value: 'haircut', labelAr: 'قصّة شعر'),
        BeautyGoal(value: 'brushing', labelAr: 'بروشينڨ'),
        BeautyGoal(value: 'makeup', labelAr: 'مكياج'),
        BeautyGoal(value: 'fashion', labelAr: 'إلهام لبسة', bookable: false),
      ];

  @override
  Future<List<BeautyQuestion>> questions(List<String> goals) async {
    askedFor = goals;
    // Le vrai catalogue vit côté serveur ; ce qui compte ici est que l'écran
    // demande les questions des objectifs cochés, et affiche ce qu'il reçoit.
    if (goals.contains('makeup')) {
      return const [
        BeautyQuestion(
          key: 'makeup_intensity',
          labelAr: 'تحبّه كيفاش؟',
          options: [
            BeautyOption(value: 'natural', labelAr: 'طبيعي'),
            BeautyOption(value: 'glam', labelAr: 'قوي'),
          ],
        ),
      ];
    }
    return const [
      BeautyQuestion(
        key: 'hair_length',
        labelAr: 'شعرك كيفاش توا؟',
        options: [
          BeautyOption(value: 'short', labelAr: 'قصير'),
          BeautyOption(value: 'long', labelAr: 'طويل'),
        ],
      ),
    ];
  }

  @override
  Future<StyleDnaStatus> status() async =>
      const StyleDnaStatus(analysis: true, images: false);

  /// Les looks gardés : l'écran les charge à l'ouverture.
  List<SavedLook> storedLooks = const [];

  final List<String> forgotten = [];

  @override
  Future<List<SavedLook>> looks() async => storedLooks;

  @override
  Future<void> deleteLook(String id) async => forgotten.add(id);
}

class _FauxSalons extends SalonRepository {
  _FauxSalons() : super(ApiClient(TokenStore()));
}

Widget _host(_FauxStyleDna repo) {
  return MultiProvider(
    providers: [
      Provider<StyleDnaRepository>.value(value: repo),
      ChangeNotifierProvider(create: (_) => SalonsController(_FauxSalons())),
    ],
    child: MaterialApp(
      // L'app tourne en arabe : les tests doivent la voir dans le même sens,
      // sinon les glissements et l'ordre des éléments ne correspondent à rien.
      home: Directionality(
        textDirection: TextDirection.rtl,
        child: StyleDnaScreen(onBack: () {}),
      ),
    ),
  );
}

/// `pumpAndSettle` ne peut pas servir ici : l'intro fait battre un anneau en
/// boucle (`repeat(reverse: true)`), donc l'arbre n'est jamais au repos. On
/// avance d'un temps fixe, plus long que la transition entre étapes (400 ms).
Future<void> _avance(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 600));
}

Future<void> _start(WidgetTester tester, _FauxStyleDna repo) async {
  // La surface par défaut (800×600) est un écran paysage : l'intro y dépasse et
  // son bouton tombe hors du cadre. On prend un téléphone ordinaire.
  tester.view.physicalSize = const Size(1080, 2400);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);

  await tester.pumpWidget(_host(repo));
  // L'intro défile : son bouton est sous la ligne de flottaison.
  await tester.ensureVisible(find.text('ابدأ الآن 🧬'));
  await tester.pump();
  await tester.tap(find.text('ابدأ الآن 🧬'));
  await _avance(tester);
}

void main() {
  testWidgets('sans profil, le style de présentation est demandé', (tester) async {
    final repo = _FauxStyleDna();
    await _start(tester, repo);

    expect(find.text('كيفاش تحب نوريوك؟'), findsOneWidget);
    for (final style in Presentation.all) {
      expect(find.text(Presentation.labelsAr[style]!), findsOneWidget);
    }
  });

  testWidgets('aucun style n\'est coché d\'avance', (tester) async {
    final repo = _FauxStyleDna();
    await _start(tester, repo);

    // Le bouton reste inactif tant que la personne n'a pas choisi : c'est ce
    // qui interdit de repartir sur un défaut.
    expect(find.byIcon(Icons.radio_button_checked), findsNothing);
    await tester.tap(find.text('كمّل'));
    await _avance(tester);
    expect(repo.savedPresentation, isNull);
    expect(find.text('كيفاش تحب نوريوك؟'), findsOneWidget);
  });

  testWidgets('le style choisi est bien celui envoyé au serveur', (tester) async {
    final repo = _FauxStyleDna();
    await _start(tester, repo);

    await tester.tap(find.text(Presentation.labelsAr[Presentation.feminine]!));
    await tester.pump();
    await tester.tap(find.text('كمّل'));
    await _avance(tester);

    expect(repo.savedPresentation, Presentation.feminine);
    expect(find.text('شنوّا تحب تجرّب؟'), findsOneWidget);
  });

  testWidgets('« شخصي » laisse la personne se décrire elle-même', (tester) async {
    final repo = _FauxStyleDna();
    await _start(tester, repo);

    await tester.tap(find.text(Presentation.labelsAr[Presentation.custom]!));
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'ستيل أندروجين');
    await tester.tap(find.text('كمّل'));
    await _avance(tester);

    expect(repo.savedPresentation, Presentation.custom);
    expect(repo.savedCustomLabel, 'ستيل أندروجين');
  });

  testWidgets('avec un profil, la question n\'est pas reposée', (tester) async {
    final repo = _FauxStyleDna(
      stored: const BeautyProfile(presentation: Presentation.feminine),
    );
    await _start(tester, repo);

    expect(find.text('كيفاش تحب نوريوك؟'), findsNothing);
    expect(find.text('شنوّا تحب تجرّب؟'), findsOneWidget);
  });

  testWidgets('le style reste changeable depuis les objectifs', (tester) async {
    final repo = _FauxStyleDna(
      stored: const BeautyProfile(presentation: Presentation.masculine),
    );
    await _start(tester, repo);

    await tester.tap(find.textContaining('ستايلك:'));
    await _avance(tester);
    expect(find.text('كيفاش تحب نوريوك؟'), findsOneWidget);
  });

  testWidgets('une inspiration non réservable est annoncée comme telle',
      (tester) async {
    final repo = _FauxStyleDna(
      stored: const BeautyProfile(presentation: Presentation.feminine),
    );
    await _start(tester, repo);

    // « إلهام » accolé à l'objectif « tenue » : on le dit avant le parcours,
    // pas au bout, et aucun salon n'est proposé derrière.
    expect(find.text('إلهام'), findsOneWidget);
  });

  testWidgets('on ne pose que les questions de l\'objectif choisi',
      (tester) async {
    final repo = _FauxStyleDna(
      stored: const BeautyProfile(presentation: Presentation.feminine),
    );
    await _start(tester, repo);

    await tester.tap(find.text('مكياج'));
    await tester.pump();
    await tester.tap(find.text('كمّل'));
    await _avance(tester);

    expect(repo.askedFor, ['makeup']);
    expect(find.text('تحبّه كيفاش؟'), findsOneWidget);
    expect(find.text('شعرك كيفاش توا؟'), findsNothing);
  });

  testWidgets('plusieurs objectifs partent ensemble', (tester) async {
    final repo = _FauxStyleDna(
      stored: const BeautyProfile(presentation: Presentation.feminine),
    );
    await _start(tester, repo);

    await tester.tap(find.text('بروشينڨ'));
    await tester.pump();
    await tester.tap(find.text('مكياج'));
    await tester.pump();
    await tester.tap(find.text('كمّل'));
    await _avance(tester);

    expect(repo.askedFor, containsAll(['brushing', 'makeup']));
  });

  testWidgets('sans objectif coché on ne va pas plus loin', (tester) async {
    final repo = _FauxStyleDna(
      stored: const BeautyProfile(presentation: Presentation.feminine),
    );
    await _start(tester, repo);

    await tester.tap(find.text('كمّل'));
    await _avance(tester);
    expect(find.text('شنوّا تحب تجرّب؟'), findsOneWidget);
  });

  testWidgets('l\'occasion et les mots de la personne sont proposés',
      (tester) async {
    final repo = _FauxStyleDna(
      stored: const BeautyProfile(presentation: Presentation.feminine),
    );
    await _start(tester, repo);

    await tester.tap(find.text('مكياج'));
    await tester.pump();
    await tester.tap(find.text('كمّل'));
    await _avance(tester);

    expect(find.text('علاش؟ (اختياري)'), findsOneWidget);
    expect(find.text('عرس'), findsOneWidget);
    // Le champ libre existait côté serveur mais l'app ne l'affichait nulle
    // part : `hint` était du code mort.
    expect(find.text('حاجة أخرى تحب تقولها؟'), findsOneWidget);
  });

  testWidgets('aucune question n\'est obligatoire pour passer à la photo',
      (tester) async {
    final repo = _FauxStyleDna(
      stored: const BeautyProfile(presentation: Presentation.feminine),
    );
    await _start(tester, repo);

    await tester.tap(find.text('مكياج'));
    await tester.pump();
    await tester.tap(find.text('كمّل'));
    await _avance(tester);
    await tester.tap(find.text('نكمّلو للتصويرة 📸'));
    await _avance(tester);

    expect(find.text('اختار طريقة التحميل'), findsOneWidget);
  });

  testWidgets('revenir de la photo ramène au questionnaire', (tester) async {
    final repo = _FauxStyleDna(
      stored: const BeautyProfile(presentation: Presentation.feminine),
    );
    await _start(tester, repo);

    await tester.tap(find.text('مكياج'));
    await tester.pump();
    await tester.tap(find.text('كمّل'));
    await _avance(tester);
    await tester.tap(find.text('نكمّلو للتصويرة 📸'));
    await _avance(tester);

    await tester.tap(find.byIcon(Icons.arrow_back_ios_new_rounded));
    await _avance(tester);
    expect(find.text('تحبّه كيفاش؟'), findsOneWidget);
  });
}
