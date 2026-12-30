import 'package:flutter_test/flutter_test.dart';
import 'package:lamssa/core/api_client.dart';
import 'package:lamssa/core/token_store.dart';
import 'package:lamssa/data/models.dart';
import 'package:lamssa/data/repositories/booking_repository.dart';
import 'package:lamssa/data/repositories/salon_repository.dart';
import 'package:lamssa/state/booking_controller.dart';
import 'package:lamssa/widgets/services_editor.dart';

/// Promotions sur les prestations (§3.10) : le client paie le prix remisé.
class _FauxSalons extends SalonRepository {
  _FauxSalons() : super(ApiClient(TokenStore()));

  @override
  Future<List<DayAvailability>> availability({
    required String staffId,
    List<String> serviceIds = const [],
    int days = 14,
  }) async =>
      const [];

  @override
  Future<List<BookingSlot>> slots({
    required String staffId,
    required String isoDate,
    List<String> serviceIds = const [],
  }) async =>
      const [BookingSlot(time: '10:00', start: '2026-12-31T09:00:00Z')];
}

void main() {
  const coupe = ServiceItem(id: 'coupe', name: 'Coupe', price: 25, duration: 30);
  final brushing = ServiceItem.fromJson(const {
    'id': 'brushing',
    'name': 'Brushing',
    'price': 30,
    'duration_min': 30,
    'final_price': 20,
    'on_promotion': true,
    'savings_pct': 33.3,
  });

  group('Lecture du catalogue', () {
    test('une prestation en promotion porte les deux prix', () {
      expect(brushing.price, 30, reason: 'le prix barré reste visible');
      expect(brushing.finalPrice, 20);
      expect(brushing.onPromotion, isTrue);
    });

    test('sans promotion, le client paie le prix catalogue', () {
      expect(coupe.finalPrice, 25);
      expect(coupe.onPromotion, isFalse);
    });
  });

  group('Tunnel de réservation', () {
    late BookingController tunnel;

    setUp(() {
      tunnel = BookingController(
        _FauxSalons(),
        BookingRepository(ApiClient(TokenStore())),
      )..start(salonId: 's1', staffId: 'st1');
    });

    test('le total retient le prix promotionnel', () async {
      await tunnel.toggleService(brushing);

      expect(tunnel.totalPrice, 20);
      expect(tunnel.totalBasePrice, 30);
      expect(tunnel.hasPromotion, isTrue);
    });

    test('une prestation en promotion et une au plein tarif', () async {
      await tunnel.toggleService(coupe);
      await tunnel.toggleService(brushing);

      expect(tunnel.totalPrice, 45);
      expect(tunnel.totalBasePrice, 55);
    });

    test('sans promotion, rien n’est barré', () async {
      await tunnel.toggleService(coupe);

      expect(tunnel.totalPrice, tunnel.totalBasePrice);
      expect(tunnel.hasPromotion, isFalse);
    });
  });

  group('Correction des prestations à l’encaissement', () {
    test('le total encaissé retient le prix promotionnel', () {
      expect(servicesTotal([coupe, brushing], ['coupe', 'brushing']), 45);
    });

    test('une prestation absente du catalogue empêche un faux total', () {
      expect(servicesTotal([coupe], ['coupe', 'ancienne']), isNull);
    });
  });
}
