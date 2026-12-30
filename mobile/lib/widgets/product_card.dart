import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../core/env.dart';
import '../core/money.dart';
import '../data/product.dart';
import '../theme/app_theme.dart';

/// Badge d'état du rayon (§3.9).
///
/// La couleur porte l'information : un client doit voir d'un coup d'œil qu'un
/// produit est épuisé, sans lire.
class StockBadge extends StatelessWidget {
  const StockBadge({super.key, required this.state, this.compact = false});

  final StockState state;
  final bool compact;

  Color get _couleur => switch (state) {
        StockState.inStock => AppColors.green,
        StockState.low => AppColors.gold,
        StockState.outOfStock => AppColors.red,
      };

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.symmetric(horizontal: compact ? 8 : 10, vertical: 4),
      decoration: BoxDecoration(
        color: _couleur.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(50),
        border: Border.all(color: _couleur.withValues(alpha: 0.35)),
      ),
      child: Text(
        state.label,
        style: AppTextStyle.dmSans(
            size: compact ? 10 : 11, weight: FontWeight.w700, color: _couleur),
      ),
    );
  }
}

/// Badge « promotion » (§3.10).
///
/// Le pourcentage plutôt que le mot seul : « -30 % » dit tout de suite si la
/// remise vaut le déplacement.
class PromoBadge extends StatelessWidget {
  const PromoBadge({super.key, required this.savingsPct});

  final double savingsPct;

  @override
  Widget build(BuildContext context) {
    final arrondi = savingsPct.round();
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: AppColors.pink.withValues(alpha: 0.18),
        borderRadius: BorderRadius.circular(50),
        border: Border.all(color: AppColors.pink.withValues(alpha: 0.4)),
      ),
      child: Text(
        arrondi > 0 ? '🔥 -$arrondi %' : '🔥 تخفيض',
        style: AppTextStyle.dmSans(
            size: 10, weight: FontWeight.w700, color: AppColors.pink),
      ),
    );
  }
}

/// La photo d'un produit, ou un repli lisible quand il n'y en a pas.
class ProductThumb extends StatelessWidget {
  const ProductThumb({super.key, required this.product, this.size = 64});

  final Product product;
  final double size;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: SizedBox(
        width: size,
        height: size,
        child: product.hasPhoto
            ? CachedNetworkImage(
                imageUrl: Env.mediaUrl(product.photos.first),
                fit: BoxFit.cover,
                placeholder: (_, __) =>
                    const ColoredBox(color: AppColors.card2),
                errorWidget: (_, __, ___) => _repli(),
              )
            : _repli(),
      ),
    );
  }

  Widget _repli() => Container(
        color: AppColors.card2,
        alignment: Alignment.center,
        child: Text('🧴', style: TextStyle(fontSize: size * 0.4)),
      );
}

/// Bouton d'attente de réassort (§3.9).
///
/// Un produit épuisé n'est pas une impasse : le client demande à être prévenu
/// de son retour, et le voit tout de suite à l'état du bouton — une demande
/// dont rien ne dit qu'elle est partie se redemande dix fois.
class WatchButton extends StatelessWidget {
  const WatchButton({super.key, required this.watching, this.onTap});

  final bool watching;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final couleur = watching ? AppColors.green : AppColors.gold;
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: couleur.withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(50),
          border: Border.all(color: couleur.withValues(alpha: 0.4)),
        ),
        child: Text(
          watching ? '✅ باش نعيّطولك' : '🔔 عيّطلي كي يرجع',
          style: AppTextStyle.dmSans(
              size: 10, weight: FontWeight.w700, color: couleur),
        ),
      ),
    );
  }
}

/// Un produit tel que le client le voit dans la fiche du salon.
class ProductCard extends StatelessWidget {
  const ProductCard({
    super.key,
    required this.product,
    this.onTap,
    this.onWatchToggle,
  });

  final Product product;
  final VoidCallback? onTap;

  /// Fourni seulement côté client : le gérant réapprovisionne, il n'attend pas.
  final VoidCallback? onWatchToggle;

  @override
  Widget build(BuildContext context) {
    // Un produit épuisé reste visible — le client saura qu'il existe — mais
    // estompé, pour qu'il ne se déplace pas pour rien. L'estompe porte sur la
    // photo, le nom et le prix, jamais sur les badges : l'état du rayon et le
    // bouton « prévenez-moi » sont justement ce qu'il faut lire alors.
    final estompe = product.sellable ? 1.0 : 0.55;

    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: AppColors.card,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: AppColors.border),
        ),
        child: Row(children: [
          Opacity(opacity: estompe, child: ProductThumb(product: product)),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Opacity(
                  opacity: estompe,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(product.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTextStyle.dmSans(
                              size: 14, weight: FontWeight.w700)),
                      if (product.description.trim().isNotEmpty) ...[
                        const SizedBox(height: 3),
                        Text(product.description,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: AppTextStyle.dmSans(
                                size: 11, color: AppColors.sub)),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 6),
                Wrap(spacing: 6, runSpacing: 4, children: [
                  StockBadge(state: product.stockState, compact: true),
                  if (product.onPromotion)
                    PromoBadge(savingsPct: product.savingsPct),
                  if (onWatchToggle != null && product.canWatch)
                    WatchButton(
                      watching: product.watching,
                      onTap: onWatchToggle,
                    ),
                ]),
              ],
            ),
          ),
          const SizedBox(width: 10),
          // En promotion, les deux prix sont montrés : la remise ne se voit
          // que par rapport au prix de départ.
          Opacity(
            opacity: estompe,
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
              if (product.onPromotion)
                Text(formatDt(product.price),
                    style: AppTextStyle.dmSans(size: 11, color: AppColors.sub)
                        .copyWith(decoration: TextDecoration.lineThrough)),
              Text(formatDt(product.finalPrice),
                  style:
                      AppTextStyle.playfair(size: 16, color: AppColors.gold)),
            ]),
          ),
        ]),
      ),
    );
  }
}
