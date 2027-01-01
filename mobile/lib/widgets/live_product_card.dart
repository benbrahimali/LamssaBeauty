import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../core/env.dart';
import '../core/money.dart';
import '../data/product.dart';
import '../theme/app_theme.dart';

/// Un produit en vente, tel qu'un client le découvre avant d'avoir choisi un
/// salon (§3.9).
///
/// Jumelle de `LivePromotionCard`, et délibérément : les deux bandes se
/// suivent à l'accueil, et deux gabarits différents donneraient l'impression
/// de deux applications cousues ensemble. Mêmes dimensions, même hiérarchie —
/// quoi, combien, où.
///
/// Ce qui change, c'est le ton. Pas de prix barré ni de badge rose : un
/// produit sans remise n'a rien à crier. Il dit ce qu'il est, son prix, et
/// d'où il vient.
class LiveProductCard extends StatelessWidget {
  const LiveProductCard({super.key, required this.article, this.onTap});

  final LiveProduct article;
  final VoidCallback? onTap;

  /// Identiques à celles de la carte promotion : les deux bandes doivent
  /// s'aligner à l'œil quand on fait défiler l'accueil.
  static const double largeur = 168;
  static const double hauteurPhoto = 112;
  static const double hauteur = 252;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: SizedBox(
        width: largeur,
        height: hauteur,
        child: Container(
          decoration: BoxDecoration(
            color: AppColors.card,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: AppColors.border),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _visuel(),
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      article.nom,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyle.dmSans(
                          size: 13, weight: FontWeight.w700),
                    ),
                    const SizedBox(height: 4),
                    _prix(),
                    const SizedBox(height: 6),
                    Row(children: [
                      const Icon(Icons.storefront_rounded,
                          size: 12, color: AppColors.sub),
                      const SizedBox(width: 4),
                      Expanded(
                        child: Text(
                          article.salonName,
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

  Widget _visuel() {
    final photo = article.photo;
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
        if (article.product.stockState == StockState.low)
          PositionedDirectional(
            top: 8,
            start: 8,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: AppColors.gold,
                borderRadius: BorderRadius.circular(50),
              ),
              // Dire qu'il en reste peu sans dire combien : le chiffre exact
              // ne regarde que le salon, et « 2 » se lit comme une pénurie
              // alors que c'est parfois son rythme normal.
              child: Text(
                '⏳ آخر قطع',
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

  Widget _repli() => const ColoredBox(
        color: AppColors.card2,
        child: Center(child: Text('🧴', style: TextStyle(fontSize: 30))),
      );

  /// Un seul prix, et souple.
  ///
  /// Souple parce qu'un article à « 139,50 DT » dépasse la largeur de la
  /// carte dès que la police grossit : c'est exactement ce qui avait fait
  /// déborder la carte promotion de 6,3 px.
  Widget _prix() => Row(children: [
        Flexible(
          child: Text(
            formatDt(article.product.price),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppTextStyle.playfair(size: 16, color: AppColors.gold),
          ),
        ),
      ]);
}
