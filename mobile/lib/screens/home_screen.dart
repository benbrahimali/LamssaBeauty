import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';

import '../data/models.dart';
import '../data/product.dart';
import '../data/promotion.dart';
import '../data/repositories/booking_repository.dart';
import '../data/repositories/product_repository.dart';
import '../data/repositories/promotion_repository.dart';
import '../data/repositories/style_dna_repository.dart';
import '../state/auth_controller.dart';
import '../state/notifications_controller.dart';
import '../core/location.dart';
import '../state/salons_controller.dart';
import '../core/env.dart';
import '../theme/app_theme.dart';
import '../widgets/async_states.dart';
import '../widgets/bottom_nav.dart';
import '../widgets/live_product_card.dart';
import '../widgets/promotion_card.dart';
import '../widgets/common_widgets.dart';
import 'my_bookings_screen.dart';
import '../widgets/salon_search_field.dart';

class HomeScreen extends StatefulWidget {
  final Function(Salon) onGoSalon;
  final Function(Coiffeur) onGoCoiffeur;

  /// Changer d'onglet, par son nom.
  ///
  /// C'était un index. Or les onglets ne sont pas les mêmes d'un rôle à
  /// l'autre : « 2 » désignait la cloche au moment où la ligne a été écrite,
  /// puis les reels se sont glissés dans la liste et la cloche a silencieusement
  /// changé de destination. Avec un nom, ce glissement ne peut plus arriver.
  final ValueChanged<LamssaTab> onNav;
  final VoidCallback? onStyleDna;

  const HomeScreen({
    super.key,
    required this.onGoSalon,
    required this.onGoCoiffeur,
    required this.onNav,
    this.onStyleDna,
  });

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  Future<List<Booking>>? _upcoming;

  /// Les remises en cours autour du client.
  ///
  /// Vides tant qu'elles ne sont pas chargées, et la section disparaît s'il
  /// n'y en a aucune : un bandeau « عروض » sur une liste vide fait croire à
  /// une panne.
  List<LivePromotion> _promotions = const [];
  List<LiveProduct> _produits = const [];

  /// Style DNA n'existe que si le serveur a une clé de modèle vision — sinon la
  /// carte enverrait l'utilisateur vers un écran qui ne peut que échouer.
  bool _styleDnaAvailable = false;

  /// Vrai pendant une recherche de position déclenchée par l'utilisateur.
  bool _localisation = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      context.read<SalonsController>().load();
      _reloadUpcoming();
      // La position d'abord : les remises se cherchent autour du client, pas
      // au hasard de la base.
      await _localiser(silencieux: true);
      if (!mounted) return;
      await _chargerPromotions();
      if (!mounted) return;
      await _chargerProduits();
      if (!mounted) return;

      final available = await context.read<StyleDnaRepository>().isAvailable();
      if (mounted) setState(() => _styleDnaAvailable = available);
    });
  }

  /// Trie les salons par distance réelle.
  ///
  /// La section s'appelle « قريب منك » : sans position, elle mentait — les
  /// salons arrivaient dans l'ordre du serveur, pas par proximité. La
  /// tentative d'ouverture est silencieuse ; si elle échoue, l'écran propose
  /// le geste au lieu d'insister.
  Future<void> _localiser({bool silencieux = false}) async {
    final salons = context.read<SalonsController>();
    if (salons.hasPosition && silencieux) return;

    if (!silencieux) setState(() => _localisation = true);
    try {
      final position = await resolvePosition(context, silencieux: silencieux);
      if (!mounted || position == null) return;
      salons.setPosition(position.position.latitude, position.position.longitude);
      await salons.refresh();
    } finally {
      if (mounted && !silencieux) setState(() => _localisation = false);
    }
  }

  /// Invite discrète, affichée seulement tant qu'on n'a pas de position.
  Widget _buildLocationPrompt(SalonsController salons) {
    if (salons.hasPosition) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 0, 24, 12),
      child: GestureDetector(
        onTap: _localisation ? null : () => _localiser(),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: AppColors.gold.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: AppColors.gold.withValues(alpha: 0.3)),
          ),
          child: Row(children: [
            if (_localisation)
              const SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(
                    strokeWidth: 2, color: AppColors.gold),
              )
            else
              const Icon(Icons.my_location, size: 16, color: AppColors.gold),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'حدّد موقعك باش نرتّبولك الصالونات حسب القرب',
                maxLines: 2,
                style: AppTextStyle.dmSans(size: 12, color: AppColors.gold),
              ),
            ),
          ]),
        ),
      ),
    );
  }

  /// Charge les remises en cours, au plus près si la position est connue.
  ///
  /// Une promotion manquante n'est pas une panne de l'accueil : en cas
  /// d'échec la section disparaît, le reste de l'écran reste debout.
  Future<void> _chargerPromotions() async {
    final salons = context.read<SalonsController>();
    try {
      final trouvees = await context.read<PromotionRepository>().live(
            lat: salons.lat,
            lng: salons.lng,
          );
      if (mounted) setState(() => _promotions = trouvees);
    } catch (_) {
      if (mounted) setState(() => _promotions = const []);
    }
  }

  /// Charge les rayons des salons alentour (§3.9).
  ///
  /// Une seule page ici : l'accueil montre, il n'inventorie pas. La suite se
  /// déroule sur l'écran du salon, où le client sait déjà ce qu'il cherche.
  ///
  /// Comme pour les remises, un échec efface la section plutôt que l'écran :
  /// un rayon indisponible ne doit pas empêcher de trouver un coiffeur.
  Future<void> _chargerProduits() async {
    final salons = context.read<SalonsController>();
    try {
      final page = await context.read<ProductRepository>().live(
            lat: salons.lat,
            lng: salons.lng,
            limit: 12,
          );
      if (mounted) setState(() => _produits = page.items);
    } catch (_) {
      if (mounted) setState(() => _produits = const []);
    }
  }

  void _reloadUpcoming() {
    final auth = context.read<AuthController>();
    if (auth.status != AuthStatus.loggedIn) {
      setState(() => _upcoming = null);
      return;
    }
    setState(() {
      _upcoming = context.read<BookingRepository>().mine(upcoming: true);
    });
  }

  @override
  Widget build(BuildContext context) {
    final salons = context.watch<SalonsController>();

    return Scaffold(
      backgroundColor: AppColors.bg,
      body: RefreshIndicator(
        color: AppColors.gold,
        backgroundColor: AppColors.card,
        onRefresh: () async {
          await salons.refresh();
          _reloadUpcoming();
          await _chargerPromotions();
          await _chargerProduits();
        },
        child: CustomScrollView(
          slivers: [
            SliverToBoxAdapter(child: _buildHeader()),
            SliverToBoxAdapter(child: _buildSearch(salons)),
            SliverToBoxAdapter(child: _buildFilters(salons)),
            SliverToBoxAdapter(child: Padding(
              padding: const EdgeInsets.fromLTRB(24, 8, 24, 14),
              child: SectionHeader(
                title: 'قريب منك 📍',
                actionLabel: 'شوف الكل',
                onAction: () => widget.onNav(LamssaTab.explore),
              ),
            )),
            SliverToBoxAdapter(child: _buildLocationPrompt(salons)),
            SliverToBoxAdapter(child: _buildNearbySalons(salons)),
            if (_promotions.isNotEmpty) ...[
              const SliverToBoxAdapter(child: Padding(
                padding: EdgeInsets.fromLTRB(24, 24, 24, 14),
                child: SectionHeader(title: 'عروض اليوم 🏷️'),
              )),
              SliverToBoxAdapter(child: _buildPromotions()),
            ],
            if (_produits.isNotEmpty) ...[
              const SliverToBoxAdapter(child: Padding(
                padding: EdgeInsets.fromLTRB(24, 24, 24, 14),
                child: SectionHeader(title: 'جديد في الرفوف 🧴'),
              )),
              SliverToBoxAdapter(child: _buildProduits()),
            ],
            if (salons.featuredStaff.isNotEmpty) ...[
              const SliverToBoxAdapter(child: Padding(
                padding: EdgeInsets.fromLTRB(24, 24, 24, 14),
                child: SectionHeader(title: 'حجامين ترند 🔥'),
              )),
              SliverToBoxAdapter(child: _buildCoiffeurs(salons.featuredStaff)),
            ],
            if (_styleDnaAvailable) SliverToBoxAdapter(child: _buildStyleDNA()),
            SliverToBoxAdapter(child: _buildUpcomingBooking()),
            const SliverToBoxAdapter(child: SizedBox(height: 110)),
          ],
        ),
      ),
    );
  }

  Widget _buildHeader() {
    final auth = context.watch<AuthController>();
    final user = auth.user;
    final unread = context.watch<NotificationsController>().unread;
    final name = user?.name.trim().isNotEmpty == true ? user!.name : 'ضيف';

    return Padding(
      padding: EdgeInsets.fromLTRB(24, MediaQuery.of(context).padding.top + 20, 24, 20),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('🌙 مساء النور,',
                  style: GoogleFonts.dmSans(fontSize: 13, color: AppColors.sub)),
              const SizedBox(height: 4),
              Text('$name ✨',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: GoogleFonts.playfairDisplay(
                    fontSize: 26, fontWeight: FontWeight.w700, color: AppColors.text,
                  )),
            ]),
          ),
          Row(children: [
            GestureDetector(
              onTap: () => widget.onNav(LamssaTab.notifications),
              child: Container(
                width: 42, height: 42,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: AppColors.card,
                  border: Border.all(color: AppColors.border),
                ),
                child: Stack(alignment: Alignment.center, children: [
                  const Icon(Icons.notifications_rounded, color: AppColors.sub, size: 20),
                  if (unread > 0)
                    Positioned(
                      top: 6, right: 6,
                      child: Container(
                        width: 10, height: 10,
                        decoration: const BoxDecoration(
                            color: AppColors.red, shape: BoxShape.circle),
                      ),
                    ),
                ]),
              ),
            ),
            const SizedBox(width: 10),
            InitialsAvatar(
              initials: initialsOf(name),
              color: AppColors.gold,
              size: 44,
              imageUrl: auth.canHaveAvatar ? user?.avatarUrl : null,
            ),
          ]),
        ],
      ),
    );
  }

  Widget _buildSearch(SalonsController salons) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
      child: SalonSearchField(
        query: salons.query,
        onSearch: salons.setQuery,
        // L'épingle trie « قريب منك » par distance réelle, et redemande la
        // position si l'utilisateur s'est déplacé.
        onLocate: () {
          if (!_localisation) _localiser();
        },
        locating: _localisation,
        located: salons.hasPosition,
      ),
    );
  }

  Widget _buildFilters(SalonsController salons) {
    final filters = <Map<String, Object?>>[
      {'id': null, 'label': '🏪 الكل'},
      {'id': SalonType.barbershop, 'label': '💈 رجال'},
      {'id': SalonType.femme, 'label': '💅 نساء'},
      {'id': SalonType.mixte, 'label': '✨ Mixte'},
      {'id': SalonType.mariage, 'label': '👰 عرايس'},
    ];
    return SizedBox(
      height: 40,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 24),
        itemCount: filters.length,
        separatorBuilder: (_, __) => const SizedBox(width: 10),
        itemBuilder: (context, i) {
          final filter = filters[i];
          return FilterPill(
            label: filter['label'] as String,
            active: salons.type == filter['id'],
            onTap: () => salons.setType(filter['id'] as SalonType?),
          );
        },
      ),
    );
  }

  Widget _buildNearbySalons(SalonsController salons) {
    if (salons.loading && salons.salons.isEmpty) {
      return SizedBox(
        height: SalonCard.heightIn(context),
        child: const AppLoader(),
      );
    }
    if (salons.error != null && salons.salons.isEmpty) {
      return SizedBox(
        height: SalonCard.heightIn(context),
        child: AppError(message: salons.error!, onRetry: salons.refresh),
      );
    }
    if (salons.salons.isEmpty) {
      return SizedBox(
        height: SalonCard.heightIn(context),
        child: const AppEmpty(
          emoji: '🔍',
          title: 'Aucun salon trouvé',
          subtitle: 'Change de filtre ou élargis ta recherche.',
        ),
      );
    }

    return SizedBox(
      height: SalonCard.heightIn(context),
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 24),
        itemCount: salons.salons.length,
        separatorBuilder: (_, __) => const SizedBox(width: 14),
        itemBuilder: (context, i) {
          final salon = salons.salons[i];
          return GestureDetector(
            onTap: () => widget.onGoSalon(salon),
            child: SalonCard(salon: salon),
          );
        },
      ),
    );
  }

  Widget _buildPromotions() {
    return SizedBox(
      height: LivePromotionCard.hauteur,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 24),
        itemCount: _promotions.length,
        separatorBuilder: (_, __) => const SizedBox(width: 12),
        itemBuilder: (context, i) {
          final promo = _promotions[i];
          return LivePromotionCard(
            promo: promo,
            // La remise est dans un salon précis : la carte mène à sa fiche,
            // là où elle s'applique vraiment.
            onTap: () => widget.onGoSalon(Salon(
              id: promo.salonId,
              name: promo.salonName,
              type: SalonType.mixte,
            )),
          );
        },
      ),
    );
  }

  Widget _buildProduits() {
    return SizedBox(
      height: LiveProductCard.hauteur,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 24),
        itemCount: _produits.length,
        separatorBuilder: (_, __) => const SizedBox(width: 12),
        itemBuilder: (context, i) {
          final article = _produits[i];
          return LiveProductCard(
            article: article,
            // Le produit se vend au comptoir : la carte mène au salon, pas à
            // un panier. On ne promet pas une livraison qui n'existe pas.
            onTap: () => widget.onGoSalon(Salon(
              id: article.salonId,
              name: article.salonName,
              type: SalonType.mixte,
            )),
          );
        },
      ),
    );
  }

  Widget _buildCoiffeurs(List<Coiffeur> coiffeurs) {
    return SizedBox(
      height: CoiffeurCard.heightIn(context),
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 24),
        itemCount: coiffeurs.length,
        separatorBuilder: (_, __) => const SizedBox(width: 12),
        itemBuilder: (context, i) {
          final coiffeur = coiffeurs[i];
          return GestureDetector(
            onTap: () => widget.onGoCoiffeur(coiffeur),
            child: CoiffeurCard(coiffeur: coiffeur),
          );
        },
      ),
    );
  }

  Widget _buildStyleDNA() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 24, 24, 0),
      child: GestureDetector(
        onTap: widget.onStyleDna,
        child: Container(
          decoration: BoxDecoration(
            gradient: LinearGradient(colors: [
              AppColors.gold.withValues(alpha: 0.15),
              AppColors.pink.withValues(alpha: 0.1),
            ]),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: AppColors.gold.withValues(alpha: 0.3)),
          ),
          padding: const EdgeInsets.all(20),
          child: Row(children: [
            Container(
              width: 48, height: 48,
              decoration: BoxDecoration(
                color: AppColors.gold.withValues(alpha: 0.2),
                borderRadius: BorderRadius.circular(14),
              ),
              alignment: Alignment.center,
              child: const Text('🧬', style: TextStyle(fontSize: 24)),
            ),
            const SizedBox(width: 14),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('✨ Style DNA — جديد', style: GoogleFonts.dmSans(
                fontSize: 11, letterSpacing: 2, color: AppColors.gold,
                fontWeight: FontWeight.w600,
              )),
              const SizedBox(height: 4),
              Text('شوف ستايلك المناسب', style: GoogleFonts.playfairDisplay(
                fontSize: 17, fontWeight: FontWeight.w700, color: AppColors.text,
              )),
              const SizedBox(height: 3),
              Text('حط سيلفي والـ AI يقترحلك أحسن تريند', style: GoogleFonts.dmSans(
                fontSize: 12, color: AppColors.sub,
              )),
            ])),
          ]),
        ),
      ),
    );
  }

  Widget _buildUpcomingBooking() {
    final future = _upcoming;
    if (future == null) return const SizedBox.shrink();

    return FutureBuilder<List<Booking>>(
      future: future,
      builder: (context, snapshot) {
        final bookings = snapshot.data ?? const <Booking>[];
        if (bookings.isEmpty) return const SizedBox.shrink();

        // Le backend trie du plus récent au plus ancien : le prochain RDV est le dernier.
        final next = bookings.last;
        return Padding(
          padding: const EdgeInsets.fromLTRB(24, 14, 24, 0),
          child: GestureDetector(
            onTap: () async {
              await Navigator.of(context).push(MaterialPageRoute(
                builder: (_) => const MyBookingsScreen(),
              ));
              // Le client a pu annuler depuis la liste : on resynchronise.
              _reloadUpcoming();
            },
            child: Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: AppColors.green.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: AppColors.green.withValues(alpha: 0.2)),
            ),
            child: Row(children: [
              Container(
                width: 44, height: 44,
                decoration: BoxDecoration(
                  color: AppColors.green.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(12),
                ),
                alignment: Alignment.center,
                child: const Text('📅', style: TextStyle(fontSize: 20)),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('موعدك القادم', style: GoogleFonts.dmSans(
                    fontWeight: FontWeight.w600, fontSize: 14, color: AppColors.text,
                  )),
                  const SizedBox(height: 2),
                  Text(
                    '${next.date} — ${next.time} · ${next.service}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: GoogleFonts.dmSans(fontSize: 12, color: AppColors.sub),
                  ),
                ]),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                decoration: BoxDecoration(
                  color: AppColors.green.withValues(alpha: 0.2),
                  borderRadius: BorderRadius.circular(50),
                ),
                child: Text(next.status.label, style: GoogleFonts.dmSans(
                  fontSize: 11, fontWeight: FontWeight.w600, color: AppColors.green,
                )),
              ),
              const SizedBox(width: 6),
              const Icon(Icons.chevron_right, size: 18, color: AppColors.sub),
            ]),
            ),
          ),
        );
      },
    );
  }
}

// ── Sub-widgets ───────────────────────────────────────────────────
/// Carte salon des listes horizontales de l'accueil.
class SalonCard extends StatelessWidget {
  final Salon salon;
  const SalonCard({super.key, required this.salon});

  /// Hauteur du visuel en tête de carte — la seule partie qui ne bouge pas.
  static const imageHeight = 140.0;
  static const cardWidth = 240.0;

  /// Hauteur à réserver dans la liste.
  ///
  /// Elle était figée à 210 px : les cartes affichant un prix débordaient de
  /// 15 px, et n'importe quel agrandissement de la police système cassait les
  /// autres. Le bloc texte suit donc le réglage d'accessibilité de l'appareil.
  static double heightIn(BuildContext context) {
    const padding = 26.0;      // EdgeInsets.fromLTRB(14, 12, 14, 14)
    // Nom + ligne d'infos — deux lignes depuis que le prix est passé sur la
    // vitrine. Mesuré à 204 px au total avec les polices de test ; on réserve
    // un peu plus, car DM Sans rendu sur l'appareil est plus haut que la
    // police de substitution des tests, et c'est cet écart qui avait produit
    // les 15 px de débordement. Pas davantage : une réserve trop large
    // laisserait une bande vide sous chaque carte.
    const textBlock = 52.0;
    return imageHeight +
        padding +
        MediaQuery.textScalerOf(context).scale(textBlock);
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      width: cardWidth,
      decoration: BoxDecoration(
        color: AppColors.card,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppColors.border),
      ),
      clipBehavior: Clip.hardEdge,
      child: Column(
        // Sans étirement, le bloc visuel se réduisait à la largeur du
        // monogramme : une bande étroite au milieu d'une carte vide, au lieu
        // d'une vitrine pleine largeur.
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildVisual(),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(salon.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.dmSans(
                        fontWeight: FontWeight.w700,
                        fontSize: 15,
                        color: AppColors.text,
                      )),
                  const SizedBox(height: 7),
                  _buildMeta(),
                ]),
          ),
        ],
      ),
    );
  }

  /// La vitrine : photo si elle existe, monogramme sinon.
  Widget _buildVisual() {
    return SizedBox(
      height: imageHeight,
      child: Stack(fit: StackFit.expand, children: [
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              colors: [salon.color, salon.accent.withValues(alpha: 0.13)],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
          ),
          child: salon.photos.isEmpty
              ? Center(
                  child: Text(salon.initials,
                      style: GoogleFonts.playfairDisplay(
                        fontSize: 46,
                        fontWeight: FontWeight.w900,
                        color: salon.accent,
                        shadows: [
                          Shadow(
                              color: salon.accent.withValues(alpha: 0.5),
                              blurRadius: 20)
                        ],
                      )),
                )
              // La photo prime sur les initiales : c'est elle qui fait cliquer.
              : CachedNetworkImage(
                  imageUrl: Env.mediaUrl(salon.photos.first),
                  fit: BoxFit.cover,
                  placeholder: (_, __) => const SizedBox.shrink(),
                  // En cas d'échec on ne met rien : le dégradé de la carte
                  // reste visible, ce qui vaut mieux qu'une icône cassée.
                  errorWidget: (_, __, ___) => const SizedBox.shrink(),
                ),
        ),
        // Voile bas : le badge et le prix restent lisibles sur une photo
        // claire, sans assombrir la vitrine entière.
        const Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          height: 56,
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.bottomCenter,
                end: Alignment.topCenter,
                colors: [Color(0xCC000000), Color(0x00000000)],
              ),
            ),
          ),
        ),
        Positioned(top: 10, right: 10, child: _buildStatus()),
        // Le badge de remise se lit depuis la liste : sans lui, il fallait
        // ouvrir chaque fiche pour savoir laquelle en faisait une.
        if (salon.hasPromotions)
          const Positioned(top: 10, left: 10, child: _BadgePromo()),
        if (salon.price.isNotEmpty)
          Positioned(bottom: 10, right: 10, child: _buildPrice()),
      ]),
    );
  }

  Widget _buildStatus() {
    final ouvert = salon.open;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: ouvert
            ? AppColors.green.withValues(alpha: 0.9)
            : AppColors.red.withValues(alpha: 0.85),
        borderRadius: BorderRadius.circular(50),
      ),
      child: Text(ouvert ? 'مفتوح' : 'مغلق',
          style: GoogleFonts.dmSans(
              fontSize: 10, fontWeight: FontWeight.w700, color: Colors.white)),
    );
  }

  Widget _buildPrice() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
      decoration: BoxDecoration(
        color: AppColors.gold,
        borderRadius: BorderRadius.circular(50),
      ),
      child: Text(salon.price,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: GoogleFonts.dmSans(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: Colors.black)),
    );
  }

  /// Note et distance, sur une seule ligne.
  Widget _buildMeta() {
    return Row(children: [
      // Un salon sans avis affichait « 0.0 ★ », ce qui se lit comme une
      // mauvaise note alors qu'il vient d'ouvrir.
      if (salon.reviews == 0)
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
          decoration: BoxDecoration(
            color: AppColors.gold.withValues(alpha: 0.14),
            borderRadius: BorderRadius.circular(6),
          ),
          child: Text('جديد',
              style: GoogleFonts.dmSans(
                  fontSize: 10,
                  fontWeight: FontWeight.w700,
                  color: AppColors.gold)),
        )
      else ...[
        const Icon(Icons.star_rounded, size: 14, color: AppColors.gold),
        const SizedBox(width: 3),
        Text(salon.rating.toStringAsFixed(1),
            style: GoogleFonts.dmSans(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: AppColors.text)),
        const SizedBox(width: 3),
        Text('(${salon.reviews})',
            style: GoogleFonts.dmSans(fontSize: 11, color: AppColors.sub)),
      ],
      if (salon.distance.isNotEmpty) ...[
        const SizedBox(width: 10),
        const Icon(Icons.location_on_rounded, size: 13, color: AppColors.sub),
        const SizedBox(width: 2),
        // Le nom prend la place, la distance cède : elle reste lisible même
        // tronquée, un nom coupé au milieu ne l'est pas.
        Flexible(
          child: Text(salon.distance,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: GoogleFonts.dmSans(fontSize: 12, color: AppColors.sub)),
        ),
      ],
    ]);
  }
}

/// Carte coiffeur des listes horizontales de l'accueil.
class CoiffeurCard extends StatelessWidget {
  final Coiffeur coiffeur;
  const CoiffeurCard({super.key, required this.coiffeur});

  static const avatarSize = 56.0;

  /// Même raison que pour [SalonCard.heightIn] : trois lignes de texte sous
  /// l'avatar, dont la hauteur dépend du réglage système.
  static double heightIn(BuildContext context) {
    const padding = 32.0;      // symmetric(vertical: 16)
    // Prénom + rôle + note : 59 px mesurés, arrondis pour la même raison.
    const textBlock = 64.0;
    return avatarSize +
        padding +
        MediaQuery.textScalerOf(context).scale(textBlock);
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 120,
      decoration: BoxDecoration(
        color: AppColors.card,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: AppColors.border),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
      child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
        InitialsAvatar(
          initials: coiffeur.initials,
          imageUrl: coiffeur.avatarUrl,
          color: coiffeur.color,
          size: avatarSize,
          showBadge: true,
          available: coiffeur.available,
        ),
        const SizedBox(height: 8),
        Text(
          coiffeur.name.split(' ').first,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: GoogleFonts.dmSans(
              fontSize: 13, fontWeight: FontWeight.w600, color: AppColors.text),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 2),
        Text(coiffeur.role,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: GoogleFonts.dmSans(fontSize: 10, color: AppColors.sub),
            textAlign: TextAlign.center),
        const SizedBox(height: 4),
        Text('⭐ ${coiffeur.rating.toStringAsFixed(1)} · ${coiffeur.cuts}+',
            style: GoogleFonts.dmSans(
                fontSize: 10, color: AppColors.gold, fontWeight: FontWeight.w600)),
      ]),
    );
  }
}

/// « Ce salon fait une promotion », lisible depuis la liste (§3.10).
///
/// Volontairement sans chiffre : la carte ne connaît qu'un drapeau, et
/// afficher « -20 % » alors que la remise porte sur un seul article
/// promettrait plus que le salon ne tient.
class _BadgePromo extends StatelessWidget {
  const _BadgePromo();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: AppColors.pink.withValues(alpha: 0.92),
        borderRadius: BorderRadius.circular(50),
      ),
      child: Text('🔥 عروض',
          maxLines: 1,
          softWrap: false,
          style: GoogleFonts.dmSans(
              fontSize: 10, fontWeight: FontWeight.w700, color: Colors.black)),
    );
  }
}
