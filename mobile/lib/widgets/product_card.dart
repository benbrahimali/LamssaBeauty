import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../core/env.dart';
import '../core/money.dart';
import '../data/product.dart';
import '../theme/app_theme.dart';

/// La pastille commune aux badges du rayon.
///
/// Les trois badges avaient la même forme recopiée trois fois, et le même
/// défaut : serrés, ils repliaient leur libellé lettre par lettre — « متو /
/// فر ». Le libellé tient désormais sur une ligne, quitte à être tronqué :
/// un mot coupé se comprend encore, un mot empilé à la verticale, non.
class TagBadge extends StatelessWidget {
  const TagBadge({
    super.key,
    required this.label,
    required this.color,
    this.compact = false,
    this.onTap,
  });

  final String label;
  final Color color;
  final bool compact;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final pastille = Container(
      padding: EdgeInsets.symmetric(
          horizontal: compact ? 8 : 10, vertical: compact ? 4 : 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(50),
        border: Border.all(color: color.withValues(alpha: 0.38)),
      ),
      child: Text(
        label,
        maxLines: 1,
        softWrap: false,
        overflow: TextOverflow.ellipsis,
        style: AppTextStyle.dmSans(
            size: compact ? 10 : 11, weight: FontWeight.w700, color: color),
      ),
    );
    if (onTap == null) return pastille;
    return GestureDetector(onTap: onTap, child: pastille);
  }
}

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
  Widget build(BuildContext context) =>
      TagBadge(label: state.label, color: _couleur, compact: compact);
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
    return TagBadge(
      label: arrondi > 0 ? '🔥 -$arrondi %' : '🔥 تخفيض',
      color: AppColors.pink,
      compact: true,
    );
  }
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
  Widget build(BuildContext context) => TagBadge(
        label: watching ? '✅ باش نعيّطولك' : '🔔 عيّطلي كي يرجع',
        color: watching ? AppColors.green : AppColors.gold,
        compact: true,
        onTap: onTap,
      );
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

/// Un produit tel que le gérant le voit dans la gestion du salon.
///
/// Tenait sur une seule ligne : photo, nom, badges, prix et trois boutons.
/// Les badges n'y recevaient qu'une soixantaine de pixels et se repliaient
/// lettre par lettre — « متو / فر », « -2 / 0 / % ». Ils ont maintenant leur
/// propre ligne, sur toute la largeur de la carte.
class ManagedProductTile extends StatelessWidget {
  const ManagedProductTile({
    super.key,
    required this.product,
    required this.menu,
    this.onSell,
    this.onStock,
  });

  final Product product;

  /// Le menu « bdel / na7i » du gérant, monté par l'écran.
  final Widget menu;
  final VoidCallback? onSell;
  final VoidCallback? onStock;

  @override
  Widget build(BuildContext context) {
    return Opacity(
      // Un produit retiré de la vente reste listé pour le gérant : lui seul
      // peut le remettre en rayon.
      opacity: product.active ? 1 : 0.5,
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: AppColors.card,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: AppColors.border),
        ),
        child: Column(children: [
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            ProductThumb(product: product, size: 54),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(product.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyle.dmSans(
                          size: 14, weight: FontWeight.w700)),
                  const SizedBox(height: 4),
                  Text('${product.stock} في المخزون',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style:
                          AppTextStyle.dmSans(size: 11, color: AppColors.sub)),
                ],
              ),
            ),
            const SizedBox(width: 8),
            // En promotion, les deux prix : la remise ne se voit que par
            // rapport au prix de départ.
            Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
              if (product.onPromotion)
                Text(formatDt(product.price),
                    style: AppTextStyle.dmSans(size: 11, color: AppColors.sub)
                        .copyWith(decoration: TextDecoration.lineThrough)),
              Text(formatDt(product.finalPrice),
                  style:
                      AppTextStyle.playfair(size: 16, color: AppColors.gold)),
            ]),
          ]),
          const SizedBox(height: 10),
          Row(children: [
            Expanded(
              child: Wrap(spacing: 6, runSpacing: 6, children: [
                StockBadge(state: product.stockState, compact: true),
                if (product.onPromotion)
                  PromoBadge(savingsPct: product.savingsPct),
                if (!product.active)
                  const TagBadge(
                      label: 'موقّف', color: AppColors.red, compact: true),
              ]),
            ),
            // Boutons resserrés : vendre, stock et le menu tiennent en bout
            // de ligne sur un téléphone ordinaire.
            if (product.sellable)
              IconButton(
                tooltip: 'بيع',
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
                onPressed: onSell,
                icon: const Icon(Icons.point_of_sale_rounded,
                    size: 18, color: AppColors.gold),
              ),
            IconButton(
              tooltip: 'المخزون',
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
              onPressed: onStock,
              icon: const Icon(Icons.inventory_2_outlined,
                  size: 18, color: AppColors.sub),
            ),
            menu,
          ]),
        ]),
      ),
    );
  }
}
