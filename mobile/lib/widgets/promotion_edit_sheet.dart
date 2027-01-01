import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/api_exception.dart';
import '../core/money.dart';
import '../core/nombres.dart';
import '../data/models.dart';
import '../data/product.dart';
import '../data/promotion.dart';
import '../data/repositories/promotion_repository.dart';
import '../theme/app_theme.dart';
import 'async_states.dart';

/// Créer une promotion sur un produit ou une prestation (§3.10).
///
/// Le gérant dit la remise d'une seule façon : un pourcentage **ou** un prix.
/// Les deux à la fois ne donnent pas le même résultat, et personne ne saurait
/// lequel le client paie.
class PromotionEditSheet extends StatefulWidget {
  const PromotionEditSheet({
    super.key,
    required this.salonId,
    required this.products,
    required this.services,
  });

  final String salonId;
  final List<Product> products;
  final List<ServiceItem> services;

  /// Renvoie true si une promotion a été créée.
  static Future<bool> show(
    BuildContext context, {
    required String salonId,
    required List<Product> products,
    required List<ServiceItem> services,
  }) async {
    final cree = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => PromotionEditSheet(
        salonId: salonId,
        products: products,
        services: services,
      ),
    );
    return cree == true;
  }

  @override
  State<PromotionEditSheet> createState() => _PromotionEditSheetState();
}

class _PromotionEditSheetState extends State<PromotionEditSheet> {
  final _valeur = TextEditingController();

  late PromotionTarget _target =
      widget.products.isNotEmpty ? PromotionTarget.product : PromotionTarget.service;
  String? _cibleId;

  /// Remise dite en pourcentage, ou en prix promis.
  bool _enPourcentage = true;

  late DateTime _debut = DateTime.now();
  late DateTime _fin = DateTime.now().add(const Duration(days: 7));

  /// Prévenir les clients déjà venus au salon. Coché par défaut : une remise
  /// se fait pour qu'elle se sache. Décochable, pour écouler un fond de rayon
  /// sans réveiller tout le fichier client.
  bool _annoncer = true;
  bool _saving = false;

  /// Vrai dès la première tentative : les erreurs n'apparaissent qu'ensuite.
  bool _tente = false;

  /// Pourquoi la cible ne convient pas, ou `null`.
  String? get _erreurCible {
    if (_choix.isEmpty) {
      return _target == PromotionTarget.product
          ? 'زيد منتج قبل ما تعمل عرض عليه'
          : 'زيد خدمة قبل ما تعمل عرض عليها';
    }
    return _cibleId == null ? 'اختار المنتج ولا الخدمة' : null;
  }

  /// Pourquoi la remise ne convient pas, ou `null`.
  ///
  /// Le message dit la borne franchie, et non « valeur invalide » : une remise
  /// refusée sans raison se retente à l'identique.
  String? get _erreurValeur {
    final brut = _valeur.text.trim();
    if (brut.isEmpty) {
      return _enPourcentage ? 'اكتب نسبة التخفيض' : 'اكتب ثمن العرض';
    }
    final saisie = lireMontant(brut);
    if (saisie == null) return 'اكتب رقم صحيح';
    if (_enPourcentage) {
      if (saisie <= 0) return 'النسبة لازم تكون أكبر من صفر';
      if (saisie > 90) return 'أقصى تخفيض 90%';
      return null;
    }
    final base = _prixCible;
    if (saisie < 0) return 'الثمن ما ينجمش يكون بالسالب';
    if (base != null && saisie >= base) {
      return 'ثمن العرض لازم يكون أرخص من ${formatDt(base)}';
    }
    return null;
  }

  @override
  void initState() {
    super.initState();
    _cibleId = _choix.isEmpty ? null : _choix.first.$1;
  }

  @override
  void dispose() {
    _valeur.dispose();
    super.dispose();
  }

  /// Les articles proposés : identifiant, nom, prix.
  List<(String, String, double)> get _choix => _target == PromotionTarget.product
      ? [for (final p in widget.products) (p.id, p.title, p.price)]
      : [
          for (final s in widget.services)
            (s.id, s.nameAr.trim().isNotEmpty ? s.nameAr : s.name, s.price)
        ];

  double? get _prixCible {
    final choisi = _choix.where((c) => c.$1 == _cibleId).firstOrNull;
    return choisi?.$3;
  }

  /// Ce que le client paiera, pour que le gérant le voie avant de valider.
  double? get _apercu {
    final base = _prixCible;
    final saisie = lireMontant(_valeur.text);
    if (base == null || saisie == null) return null;
    if (_enPourcentage) {
      if (saisie <= 0 || saisie > 90) return null;
      return double.parse((base * (100 - saisie) / 100).toStringAsFixed(2));
    }
    if (saisie < 0 || saisie >= base) return null;
    return saisie;
  }

  Future<void> _creer() async {
    // Comme pour la fiche produit : le bouton reste actif, et l'appui fait
    // apparaître ce qui manque sous le champ concerné. Un bandeau qui s'efface
    // en trois secondes, derrière le clavier, ne se lit pas.
    setState(() => _tente = true);
    if (_erreurCible != null || _erreurValeur != null) return;

    final saisie = lireMontant(_valeur.text)!;

    setState(() => _saving = true);
    try {
      await context.read<PromotionRepository>().create(
            widget.salonId,
            target: _target,
            targetId: _cibleId!,
            startsAt: _debut,
            endsAt: _fin,
            discountPct: _enPourcentage ? saisie : null,
            promoPrice: _enPourcentage ? null : saisie,
            announce: _annoncer,
          );
    } on ApiException catch (e) {
      // Chevauchement avec une autre promotion, par exemple : le serveur
      // explique pourquoi.
      if (!mounted) return;
      setState(() => _saving = false);
      showAppSnack(context, e.message);
      return;
    }
    if (!mounted) return;
    Navigator.of(context).pop(true);
    showAppSnack(context, 'العرض تعمل 🔥', success: true);
  }

  Future<void> _choisirPeriode() async {
    final maintenant = DateTime.now();
    final choisi = await showDateRangePicker(
      context: context,
      firstDate: DateTime(maintenant.year, maintenant.month, maintenant.day),
      lastDate: maintenant.add(const Duration(days: 365)),
      initialDateRange: DateTimeRange(start: _debut, end: _fin),
      helpText: 'مدّة العرض',
      builder: (context, child) => Theme(
        data: Theme.of(context).copyWith(
          colorScheme: const ColorScheme.dark(
            primary: AppColors.gold,
            onPrimary: Colors.black,
            surface: AppColors.card,
            onSurface: AppColors.text,
          ),
        ),
        child: child!,
      ),
    );
    if (choisi == null || !mounted) return;
    setState(() {
      _debut = choisi.start;
      // Jusqu'à la fin du dernier jour : sinon une promotion « au 7 » se
      // couperait à minuit le 6 au soir.
      _fin = DateTime(choisi.end.year, choisi.end.month, choisi.end.day, 23, 59);
    });
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: Container(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 28),
        constraints:
            BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.9),
        decoration: const BoxDecoration(
          color: AppColors.card,
          borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
        ),
        child: SingleChildScrollView(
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
            Text('عرض جديد', style: AppTextStyle.playfair(size: 20)),
            const SizedBox(height: 18),
            _typeCible(),
            const SizedBox(height: 12),
            _listeCibles(),
            if (_tente && _erreurCible != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: Text(_erreurCible!,
                      style: AppTextStyle.dmSans(size: 12, color: AppColors.red)),
                ),
              ),
            const SizedBox(height: 16),
            _formeRemise(),
            const SizedBox(height: 12),
            TextField(
              controller: _valeur,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              inputFormatters: [montantFormatter],
              onChanged: (_) => setState(() {}),
              style: AppTextStyle.dmSans(),
              decoration: _deco(
                _enPourcentage ? 'نسبة التخفيض (%)' : 'ثمن العرض (DT)',
                requis: true,
                erreur: _tente ? _erreurValeur : null,
              ),
            ),
            const SizedBox(height: 12),
            _periode(),
            const SizedBox(height: 14),
            _apercuPrix(),
            const SizedBox(height: 14),
            _annonce(),
            const SizedBox(height: 18),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                onPressed: _saving ? null : _creer,
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.gold,
                  foregroundColor: Colors.black,
                  minimumSize: const Size.fromHeight(50),
                  shape:
                      RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                ),
                child: _saving
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: Colors.black),
                      )
                    : Text('اعمل العرض',
                        style: AppTextStyle.dmSans(
                            color: Colors.black, weight: FontWeight.w700)),
              ),
            ),
          ]),
        ),
      ),
    );
  }

  Widget _typeCible() {
    return Row(children: [
      for (final (cible, label) in const [
        (PromotionTarget.product, '🧴 منتج'),
        (PromotionTarget.service, '✂️ خدمة'),
      ])
        Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: GestureDetector(
              onTap: () => setState(() {
                _target = cible;
                _cibleId = _choix.isEmpty ? null : _choix.first.$1;
              }),
              child: Container(
                padding: const EdgeInsets.symmetric(vertical: 11),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: _target == cible
                      ? AppColors.gold.withValues(alpha: 0.15)
                      : AppColors.card2,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                      color: _target == cible ? AppColors.gold : AppColors.border),
                ),
                child: Text(label,
                    style: AppTextStyle.dmSans(
                      size: 13,
                      weight:
                          _target == cible ? FontWeight.w700 : FontWeight.w400,
                      color: _target == cible ? AppColors.gold : AppColors.sub,
                    )),
              ),
            ),
          ),
        ),
    ]);
  }

  Widget _listeCibles() {
    if (_choix.isEmpty) {
      return Text(
        _target == PromotionTarget.product
            ? 'ما عندكش منتجات'
            : 'ما عندكش خدمات',
        style: AppTextStyle.dmSans(size: 12, color: AppColors.sub),
      );
    }
    return ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: 150),
      child: SingleChildScrollView(
        child: Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final (id, nom, prix) in _choix)
              GestureDetector(
                onTap: () => setState(() => _cibleId = id),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: _cibleId == id
                        ? AppColors.gold.withValues(alpha: 0.15)
                        : AppColors.card2,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                        color: _cibleId == id ? AppColors.gold : AppColors.border),
                  ),
                  child: Text('$nom · ${formatDt(prix)}',
                      style: AppTextStyle.dmSans(
                        size: 12,
                        weight:
                            _cibleId == id ? FontWeight.w700 : FontWeight.w400,
                        color: _cibleId == id ? AppColors.gold : AppColors.text,
                      )),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _formeRemise() {
    return Row(children: [
      for (final (pourcentage, label) in const [
        (true, 'نسبة %'),
        (false, 'ثمن مباشر'),
      ])
        Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: GestureDetector(
              onTap: () => setState(() {
                _enPourcentage = pourcentage;
                _valeur.clear();
              }),
              child: Container(
                padding: const EdgeInsets.symmetric(vertical: 10),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: _enPourcentage == pourcentage
                      ? AppColors.pink.withValues(alpha: 0.15)
                      : AppColors.card2,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                      color: _enPourcentage == pourcentage
                          ? AppColors.pink
                          : AppColors.border),
                ),
                child: Text(label,
                    style: AppTextStyle.dmSans(
                      size: 12,
                      color: _enPourcentage == pourcentage
                          ? AppColors.pink
                          : AppColors.sub,
                    )),
              ),
            ),
          ),
        ),
    ]);
  }

  Widget _periode() {
    String jour(DateTime d) =>
        '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}';
    return GestureDetector(
      onTap: _choisirPeriode,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
        decoration: BoxDecoration(
          color: AppColors.card2,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Row(children: [
          const Icon(Icons.edit_calendar_rounded, size: 18, color: AppColors.gold),
          const SizedBox(width: 10),
          Expanded(
            child: Text('${jour(_debut)} → ${jour(_fin)}',
                style: AppTextStyle.dmSans(size: 13, weight: FontWeight.w600)),
          ),
        ]),
      ),
    );
  }

  /// Prévenir les clients, ou non (§3.7).
  ///
  /// L'annonce part quand la remise commence, pas à la création : une promotion
  /// programmée pour vendredi n'envoie rien aujourd'hui.
  Widget _annonce() {
    return GestureDetector(
      onTap: () => setState(() => _annoncer = !_annoncer),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: AppColors.card2,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Row(children: [
          Icon(
            _annoncer
                ? Icons.check_box_rounded
                : Icons.check_box_outline_blank_rounded,
            size: 20,
            color: _annoncer ? AppColors.gold : AppColors.sub,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('🔔 عرّف الزبائن',
                    style:
                        AppTextStyle.dmSans(size: 13, weight: FontWeight.w600)),
                const SizedBox(height: 2),
                Text('الزبائن اللي جاو للصالون يوصلهم إشعار كي يبدا العرض',
                    style: AppTextStyle.dmSans(size: 11, color: AppColors.sub)),
              ],
            ),
          ),
        ]),
      ),
    );
  }

  Widget _apercuPrix() {
    final base = _prixCible;
    final apres = _apercu;
    if (base == null) return const SizedBox.shrink();
    if (apres == null) {
      return Text(
        _enPourcentage
            ? 'اكتب نسبة بين 1 و 90'
            : 'الثمن لازم يكون أقل من ${formatDt(base)}',
        style: AppTextStyle.dmSans(size: 12, color: AppColors.sub),
      );
    }
    return Row(mainAxisAlignment: MainAxisAlignment.center, children: [
      Text(formatDt(base),
          style: AppTextStyle.dmSans(size: 13, color: AppColors.sub)
              .copyWith(decoration: TextDecoration.lineThrough)),
      const SizedBox(width: 10),
      const Icon(Icons.arrow_back_rounded, size: 16, color: AppColors.sub),
      const SizedBox(width: 10),
      Text(formatDt(apres),
          style: AppTextStyle.playfair(size: 22, color: AppColors.gold)),
    ]);
  }

  /// Même forme que la fiche produit : un libellé qui reste, et l'erreur sous
  /// le champ plutôt qu'un bandeau qui s'efface.
  InputDecoration _deco(
    String libelle, {
    String? hint,
    bool requis = false,
    String? erreur,
  }) =>
      InputDecoration(
        label: Text.rich(TextSpan(children: [
          TextSpan(text: libelle),
          if (requis)
            TextSpan(
              text: ' *',
              style: AppTextStyle.dmSans(size: 13, color: AppColors.gold),
            ),
        ])),
        labelStyle: AppTextStyle.dmSans(size: 13, color: AppColors.sub),
        floatingLabelBehavior: FloatingLabelBehavior.always,
        hintText: hint,
        hintStyle: AppTextStyle.dmSans(size: 13, color: AppColors.sub),
        errorText: erreur,
        errorStyle: AppTextStyle.dmSans(size: 12, color: AppColors.red),
        filled: true,
        fillColor: AppColors.card2,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide.none,
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide.none,
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: const BorderSide(color: AppColors.red),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: const BorderSide(color: AppColors.red),
        ),
      );
}
