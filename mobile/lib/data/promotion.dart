/// Promotions sur les produits et les prestations (§3.10).
library;

/// Ce sur quoi porte la remise.
enum PromotionTarget { product, service }

extension PromotionTargetExt on PromotionTarget {
  String get apiValue => this == PromotionTarget.product ? 'product' : 'service';

  String get label =>
      this == PromotionTarget.product ? 'منتج' : 'خدمة';

  static PromotionTarget parse(String? value) =>
      value == 'service' ? PromotionTarget.service : PromotionTarget.product;
}

/// Où en est une promotion, pour l'afficher sans la recalculer.
enum PromotionPhase { live, upcoming, finished }

class Promotion {
  const Promotion({
    required this.id,
    required this.target,
    required this.targetId,
    this.discountPct,
    this.promoPrice,
    this.startsAt,
    this.endsAt,
    this.active = true,
    this.live = false,
    this.expired = false,
    this.basePrice,
    this.finalPrice,
    this.savings = 0,
    this.savingsPct = 0,
    this.announce = true,
    this.announced = false,
  });

  final String id;
  final PromotionTarget target;
  final String targetId;
  final double? discountPct;
  final double? promoPrice;
  final DateTime? startsAt;
  final DateTime? endsAt;

  /// Le gérant ne l'a pas annulée.
  final bool active;

  /// Elle s'applique en ce moment — calculé par le serveur.
  final bool live;
  final bool expired;

  /// Prix de l'article visé, quand le serveur a pu le joindre.
  final double? basePrice;
  final double? finalPrice;
  final double savings;
  final double savingsPct;

  /// Le gérant veut prévenir ses clients du début de la remise.
  final bool announce;

  /// L'annonce est déjà partie. La décocher ensuite ne rappellerait pas les
  /// notifications reçues : le gérant doit le savoir avant de la chercher.
  final bool announced;

  /// En cours, à venir, ou terminée. Une promotion annulée avant son terme
  /// compte comme terminée : elle ne reviendra pas.
  PromotionPhase get phase {
    if (live) return PromotionPhase.live;
    if (expired || !active) return PromotionPhase.finished;
    return PromotionPhase.upcoming;
  }

  /// La remise en clair, telle que le gérant l'a saisie.
  String get label {
    if (promoPrice != null) return '${_montant(promoPrice!)} DT';
    if (discountPct != null) return '-${discountPct!.round()} %';
    return '—';
  }

  static String _montant(double v) =>
      v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(2);

  factory Promotion.fromJson(Map<String, dynamic> json) => Promotion(
        id: json['id']?.toString() ?? '',
        target: PromotionTargetExt.parse(json['target']?.toString()),
        targetId: json['target_id']?.toString() ?? '',
        discountPct: (json['discount_pct'] as num?)?.toDouble(),
        promoPrice: (json['promo_price'] as num?)?.toDouble(),
        startsAt: DateTime.tryParse(json['starts_at']?.toString() ?? '')?.toLocal(),
        endsAt: DateTime.tryParse(json['ends_at']?.toString() ?? '')?.toLocal(),
        active: json['active'] != false,
        live: json['live'] == true,
        expired: json['expired'] == true,
        basePrice: (json['base_price'] as num?)?.toDouble(),
        finalPrice: (json['final_price'] as num?)?.toDouble(),
        savings: (json['savings'] as num?)?.toDouble() ?? 0,
        savingsPct: (json['savings_pct'] as num?)?.toDouble() ?? 0,
        announce: json['announce'] != false,
        announced: json['announced'] == true,
      );
}
