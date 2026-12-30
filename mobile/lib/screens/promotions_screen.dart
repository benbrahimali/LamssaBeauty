import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/api_exception.dart';
import '../core/money.dart';
import '../data/models.dart';
import '../data/product.dart';
import '../data/promotion.dart';
import '../data/repositories/product_repository.dart';
import '../data/repositories/promotion_repository.dart';
import '../data/repositories/salon_admin_repository.dart';
import '../theme/app_theme.dart';
import '../widgets/async_states.dart';
import '../widgets/promotion_edit_sheet.dart';

/// Les promotions du salon, produits et prestations (§3.10).
///
/// Séparées en « en cours », « à venir » et « terminées » : un gérant veut
/// d'abord savoir ce que ses clients voient en ce moment.
class PromotionsScreen extends StatefulWidget {
  const PromotionsScreen({super.key, required this.salonId});

  final String salonId;

  @override
  State<PromotionsScreen> createState() => _PromotionsScreenState();
}

class _PromotionsScreenState extends State<PromotionsScreen> {
  List<Promotion> _promotions = const [];
  List<Product> _products = const [];
  List<ServiceItem> _services = const [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final resultats = await Future.wait([
        // Tout l'historique : le gérant relit aussi ce qui est terminé.
        context.read<PromotionRepository>().ofSalon(widget.salonId, onlyLive: false),
        context.read<ProductRepository>().ofSalon(widget.salonId),
        context.read<SalonAdminRepository>().services(widget.salonId),
      ]);
      if (!mounted) return;
      setState(() {
        _promotions = resultats[0] as List<Promotion>;
        _products = resultats[1] as List<Product>;
        _services = resultats[2] as List<ServiceItem>;
        _loading = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _loading = false;
      });
    }
  }

  /// Le nom de l'article visé. Inconnu s'il a été retiré du catalogue entre
  /// temps : la promotion reste listée, mais on ne devine pas son nom.
  String _nomCible(Promotion promo) {
    if (promo.target == PromotionTarget.product) {
      final p = _products.where((p) => p.id == promo.targetId).firstOrNull;
      return p?.title ?? 'منتج';
    }
    final s = _services.where((s) => s.id == promo.targetId).firstOrNull;
    if (s == null) return 'خدمة';
    return s.nameAr.trim().isNotEmpty ? s.nameAr : s.name;
  }

  Future<void> _nouvelle() async {
    if (_products.isEmpty && _services.isEmpty) {
      showAppSnack(context, 'زيد منتج ولا خدمة قبل ما تعمل عرض');
      return;
    }
    final cree = await PromotionEditSheet.show(
      context,
      salonId: widget.salonId,
      products: _products,
      services: _services,
    );
    if (cree && mounted) await _load();
  }

  Future<void> _annuler(Promotion promo) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.card,
        title: Text('تبطّل العرض ؟', style: AppTextStyle.playfair(size: 18)),
        content: Text(
          'الحرفاء ما يبقاوش يشوفوه. التبيعات اللي صارت بالعرض ما يتبدّلوش.',
          style: AppTextStyle.dmSans(size: 13, color: AppColors.sub)
              .copyWith(height: 1.5),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('لا', style: AppTextStyle.dmSans(color: AppColors.sub)),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('نعم',
                style: AppTextStyle.dmSans(
                    color: AppColors.red, weight: FontWeight.w700)),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;

    try {
      await context.read<PromotionRepository>().cancel(promo.id);
    } on ApiException catch (e) {
      if (mounted) showAppSnack(context, e.message);
      return;
    }
    if (mounted) await _load();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        backgroundColor: AppColors.bg,
        elevation: 0,
        foregroundColor: AppColors.text,
        title: Text('العروض', style: AppTextStyle.playfair(size: 20)),
      ),
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: AppColors.gold,
        foregroundColor: Colors.black,
        onPressed: _nouvelle,
        icon: const Icon(Icons.local_offer_rounded, size: 20),
        label: Text('عرض جديد',
            style: AppTextStyle.dmSans(
                color: Colors.black, weight: FontWeight.w700)),
      ),
      body: _body(),
    );
  }

  Widget _body() {
    if (_loading) return const AppLoader();
    if (_error != null) return AppError(message: _error!, onRetry: _load);
    if (_promotions.isEmpty) {
      return const AppEmpty(
        emoji: '🔥',
        title: 'ما فماش عروض',
        subtitle: 'اعمل عرض على منتج ولا خدمة — الحرفاء يشوفوه في صفحة الصالون.',
      );
    }

    final groupes = <PromotionPhase, List<Promotion>>{
      for (final phase in PromotionPhase.values)
        phase: _promotions.where((p) => p.phase == phase).toList(),
    };

    return RefreshIndicator(
      color: AppColors.gold,
      backgroundColor: AppColors.card,
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 100),
        children: [
          for (final (phase, titre) in const [
            (PromotionPhase.live, '🔥 جارية توّا'),
            (PromotionPhase.upcoming, '⏳ جايّة'),
            (PromotionPhase.finished, '✅ سالات'),
          ])
            if (groupes[phase]!.isNotEmpty) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(0, 12, 0, 10),
                child: Text(titre, style: AppTextStyle.playfair(size: 17)),
              ),
              for (final promo in groupes[phase]!) _carte(promo),
            ],
        ],
      ),
    );
  }

  Widget _carte(Promotion promo) {
    final terminee = promo.phase == PromotionPhase.finished;
    return Opacity(
      opacity: terminee ? 0.6 : 1,
      child: Container(
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: AppColors.card,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: promo.live
                ? AppColors.pink.withValues(alpha: 0.4)
                : AppColors.border,
          ),
        ),
        child: Row(children: [
          Text(promo.target == PromotionTarget.product ? '🧴' : '✂️',
              style: const TextStyle(fontSize: 22)),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(_nomCible(promo),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyle.dmSans(size: 14, weight: FontWeight.w700)),
              const SizedBox(height: 4),
              Text(_periode(promo),
                  style: AppTextStyle.dmSans(size: 11, color: AppColors.sub)),
              // Le gérant doit savoir si ses clients ont été prévenus : sans
              // ça, il attendrait un effet d'une annonce qu'il avait décochée.
              Text(
                promo.announced
                    ? '🔔 الزبائن تعرّفو'
                    : promo.announce
                        ? '🔔 باش يتعرّفو كي يبدا'
                        : '🔕 بلا إشعار',
                style: AppTextStyle.dmSans(size: 10, color: AppColors.sub),
              ),
              if (promo.basePrice != null && promo.finalPrice != null) ...[
                const SizedBox(height: 4),
                Wrap(spacing: 6, children: [
                  Text(formatDt(promo.basePrice!),
                      style: AppTextStyle.dmSans(size: 11, color: AppColors.sub)
                          .copyWith(decoration: TextDecoration.lineThrough)),
                  Text(formatDt(promo.finalPrice!),
                      style: AppTextStyle.dmSans(
                          size: 12,
                          weight: FontWeight.w700,
                          color: AppColors.gold)),
                ]),
              ],
              if (!promo.active)
                Text('تبطّل',
                    style: AppTextStyle.dmSans(size: 11, color: AppColors.red)),
            ]),
          ),
          const SizedBox(width: 8),
          // La remise cède la place avant le nom : les deux doivent tenir
          // avec une police système agrandie.
          Flexible(
            child: Text(promo.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTextStyle.playfair(size: 15, color: AppColors.pink)),
          ),
          if (!terminee)
            IconButton(
              tooltip: 'بطّل',
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
              onPressed: () => _annuler(promo),
              icon: const Icon(Icons.close_rounded, size: 18, color: AppColors.sub),
            ),
        ]),
      ),
    );
  }

  String _periode(Promotion promo) {
    String jour(DateTime? d) => d == null
        ? '—'
        : '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}';
    return '${jour(promo.startsAt)} → ${jour(promo.endsAt)}';
  }
}
