import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';

import '../core/api_exception.dart';
import '../core/env.dart';
import '../data/product.dart';
import '../data/repositories/product_repository.dart';
import '../theme/app_theme.dart';
import 'async_states.dart';

/// Créer ou corriger une fiche produit (§3.9).
///
/// Le stock n'y figure pas : il ne change que par un mouvement, pour qu'un
/// écart de rayon reste explicable. Seul le stock de départ se saisit ici, à
/// la création.
class ProductEditSheet extends StatefulWidget {
  const ProductEditSheet({super.key, required this.salonId, this.product});

  final String salonId;

  /// Null pour une création.
  final Product? product;

  /// Renvoie true si quelque chose a été enregistré.
  static Future<bool> show(
    BuildContext context, {
    required String salonId,
    Product? product,
  }) async {
    final change = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => ProductEditSheet(salonId: salonId, product: product),
    );
    return change == true;
  }

  @override
  State<ProductEditSheet> createState() => _ProductEditSheetState();
}

class _ProductEditSheetState extends State<ProductEditSheet> {
  late final _nom = TextEditingController(text: widget.product?.name ?? '');
  late final _nomAr = TextEditingController(text: widget.product?.nameAr ?? '');
  late final _description =
      TextEditingController(text: widget.product?.description ?? '');
  late final _prix =
      TextEditingController(text: _montant(widget.product?.price));
  late final _seuil = TextEditingController(
      text: (widget.product?.lowStockThreshold ?? 0).toString());
  final _stockInitial = TextEditingController(text: '0');

  late Product? _produit = widget.product;
  bool _saving = false;
  bool _uploading = false;

  bool get _creation => widget.product == null;

  ProductRepository get _repo => context.read<ProductRepository>();

  static String _montant(double? v) {
    if (v == null) return '';
    return v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(2);
  }

  @override
  void dispose() {
    for (final c in [
      _nom,
      _nomAr,
      _description,
      _prix,
      _seuil,
      _stockInitial
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _enregistrer() async {
    final nom = _nom.text.trim();
    final prix = double.tryParse(_prix.text.replaceAll(',', '.'));
    if (nom.length < 2 || prix == null || prix <= 0) {
      showAppSnack(context, 'اكتب الاسم والثمن');
      return;
    }

    setState(() => _saving = true);
    try {
      if (_creation) {
        await _repo.create(
          widget.salonId,
          name: nom,
          nameAr: _nomAr.text.trim(),
          description: _description.text.trim(),
          price: prix,
          stock: int.tryParse(_stockInitial.text.trim()) ?? 0,
          lowStockThreshold: int.tryParse(_seuil.text.trim()) ?? 0,
        );
      } else {
        await _repo.update(
          _produit!.id,
          name: nom,
          nameAr: _nomAr.text.trim(),
          description: _description.text.trim(),
          price: prix,
          lowStockThreshold: int.tryParse(_seuil.text.trim()) ?? 0,
        );
      }
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      showAppSnack(context, e.message);
      return;
    }
    if (!mounted) return;
    Navigator.of(context).pop(true);
    showAppSnack(context, _creation ? 'المنتج تزاد ✅' : 'تبدّل المنتج ✅',
        success: true);
  }

  Future<void> _ajouterPhoto(ImageSource source) async {
    final picked = await ImagePicker().pickImage(
      source: source,
      // Assez pour une vitrine, sans envoyer 8 Mo en 3G.
      maxWidth: 1400,
      imageQuality: 85,
    );
    if (picked == null || !mounted) return;

    setState(() => _uploading = true);
    try {
      final maj = await _repo.uploadPhoto(_produit!.id, File(picked.path));
      if (mounted) setState(() => _produit = maj);
    } on ApiException catch (e) {
      if (mounted) showAppSnack(context, e.message);
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  Future<void> _retirerPhoto(String url) async {
    try {
      final maj = await _repo.removePhoto(_produit!.id, url);
      if (mounted) setState(() => _produit = maj);
    } on ApiException catch (e) {
      if (mounted) showAppSnack(context, e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding:
          EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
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
            Text(_creation ? 'منتج جديد' : 'تبديل المنتج',
                style: AppTextStyle.playfair(size: 20)),
            const SizedBox(height: 18),
            TextField(
              controller: _nom,
              style: AppTextStyle.dmSans(),
              decoration: _deco('الاسم (مثلا : Shampoing argan)'),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _nomAr,
              style: AppTextStyle.dmSans(),
              decoration: _deco('الاسم بالعربي (اختياري)'),
            ),
            const SizedBox(height: 10),
            Row(children: [
              Expanded(
                child: TextField(
                  controller: _prix,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  inputFormatters: [
                    FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))
                  ],
                  style: AppTextStyle.dmSans(),
                  decoration: _deco('الثمن (DT)'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: TextField(
                  controller: _seuil,
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  style: AppTextStyle.dmSans(),
                  decoration: _deco('نبّهني كي يوصل لـ'),
                ),
              ),
            ]),
            if (_creation) ...[
              const SizedBox(height: 10),
              TextField(
                controller: _stockInitial,
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                style: AppTextStyle.dmSans(),
                decoration: _deco('الكمية الموجودة توّا'),
              ),
            ],
            const SizedBox(height: 10),
            TextField(
              controller: _description,
              maxLines: 2,
              style: AppTextStyle.dmSans(),
              decoration: _deco('وصف قصير (اختياري)'),
            ),
            if (!_creation) ...[
              const SizedBox(height: 18),
              _photos(),
            ],
            const SizedBox(height: 20),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                onPressed: _saving ? null : _enregistrer,
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.gold,
                  foregroundColor: Colors.black,
                  minimumSize: const Size.fromHeight(50),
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
                    : Text('سجّل',
                        style: AppTextStyle.dmSans(
                            color: Colors.black, weight: FontWeight.w700)),
              ),
            ),
          ]),
        ),
      ),
    );
  }

  Widget _photos() {
    final photos = _produit?.photos ?? const <String>[];
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.card2,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('📸 التصاور', style: AppTextStyle.dmSans(weight: FontWeight.w700)),
        const SizedBox(height: 10),
        if (photos.isEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Text('بلا تصويرة، المنتج ما يبانش في الواجهة',
                style: AppTextStyle.dmSans(size: 12, color: AppColors.sub)),
          )
        else
          SizedBox(
            height: 80,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: photos.length,
              separatorBuilder: (_, __) => const SizedBox(width: 8),
              itemBuilder: (_, i) => Stack(children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: CachedNetworkImage(
                    imageUrl: Env.mediaUrl(photos[i]),
                    width: 80,
                    height: 80,
                    fit: BoxFit.cover,
                    placeholder: (_, __) =>
                        const ColoredBox(color: AppColors.card),
                    errorWidget: (_, __, ___) => const Icon(
                        Icons.broken_image_outlined,
                        color: AppColors.sub),
                  ),
                ),
                PositionedDirectional(
                  top: 0,
                  end: 0,
                  child: GestureDetector(
                    onTap: () => _retirerPhoto(photos[i]),
                    child: Container(
                      padding: const EdgeInsets.all(3),
                      decoration: const BoxDecoration(
                        color: Colors.black54,
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(Icons.close_rounded,
                          size: 14, color: Colors.white),
                    ),
                  ),
                ),
              ]),
            ),
          ),
        if (_uploading)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 8),
            child: LinearProgressIndicator(
                color: AppColors.gold, backgroundColor: AppColors.card),
          ),
        const SizedBox(height: 8),
        Row(children: [
          Expanded(
            child: OutlinedButton.icon(
              onPressed:
                  _uploading ? null : () => _ajouterPhoto(ImageSource.camera),
              icon: const Icon(Icons.photo_camera_rounded, size: 16),
              label: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text('صوّر', style: AppTextStyle.dmSans(size: 12)),
              ),
              style: OutlinedButton.styleFrom(
                foregroundColor: AppColors.text,
                side: const BorderSide(color: AppColors.border),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: OutlinedButton.icon(
              onPressed:
                  _uploading ? null : () => _ajouterPhoto(ImageSource.gallery),
              icon: const Icon(Icons.photo_library_rounded, size: 16),
              label: FittedBox(
                fit: BoxFit.scaleDown,
                child:
                    Text('من الغاليري', style: AppTextStyle.dmSans(size: 12)),
              ),
              style: OutlinedButton.styleFrom(
                foregroundColor: AppColors.text,
                side: const BorderSide(color: AppColors.border),
              ),
            ),
          ),
        ]),
      ]),
    );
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
