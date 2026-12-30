import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../core/api_exception.dart';
import '../data/product.dart';
import '../data/repositories/product_repository.dart';
import '../theme/app_theme.dart';
import 'async_states.dart';
import 'product_card.dart';

/// Entrées et sorties de stock d'un produit (§3.9).
///
/// Chaque variation porte sa raison : sans elle, un stock qui baisse ne
/// distingue plus une vente d'une casse, et l'écart de fin de mois reste
/// inexplicable.
class StockSheet extends StatefulWidget {
  const StockSheet({super.key, required this.product});

  final Product product;

  /// Le stock peut bouger plusieurs fois avant la fermeture : l'appelant
  /// recharge sa liste au retour plutôt que de suivre chaque mouvement.
  static Future<void> show(BuildContext context, Product product) =>
      showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        builder: (_) => StockSheet(product: product),
      );

  @override
  State<StockSheet> createState() => _StockSheetState();
}

class _StockSheetState extends State<StockSheet> {
  final _quantite = TextEditingController(text: '1');
  final _note = TextEditingController();
  StockReason _raison = StockReason.restock;

  late Product _produit = widget.product;
  List<StockMovement> _mouvements = const [];
  bool _saving = false;

  ProductRepository get _repo => context.read<ProductRepository>();

  /// Une entrée pour un réapprovisionnement, une sortie pour une perte. Pour
  /// un inventaire, le gérant choisit le sens lui-même.
  bool get _entree => _raison == StockReason.restock;

  @override
  void initState() {
    super.initState();
    _chargerHistorique();
  }

  @override
  void dispose() {
    _quantite.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _chargerHistorique() async {
    try {
      final lignes = await _repo.movements(_produit.id);
      if (mounted) setState(() => _mouvements = lignes);
    } on ApiException {
      // L'historique est un confort : son échec ne doit pas empêcher de
      // corriger le stock.
    }
  }

  Future<void> _appliquer({int? signe}) async {
    final quantite = int.tryParse(_quantite.text.trim()) ?? 0;
    if (quantite <= 0) {
      showAppSnack(context, 'اكتب كمية أكبر من صفر');
      return;
    }

    setState(() => _saving = true);
    try {
      final maj = await _repo.adjustStock(
        _produit.id,
        delta: quantite * (signe ?? (_entree ? 1 : -1)),
        reason: _raison,
        note: _note.text.trim(),
      );
      if (!mounted) return;
      setState(() {
        _produit = maj;
        _note.clear();
      });
      await _chargerHistorique();
    } on ApiException catch (e) {
      // Stock insuffisant, par exemple : le serveur explique pourquoi.
      if (mounted) showAppSnack(context, e.message);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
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
          Text('📦 المخزون', style: AppTextStyle.playfair(size: 20)),
          const SizedBox(height: 4),
          Text(_produit.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTextStyle.dmSans(size: 12, color: AppColors.sub)),
          const SizedBox(height: 14),
          Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            Text('${_produit.stock}',
                style: AppTextStyle.playfair(size: 34, color: AppColors.gold)),
            const SizedBox(width: 12),
            StockBadge(state: _produit.stockState),
          ]),
          const SizedBox(height: 16),
          Flexible(
            child: SingleChildScrollView(
              child: Column(children: [
                _raisons(),
                const SizedBox(height: 12),
                _saisie(),
                const SizedBox(height: 18),
                _historique(),
              ]),
            ),
          ),
        ]),
      ),
    );
  }

  Widget _raisons() {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final raison in StockReason.values)
          if (raison != StockReason.sale)
            GestureDetector(
              onTap: () => setState(() => _raison = raison),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: _raison == raison
                      ? AppColors.gold.withValues(alpha: 0.15)
                      : AppColors.card2,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                      color: _raison == raison ? AppColors.gold : AppColors.border),
                ),
                child: Text(raison.label,
                    style: AppTextStyle.dmSans(
                      size: 12,
                      weight:
                          _raison == raison ? FontWeight.w700 : FontWeight.w400,
                      color: _raison == raison ? AppColors.gold : AppColors.sub,
                    )),
              ),
            ),
      ],
    );
  }

  Widget _saisie() {
    return Column(children: [
      Row(children: [
        Expanded(
          child: TextField(
            controller: _quantite,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            style: AppTextStyle.dmSans(),
            decoration: _deco('الكمية'),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          flex: 2,
          child: TextField(
            controller: _note,
            style: AppTextStyle.dmSans(),
            decoration: _deco('ملاحظة (اختياري)'),
          ),
        ),
      ]),
      const SizedBox(height: 12),
      if (_raison == StockReason.correction)
        // L'inventaire peut corriger dans les deux sens : c'est le rayon qui
        // fait foi, pas le chiffre de l'app.
        Row(children: [
          Expanded(child: _bouton('زيد', AppColors.green, () => _appliquer(signe: 1))),
          const SizedBox(width: 10),
          Expanded(child: _bouton('نقّص', AppColors.red, () => _appliquer(signe: -1))),
        ])
      else
        SizedBox(
          width: double.infinity,
          child: _bouton(
            _entree ? 'زيد للمخزون' : 'نحّي من المخزون',
            _entree ? AppColors.gold : AppColors.red,
            _appliquer,
          ),
        ),
    ]);
  }

  Widget _bouton(String label, Color couleur, VoidCallback onTap) {
    return ElevatedButton(
      onPressed: _saving ? null : onTap,
      style: ElevatedButton.styleFrom(
        backgroundColor: couleur,
        foregroundColor: Colors.black,
        minimumSize: const Size.fromHeight(48),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      ),
      child: _saving
          ? const SizedBox(
              width: 18,
              height: 18,
              child:
                  CircularProgressIndicator(strokeWidth: 2, color: Colors.black),
            )
          : Text(label,
              style: AppTextStyle.dmSans(
                  color: Colors.black, weight: FontWeight.w700)),
    );
  }

  Widget _historique() {
    if (_mouvements.isEmpty) return const SizedBox.shrink();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('آخر الحركات',
          style: AppTextStyle.dmSans(size: 12, color: AppColors.sub)),
      const SizedBox(height: 8),
      for (final m in _mouvements.take(12))
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Row(children: [
            Icon(m.isEntry ? Icons.south_west_rounded : Icons.north_east_rounded,
                size: 14, color: m.isEntry ? AppColors.green : AppColors.red),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                m.note.trim().isEmpty ? m.reason.label : '${m.reason.label} · ${m.note}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTextStyle.dmSans(size: 12),
              ),
            ),
            Text(
              '${m.isEntry ? '+' : ''}${m.delta} → ${m.stockAfter}',
              style: AppTextStyle.dmSans(
                  size: 12,
                  weight: FontWeight.w700,
                  color: m.isEntry ? AppColors.green : AppColors.red),
            ),
          ]),
        ),
    ]);
  }

  InputDecoration _deco(String hint) => InputDecoration(
        hintText: hint,
        hintStyle: AppTextStyle.dmSans(size: 13, color: AppColors.sub),
        filled: true,
        fillColor: AppColors.card2,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide.none,
        ),
      );
}
