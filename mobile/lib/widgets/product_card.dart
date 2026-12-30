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
                placeholder: (_, __) => const ColoredBox(color: AppColors.card2),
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
  const ProductCard({super.key, required this.product, this.onTap});

  final Product product;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    // Un produit épuisé reste visible — le client saura qu'il existe — mais
    // grisé, pour qu'il ne se déplace pas pour rien.
    final epuise = !product.sellable;

    return GestureDetector(
      onTap: onTap,
      child: Opacity(
        opacity: epuise ? 0.55 : 1,
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: AppColors.card,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: AppColors.border),
          ),
          child: Row(children: [
            ProductThumb(product: product),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(product.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyle.dmSans(size: 14, weight: FontWeight.w700)),
                  if (product.description.trim().isNotEmpty) ...[
                    const SizedBox(height: 3),
                    Text(product.description,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: AppTextStyle.dmSans(size: 11, color: AppColors.sub)),
                  ],
                  const SizedBox(height: 6),
                  StockBadge(state: product.stockState, compact: true),
                ],
              ),
            ),
            const SizedBox(width: 10),
            Text(formatDt(product.price),
                style: AppTextStyle.playfair(size: 16, color: AppColors.gold)),
          ]),
        ),
      ),
    );
  }
}
