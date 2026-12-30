import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../core/api_exception.dart';
import '../data/models.dart';
import '../core/env.dart';
import '../core/money.dart';
import '../data/product.dart';
import '../data/repositories/product_repository.dart';
import '../data/repositories/salon_admin_repository.dart';
import '../data/repositories/salon_repository.dart';
import '../theme/app_theme.dart';
import '../widgets/async_states.dart';
import '../widgets/common_widgets.dart';
import '../widgets/product_card.dart';
import '../widgets/product_edit_sheet.dart';
import '../widgets/prompt_dialog.dart';
import 'promotions_screen.dart';
import '../widgets/sell_product_sheet.dart';
import '../widgets/stock_sheet.dart';
import '../widgets/reviews_moderation_sheet.dart';
import '../widgets/team_ranking_sheet.dart';
import '../widgets/time_off_sheet.dart';

/// Les onglets de la gestion, dans l'ordre où ils s'affichent.
///
/// Nommés plutôt que numérotés : une notification de stock bas doit ouvrir
/// « المنتجات », pas « l'onglet 1 » — un onglet inséré demain déplacerait le
/// numéro sans que rien ne le signale.
enum ManageSalonTab { services, products, team, photos, hours }

/// Gestion du salon par son gérant : catalogue et équipe (§3.1, §3.5).
class ManageSalonScreen extends StatefulWidget {
  const ManageSalonScreen({
    super.key,
    required this.salonId,
    required this.salonName,
    this.initialTab = ManageSalonTab.services,
  });

  final String salonId;
  final String salonName;

  /// Onglet ouvert à l'arrivée. Une alerte de stock mène droit au rayon.
  final ManageSalonTab initialTab;

  @override
  State<ManageSalonScreen> createState() => _ManageSalonScreenState();
}

class _ManageSalonScreenState extends State<ManageSalonScreen> {
  late int _tab = widget.initialTab.index;
  List<ServiceItem> _services = const [];

  /// Semaine d'ouverture du salon. Le dimanche fermé n'est qu'un défaut de
  /// création : beaucoup de salons tunisiens ouvrent 7j/7 et doivent pouvoir
  /// le déclarer eux-mêmes.
  Map<String, DayHours> _hours = const {};
  List<Coiffeur> _team = const [];
  List<String> _photos = const [];
  List<Product> _products = const [];
  bool _uploading = false;
  bool _loading = true;
  String? _error;

  SalonAdminRepository get _repo => context.read<SalonAdminRepository>();

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final results = await Future.wait([
        _repo.services(widget.salonId),
        _repo.staff(widget.salonId),
        // La fiche publique porte déjà les photos : pas besoin d'une route
        // dédiée pour les relire.
        context.read<SalonRepository>().detail(widget.salonId),
        // Le gérant voit aussi ses produits retirés de la vente : lui seul
        // peut les remettre en rayon.
        context
            .read<ProductRepository>()
            .ofSalon(widget.salonId, includeInactive: true),
      ]);
      if (!mounted) return;
      setState(() {
        _services = results[0] as List<ServiceItem>;
        _team = results[1] as List<Coiffeur>;
        _photos = (results[2] as SalonDetail).salon.photos;
        _hours = (results[2] as SalonDetail).hours;
        _products = results[3] as List<Product>;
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

  /// Exécute une action d'administration et resynchronise, en affichant
  /// l'erreur du serveur telle quelle (409 sur suppression d'un coiffeur
  /// occupé, par exemple).
  Future<void> _run(Future<void> Function() action, String success) async {
    try {
      await action();
      if (!mounted) return;
      await _load();
      if (mounted) showAppSnack(context, success, success: true);
    } on ApiException catch (e) {
      if (mounted) showAppSnack(context, e.message);
    }
  }

  // ── Services ───────────────────────────────────────────────────────────
  Future<void> _editService([ServiceItem? existing]) async {
    final payload = await showModalBottomSheet<_ServicePayload>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (_) => _ServiceSheet(existing: existing),
    );
    if (payload == null || !mounted) return;

    await _run(
      () => existing == null
          ? _repo.createService(
              widget.salonId,
              name: payload.name,
              nameAr: payload.nameAr,
              price: payload.price,
              durationMin: payload.durationMin,
              bufferMin: payload.bufferMin,
              commissionPct: payload.commissionPct,
              productCost: payload.productCost,
            )
          : _repo.updateService(
              widget.salonId,
              existing.id,
              name: payload.name,
              nameAr: payload.nameAr,
              price: payload.price,
              durationMin: payload.durationMin,
              bufferMin: payload.bufferMin,
              commissionPct: payload.commissionPct,
              productCost: payload.productCost,
            ),
      existing == null ? 'الخدمة تزادت ✅' : 'الخدمة تبدّلت ✅',
    );
  }

  Future<void> _deleteService(ServiceItem service) async {
    final ok = await _confirm(
      'تنحّي « ${service.name} » ؟',
      'الخدمة ما تبقاش معروضة، أما الحجوزات القديمة تبقى موجودة.',
    );
    if (ok != true) return;
    await _run(
      () => _repo.deleteService(widget.salonId, service.id),
      'الخدمة تنحّات',
    );
  }

  // ── Équipe ─────────────────────────────────────────────────────────────
  Future<void> _editStaff([Coiffeur? existing]) async {
    if (_services.isEmpty) {
      showAppSnack(context, 'زيد خدمة قبل ما تزيد حجام');
      return;
    }
    final payload = await showModalBottomSheet<_StaffPayload>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (_) => _StaffSheet(existing: existing, services: _services),
    );
    if (payload == null || !mounted) return;

    await _run(
      () => existing == null
          ? _repo.addStaff(
              widget.salonId,
              phone: payload.phone,
              displayName: payload.name,
              chairNumber: payload.chair,
              commissionPct: payload.commissionPct,
              serviceIds: payload.serviceIds,
              daysOff: payload.daysOff,
            )
          : _repo.updateStaff(
              widget.salonId,
              existing.id,
              displayName: payload.name,
              chairNumber: payload.chair,
              commissionPct: payload.commissionPct,
              serviceIds: payload.serviceIds,
              daysOff: payload.daysOff,
            ),
      existing == null ? 'الحجام تزاد ✅' : 'المعطيات تبدّلت ✅',
    );
  }

  Future<void> _removeStaff(Coiffeur member) async {
    final ok = await _confirm(
      'تنحّي ${member.name} ؟',
      'ما ينجمش يتنحّى كان عندو مواعيد جاية.',
    );
    if (ok != true) return;
    await _run(
      () => _repo.removeStaff(widget.salonId, member.id),
      'الحجام تنحّى',
    );
  }

  Future<bool?> _confirm(String title, String body) => showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          backgroundColor: AppColors.card2,
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          title: Text(title, style: AppTextStyle.playfair(size: 17)),
          content: Text(body,
              style: AppTextStyle.dmSans(size: 13, color: AppColors.sub)),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: Text('رجوع',
                  style: AppTextStyle.dmSans(color: AppColors.sub)),
            ),
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: Text('نحّي',
                  style: AppTextStyle.dmSans(
                      color: AppColors.red, weight: FontWeight.w700)),
            ),
          ],
        ),
      );

  Widget _photosGrid() {
    if (_photos.isEmpty) {
      return const AppEmpty(
        emoji: '📷',
        title: 'ما فماش تصاور',
        subtitle: 'الحرفاء يختارو بعينيهم — زيد تصاور الصالون',
      );
    }
    return GridView.builder(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 100),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 2,
        crossAxisSpacing: 12,
        mainAxisSpacing: 12,
      ),
      itemCount: _photos.length,
      itemBuilder: (_, i) => GestureDetector(
        onLongPress: () => _removePhoto(_photos[i]),
        child: Stack(fit: StackFit.expand, children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(16),
            child: CachedNetworkImage(
              imageUrl: Env.mediaUrl(_photos[i]),
              fit: BoxFit.cover,
              placeholder: (_, __) => Container(color: AppColors.card2),
              errorWidget: (_, __, ___) => Container(
                color: AppColors.card2,
                alignment: Alignment.center,
                child: const Text('🖼️', style: TextStyle(fontSize: 24)),
              ),
            ),
          ),
          if (i == 0)
            Positioned(
              left: 8,
              top: 8,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: AppColors.gold,
                  borderRadius: BorderRadius.circular(50),
                ),
                // La première photo est celle qui représente le salon partout
                // ailleurs : le gérant doit savoir laquelle c'est.
                child: Text('الرئيسية',
                    style: AppTextStyle.dmSans(
                        size: 10,
                        color: Colors.black,
                        weight: FontWeight.w700)),
              ),
            ),
        ]),
      ),
    );
  }

  Future<void> _addPhoto() async {
    final picked = await ImagePicker().pickImage(
      source: ImageSource.gallery,
      // Réduit avant l'envoi : le serveur refuse au-delà de MAX_UPLOAD_MB, et
      // une photo de 8 Mo prend une éternité en 3G.
      maxWidth: 1600,
      imageQuality: 85,
    );
    if (picked == null || !mounted) return;

    setState(() => _uploading = true);
    try {
      final photos = await _repo.addPhoto(widget.salonId, File(picked.path));
      if (!mounted) return;
      setState(() => _photos = photos);
      showAppSnack(context, 'التصويرة تزادت ✅', success: true);
    } on ApiException catch (e) {
      if (mounted) showAppSnack(context, e.message);
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  Future<void> _removePhoto(String url) async {
    final ok = await _confirm('تنحّي التصويرة ؟', 'ما تنجّمش ترجّعها بعد.');
    if (ok != true) return;
    try {
      final photos = await _repo.removePhoto(widget.salonId, url);
      if (!mounted) return;
      setState(() => _photos = photos);
    } on ApiException catch (e) {
      if (mounted) showAppSnack(context, e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.bg,
      // Pas de bouton « + » sur les horaires : les sept jours existent déjà,
      // on les modifie, on n'en ajoute aucun. Le laisser affiché masquait en
      // prime la dernière ligne de la liste.
      floatingActionButton: _loading || _error != null || _tab == 4
          ? null
          : FloatingActionButton(
              backgroundColor: AppColors.gold,
              onPressed: _uploading
                  ? null
                  : () => switch (_tab) {
                        0 => _editService(),
                        1 => _editProduct(),
                        2 => _editStaff(),
                        _ => _addPhoto(),
                      },
              child: _uploading
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(
                          strokeWidth: 2.2, color: Colors.black),
                    )
                  : const Icon(Icons.add_rounded, color: Colors.black),
            ),
      body: Column(
        children: [
          _header(),
          _tabs(),
          Expanded(child: _body()),
        ],
      ),
    );
  }

  Widget _header() {
    return Padding(
      padding: EdgeInsets.fromLTRB(
          16, MediaQuery.of(context).padding.top + 16, 20, 12),
      child: Row(children: [
        GestureDetector(
          onTap: () => Navigator.of(context).maybePop(),
          child: Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: AppColors.card,
              shape: BoxShape.circle,
              border: Border.all(color: AppColors.border),
            ),
            child: const Icon(Icons.arrow_back_rounded,
                size: 20, color: AppColors.text),
          ),
        ),
        const SizedBox(width: 14),
        Expanded(
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('إدارة الصالون',
                style: AppTextStyle.dmSans(size: 12, color: AppColors.sub)),
            Text(widget.salonName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTextStyle.playfair(size: 20)),
          ]),
        ),
        GestureDetector(
          onTap: () => Navigator.of(context).push(MaterialPageRoute(
            builder: (_) => PromotionsScreen(salonId: widget.salonId),
          )),
          child: Container(
            width: 40,
            height: 40,
            margin: const EdgeInsets.only(left: 8),
            decoration: BoxDecoration(
              color: AppColors.card,
              shape: BoxShape.circle,
              border: Border.all(color: AppColors.border),
            ),
            child: const Icon(Icons.local_offer_rounded,
                size: 19, color: AppColors.pink),
          ),
        ),
        GestureDetector(
          onTap: () => ReviewsModerationSheet.show(context, widget.salonId),
          child: Container(
            width: 40,
            height: 40,
            margin: const EdgeInsets.only(left: 8),
            decoration: BoxDecoration(
              color: AppColors.card,
              shape: BoxShape.circle,
              border: Border.all(color: AppColors.border),
            ),
            child: const Icon(Icons.star_rounded, size: 19, color: AppColors.gold),
          ),
        ),
        // Classement réservé au gérant : outil de motivation interne, pas
        // argument de vitrine — publié, il exposerait les moins bien notés.
        GestureDetector(
          onTap: () => TeamRankingSheet.show(context, widget.salonId),
          child: Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: AppColors.card,
              shape: BoxShape.circle,
              border: Border.all(color: AppColors.border),
            ),
            child: const Icon(Icons.emoji_events_rounded,
                size: 19, color: AppColors.gold),
          ),
        ),
      ]),
    );
  }

  /// Horaires du salon, jour par jour.
  ///
  /// Aucun jour n'est fermé d'office : le dimanche l'est seulement par défaut
  /// à la création, et un salon qui ouvre 7j/7 le rouvre ici. Le serveur
  /// fusionne les jours envoyés, donc modifier un jour ne touche pas aux
  /// autres.
  Widget _hoursList() {
    // Défilant comme les autres onglets : sept rangées à interrupteur
    // dépassent la hauteur d'un téléphone ordinaire, et davantage encore avec
    // une police système agrandie.
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 100),
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Text(
            'الأيّام اللي الصالون مسكّر فيهم تتحدّد من هنا — كان تخدم 7 أيّام، '
            'حلّ الكل.',
            style: AppTextStyle.dmSans(size: 12, color: AppColors.sub),
          ),
        ),
        ...kWeekdays.map((jour) {
          final h = _hours[jour.key] ?? const DayHours();
          return Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: AppColors.card,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                    color: h.closed ? AppColors.border : AppColors.gold
                        .withValues(alpha: 0.35)),
              ),
              child: Row(children: [
                SizedBox(
                  // Assez large pour « الأربعاء », le plus long des sept.
                  width: 78,
                  child: Text(jour.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyle.dmSans(
                          size: 13, weight: FontWeight.w700)),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: GestureDetector(
                    onTap: h.closed ? null : () => _editDayHours(jour.key, h),
                    child: Text(
                      h.closed
                          ? 'مسكّر'
                          : '${h.open} – ${h.close}'
                              '${h.hasBreak ? '  ·  ${h.breakStart}–${h.breakEnd}' : ''}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyle.dmSans(
                        size: 13,
                        color: h.closed ? AppColors.sub : AppColors.gold,
                      ),
                    ),
                  ),
                ),
                Switch(
                  value: !h.closed,
                  activeThumbColor: AppColors.gold,
                  onChanged: (ouvert) => _basculerJour(jour.key, h, ouvert),
                ),
              ]),
            ),
          );
        }),
      ],
    );
  }

  /// Ouvre ou ferme un jour.
  ///
  /// À l'ouverture, l'éditeur enchaîne : sans cela le jour serait enregistré
  /// aux heures par défaut, et un gérant qui s'arrête là déclarerait
  /// 09:00–19:00 sans l'avoir voulu.
  Future<void> _basculerJour(String cle, DayHours actuel, bool ouvert) async {
    await _saveDayHours(cle, actuel.copyWith(closed: !ouvert));
    if (ouvert && mounted) await _editDayHours(cle, _hours[cle] ?? actuel);
  }

  /// Édite les heures d'un jour ouvert.
  Future<void> _editDayHours(String cle, DayHours actuel) async {
    final saisie = await PromptDialog.show(
      context,
      title: 'أوقات ${kWeekdays.firstWhere((j) => j.key == cle).label}',
      message: 'الوقت بصيغة 24 ساعة، مثال 09:00',
      fields: [
        PromptField(name: 'open', label: 'الحلّ', initial: actuel.open),
        PromptField(name: 'close', label: 'السكران', initial: actuel.close),
        PromptField(
            name: 'pause_debut',
            label: 'بداية الراحة (اختياري)',
            initial: actuel.breakStart ?? ''),
        PromptField(
            name: 'pause_fin',
            label: 'آخر الراحة (اختياري)',
            initial: actuel.breakEnd ?? ''),
      ],
    );
    if (saisie == null || !mounted) return;

    final ouverture = saisie['open'];
    final fermeture = saisie['close'];
    if (!_heureValide(ouverture) || !_heureValide(fermeture)) {
      showAppSnack(context, 'الوقت لازم يكون على شكل 09:00');
      return;
    }
    if (ouverture.compareTo(fermeture) >= 0) {
      // Comparaison lexicographique : elle suffit sur du HH:MM zéro-complété,
      // et elle empêche la journée vide qui ne produirait aucun créneau.
      showAppSnack(context, 'السكران لازم يكون بعد الحلّ');
      return;
    }

    final debut = saisie['pause_debut'];
    final fin = saisie['pause_fin'];
    final avecPause = debut.isNotEmpty || fin.isNotEmpty;
    if (avecPause && (!_heureValide(debut) || !_heureValide(fin))) {
      showAppSnack(context, 'وقت الراحة لازم يكون كامل ولا فارغ');
      return;
    }
    if (avecPause && debut.compareTo(fin) >= 0) {
      showAppSnack(context, 'آخر الراحة لازم يكون بعد بدايتها');
      return;
    }

    await _saveDayHours(
      cle,
      DayHours(
        closed: false,
        open: ouverture,
        close: fermeture,
        breakStart: avecPause ? debut : null,
        breakEnd: avecPause ? fin : null,
      ),
    );
  }

  /// `HH:MM` sur 24 heures. Le serveur refuserait le reste, autant le dire ici.
  bool _heureValide(String v) {
    final m = RegExp(r'^([01]\d|2[0-3]):([0-5]\d)$').firstMatch(v);
    return m != null;
  }

  Future<void> _saveDayHours(String cle, DayHours valeur) async {
    final avant = _hours;
    setState(() => _hours = {..._hours, cle: valeur});
    try {
      // Un seul jour est envoyé : le serveur fusionne, les six autres restent
      // tels quels.
      await _repo.updateSalon(widget.salonId, hours: {cle: valeur});
      if (mounted) showAppSnack(context, 'الأوقات تبدّلت ✅', success: true);
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _hours = avant);
      showAppSnack(context, e.message);
    }
  }

  Widget _tabs() {
    final labels = [
      'الخدمات (${_services.length})',
      'المنتجات (${_products.length})',
      'الفريق (${_team.length})',
      'التصاور (${_photos.length})',
      'الأوقات',
    ];
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
      child: Container(
        height: 44,
        decoration: BoxDecoration(
          color: AppColors.card,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: AppColors.border),
        ),
        child: Row(
          children: List.generate(labels.length, (i) {
            final active = _tab == i;
            return Expanded(
              child: GestureDetector(
                onTap: () => setState(() => _tab = i),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 200),
                  margin: const EdgeInsets.all(3),
                  decoration: BoxDecoration(
                    color: active ? AppColors.gold : Colors.transparent,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  alignment: Alignment.center,
                  // Cinq onglets ne tiennent plus à taille fixe sur un
                  // téléphone ordinaire : le libellé se réduit au lieu de
                  // déborder, y compris avec une police système agrandie.
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: Text(labels[i],
                          style: AppTextStyle.dmSans(
                            size: 13,
                            weight: active ? FontWeight.w700 : FontWeight.w400,
                            color: active ? Colors.black : AppColors.sub,
                          )),
                    ),
                  ),
                ),
              ),
            );
          }),
        ),
      ),
    );
  }

  Widget _body() {
    if (_loading) return const AppLoader();
    if (_error != null) return AppError(message: _error!, onRetry: _load);
    return switch (_tab) {
      0 => _servicesList(),
      1 => _productsList(),
      2 => _teamList(),
      3 => _photosGrid(),
      _ => _hoursList(),
    };
  }

  // ── Produits ──────────────────────────────────────────────────────────────
  Widget _productsList() {
    if (_products.isEmpty) {
      return const AppEmpty(
        emoji: '🧴',
        title: 'ما فماش منتجات',
        subtitle: 'زيد منتج بالزر الذهبي — يظهر للحرفاء في صفحة الصالون.',
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 100),
      itemCount: _products.length,
      separatorBuilder: (_, __) => const SizedBox(height: 10),
      itemBuilder: (context, i) {
        final produit = _products[i];
        return Opacity(
          // Un produit retiré de la vente reste listé pour le gérant : lui
          // seul peut le remettre en rayon.
          opacity: produit.active ? 1 : 0.5,
          child: Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppColors.card,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: AppColors.border),
            ),
            child: Row(children: [
              ProductThumb(product: produit, size: 54),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(produit.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTextStyle.dmSans(
                            size: 14, weight: FontWeight.w700)),
                    const SizedBox(height: 5),
                    Wrap(spacing: 8, runSpacing: 4, children: [
                      StockBadge(state: produit.stockState, compact: true),
                      if (produit.onPromotion)
                        PromoBadge(savingsPct: produit.savingsPct),
                      Text('${produit.stock} في المخزون',
                          style: AppTextStyle.dmSans(
                              size: 11, color: AppColors.sub)),
                      if (!produit.active)
                        Text('موقّف',
                            style: AppTextStyle.dmSans(
                                size: 11, color: AppColors.red)),
                    ]),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              Text(formatDt(produit.finalPrice),
                  style: AppTextStyle.playfair(size: 15, color: AppColors.gold)),
              // Boutons resserrés : vendre, stock et le menu tiennent en bout
              // de ligne sur un téléphone ordinaire.
              if (produit.sellable)
                IconButton(
                  tooltip: 'بيع',
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
                  onPressed: () => _sellProduct(produit),
                  icon: const Icon(Icons.point_of_sale_rounded,
                      size: 18, color: AppColors.gold),
                ),
              IconButton(
                tooltip: 'المخزون',
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
                onPressed: () => _openStock(produit),
                icon: const Icon(Icons.inventory_2_outlined,
                    size: 18, color: AppColors.sub),
              ),
              _menu(
                onEdit: () => _editProduct(produit),
                onDelete: () => _deleteProduct(produit),
              ),
            ]),
          ),
        );
      },
    );
  }

  Future<void> _editProduct([Product? produit]) async {
    await ProductEditSheet.show(context,
        salonId: widget.salonId, product: produit);
    if (mounted) await _load();
  }

  Future<void> _sellProduct(Product produit) async {
    final vendu = await SellProductSheet.show(context, produit);
    if (vendu && mounted) await _load();
  }

  Future<void> _openStock(Product produit) async {
    await StockSheet.show(context, produit);
    if (mounted) await _load();
  }

  Future<void> _deleteProduct(Product produit) async {
    // Désactivation, jamais suppression : l'historique du stock doit rester
    // lisible, comme pour les services.
    await _run(
      () => context.read<ProductRepository>().remove(produit.id),
      'تنحّى من البيع',
    );
  }

  Widget _servicesList() {
    if (_services.isEmpty) {
      return const AppEmpty(
        emoji: '✂️',
        title: 'ما فماش خدمات',
        subtitle: 'زيد خدمة بالزر الذهبي — بلا خدمات الحرفاء ما ينجموش يحجزو.',
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 100),
      itemCount: _services.length,
      separatorBuilder: (_, __) => const SizedBox(height: 10),
      itemBuilder: (context, i) {
        final service = _services[i];
        final title =
            service.nameAr.trim().isNotEmpty ? service.nameAr : service.name;
        return Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: AppColors.card,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: AppColors.border),
          ),
          child: Row(children: [
            Text(service.icon, style: const TextStyle(fontSize: 22)),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTextStyle.dmSans(
                            size: 14, weight: FontWeight.w700)),
                    const SizedBox(height: 3),
                    Text(
                        '⏱ ${service.duration} دقيقة · +${service.bufferMin} فاصل',
                        style: AppTextStyle.dmSans(
                            size: 11, color: AppColors.sub)),
                  ]),
            ),
            Text('${service.price.toStringAsFixed(0)} DT',
                style: AppTextStyle.playfair(size: 16, color: AppColors.gold)),
            const SizedBox(width: 6),
            _menu(
              onEdit: () => _editService(service),
              onDelete: () => _deleteService(service),
            ),
          ]),
        );
      },
    );
  }

  Widget _teamList() {
    if (_team.isEmpty) {
      return const AppEmpty(
        emoji: '👥',
        title: 'ما فماش فريق',
        subtitle: 'زيد حجام برقم تليفونو — الحساب يتعمل وحدو.',
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 100),
      itemCount: _team.length,
      separatorBuilder: (_, __) => const SizedBox(height: 10),
      itemBuilder: (context, i) {
        final member = _team[i];
        return Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: AppColors.card,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: AppColors.border),
          ),
          child: Row(children: [
            InitialsAvatar(
              initials: member.initials,
              imageUrl: member.avatarUrl,
              color: member.color,
              size: 46,
              showBadge: true,
              available: member.available,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(member.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTextStyle.dmSans(
                            size: 14, weight: FontWeight.w700)),
                    const SizedBox(height: 3),
                    Text(
                      'كرسي ${member.chairNumber} · '
                      'نسبة ${member.commissionPct.toStringAsFixed(0)}% · '
                      '${member.serviceIds.isEmpty ? 'كل الخدمات' : '${member.serviceIds.length} خدمة'}',
                      style:
                          AppTextStyle.dmSans(size: 11, color: AppColors.sub),
                    ),
                  ]),
            ),
            _menu(
              onEdit: () => _editStaff(member),
              onDelete: () => _removeStaff(member),
              onTimeOff: () => TimeOffSheet.show(
                context,
                salonId: widget.salonId,
                member: member,
              ),
            ),
          ]),
        );
      },
    );
  }

  Widget _menu({
    required VoidCallback onEdit,
    required VoidCallback onDelete,
    VoidCallback? onTimeOff,
  }) {
    return PopupMenuButton<String>(
      color: AppColors.card2,
      icon: const Icon(Icons.more_vert_rounded, color: AppColors.sub, size: 20),
      onSelected: (value) => switch (value) {
        'edit' => onEdit(),
        'timeoff' => onTimeOff?.call(),
        _ => onDelete(),
      },
      itemBuilder: (_) => [
        PopupMenuItem(
          value: 'edit',
          child: Text('بدّل', style: AppTextStyle.dmSans(size: 13)),
        ),
        // Absent pour les services : seuls les coiffeurs prennent des congés.
        if (onTimeOff != null)
          PopupMenuItem(
            value: 'timeoff',
            child: Text('العطل', style: AppTextStyle.dmSans(size: 13)),
          ),
        PopupMenuItem(
          value: 'delete',
          child: Text('نحّي',
              style: AppTextStyle.dmSans(size: 13, color: AppColors.red)),
        ),
      ],
    );
  }
}

// ── Feuille service ────────────────────────────────────────────────────────
class _ServicePayload {
  final String name;
  final String nameAr;
  final double price;
  final int durationMin;
  final int bufferMin;

  /// Null = le taux du coiffeur s'applique. Une couleur laisse moins de marge
  /// qu'une coupe : le salon peut la commissionner à part.
  final double? commissionPct;

  /// Produit consommé, retenu par le salon avant partage.
  final double productCost;

  const _ServicePayload({
    required this.name,
    required this.nameAr,
    required this.price,
    required this.durationMin,
    required this.bufferMin,
    this.commissionPct,
    this.productCost = 0,
  });
}

class _ServiceSheet extends StatefulWidget {
  const _ServiceSheet({this.existing});
  final ServiceItem? existing;

  @override
  State<_ServiceSheet> createState() => _ServiceSheetState();
}

class _ServiceSheetState extends State<_ServiceSheet> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _name;
  late final TextEditingController _nameAr;
  late final TextEditingController _price;
  late final TextEditingController _duration;
  late final TextEditingController _buffer;
  late final TextEditingController _commission;
  late final TextEditingController _productCost;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    _name = TextEditingController(text: e?.name ?? '');
    _nameAr = TextEditingController(text: e?.nameAr ?? '');
    _price = TextEditingController(
        text: e == null ? '' : e.price.toStringAsFixed(0));
    _duration = TextEditingController(text: e == null ? '30' : '${e.duration}');
    _buffer = TextEditingController(text: e == null ? '10' : '${e.bufferMin}');
    // Vide = pas de règle propre à cette prestation : celle du coiffeur
    // s'applique. Préremplir avec 50 imposerait un taux jamais choisi.
    _commission = TextEditingController(
        text: e?.commissionPct == null ? '' : e!.commissionPct!.toStringAsFixed(0));
    _productCost = TextEditingController(
        text: (e?.productCost ?? 0) == 0 ? '' : e!.productCost.toStringAsFixed(0));
  }

  @override
  void dispose() {
    for (final c in [
      _name,
      _nameAr,
      _price,
      _duration,
      _buffer,
      _commission,
      _productCost,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return _SheetShell(
      title: widget.existing == null ? 'خدمة جديدة' : 'بدّل الخدمة',
      child: Form(
        key: _formKey,
        child: Column(children: [
          TextFormField(
            controller: _name,
            textCapitalization: TextCapitalization.words,
            style: AppTextStyle.dmSans(size: 15),
            decoration: const InputDecoration(hintText: 'Nom (Skin fade)'),
            validator: (v) => (v ?? '').trim().length < 2
                ? 'حطّ اسم (حرفين على الأقل)'
                : null,
          ),
          const SizedBox(height: 12),
          TextFormField(
            controller: _nameAr,
            style: AppTextStyle.dmSans(size: 15),
            decoration:
                const InputDecoration(hintText: 'الاسم بالعربي (اختياري)'),
          ),
          const SizedBox(height: 12),
          Row(children: [
            Expanded(
              child: TextFormField(
                controller: _price,
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                style: AppTextStyle.dmSans(size: 15),
                decoration: const InputDecoration(hintText: 'السعر (DT)'),
                validator: (v) {
                  final n = double.tryParse((v ?? '').trim()) ?? 0;
                  return n <= 0 ? 'سعر غالط' : null;
                },
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: TextFormField(
                controller: _duration,
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                style: AppTextStyle.dmSans(size: 15),
                decoration: const InputDecoration(hintText: 'المدة (دق)'),
                validator: (v) {
                  final n = int.tryParse((v ?? '').trim()) ?? 0;
                  return n <= 0 || n > 600 ? 'بين 1 و 600' : null;
                },
              ),
            ),
          ]),
          const SizedBox(height: 12),
          TextFormField(
            controller: _buffer,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            style: AppTextStyle.dmSans(size: 15),
            decoration: const InputDecoration(
              hintText: 'وقت الفاصل بين موعدين (دق)',
            ),
            validator: (v) {
              final n = int.tryParse((v ?? '').trim()) ?? -1;
              return n < 0 || n > 120 ? 'بين 0 و 120' : null;
            },
          ),
          const SizedBox(height: 18),
          // Règles de rémunération propres à cette prestation. Laissées vides,
          // le taux du coiffeur et l'absence de produit s'appliquent : le
          // gérant n'a rien à saisir tant qu'il ne veut pas d'exception.
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: Text('قواعد الخلاص (اختياري)',
                style: AppTextStyle.dmSans(size: 12, color: AppColors.sub)),
          ),
          const SizedBox(height: 8),
          Row(children: [
            Expanded(
              child: TextFormField(
                controller: _commission,
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                style: AppTextStyle.dmSans(size: 15),
                decoration: const InputDecoration(hintText: 'نسبة الحجّام (%)'),
                validator: (v) {
                  final texte = (v ?? '').trim();
                  if (texte.isEmpty) return null;
                  final n = double.tryParse(texte) ?? -1;
                  return n < 0 || n > 100 ? 'بين 0 و 100' : null;
                },
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: TextFormField(
                controller: _productCost,
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                style: AppTextStyle.dmSans(size: 15),
                decoration: const InputDecoration(hintText: 'ثمن المواد (DT)'),
              ),
            ),
          ]),
          const SizedBox(height: 6),
          Text(
            'ثمن المواد يتنحّى قبل التقسيم — الصالون هو اللي شراها',
            style: AppTextStyle.dmSans(size: 11, color: AppColors.sub),
          ),
          const SizedBox(height: 20),
          GoldButton(
            text: 'سجّل',
            onPressed: () {
              if (!_formKey.currentState!.validate()) return;
              final commission = _commission.text.trim();
              Navigator.pop(
                context,
                _ServicePayload(
                  name: _name.text.trim(),
                  nameAr: _nameAr.text.trim(),
                  price: double.parse(_price.text.trim()),
                  durationMin: int.parse(_duration.text.trim()),
                  bufferMin: int.parse(_buffer.text.trim()),
                  commissionPct:
                      commission.isEmpty ? null : double.parse(commission),
                  productCost:
                      double.tryParse(_productCost.text.trim()) ?? 0,
                ),
              );
            },
          ),
        ]),
      ),
    );
  }
}

// ── Feuille coiffeur ───────────────────────────────────────────────────────
class _StaffPayload {
  final String phone;
  final String name;
  final int chair;
  final double commissionPct;
  final List<String> serviceIds;
  final List<String> daysOff;

  const _StaffPayload({
    required this.phone,
    required this.name,
    required this.chair,
    required this.commissionPct,
    required this.serviceIds,
    required this.daysOff,
  });
}

class _StaffSheet extends StatefulWidget {
  const _StaffSheet({this.existing, required this.services});
  final Coiffeur? existing;
  final List<ServiceItem> services;

  @override
  State<_StaffSheet> createState() => _StaffSheetState();
}

class _StaffSheetState extends State<_StaffSheet> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _phone;
  late final TextEditingController _name;
  late int _chair;
  late double _commission;
  late Set<String> _serviceIds;
  late Set<String> _daysOff;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    _phone = TextEditingController();
    _name = TextEditingController(text: e?.name ?? '');
    _chair = e?.chairNumber ?? 1;
    _commission = e?.commissionPct ?? 50;
    _serviceIds = {...?e?.serviceIds};
    _daysOff = {...?e?.daysOff};
  }

  @override
  void dispose() {
    _phone.dispose();
    _name.dispose();
    super.dispose();
  }

  /// Jours de repos hebdomadaires du coiffeur.
  ///
  /// Distinct des horaires du salon : celui-ci peut ouvrir six jours sur sept
  /// pendant qu'un coiffeur se repose le lundi. Sans ce réglage, ses créneaux
  /// du lundi restaient réservables et le client se déplaçait pour rien.
  Widget _buildDaysOff() {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Align(
        alignment: Alignment.centerRight,
        child: Text(
          _daysOff.isEmpty ? 'أيّام الراحة : ما فماش' : 'أيّام الراحة',
          style: AppTextStyle.dmSans(
              size: 12, weight: FontWeight.w600, color: AppColors.sub),
        ),
      ),
      const SizedBox(height: 8),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: kWeekdays.map((jour) {
          final repos = _daysOff.contains(jour.key);
          return GestureDetector(
            onTap: () => setState(() {
              repos ? _daysOff.remove(jour.key) : _daysOff.add(jour.key);
            }),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: repos
                    ? AppColors.red.withValues(alpha: 0.15)
                    : AppColors.card,
                borderRadius: BorderRadius.circular(12),
                border:
                    Border.all(color: repos ? AppColors.red : AppColors.border),
              ),
              child: Text(jour.label,
                  style: AppTextStyle.dmSans(
                    size: 12,
                    color: repos ? AppColors.red : AppColors.text,
                  )),
            ),
          );
        }).toList(),
      ),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final isNew = widget.existing == null;
    return _SheetShell(
      title: isNew ? 'زيد حجام' : 'بدّل الحجام',
      child: Form(
        key: _formKey,
        child: Column(children: [
          if (isNew) ...[
            TextFormField(
              controller: _phone,
              keyboardType: TextInputType.phone,
              inputFormatters: [
                FilteringTextInputFormatter.allow(RegExp(r'[0-9+ ]')),
                LengthLimitingTextInputFormatter(16),
              ],
              style: AppTextStyle.dmSans(size: 15),
              decoration: const InputDecoration(hintText: 'رقم التليفون'),
              validator: (v) {
                final digits = (v ?? '').replaceAll(RegExp(r'\D'), '');
                return digits.length < 8 ? 'رقم ناقص' : null;
              },
            ),
            const SizedBox(height: 6),
            Text(
              'كان ما عندوش حساب، يتعمّلو وحدو.',
              style: AppTextStyle.dmSans(size: 11, color: AppColors.sub),
            ),
            const SizedBox(height: 12),
          ],
          TextFormField(
            controller: _name,
            textCapitalization: TextCapitalization.words,
            style: AppTextStyle.dmSans(size: 15),
            decoration: const InputDecoration(hintText: 'الاسم'),
            validator: (v) => (v ?? '').trim().isEmpty ? 'حطّ الاسم' : null,
          ),
          const SizedBox(height: 16),
          _row('الكرسي', '$_chair'),
          Slider(
            value: _chair.toDouble(),
            min: 1,
            max: 12,
            divisions: 11,
            activeColor: AppColors.gold,
            inactiveColor: AppColors.border,
            onChanged: (v) => setState(() => _chair = v.round()),
          ),
          _row('نسبتو', '${_commission.toStringAsFixed(0)}%'),
          Slider(
            value: _commission,
            min: 0,
            max: 100,
            divisions: 20,
            activeColor: AppColors.gold,
            inactiveColor: AppColors.border,
            onChanged: (v) => setState(() => _commission = v),
          ),
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerRight,
            child: Text(
              _serviceIds.isEmpty
                  ? 'الخدمات المسموحة : الكل'
                  : 'الخدمات المسموحة : ${_serviceIds.length}',
              style: AppTextStyle.dmSans(
                  size: 12, weight: FontWeight.w600, color: AppColors.sub),
            ),
          ),
          const SizedBox(height: 8),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 150),
            child: SingleChildScrollView(
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: widget.services.map((service) {
                  final selected = _serviceIds.contains(service.id);
                  final title = service.nameAr.trim().isNotEmpty
                      ? service.nameAr
                      : service.name;
                  return GestureDetector(
                    onTap: () => setState(() {
                      selected
                          ? _serviceIds.remove(service.id)
                          : _serviceIds.add(service.id);
                    }),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 8),
                      decoration: BoxDecoration(
                        color: selected
                            ? AppColors.gold.withValues(alpha: 0.15)
                            : AppColors.card,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                            color:
                                selected ? AppColors.gold : AppColors.border),
                      ),
                      child: Text(title,
                          style: AppTextStyle.dmSans(
                            size: 12,
                            color: selected ? AppColors.gold : AppColors.text,
                          )),
                    ),
                  );
                }).toList(),
              ),
            ),
          ),
          const SizedBox(height: 18),
          _buildDaysOff(),
          const SizedBox(height: 20),
          GoldButton(
            text: 'سجّل',
            onPressed: () {
              if (!_formKey.currentState!.validate()) return;
              Navigator.pop(
                context,
                _StaffPayload(
                  phone: _phone.text.trim(),
                  name: _name.text.trim(),
                  chair: _chair,
                  commissionPct: _commission,
                  serviceIds: _serviceIds.toList(),
                  daysOff: _daysOff.toList(),
                ),
              );
            },
          ),
        ]),
      ),
    );
  }

  Widget _row(String label, String value) => Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label,
              style: AppTextStyle.dmSans(
                  size: 12, weight: FontWeight.w600, color: AppColors.sub)),
          Text(value,
              style: AppTextStyle.dmSans(size: 13, weight: FontWeight.w700)),
        ],
      );
}

class _SheetShell extends StatelessWidget {
  const _SheetShell({required this.title, required this.child});

  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding:
          EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: Container(
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 28),
        decoration: const BoxDecoration(
          color: AppColors.card2,
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
          border: Border(top: BorderSide(color: AppColors.border)),
        ),
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: AppColors.border,
                borderRadius: BorderRadius.circular(50),
              ),
            ),
            const SizedBox(height: 18),
            Text(title, style: AppTextStyle.playfair(size: 20)),
            const SizedBox(height: 20),
            child,
          ]),
        ),
      ),
    );
  }
}
