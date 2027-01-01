import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lamssa/core/api_client.dart';
import 'package:lamssa/core/push_service.dart';
import 'package:lamssa/core/token_store.dart';
import 'package:lamssa/data/models.dart';
import 'package:lamssa/data/repositories/auth_repository.dart';
import 'package:lamssa/data/repositories/booking_repository.dart';
import 'package:lamssa/data/repositories/notification_repository.dart';
import 'package:lamssa/data/repositories/promotion_repository.dart';
import 'package:lamssa/data/repositories/salon_repository.dart';
import 'package:lamssa/data/repositories/style_dna_repository.dart';
import 'package:lamssa/screens/home_screen.dart';
import 'package:lamssa/state/auth_controller.dart';
import 'package:lamssa/state/notifications_controller.dart';
import 'package:lamssa/state/salons_controller.dart';
import 'package:lamssa/widgets/bottom_nav.dart';
import 'package:provider/provider.dart';

/// Où mène la cloche de l'accueil (§3.7).
///
/// Elle menait à l'onglet numéro 2. Au moment où la ligne a été écrite, 2
/// désignait bien les notifications ; puis les reels se sont glissés dans la
/// barre et la cloche a silencieusement changé de destination, sans qu'aucun
/// test ne s'en aperçoive — un index ne dit pas ce qu'il désigne.
///
/// Ces tests portent sur le nom, pas sur la position : c'est toute la
/// différence.
void main() {
  late ApiClient api;

  setUp(() => api = ApiClient(TokenStore()));

  /// L'accueil, avec juste assez de dépendances pour se peindre.
  Future<List<LamssaTab>> ouvrirAccueil(WidgetTester tester) async {
    // Large : sans salon ni promotion à afficher, l'accueil montre ses états
    // vides, qui débordent de quelques pixels sur un écran étroit. Ce n'est
    // pas le sujet ici — la mise en page des cartes a ses propres tests.
    tester.view.physicalSize = const Size(1320, 3000);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);

    final visites = <LamssaTab>[];
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider(
          create: (_) => AuthController(
              api, AuthRepository(api), PushService(AuthRepository(api))),
        ),
        ChangeNotifierProvider(
            create: (_) => NotificationsController(NotificationRepository(api))),
        ChangeNotifierProvider(
            create: (_) => SalonsController(SalonRepository(api))),
        Provider<BookingRepository>(create: (_) => BookingRepository(api)),
        Provider<PromotionRepository>(create: (_) => PromotionRepository(api)),
        Provider<StyleDnaRepository>(create: (_) => StyleDnaRepository(api)),
      ],
      child: MaterialApp(
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: HomeScreen(
            onGoSalon: (_) {},
            onGoCoiffeur: (_) {},
            onNav: visites.add,
          ),
        ),
      ),
    ));
    await tester.pump();
    return visites;
  }

  testWidgets('la cloche mène aux notifications, pas aux reels',
      (tester) async {
    final visites = await ouvrirAccueil(tester);

    await tester.tap(find.byIcon(Icons.notifications_rounded));
    await tester.pump();

    expect(visites, [LamssaTab.notifications]);
    expect(visites, isNot(contains(LamssaTab.reels)));
  });

  testWidgets('« شوف الكل » mène bien à la recherche', (tester) async {
    final visites = await ouvrirAccueil(tester);

    await tester.tap(find.text('شوف الكل'));
    await tester.pump();

    expect(visites, [LamssaTab.explore]);
  });

  test('la destination de la cloche ne dépend plus d\'une position', () {
    // La garantie de fond : l'onglet visé existe dans les trois rôles, donc
    // aucun réarrangement de la barre ne peut le déplacer sous la cloche.
    for (final role in AppRole.values) {
      expect(tabsFor(role), contains(LamssaTab.notifications), reason: '$role');
    }
  });

  test('les notifications ne sont pas au même rang selon le rôle', () {
    // La preuve que l'index était le mauvais repère : un seul nombre ne peut
    // pas désigner la cloche pour tout le monde.
    final rangs = {
      for (final role in AppRole.values)
        role: tabsFor(role).indexOf(LamssaTab.notifications)
    };
    expect(rangs.values.toSet().length, greaterThan(1), reason: '$rangs');
  });
}
