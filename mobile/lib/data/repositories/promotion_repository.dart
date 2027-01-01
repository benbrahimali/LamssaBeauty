import '../../core/api_client.dart';
import '../promotion.dart';

/// Promotions du salon (§3.10).
///
/// Le prix remisé vient toujours du serveur : l'app ne le recalcule jamais,
/// deux vérités sur le même prix finiraient par diverger.
class PromotionRepository {
  PromotionRepository(this._api);

  final ApiClient _api;

  /// Les promotions d'un salon. [onlyLive] false — réservé à son gérant —
  /// ramène aussi les passées et les annulées.
  Future<List<Promotion>> ofSalon(String salonId, {bool onlyLive = true}) async {
    final data = await _api.get('/promotions', query: {
      'salon_id': salonId,
      'only_live': onlyLive,
    }) as List;
    return data
        .map((e) => Promotion.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  /// Les remises en cours, tous salons confondus (§3.10).
  ///
  /// Publique : un visiteur sans compte est exactement celui qu'une promotion
  /// doit convaincre. Le serveur borne le rayon et le nombre de résultats —
  /// l'app ne les recalcule pas.
  Future<List<LivePromotion>> live({
    double? lat,
    double? lng,
    double maxKm = 25,
    int limit = 20,
  }) async {
    final data = await _api.get('/promotions/live', query: {
      if (lat != null && lng != null) 'near': '$lat,$lng',
      'max_km': maxKm,
      'limit': limit,
    }) as List;
    return data
        .map((e) => LivePromotion.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  Future<Promotion> create(
    String salonId, {
    required PromotionTarget target,
    required String targetId,
    required DateTime startsAt,
    required DateTime endsAt,
    double? discountPct,
    double? promoPrice,
    bool announce = true,
  }) async {
    final data = await _api.post('/promotions', query: {'salon_id': salonId}, body: {
      'target': target.apiValue,
      'target_id': targetId,
      'starts_at': startsAt.toUtc().toIso8601String(),
      'ends_at': endsAt.toUtc().toIso8601String(),
      if (discountPct != null) 'discount_pct': discountPct,
      if (promoPrice != null) 'promo_price': promoPrice,
      'announce': announce,
    }) as Map<String, dynamic>;
    return Promotion.fromJson(data);
  }

  Future<Promotion> update(
    String promotionId, {
    double? discountPct,
    double? promoPrice,
    DateTime? startsAt,
    DateTime? endsAt,
    bool? active,
    bool? announce,
  }) async {
    final data = await _api.patch('/promotions/$promotionId', body: {
      if (discountPct != null) 'discount_pct': discountPct,
      if (promoPrice != null) 'promo_price': promoPrice,
      if (startsAt != null) 'starts_at': startsAt.toUtc().toIso8601String(),
      if (endsAt != null) 'ends_at': endsAt.toUtc().toIso8601String(),
      if (active != null) 'active': active,
      if (announce != null) 'announce': announce,
    }) as Map<String, dynamic>;
    return Promotion.fromJson(data);
  }

  /// Annule la promotion. Elle reste lisible : une remise déjà appliquée à
  /// des ventes doit pouvoir s'expliquer.
  Future<void> cancel(String promotionId) =>
      _api.delete('/promotions/$promotionId');
}
