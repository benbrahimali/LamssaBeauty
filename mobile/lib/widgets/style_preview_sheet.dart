import 'dart:io';
import 'dart:typed_data';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';

import '../core/api_exception.dart';
import '../core/env.dart';
import '../data/repositories/style_dna_repository.dart';
import '../theme/app_theme.dart';

/// Voir un look (§2.4) — en illustration, ou sur son propre visage.
///
/// Trois modes volontairement distincts :
///
/// - **l'illustration** ne fait sortir aucune donnée personnelle : un visage
///   générique, mis en cache, partagé entre tous les clients ;
/// - **l'essayage** envoie le visage du client à un fournisseur externe, et
///   exige donc un accord explicite, demandé ici et jamais coché d'avance ;
/// - **avant / après** compare le rendu à la photo d'origine, sans rien
///   renvoyer au serveur : les deux images sont déjà là.
///
/// Les transformations s'activent une à une : la coupe seule, la coupe et la
/// couleur, le maquillage seul. Chaque combinaison est un rendu différent, donc
/// un appel différent — c'est pour ça que le bouton se réactive dès qu'on
/// change la sélection.
///
/// Ce qui est montré est une image 2D retouchée, pas une simulation physique :
/// l'écran ne prétend nulle part faire tourner un volume, et aucune
/// « rotation » n'est proposée.
class StylePreviewSheet extends StatefulWidget {
  const StylePreviewSheet({
    super.key,
    required this.items,
    this.presentationLabel = '',
    this.occasion = '',
    this.selfie,
    this.lat,
    this.lng,
    this.onBook,
  });

  /// Les transformations du look, dans l'ordre d'affichage.
  final List<LookItem> items;

  /// Le style de présentation utilisé pour dessiner l'illustration, tel que la
  /// personne l'a choisi. Affiché, pas modifiable ici : il se change dans le
  /// parcours Beauty, et un sélecteur dans cette feuille redonnerait à l'image
  /// le droit de contredire le profil.
  final String presentationLabel;

  /// Gardée avec le look : un brushing de mariage n'est pas un brushing de tous
  /// les jours, et le favori perdrait son sens sans elle.
  final String occasion;

  /// Le selfie déjà analysé. Sans lui, seul l'aperçu générique est proposé.
  final File? selfie;

  /// La position, quand on veut que la feuille cherche elle-même les salons.
  ///
  /// Les résultats d'analyse ne la passent pas : chaque carte y affiche déjà
  /// ses offres. Un look rouvert depuis les favoris, lui, n'a plus rien — et
  /// c'est là qu'il faut reposer la question.
  final double? lat;
  final double? lng;

  /// Ouvre le profil du coiffeur, d'où part la réservation.
  final void Function(String staffId)? onBook;

  static Future<void> show(
    BuildContext context, {
    required List<LookItem> items,
    String presentationLabel = '',
    String occasion = '',
    File? selfie,
    double? lat,
    double? lng,
    void Function(String staffId)? onBook,
  }) {
    return showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => StylePreviewSheet(
        items: items,
        presentationLabel: presentationLabel,
        occasion: occasion,
        selfie: selfie,
        lat: lat,
        lng: lng,
        onBook: onBook,
      ),
    );
  }

  @override
  State<StylePreviewSheet> createState() => _StylePreviewSheetState();
}

class _StylePreviewSheetState extends State<StylePreviewSheet> {
  String? _previewUrl;
  Uint8List? _tryOnImage;
  bool _loading = false;
  bool _tryingOn = false;
  bool _saving = false;
  bool _saved = false;
  String? _error;

  /// Ce qui est coché, par objectif. Tout l'est au départ : le look proposé est
  /// un ensemble cohérent, et la personne le détricote si elle veut.
  late final Set<String> _active = {
    for (final item in widget.items)
      if (item.isTryonable) item.goal,
  };

  /// La sélection qui a produit l'image affichée. Sert à savoir si le rendu
  /// correspond encore à ce qui est coché — sinon on montrerait une image
  /// périmée comme si elle répondait à la demande.
  Set<String> _rendered = const {};

  /// Bascule avant/après. Le « avant », c'est la photo d'origine telle quelle.
  bool _showBefore = false;

  List<LookItem> get _selection =>
      widget.items.where((i) => _active.contains(i.goal)).toList();

  /// L'illustration n'a de sens que pour une transformation à la fois : un
  /// visage générique ne peut pas montrer « la coupe + la couleur + le
  /// maquillage » sans que l'image devienne un collage.
  LookItem? get _soleItem => _selection.length == 1 ? _selection.first : null;

  bool get _stale => _tryOnImage != null && !_sameSet(_rendered, _active);

  static bool _sameSet(Set<String> a, Set<String> b) =>
      a.length == b.length && a.every(b.contains);

  /// Où obtenir ce look. Chargé seulement quand une position est fournie.
  LookOffers? _offers;

  @override
  void initState() {
    super.initState();
    _loadPreview();
    if (widget.lat != null && widget.lng != null) _loadOffers();
  }

  Future<void> _loadOffers() async {
    try {
      final offres = await context.read<StyleDnaRepository>().offers(
            items: widget.items,
            lat: widget.lat,
            lng: widget.lng,
          );
      if (mounted) setState(() => _offers = offres);
    } on ApiException {
      // Les salons sont un plus : leur absence ne doit pas masquer le look.
    }
  }

  Future<void> _loadPreview() async {
    final seul = _soleItem;
    if (seul == null) {
      setState(() {
        _previewUrl = null;
        _loading = false;
      });
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final url = await context.read<StyleDnaRepository>().preview(
            style: seul.name,
            details: seul.descriptionAr,
          );
      if (!mounted) return;
      setState(() {
        _previewUrl = url;
        _loading = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _loading = false;
      });
    }
  }

  void _toggle(LookItem item) {
    setState(() {
      _active.contains(item.goal)
          ? _active.remove(item.goal)
          : _active.add(item.goal);
      _showBefore = false;
      _saved = false;
    });
    // L'illustration suit la sélection : une seule transformation cochée, on la
    // dessine ; plusieurs, il n'y a pas d'illustration honnête à montrer.
    _loadPreview();
  }

  /// L'essayage n'est lancé qu'après un « oui » explicite : la photo part chez
  /// un tiers, c'est une donnée biométrique.
  Future<void> _askConsentThenTryOn() async {
    final selfie = widget.selfie;
    if (selfie == null || _selection.isEmpty) return;

    final agreed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.card,
        title: Text('نبعثو تصويرتك ؟', style: AppTextStyle.playfair(size: 18)),
        content: Text(
          'باش نجرّبو الوك على وجهك، تصويرتك تتبعث لخدمة خارجية. '
          'ما تتحفظش عندنا، وما تترجعش تتبعث مرّة أخرى بلا ما تقبل.',
          style: AppTextStyle.dmSans(size: 13, color: AppColors.sub)
              .copyWith(height: 1.6),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('لا', style: AppTextStyle.dmSans(color: AppColors.sub)),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('نقبل',
                style: AppTextStyle.dmSans(
                    color: AppColors.gold, weight: FontWeight.w700)),
          ),
        ],
      ),
    );
    if (agreed != true || !mounted) return;

    final demande = _active.toSet();
    setState(() {
      _tryingOn = true;
      _error = null;
    });
    try {
      final image = await context.read<StyleDnaRepository>().tryOn(
            selfie: selfie,
            items: _selection,
            consent: true,
          );
      if (!mounted) return;
      setState(() {
        _tryOnImage = image;
        _rendered = demande;
        _showBefore = false;
        _tryingOn = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _tryingOn = false;
      });
    }
  }

  /// Garde le look : ses transformations et l'illustration générique.
  ///
  /// Pas le rendu de l'essayage — il porte le visage de la personne, et le
  /// conserver transformerait les favoris en album de visages.
  Future<void> _save() async {
    if (_selection.isEmpty) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await context.read<StyleDnaRepository>().saveLook(
            items: _selection,
            previewUrl: _previewUrl ?? '',
            occasion: widget.occasion,
          );
      if (!mounted) return;
      setState(() {
        _saving = false;
        _saved = true;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _saving = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final titre = widget.items.map((i) => i.label).join(' + ');
    return Container(
      padding: const EdgeInsets.fromLTRB(24, 12, 24, 32),
      decoration: const BoxDecoration(
        color: AppColors.card,
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      child: SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Container(
            width: 40, height: 4,
            decoration: BoxDecoration(
              color: AppColors.border,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(height: 18),
          Text(titre,
              textAlign: TextAlign.center,
              style: AppTextStyle.playfair(size: 20)),
          const SizedBox(height: 14),
          _buildImage(),
          if (_tryOnImage != null) ...[
            const SizedBox(height: 10),
            _buildBeforeAfterToggle(),
            const SizedBox(height: 8),
            // Dit ce que c'est. Une image 2D retouchée n'est pas une simulation
            // physique de la coupe : le résultat réel dépend du cheveu et de la
            // main du coiffeur, et laisser croire autre chose serait vendre du
            // vent.
            Text(
              'تصويرة معدّلة بالذكاء الاصطناعي — مش محاكاة حقيقية للقصّة',
              textAlign: TextAlign.center,
              style: AppTextStyle.dmSans(size: 10, color: AppColors.sub),
            ),
          ],
          if (_stale) ...[
            const SizedBox(height: 8),
            Text(
              'بدّلت الاختيار — عاود جرّب باش تشوف النتيجة الجديدة',
              textAlign: TextAlign.center,
              style: AppTextStyle.dmSans(size: 11, color: AppColors.gold),
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(_error!,
                textAlign: TextAlign.center,
                style: AppTextStyle.dmSans(size: 12, color: AppColors.red)),
          ],
          const SizedBox(height: 16),
          // Une seule transformation : rien à activer ou désactiver, la case
          // serait du bruit.
          if (widget.items.length > 1) _buildTransformationToggles(),
          if (widget.presentationLabel.isNotEmpty) ...[
            const SizedBox(height: 10),
            _buildPresentationNote(),
          ],
          if (widget.selfie != null) ...[
            const SizedBox(height: 12),
            _buildTryOnButton(),
            const SizedBox(height: 8),
            Text(
              'تصويرتك تتبعث لخدمة خارجية وما تتحفظش',
              textAlign: TextAlign.center,
              style: AppTextStyle.dmSans(size: 11, color: AppColors.sub),
            ),
          ],
          const SizedBox(height: 12),
          _buildSaveButton(),
          if (_offers != null) _buildOffers(_offers!),
        ]),
      ),
    );
  }

  /// Compare le rendu à la photo d'origine.
  ///
  /// Les deux images sont déjà en mémoire : basculer ne coûte rien et ne
  /// renvoie rien au serveur. C'est la seule façon honnête de juger un
  /// essayage — « ça me va » n'a de sens que par rapport à avant.
  Widget _buildBeforeAfterToggle() {
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        _buildSmallPill(
            'قبل', _showBefore, () => setState(() => _showBefore = true)),
        const SizedBox(width: 8),
        _buildSmallPill(
            'بعد', !_showBefore, () => setState(() => _showBefore = false)),
      ],
    );
  }

  Widget _buildSmallPill(String label, bool active, VoidCallback onTap) {
    return GestureDetector(
      onTap: active ? null : onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
        decoration: BoxDecoration(
          color: active ? AppColors.gold : AppColors.card2,
          borderRadius: BorderRadius.circular(50),
        ),
        child: Text(label,
            style: AppTextStyle.dmSans(
              size: 12,
              color: active ? Colors.black : AppColors.sub,
              weight: active ? FontWeight.w700 : FontWeight.w400,
            )),
      ),
    );
  }

  /// Chaque transformation s'active séparément, pour voir ce qu'elle change
  /// toute seule.
  Widget _buildTransformationToggles() {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      alignment: WrapAlignment.center,
      children: widget.items.map((item) {
        final actif = _active.contains(item.goal);
        // Ce qui ne se voit pas sur un portrait n'est pas essayable : on le
        // montre, grisé, au lieu de laisser croire qu'il manque.
        final essayable = item.isTryonable;
        return GestureDetector(
          onTap: essayable ? () => _toggle(item) : null,
          child: Opacity(
            opacity: essayable ? 1 : 0.45,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color:
                    actif ? AppColors.gold.withValues(alpha: 0.16) : AppColors.card2,
                borderRadius: BorderRadius.circular(50),
                border: Border.all(color: actif ? AppColors.gold : AppColors.border),
              ),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(
                  actif ? Icons.check_circle_rounded : Icons.circle_outlined,
                  size: 14,
                  color: actif ? AppColors.gold : AppColors.sub,
                ),
                const SizedBox(width: 6),
                Text('${item.emoji} ${item.label}',
                    style: AppTextStyle.dmSans(
                      size: 12,
                      color: actif ? AppColors.gold : AppColors.sub,
                    )),
              ]),
            ),
          ),
        );
      }).toList(),
    );
  }

  Widget _buildTryOnButton() {
    final possible = _selection.isNotEmpty && !_tryingOn;
    return SizedBox(
      width: double.infinity,
      child: ElevatedButton.icon(
        style: ElevatedButton.styleFrom(
          backgroundColor: AppColors.gold,
          foregroundColor: Colors.black,
          disabledBackgroundColor: AppColors.card2,
          minimumSize: const Size.fromHeight(50),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        ),
        onPressed: possible ? _askConsentThenTryOn : null,
        icon: _tryingOn
            ? const SizedBox(
                width: 16, height: 16,
                child:
                    CircularProgressIndicator(strokeWidth: 2, color: Colors.black),
              )
            : const Icon(Icons.face_retouching_natural_rounded, size: 18),
        label: Text(
          _tryOnImage == null ? 'جرّبها على وجهي' : 'عاود جرّب',
          style: AppTextStyle.dmSans(
            color: possible ? Colors.black : AppColors.sub,
            weight: FontWeight.w700,
          ),
        ),
      ),
    );
  }

  Widget _buildSaveButton() {
    return SizedBox(
      width: double.infinity,
      child: OutlinedButton.icon(
        style: OutlinedButton.styleFrom(
          foregroundColor: AppColors.gold,
          side: BorderSide(color: AppColors.gold.withValues(alpha: 0.4)),
          minimumSize: const Size.fromHeight(46),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        ),
        onPressed: _saved || _saving || _selection.isEmpty ? null : _save,
        icon: Icon(
          _saved ? Icons.bookmark_rounded : Icons.bookmark_border_rounded,
          size: 18,
        ),
        label: Text(
          _saved ? 'تسجّل ✓' : 'سجّل هالوك',
          style: AppTextStyle.dmSans(
              size: 13, color: AppColors.gold, weight: FontWeight.w600),
        ),
      ),
    );
  }

  /// Les salons qui font réellement ces prestations.
  ///
  /// Sans ce bloc, un look gardé reste un conseil que la personne doit
  /// elle-même traduire en salon, prestation et prix.
  Widget _buildOffers(LookOffers offres) {
    final lignes = <Widget>[];
    for (final item in widget.items) {
      final trouvees = offres.forItem(item);
      if (trouvees.isEmpty) continue;
      for (final offre in trouvees.take(2)) {
        lignes.add(_buildOfferRow(item, offre));
      }
    }

    return Padding(
      padding: const EdgeInsets.only(top: 18),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('وين تلقاها',
            style: AppTextStyle.dmSans(
                size: 12, color: AppColors.sub, weight: FontWeight.w600)),
        const SizedBox(height: 8),
        if (lignes.isEmpty)
          Text(
            // Deux causes, deux phrases : confondre « aucun salon ne fait ça »
            // et « on ne sait pas où tu es » tromperait dans les deux sens.
            offres.located
                ? 'ما لقيناش صالون قريب يعمل هالخدمة'
                : 'شارك موقعك باش نلقاولك صالون قريب',
            style: AppTextStyle.dmSans(size: 11, color: AppColors.sub),
          )
        else
          ...lignes,
      ]),
    );
  }

  Widget _buildOfferRow(LookItem item, StyleMatch offre) {
    // `GestureDetector` et pas `InkWell` : celui-ci exige un `Material`
    // au-dessus de lui, que la feuille n'a que par accident — elle vit
    // d'habitude dans un `showModalBottomSheet`, mais elle ne doit pas en
    // dépendre pour afficher une ligne.
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: widget.onBook == null ? null : () => widget.onBook!(offre.staffId),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(children: [
          Text(item.emoji, style: const TextStyle(fontSize: 14)),
          const SizedBox(width: 8),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(
                '${offre.label} · ${offre.salonName}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTextStyle.dmSans(size: 12, color: AppColors.text),
              ),
              Text(
                offre.distanceKm == null
                    ? offre.staffName
                    : '${offre.staffName} · ${offre.distanceKm} كم',
                style: AppTextStyle.dmSans(size: 10, color: AppColors.sub),
              ),
            ]),
          ),
          Text('${offre.price.toStringAsFixed(0)} د',
              style: AppTextStyle.dmSans(
                  size: 12, color: AppColors.gold, weight: FontWeight.w700)),
        ]),
      ),
    );
  }

  Widget _buildImage() {
    if (_tryOnImage != null) {
      // « Avant » montre la photo telle qu'elle a été envoyée : aucune retouche,
      // aucun filtre, sinon la comparaison ne voudrait rien dire.
      final image = _showBefore && widget.selfie != null
          ? Image.file(widget.selfie!, height: 300, fit: BoxFit.cover)
          : Image.memory(_tryOnImage!, height: 300, fit: BoxFit.cover);
      return ClipRRect(borderRadius: BorderRadius.circular(18), child: image);
    }
    if (_loading) {
      return const SizedBox(
        height: 300,
        child: Center(
          child: CircularProgressIndicator(strokeWidth: 2.4, color: AppColors.gold),
        ),
      );
    }
    if (_previewUrl == null || _previewUrl!.isEmpty) {
      // Plusieurs transformations cochées : il n'y a pas d'illustration
      // générique honnête à montrer, et on le dit plutôt que d'en bricoler une.
      return SizedBox(
        height: 300,
        child: Center(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(_selection.isEmpty ? '🤔' : '✨',
                style: GoogleFonts.dmSans(fontSize: 44)),
            const SizedBox(height: 10),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: Text(
                _selection.isEmpty
                    ? 'اختار على الأقل حاجة وحدة'
                    : 'جرّبها على وجهك باش تشوف الوك كامل',
                textAlign: TextAlign.center,
                style: AppTextStyle.dmSans(size: 12, color: AppColors.sub),
              ),
            ),
          ]),
        ),
      );
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(18),
      child: CachedNetworkImage(
        imageUrl: Env.mediaUrl(_previewUrl!),
        height: 300,
        fit: BoxFit.cover,
        placeholder: (_, __) => const SizedBox(
          height: 300,
          child: Center(
            child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.gold),
          ),
        ),
        errorWidget: (_, __, ___) => const SizedBox(
          height: 300,
          child: Center(child: Text('🖼️', style: TextStyle(fontSize: 40))),
        ),
      ),
    );
  }

  /// Rappelle sur quel style de présentation l'illustration a été dessinée.
  ///
  /// À la place de l'ancien sélecteur « راجل / مرا » : il demandait le genre à
  /// chaque aperçu, démarrait sur « راجل », et pouvait contredire le choix déjà
  /// fait par la personne.
  Widget _buildPresentationNote() {
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        const Icon(Icons.person_outline_rounded, size: 14, color: AppColors.sub),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            'الستايل: ${widget.presentationLabel}',
            textAlign: TextAlign.center,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppTextStyle.dmSans(size: 11, color: AppColors.sub),
          ),
        ),
      ],
    );
  }
}
