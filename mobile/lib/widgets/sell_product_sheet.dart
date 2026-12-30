import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/api_exception.dart';
import '../core/money.dart';
import '../data/product.dart';
import '../data/repositories/product_repository.dart';
import '../theme/app_theme.dart';
import 'async_states.dart';
import 'product_card.dart';

/// Vendre un produit au comptoir (§3.9).
///
/// Le stock baisse et l'argent entre dans la caisse du jour. Le prix vient du
/// serveur : l'app n'envoie que la quantité et le moyen de paiement.
class SellProductSheet extends StatefulWidget {
  const SellProductSheet({super.key, required this.product});

  final Product product;

  /// Renvoie true si une vente a été enregistrée.
  static Future<bool> show(BuildContext context, Product product) async {
    final vendu = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => SellProductSheet(product: product),
    );
    return vendu == true;
  }

  @override
  State<SellProductSheet> createState() => _SellProductSheetState();
}

class _SellProductSheetState extends State<SellProductSheet> {
  int _quantite = 1;
  String _method = 'cash';
  bool _saving = false;

  /// Le prix promotionnel s'il y en a un : c'est celui que le serveur
  /// encaissera, l'afficher autrement tromperait le gérant.
  double get _total => widget.product.finalPrice * _quantite;

  /// On ne vend jamais plus que le rayon : le serveur refuserait, autant
  /// l'empêcher avant la saisie.
  int get _max => widget.product.stock > 0 ? widget.product.stock : 1;

  Future<void> _vendre() async {
    setState(() => _saving = true);
    try {
      await context
          .read<ProductRepository>()
          .sell(widget.product.id, quantity: _quantite, method: _method);
    } on ApiException catch (e) {
      // Rupture, journée clôturée : le serveur explique pourquoi.
      if (!mounted) return;
      setState(() => _saving = false);
      showAppSnack(context, e.message);
      return;
    }
    if (!mounted) return;
    Navigator.of(context).pop(true);
    showAppSnack(context, 'تسجّلت التبيعة ${formatDt(_total)} ✅', success: true);
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 28),
      decoration: const BoxDecoration(
        color: AppColors.card,
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Container(
          width: 40,
          height: 4,
          decoration: BoxDecoration(
            color: AppColors.border,
            borderRadius: BorderRadius.circular(2),
          ),
        ),
        const SizedBox(height: 18),
        Text('بيع منتج', style: AppTextStyle.playfair(size: 20)),
        const SizedBox(height: 4),
        Text(widget.product.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppTextStyle.dmSans(size: 12, color: AppColors.sub)),
        const SizedBox(height: 6),
        Wrap(spacing: 6, alignment: WrapAlignment.center, children: [
          StockBadge(state: widget.product.stockState, compact: true),
          if (widget.product.onPromotion)
            PromoBadge(savingsPct: widget.product.savingsPct),
        ]),
        const SizedBox(height: 18),
        Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          _rond(Icons.remove_rounded, _quantite > 1,
              () => setState(() => _quantite--)),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Text('$_quantite',
                style: AppTextStyle.playfair(size: 30, color: AppColors.gold)),
          ),
          _rond(Icons.add_rounded, _quantite < _max,
              () => setState(() => _quantite++)),
        ]),
        const SizedBox(height: 6),
        Text('المتوفّر : ${widget.product.stock}',
            style: AppTextStyle.dmSans(size: 11, color: AppColors.sub)),
        const SizedBox(height: 18),
        Row(children: [
          for (final (code, label) in const [
            ('cash', '💵 كاش'),
            ('card', '💳 كارط'),
          ])
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: GestureDetector(
                  onTap: () => setState(() => _method = code),
                  child: Container(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: _method == code
                          ? AppColors.gold.withValues(alpha: 0.15)
                          : AppColors.card2,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                          color:
                              _method == code ? AppColors.gold : AppColors.border),
                    ),
                    child: Text(label,
                        style: AppTextStyle.dmSans(
                          size: 13,
                          weight: _method == code
                              ? FontWeight.w700
                              : FontWeight.w400,
                          color:
                              _method == code ? AppColors.gold : AppColors.sub,
                        )),
                  ),
                ),
              ),
            ),
        ]),
        const SizedBox(height: 20),
        SizedBox(
          width: double.infinity,
          child: ElevatedButton(
            onPressed: _saving ? null : _vendre,
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.gold,
              foregroundColor: Colors.black,
              minimumSize: const Size.fromHeight(52),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14)),
            ),
            child: _saving
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(
                        strokeWidth: 2, color: Colors.black),
                  )
                : FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text('خلّص ${formatDt(_total)}',
                        style: AppTextStyle.dmSans(
                            size: 15,
                            color: Colors.black,
                            weight: FontWeight.w700)),
                  ),
          ),
        ),
      ]),
    );
  }

  Widget _rond(IconData icone, bool actif, VoidCallback onTap) {
    return GestureDetector(
      onTap: actif ? onTap : null,
      child: Container(
        width: 44,
        height: 44,
        decoration: BoxDecoration(
          color: AppColors.card2,
          shape: BoxShape.circle,
          border: Border.all(color: actif ? AppColors.border : AppColors.card2),
        ),
        child: Icon(icone,
            size: 20, color: actif ? AppColors.text : AppColors.border),
      ),
    );
  }
}
