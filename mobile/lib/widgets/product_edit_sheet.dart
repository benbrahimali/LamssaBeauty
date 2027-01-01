import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';

import '../core/api_exception.dart';
import '../core/env.dart';
import '../core/nombres.dart';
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

  /// Photos choisies avant que le produit existe.
  ///
  /// À la création il n'y a pas encore d'identifiant à qui envoyer un fichier.
  /// Le bloc photos était donc simplement caché, et le gérant se retrouvait
  /// avec une fiche sans image qu'il fallait rouvrir pour l'illustrer —
  /// autant dire jamais. Les fichiers attendent ici, puis partent dès que le
  /// serveur a rendu l'identifiant du produit.
  final List<File> _enAttente = [];

  /// Le serveur refuse au-delà ; autant le dire avant d'envoyer.
  static const int _maxPhotos = 5;

  /// Vrai dès la première tentative d'enregistrement.
  ///
  /// Les erreurs n'apparaissent qu'après : un formulaire qui proteste avant
  /// qu'on ait tapé quoi que ce soit se fait ignorer, et c'est justement ce
  /// qu'on cherche à éviter ici.
  bool _tente = false;

  @override
  void initState() {
    super.initState();
    // Repeindre à chaque frappe : une fois l'erreur affichée, elle doit
    // disparaître dès que la saisie devient correcte, sans attendre un
    // second appui sur « سجّل ».
    for (final c in [_nom, _prix]) {
      c.addListener(_surSaisie);
    }
  }

  void _surSaisie() {
    if (_tente && mounted) setState(() {});
  }

  /// Ce qui manque dans le nom, ou `null`.
  String? get _erreurNom =>
      _nom.text.trim().length < 2 ? 'الاسم لازم على الأقل حرفين' : null;

  /// Ce qui cloche dans le prix, ou `null`.
  String? get _erreurPrix {
    final brut = _prix.text.trim();
    if (brut.isEmpty) return 'الثمن ضروري';
    final valeur = lireMontant(brut);
    if (valeur == null) return 'اكتب ثمن بالأرقام';
    if (valeur <= 0) return 'الثمن لازم يكون أكبر من صفر';
    return null;
  }

  bool get _creation => widget.product == null;

  ProductRepository get _repo => context.read<ProductRepository>();

  static String _montant(double? v) {
    if (v == null) return '';
    return v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(2);
  }

  @override
  void dispose() {
    for (final c in [_nom, _prix]) {
      c.removeListener(_surSaisie);
    }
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
    // Le bouton reste actif même quand le formulaire est incomplet : un bouton
    // grisé ne dit pas ce qui manque, et c'est précisément le silence qu'on
    // corrige ici. L'appui révèle l'erreur, sous le champ fautif.
    setState(() => _tente = true);
    if (_erreurNom != null || _erreurPrix != null) return;

    final nom = _nom.text.trim();
    final prix = lireMontant(_prix.text)!;

    setState(() => _saving = true);
    try {
      if (_creation) {
        final cree = await _repo.create(
          widget.salonId,
          name: nom,
          nameAr: _nomAr.text.trim(),
          description: _description.text.trim(),
          price: prix,
          stock: lireEntier(_stockInitial.text) ?? 0,
          lowStockThreshold: lireEntier(_seuil.text) ?? 0,
        );
        final perdues = await _televerserEnAttente(cree.id);
        if (!mounted) return;
        if (perdues > 0) {
          // La fiche est créée : la refuser maintenant ferait perdre la
          // saisie. On la garde et on dit franchement ce qui manque.
          Navigator.of(context).pop(true);
          showAppSnack(context,
              'المنتج تزاد ✅ أما $perdues تصويرة ما تبعثتش — زيدها من التبديل');
          return;
        }
      } else {
        await _repo.update(
          _produit!.id,
          name: nom,
          nameAr: _nomAr.text.trim(),
          description: _description.text.trim(),
          price: prix,
          lowStockThreshold: lireEntier(_seuil.text) ?? 0,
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

  /// Envoie les photos mises de côté. Renvoie le nombre de refusées.
  Future<int> _televerserEnAttente(String productId) async {
    var perdues = 0;
    for (final fichier in _enAttente) {
      try {
        await _repo.uploadPhoto(productId, fichier);
      } on ApiException {
        perdues++;
      }
    }
    return perdues;
  }

  Future<void> _ajouterPhoto(ImageSource source) async {
    final picked = await ImagePicker().pickImage(
      source: source,
      // Assez pour une vitrine, sans envoyer 8 Mo en 3G.
      maxWidth: 1400,
      imageQuality: 85,
    );
    if (picked == null || !mounted) return;

    final produit = _produit;
    if (produit == null) {
      // Rien à qui l'envoyer encore : la photo attend l'enregistrement.
      setState(() => _enAttente.add(File(picked.path)));
      return;
    }

    setState(() => _uploading = true);
    try {
      final maj = await _repo.uploadPhoto(produit.id, File(picked.path));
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
              decoration: _deco(
                'الاسم',
                hint: 'مثلا : Shampoing argan',
                requis: true,
                erreur: _tente ? _erreurNom : null,
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _nomAr,
              style: AppTextStyle.dmSans(),
              decoration: _deco('الاسم بالعربي', hint: 'اختياري'),
            ),
            const SizedBox(height: 10),
            Row(children: [
              Expanded(
                child: TextField(
                  controller: _prix,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  inputFormatters: [montantFormatter],
                  style: AppTextStyle.dmSans(),
                  decoration: _deco(
                    'الثمن (DT)',
                    requis: true,
                    erreur: _tente ? _erreurPrix : null,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: TextField(
                  controller: _seuil,
                  keyboardType: TextInputType.number,
                  inputFormatters: [entierFormatter],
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
                inputFormatters: [entierFormatter],
                style: AppTextStyle.dmSans(),
                decoration: _deco('الكمية الموجودة توّا'),
              ),
            ],
            const SizedBox(height: 10),
            TextField(
              controller: _description,
              maxLines: 2,
              style: AppTextStyle.dmSans(),
              decoration: _deco('وصف قصير', hint: 'اختياري'),
            ),
            const SizedBox(height: 18),
            _photos(),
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
    final distantes = _produit?.photos ?? const <String>[];
    final total = distantes.length + _enAttente.length;
    final plein = total >= _maxPhotos;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.card2,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('📸 التصاور', style: AppTextStyle.dmSans(weight: FontWeight.w700)),
        const SizedBox(height: 10),
        if (total == 0)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Text('بلا تصويرة، المنتج ما يبانش مليح عند الحرفاء',
                style: AppTextStyle.dmSans(size: 12, color: AppColors.sub)),
          )
        else
          SizedBox(
            height: 80,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: total,
              separatorBuilder: (_, __) => const SizedBox(width: 8),
              itemBuilder: (_, i) => i < distantes.length
                  ? _vignette(
                      image: CachedNetworkImage(
                        imageUrl: Env.mediaUrl(distantes[i]),
                        width: 80,
                        height: 80,
                        fit: BoxFit.cover,
                        placeholder: (_, __) =>
                            const ColoredBox(color: AppColors.card),
                        errorWidget: (_, __, ___) => const Icon(
                            Icons.broken_image_outlined,
                            color: AppColors.sub),
                      ),
                      onRetirer: () => _retirerPhoto(distantes[i]),
                    )
                  : _vignette(
                      image: Image.file(
                        _enAttente[i - distantes.length],
                        width: 80,
                        height: 80,
                        fit: BoxFit.cover,
                        errorBuilder: (_, __, ___) => const ColoredBox(
                          color: AppColors.card,
                          child: Icon(Icons.broken_image_outlined,
                              color: AppColors.sub),
                        ),
                      ),
                      // Une photo pas encore partie se distingue : sinon on
                      // croit la fiche illustrée avant de l'avoir enregistrée.
                      enAttente: true,
                      onRetirer: () => setState(
                          () => _enAttente.removeAt(i - distantes.length)),
                    ),
            ),
          ),
        if (_creation && _enAttente.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text('التصاور يتبعثو كي تسجّل المنتج',
              style: AppTextStyle.dmSans(size: 11, color: AppColors.sub)),
        ],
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
              onPressed: _uploading || plein
                  ? null
                  : () => _ajouterPhoto(ImageSource.camera),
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
              onPressed: _uploading || plein
                  ? null
                  : () => _ajouterPhoto(ImageSource.gallery),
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
        if (plein) ...[
          const SizedBox(height: 6),
          Text('وصلت لـ $_maxPhotos تصاور — نحّي وحدة باش تزيد أخرى',
              style: AppTextStyle.dmSans(size: 11, color: AppColors.sub)),
        ],
      ]),
    );
  }

  /// Une vignette et sa croix de retrait.
  Widget _vignette({
    required Widget image,
    required VoidCallback onRetirer,
    bool enAttente = false,
  }) =>
      Stack(children: [
        ClipRRect(borderRadius: BorderRadius.circular(10), child: image),
        if (enAttente)
          PositionedDirectional(
            bottom: 4,
            start: 4,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.6),
                borderRadius: BorderRadius.circular(50),
              ),
              child: Text('⏳',
                  style: AppTextStyle.dmSans(size: 9, color: Colors.white)),
            ),
          ),
        PositionedDirectional(
          top: 0,
          end: 0,
          child: GestureDetector(
            onTap: onRetirer,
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
      ]);

  /// Un champ dont on sait encore ce qu'il contient une fois rempli.
  ///
  /// Le formulaire n'avait que des `hintText` : l'indice disparaît dès la
  /// première frappe, et plus rien ne disait si « 140 » était un prix ou un
  /// seuil de stock. Le libellé reste maintenant affiché au-dessus de la
  /// valeur, et une étoile marque les champs sans lesquels rien ne part.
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
