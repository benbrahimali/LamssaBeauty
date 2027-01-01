import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../core/env.dart';
import '../core/money.dart';
import '../data/promotion.dart';
import '../theme/app_theme.dart';

/// Une remise en cours, telle qu'un client la découvre avant d'avoir choisi
/// un salon (§3.10).
///
/// Ce que la carte doit dire sans qu'on l'ouvre : quoi, combien, et où. Une
/// promotion sans le nom du salon oblige à toucher pour savoir si elle est à
/// dix minutes ou à l'autre bout de la ville — et la plupart ne toucheront
/// pas.
class LivePromotionCard extends StatelessWidget {
  const LivePromotionCard({super.key, required this.promo, this.onTap});

  final LivePromotion promo;
  final VoidCallback? onTap;

  /// Assez haut pour la photo, le nom de l'article, les deux prix et le
  /// salon — et borné, pour que la bande horizontale garde sa hauteur quel
  /// que soit le contenu.
  static const double largeur = 168;
  static const double hauteurPhoto = 112;
  static const double hauteur = 252;

  @override
  Widget build(BuildContext context) {
    final p = promo.promotion;
    return GestureDetector(
      onTap: onTap,
      child: SizedBox(
        width: largeur,
        height: hauteur,
        child: Container(
          decoration: BoxDecoration(
            color: AppColors.card,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: AppColors.pink.withValues(alpha: 0.3)),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _visuel(p),
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      promo.articleName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyle.dmSans(
                          size: 13, weight: FontWeight.w700),
                    ),
                    const SizedBox(height: 4),
                    _prix(p),
                    const SizedBox(height: 6),
                    Row(children: [
                      const Icon(Icons.storefront_rounded,
                          size: 12, color: AppColors.sub),
                      const SizedBox(width: 4),
                      Expanded(
                        child: Text(
                          promo.salonName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTextStyle.dmSans(
                              size: 11, color: AppColors.sub),
                        ),
                      ),
                    ]),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _visuel(Promotion p) {
    final photo = promo.photo;
    return SizedBox(
      height: hauteurPhoto,
      width: double.infinity,
      child: Stack(fit: StackFit.expand, children: [
        if (photo != null && photo.isNotEmpty)
          CachedNetworkImage(
            imageUrl: Env.mediaUrl(photo),
            fit: BoxFit.cover,
            placeholder: (_, __) => const ColoredBox(color: AppColors.card2),
            errorWidget: (_, __, ___) => _repli(),
          )
        else
          _repli(),
        PositionedDirectional(
          top: 8,
          start: 8,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(
              color: AppColors.pink,
              borderRadius: BorderRadius.circular(50),
            ),
            child: Text(
              _remise(p),
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.ellipsis,
              style: AppTextStyle.dmSans(
                  size: 11, weight: FontWeight.w700, color: Colors.black),
            ),
          ),
        ),
      ]),
    );
  }

  Widget _repli() => ColoredBox(
        color: AppColors.card2,
        child: Center(
          child: Text(
            promo.promotion.target == PromotionTarget.product ? '🧴' : '✂️',
            style: const TextStyle(fontSize: 30),
          ),
        ),
      );

  /// La remise en un mot. Le pourcentage quand il est franc, sinon rien
  /// d'inventé : « -4 % » ne décide personne, le prix barré le dira mieux.
  String _remise(Promotion p) {
    final pct = p.savingsPct.round();
    if (pct > 0) return '🔥 -$pct %';
    return '🔥 تخفيض';
  }

  Widget _prix(Promotion p) {
    final base = p.basePrice;
    final finale = p.finalPrice;
    if (finale == null) {
      // Le serveur n'a pas pu joindre l'article : afficher un prix inventé
      // serait pire que de n'en afficher aucun.
      return Text(p.label,
          style: AppTextStyle.playfair(size: 15, color: AppColors.gold));
    }
    // Les deux prix sont souples : « 139,50 DT » barré de « 140 DT » dépasse
    // la largeur de la carte, et un prix à demi caché derrière des rayures
    // jaunes est pire qu'un prix tronqué.
    return Row(children: [
      Flexible(
        child: Text(
          formatDt(finale),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: AppTextStyle.playfair(size: 16, color: AppColors.gold),
        ),
      ),
      if (base != null && base > finale) ...[
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            formatDt(base),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppTextStyle.dmSans(size: 11, color: AppColors.sub)
                .copyWith(decoration: TextDecoration.lineThrough),
          ),
        ),
      ],
    ]);
  }
}
