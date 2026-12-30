/// Désérialisation du résultat Style DNA — sans réseau ni clé API.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:lamssa/data/repositories/style_dna_repository.dart';

const _payload = {
  'face_detected': true,
  'face_shape': 'oval',
  'shape_label_ar': 'وجه بيضاوي',
  'confidence': 0.86,
  'analysis_ar': 'وجهك أطول شوية من عرضو.',
  'styles': [
    {
      'name': 'Textured Crop',
      'name_ar': 'كروب تكستشر',
      'description_ar': 'يبين ملامحك.',
      'match_score': 91,
      'tags': ['عصري', 'سهل'],
      'recommended': true,
    },
  ],
  'avoid_ar': ['شعر طويل مسطح'],
  'model': 'claude-opus-5',
};

void main() {
  group('StyleDnaResult', () {
    test('une analyse complète est lue intégralement', () {
      final result = StyleDnaResult.fromJson(Map<String, dynamic>.from(_payload));

      expect(result.faceDetected, isTrue);
      expect(result.faceShape, 'oval');
      expect(result.shapeLabelAr, 'وجه بيضاوي');
      expect(result.confidencePct, 86);
      expect(result.styles.single.nameAr, 'كروب تكستشر');
      expect(result.styles.single.recommended, isTrue);
      expect(result.avoidAr, ['شعر طويل مسطح']);
      expect(result.model, 'claude-opus-5');
    });

    test('la confiance est affichée en pourcentage borné', () {
      double pct(num c) => StyleDnaResult.fromJson({..._payload, 'confidence': c})
          .confidencePct
          .toDouble();

      expect(pct(0), 0);
      expect(pct(0.5), 50);
      expect(pct(1), 100);
      // Le backend borne déjà, mais l'app ne doit jamais afficher 140 %.
      expect(pct(1.4), 100);
      expect(pct(-0.2), 0);
    });

    test('« pas de visage » est un résultat valide, pas une erreur', () {
      final result = StyleDnaResult.fromJson(const {
        'face_detected': false,
        'face_shape': '',
        'shape_label_ar': '',
        'confidence': 0,
        'analysis_ar': '',
        'styles': [],
        'avoid_ar': [],
      });

      expect(result.faceDetected, isFalse);
      expect(result.styles, isEmpty);
    });

    test('des champs absents ne font pas planter le parsing', () {
      final result = StyleDnaResult.fromJson(const {'face_detected': true});

      expect(result.faceShape, isEmpty);
      expect(result.confidencePct, 0);
      expect(result.styles, isEmpty);
      expect(result.avoidAr, isEmpty);
    });
  });

  group('Observations visibles', () {
    test('ce qui se voit est affichable, dans l\'ordre', () {
      final result = StyleDnaResult.fromJson({
        ..._payload,
        'observation': const {
          'hair_length': 'short',
          'hair_texture': 'wavy',
          'hair_color_ar': 'أسود',
          'beard': 'stubble',
        },
      });

      expect(result.observation.chipsAr,
          ['قصير', 'مموّج', 'أسود', 'لحية خفيفة']);
    });

    test('ce que la photo ne montre pas est tu, pas affiché « inconnu »', () {
      final result = StyleDnaResult.fromJson({
        ..._payload,
        'observation': const {
          'hair_length': 'unknown',
          'hair_texture': 'unknown',
          'hair_color_ar': '',
          'beard': 'not_visible',
        },
      });

      expect(result.observation.chipsAr, isEmpty);
    });

    test('une analyse sans bloc d\'observation reste lisible', () {
      final result = StyleDnaResult.fromJson(Map<String, dynamic>.from(_payload));
      expect(result.observation.chipsAr, isEmpty);
    });
  });

  group('Une réponse par objectif', () {
    test('deux objectifs donnent deux sections distinctes', () {
      final result = StyleDnaResult.fromJson({
        ..._payload,
        'recommendations': [
          {
            'goal': 'brushing',
            'title_ar': 'بروشينڨ',
            'advice_ar': 'نصيحة.',
            'items': [
              {'name': 'Brushing lisse', 'name_ar': 'أملس', 'match_score': 90},
            ],
            'avoid_ar': <String>[],
            'bookable': true,
          },
          {
            'goal': 'hair_color',
            'title_ar': 'صباغة',
            'advice_ar': 'نصيحة 2.',
            'items': <Map<String, dynamic>>[],
            'avoid_ar': ['أشقر فاتح برشا'],
            'bookable': true,
          },
        ],
      });

      expect(result.recommendations.map((r) => r.goal), ['brushing', 'hair_color']);
      expect(result.recommendations.first.items.single.nameAr, 'أملس');
      expect(result.recommendations.last.avoidAr, ['أشقر فاتح برشا']);
    });

    test('une tenue est marquée non réservable', () {
      final result = StyleDnaResult.fromJson({
        ..._payload,
        'recommendations': [
          {
            'goal': 'fashion',
            'title_ar': 'لبسة',
            'advice_ar': '',
            'items': <Map<String, dynamic>>[],
            'avoid_ar': <String>[],
            'bookable': false,
          },
        ],
      });

      expect(result.recommendations.single.bookable, isFalse);
    });

    test('chaque objectif a son emoji, et un objectif inconnu reste affichable', () {
      final connu = GoalRecommendation.fromJson(const {'goal': 'makeup'});
      final inconnu = GoalRecommendation.fromJson(const {'goal': 'tatouage'});

      expect(connu.emoji, '💄');
      expect(inconnu.emoji, isNotEmpty);
    });

    test('une analyse libre n\'a pas de section', () {
      final result = StyleDnaResult.fromJson(Map<String, dynamic>.from(_payload));
      expect(result.recommendations, isEmpty);
      expect(result.styles, isNotEmpty);
    });
  });

  group('Le profil de présentation', () {
    test('le libellé affiché suit le style choisi', () {
      final profil = BeautyProfile.fromJson(const {'presentation': 'feminine'});
      expect(profil.labelAr, 'نسائي');
    });

    test('« personnel » affiche les mots de la personne', () {
      final profil = BeautyProfile.fromJson(const {
        'presentation': 'custom',
        'custom_label': 'ستيل أندروجين',
      });
      expect(profil.labelAr, 'ستيل أندروجين');
    });

    test('« personnel » sans mots retombe sur le libellé générique', () {
      final profil = BeautyProfile.fromJson(const {'presentation': 'custom'});
      expect(profil.labelAr, 'شخصي');
    });

    test('les quatre styles sont nommés — aucun n\'est un défaut', () {
      for (final style in Presentation.all) {
        expect(Presentation.labelsAr[style], isNotNull, reason: style);
        expect(Presentation.emojis[style], isNotNull, reason: style);
      }
    });
  });

  group('Objectifs et questions', () {
    test('un objectif non réservable est signalé comme tel', () {
      final goal = BeautyGoal.fromJson(const {
        'value': 'fashion',
        'label_ar': 'إلهام لبسة',
        'bookable': false,
      });
      expect(goal.bookable, isFalse);
      expect(goal.emoji, '👗');
    });

    test('une question à choix multiple est reconnue', () {
      final question = BeautyQuestion.fromJson(const {
        'key': 'makeup_focus',
        'label_ar': 'علاش نركّزو؟',
        'multi': true,
        'options': [
          {'value': 'eyes', 'label_ar': 'العينين'},
          {'value': 'lips', 'label_ar': 'الشفايف'},
        ],
      });

      expect(question.multi, isTrue);
      expect(question.options.map((o) => o.value), ['eyes', 'lips']);
    });

    test('une question sans choix ne fait pas planter le parsing', () {
      final question = BeautyQuestion.fromJson(const {'key': 'x'});
      expect(question.options, isEmpty);
      expect(question.multi, isFalse);
    });
  });

  group('StyleSuggestion', () {
    test('les tags absents deviennent une liste vide', () {
      final style = StyleSuggestion.fromJson(const {'name': 'Fade'});
      expect(style.tags, isEmpty);
      expect(style.matchScore, 0);
      expect(style.recommended, isFalse);
    });
  });
}
