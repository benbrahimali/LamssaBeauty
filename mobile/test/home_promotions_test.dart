import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lamssa/data/models.dart';
import 'package:lamssa/data/promotion.dart';
import 'package:lamssa/widgets/promotion_card.dart';

/// Voir les remises sans avoir à deviner où chercher (§3.10).
///
/// Pour savoir quel salon faisait une promotion, il fallait ouvrir chaque
/// fiche une par une. Deux surfaces répondent maintenant : la bande « عروض
/// اليوم » sur l'accueil, et le badge sur la carte de salon.
void main() {
  LivePromotion promo({
    double base = 140,
    double finale = 112,
    double pct = 20,
    String article = 'بلسم',
    String salon = 'Rania Beauty Lounge',
    String? photoArticle,
    String? photoSalon,
    PromotionTarget cible = PromotionTarget.product,
  }) =>
      LivePromotion.fromJson({
        'id': 'promo1',
        'salon_id': 's1',
        'target': cible == PromotionTarget.product ? 'product' : 'service',
        'target_id': 'a1',
        'discount_pct': pct,
        'starts_at': '2027-01-01T08:00:00Z',
        'ends_at': '2027-01-09T08:00:00Z',
        'active': true,
        'live': true,
        'expired': false,
        'base_price': base,
        'final_price': finale,
        'savings': base - finale,
        'savings_pct': pct,
        'salon': {
          'id': 's1',
          'name': salon,
          'city': 'Tunis',
          'photo': photoSalon,
          'rating_avg': 5.0,
        },
        'article': {
          'name': 'Baume',
          'name_ar': article,
          'photo': photoArticle,
        },
      });

  Future<void> monter(WidgetTester tester, Widget enfant) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: Directionality(
        textDirection: TextDirection.rtl,
        child: Scaffold(body: Center(child: enfant)),
      ),
    ));
    await tester.pump();
  }

  group('lecture de la réponse du serveur', () {
    test('le salon et l\'article voyagent avec la remise', () {
      // Sans eux, « -20 % » n'est qu'un chiffre : on ne sait ni sur quoi ni
      // où, et il faut toucher pour l'apprendre.
      final p = promo();
      expect(p.salonId, 's1');
      expect(p.salonName, 'Rania Beauty Lounge');
      expect(p.articleName, 'بلسم');
      expect(p.promotion.finalPrice, 112);
      expect(p.promotion.basePrice, 140);
    });

    test('le nom arabe prime sur le nom saisi', () {
      expect(promo(article: 'بلسم').articleName, 'بلسم');
    });

    test('sans nom arabe, le nom saisi est gardé', () {
      final p = LivePromotion.fromJson({
        'id': 'p',
        'salon_id': 's1',
        'target': 'product',
        'target_id': 'a1',
        'starts_at': '2027-01-01T08:00:00Z',
        'ends_at': '2027-01-09T08:00:00Z',
        'live': true,
        'salon': {'id': 's1', 'name': 'X'},
        'article': {'name': 'Shampoing argan', 'name_ar': ''},
      });
      expect(p.articleName, 'Shampoing argan');
    });

    test('la photo de l\'article prime, celle du salon sert de repli', () {
      expect(promo(photoArticle: '/a.jpg', photoSalon: '/s.jpg').photo,
          '/a.jpg');
      expect(promo(photoSalon: '/s.jpg').photo, '/s.jpg');
      expect(promo().photo, isNull);
    });

    test('une réponse sans salon ni article ne fait pas tomber l\'accueil', () {
      // Le serveur peut évoluer ; une section d'accueil ne doit pas être ce
      // qui casse parce qu'un champ manque.
      final p = LivePromotion.fromJson({
        'id': 'p',
        'target': 'service',
        'target_id': 'a1',
        'starts_at': '2027-01-01T08:00:00Z',
        'ends_at': '2027-01-09T08:00:00Z',
      });
      expect(p.salonName, '');
      expect(p.articleName, '');
      expect(p.photo, isNull);
    });
  });

  group('la carte dit quoi, combien et où', () {
    testWidgets('l\'article, les deux prix et le salon sont lisibles',
        (tester) async {
      await monter(tester, LivePromotionCard(promo: promo()));

      expect(find.text('بلسم'), findsOneWidget);
      expect(find.text('112 DT'), findsOneWidget);
      expect(find.text('140 DT'), findsOneWidget); // barré
      expect(find.text('Rania Beauty Lounge'), findsOneWidget);
      expect(find.text('🔥 -20 %'), findsOneWidget);
    });

    testWidgets('le prix de départ est barré, pas seulement affiché',
        (tester) async {
      await monter(tester, LivePromotionCard(promo: promo()));

      final barre = tester.widget<Text>(find.text('140 DT'));
      expect(barre.style?.decoration, TextDecoration.lineThrough);
    });

    testWidgets('une remise trop faible pour un pourcentage ne ment pas',
        (tester) async {
      // « -0 % » serait faux ; le prix barré dit mieux ce qu'on gagne.
      await monter(
          tester, LivePromotionCard(promo: promo(pct: 0, finale: 139.5)));

      expect(find.text('🔥 تخفيض'), findsOneWidget);
      expect(find.textContaining('-0'), findsNothing);
    });

    testWidgets('sans photo, un repli parlant selon la cible', (tester) async {
      await monter(tester, LivePromotionCard(promo: promo()));
      expect(find.text('🧴'), findsOneWidget);

      await monter(tester,
          LivePromotionCard(promo: promo(cible: PromotionTarget.service)));
      expect(find.text('✂️'), findsOneWidget);
    });

    testWidgets('un nom très long ne fait rien déborder', (tester) async {
      await monter(
        tester,
        LivePromotionCard(
          promo: promo(
            article: 'شامبو أرغان للشعر الجاف والمتقصّف حجم كبير',
            salon: 'Rania Beauty Lounge — Centre Ville Tunis',
          ),
        ),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('toucher la carte mène au salon', (tester) async {
      var touche = 0;
      await monter(
        tester,
        LivePromotionCard(promo: promo(), onTap: () => touche++),
      );

      await tester.tap(find.byType(LivePromotionCard));
      expect(touche, 1);
    });
  });

  group('drapeau sur la carte de salon', () {
    test('le serveur dit si le salon a une remise en cours', () {
      final avec = Salon.fromCard({
        'id': 's1',
        'name': 'X',
        'type': 'femme',
        'has_promotions': true,
      });
      expect(avec.hasPromotions, isTrue);
    });

    test('un serveur qui ne le dit pas ne fait pas clignoter le badge', () {
      // Un badge qui ment use la confiance plus vite qu'il ne fait venir.
      final sans = Salon.fromCard({'id': 's1', 'name': 'X', 'type': 'femme'});
      expect(sans.hasPromotions, isFalse);
    });
  });
}
