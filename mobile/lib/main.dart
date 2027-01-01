import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:provider/provider.dart';

import 'app_providers.dart';
import 'core/api_exception.dart';
import 'core/notification_route.dart';
import 'core/push_service.dart';
import 'core/staff_booking.dart';
import 'data/repositories/salon_repository.dart';
import 'data/models.dart';
import 'screens/auth_screen.dart';
import 'screens/booking_screen.dart';
import 'screens/caisse_screen.dart';
import 'screens/coiffeur_dashboard_screen.dart';
import 'screens/coiffeur_profile_screen.dart';
import 'screens/create_salon_screen.dart';
import 'screens/explore_screen.dart';
import 'screens/home_screen.dart';
import 'screens/landing_screen.dart';
import 'screens/manage_salon_screen.dart';
import 'screens/my_bookings_screen.dart';
import 'screens/notifications_screen.dart';
import 'screens/onboarding_screen.dart';
import 'screens/owner_dashboard_screen.dart';
import 'screens/profile_screen.dart';
import 'screens/reels_screen.dart';
import 'screens/salon_detail_screen.dart';
import 'screens/splash_screen.dart';
import 'screens/style_dna_screen.dart';
import 'screens/trending_screen.dart';
import 'state/auth_controller.dart';
import 'state/booking_controller.dart';
import 'state/cash_controller.dart';
import 'state/notifications_controller.dart';
import 'state/portfolio_controller.dart';
import 'theme/app_theme.dart';
import 'widgets/async_states.dart';
import 'widgets/bottom_nav.dart';
import 'widgets/swipe_pager.dart';
import 'widgets/reviews_moderation_sheet.dart';
import 'widgets/my_reviews.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    statusBarIconBrightness: Brightness.light,
    systemNavigationBarColor: AppColors.bg,
    systemNavigationBarIconBrightness: Brightness.light,
  ));
  runApp(const AppProviders(child: LamssaApp()));
}

class LamssaApp extends StatelessWidget {
  const LamssaApp({super.key});

  /// Locale de l'interface (§2.5).
  ///
  /// L'app est écrite en arabe tunisien : l'arabe est donc la locale par défaut,
  /// y compris pour un invité. Sans ça, du texte arabe serait rendu en base LTR
  /// — ponctuation, icônes et alignements se retrouvent du mauvais côté.
  static Locale localeFor(String? userLocale) =>
      userLocale == 'fr' ? const Locale('fr') : const Locale('ar');

  @override
  Widget build(BuildContext context) {
    // `watch` : changer de langue depuis le profil doit repeindre toute l'app.
    final locale = localeFor(context.watch<AuthController>().user?.locale);

    return MaterialApp(
      title: 'LAMSSA',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.dark,
      locale: locale,
      supportedLocales: const [Locale('ar'), Locale('fr')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      home: const _AppShell(),
    );
  }
}

// ── Screen states ─────────────────────────────────────────────────
enum _Screen { splash, onboarding, landing, auth, main, styleDna }

class _AppShell extends StatefulWidget {
  const _AppShell();
  @override
  State<_AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<_AppShell> {
  _Screen _screen = _Screen.splash;
  /// Onglet courant, identifié et non numéroté : les rôles n'ont pas le même
  /// nombre d'onglets, et un index nu envoyait le gérant sur un écran vide.
  LamssaTab _tab = LamssaTab.home;

  /// Position de l'onglet courant dans la barre du rôle actif.
  int get _navIndex {
    final tabs = tabsFor(_auth.role);
    final index = tabs.indexOf(_tab);
    return index < 0 ? 0 : index;
  }

  /// Rôle affiché à la dernière image : sert à repositionner l'onglet quand
  /// l'utilisateur bascule entre client et gérant depuis son profil.
  AppRole? _lastRole;

  /// L'utilisateur s'inscrit-il pour gérer un salon ?
  ///
  /// Le rôle n'est pas déclaratif : le serveur promeut en OWNER à la création
  /// du salon. Cette intention sert donc seulement à enchaîner sur le bon
  /// écran une fois le compte ouvert.
  bool _proSignup = false;

  @override
  void initState() {
    super.initState();
    // Le tap sur une notification doit atterrir sur l'écran concerné, pas sur
    // l'accueil : c'est ce qui différencie un rappel utile d'une alerte subie.
    context.read<PushService>().onTap = _openFromPush;
  }

  void _openFromPush(Map<String, dynamic> data) {
    if (!mounted) return;
    context.read<NotificationsController>().load();
    _openNotification(data['type']?.toString() ?? '', data);
  }

  /// Aiguillage commun au volet Android et à la liste de l'app.
  ///
  /// Les deux doivent mener au même endroit : une notification touchée dans le
  /// volet système et la même notification touchée dans la liste sont le même
  /// objet pour l'utilisateur. La décision elle-même vit dans
  /// `core/notification_route.dart`, où elle est testable.
  void _openNotification(String type, Map<String, dynamic> data) {
    if (!mounted) return;
    final role = _auth.role;

    void allerA(LamssaTab tab) {
      setState(() {
        _screen = _Screen.main;
        _tab = tabsFor(role).contains(tab) ? tab : tabsFor(role).first;
      });
    }

    switch (targetFor(type, role)) {
      case NotificationTarget.myBookings:
        if (_auth.status != AuthStatus.loggedIn) return;
        Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => const MyBookingsScreen()),
        );

      case NotificationTarget.agenda:
        allerA(role == AppRole.owner ? LamssaTab.dashboard : LamssaTab.agenda);

      case NotificationTarget.cash:
        allerA(role == AppRole.owner ? LamssaTab.dashboard : LamssaTab.cash);

      case NotificationTarget.reviews:
        final salonId = _auth.context?.ownedSalonId;
        if (salonId != null) ReviewsModerationSheet.show(context, salonId);

      case NotificationTarget.myReviews:
        MyReviewsSheet.show(context);

      case NotificationTarget.trending:
        allerA(LamssaTab.trending);

      case NotificationTarget.reels:
        allerA(LamssaTab.reels);

      case NotificationTarget.salon:
        _openSalonFromNotification(data['salon_id']?.toString());

      case NotificationTarget.myProducts:
        final salonId = _auth.context?.ownedSalonId;
        if (salonId != null) {
          Navigator.of(context).push(MaterialPageRoute(
            builder: (_) => ManageSalonScreen(
              salonId: salonId,
              salonName: _auth.context?.ownedSalonName ?? 'Mon salon',
              initialTab: ManageSalonTab.products,
            ),
          ));
        }

      case NotificationTarget.none:
        // Rien à ouvrir : on laisse l'utilisateur où il est plutôt que de le
        // renvoyer vers une liste qu'il regarde déjà.
        break;
    }
  }

  /// Ouvre la fiche du salon désigné par une notification.
  ///
  /// La notification ne porte que l'identifiant : la fiche se charge ici. Un
  /// salon devenu invisible — fermé, ou en attente de vérification — ne mène
  /// nulle part plutôt que vers une page d'erreur.
  Future<void> _openSalonFromNotification(String? salonId) async {
    if (salonId == null || salonId.isEmpty) return;
    try {
      final detail = await context.read<SalonRepository>().detail(salonId);
      if (!mounted) return;
      _goSalon(detail.salon);
    } on ApiException {
      // Silencieux : l'utilisateur a touché une notification, pas demandé ce
      // salon — lui montrer une erreur ne lui apprendrait rien d'utile.
    }
  }

  // Detail navigation
  Salon? _currentSalon;
  Coiffeur? _currentCoiffeur;
  bool _inBooking = false;
  Booking? _confirmedBooking;

  AuthController get _auth => context.read<AuthController>();

  void _goSalon(Salon s) => setState(() { _currentSalon = s; _currentCoiffeur = null; });
  /// Coiffeur touché dans « حجامين ترند » ou dans l'équipe d'un salon.
  ///
  /// Depuis la page du salon, celui-ci est déjà chargé. Depuis l'accueil, non :
  /// sans son salon, le bouton « احجز مع… » restait caché.
  Future<void> _goCoiffeur(Coiffeur c) async {
    if (c.salonId.isEmpty || _currentSalon?.id == c.salonId) {
      setState(() => _currentCoiffeur = c);
      return;
    }
    final salon = await resolveSalonOf(context.read<SalonRepository>(), c);
    if (!mounted) return;
    setState(() {
      _currentSalon = salon;
      _currentCoiffeur = c;
    });
    if (salon == null) {
      showAppSnack(context, 'الحجز مع هالحجّام موش متاح توّا');
    }
  }
  void _goBack() => setState(() {
    if (_inBooking) { _inBooking = false; }
    else if (_currentCoiffeur != null) { _currentCoiffeur = null; }
    else { _currentSalon = null; }
  });

  void _goBook(Salon s, Coiffeur? c) {
    // La réservation exige un compte : on redirige plutôt que d'échouer en 401.
    if (_auth.status != AuthStatus.loggedIn) {
      setState(() => _screen = _Screen.auth);
      return;
    }
    context.read<BookingController>().start(salonId: s.id, staffId: c?.id);
    setState(() {
      _currentSalon = s;
      _currentCoiffeur = c;
      _inBooking = true;
      _confirmedBooking = null;
    });
  }

  void _onAuthSuccess() {
    final wasPro = _proSignup;
    setState(() {
      _proSignup = false;
      _screen = _Screen.main;
      _tab = tabsFor(_auth.role).first;
    });
    _refreshForSession();

    if (wasPro) unawaited(_orienterProfessionnel());
  }

  /// Envoie l'inscrit « professionnel » là où il a affaire.
  Future<void> _orienterProfessionnel() async {
    var ctx = _auth.context;
    ProLanding destination() => AuthController.proLandingFor(
          ownedSalonId: ctx?.ownedSalonId,
          staffId: ctx?.staffId,
          canCreateSalon: ctx?.canCreateSalon ?? false,
        );

    // « عندي صالون » vaut déclaration : le gérant ouvre son salon tout de
    // suite, LAMSSA le vérifie ensuite et il reste invisible des clients d'ici
    // là. Le serveur refuse un coiffeur employé.
    if (destination() == ProLanding.proLocked) {
      await _auth.activateProAccount();
      if (!mounted) return;
      ctx = _auth.context;
    }

    switch (destination()) {
      case ProLanding.ownerSpace:
        break;   // il est déjà chez lui

      case ProLanding.staffSpace:
        _auth.switchView(AppRole.coiffeur);
        setState(() => _tab = tabsFor(_auth.role).first);

      case ProLanding.createSalon:
        // L'écran reste refermable : s'inscrire n'oblige personne à créer un
        // salon dans la foulée.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          Navigator.of(context).push(MaterialPageRoute(
            builder: (_) => const CreateSalonScreen(),
          ));
        });

      case ProLanding.proLocked:
        // L'activation a échoué (réseau, ou coiffeur refusé par le serveur) :
        // lui montrer le formulaire le ferait tout saisir pour un 403. Il
        // reste sur l'espace client — un compte utilisable vaut mieux qu'une
        // impasse.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          showAppSnack(
            context,
            'ما نجمناش نحلّولك حساب مهني توّا — عاود جرّب، ولا كلّمنا',
          );
        });
    }
  }

  /// Recharge ce qui dépend du compte connecté.
  void _refreshForSession() {
    final auth = _auth;
    context.read<NotificationsController>().load();
    if (auth.role != AppRole.client) {
      context.read<CashController>().attach(auth.salonId);
      if (auth.role == AppRole.owner) {
        context.read<CashController>().load();
      } else {
        context.read<MyCashController>().load();
      }
    }
  }

  void _goStyleDna() => setState(() => _screen = _Screen.styleDna);

  @override
  Widget build(BuildContext context) {
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 350),
      transitionBuilder: (child, anim) => FadeTransition(opacity: anim, child: child),
      child: _buildScreen(),
    );
  }

  Widget _buildScreen() {
    switch (_screen) {
      case _Screen.splash:
        return SplashScreen(
          key: const ValueKey('splash'),
          onContinue: () {
            // Session déjà valide : on saute l'onboarding et la landing.
            final auth = _auth;
            if (auth.status == AuthStatus.loggedIn) {
              _onAuthSuccess();
            } else {
              setState(() => _screen = _Screen.onboarding);
            }
          },
        );
      case _Screen.onboarding:
        return OnboardingScreen(
          key: const ValueKey('onboarding'),
          onFinish: () => setState(() => _screen = _Screen.landing),
        );
      case _Screen.landing:
        return LandingScreen(
          key: const ValueKey('landing'),
          onSignIn: () => setState(() {
            _proSignup = false;
            _screen = _Screen.auth;
          }),
          onSignUp: () => setState(() {
            _proSignup = false;
            _screen = _Screen.auth;
          }),
          onSignUpPro: () => setState(() {
            _proSignup = true;
            _screen = _Screen.auth;
          }),
          onGuest: () {
            _auth.continueAsGuest();
            setState(() { _screen = _Screen.main; _tab = tabsFor(_auth.role).first; });
          },
        );
      case _Screen.auth:
        return AuthScreen(
          key: const ValueKey('auth'),
          isPro: _proSignup,
          onSuccess: _onAuthSuccess,
          onBack: () => setState(() {
            _proSignup = false;
            _screen = _Screen.landing;
          }),
        );
      case _Screen.styleDna:
        return StyleDnaScreen(
          key: const ValueKey('styleDna'),
          onBack: () => setState(() => _screen = _Screen.main),
          onGoStaff: (staffId) {
            // On quitte l'écran d'analyse avant d'ouvrir le coiffeur, sinon le
            // retour ramènerait sur un résultat périmé.
            setState(() => _screen = _Screen.main);
            _goStaffById(staffId);
          },
        );
      case _Screen.main:
        break;
    }

    // ── Post-auth: detail screens overlay ─────────────────────────
    if (_inBooking && _currentSalon != null) {
      if (_confirmedBooking != null) return _buildConfirmationPage();
      return BookingScreen(
        key: const ValueKey('booking'),
        salon: _currentSalon!,
        coiffeur: _currentCoiffeur,
        onBack: () => setState(() => _inBooking = false),
        onConfirm: (booking) => setState(() => _confirmedBooking = booking),
      );
    }
    if (_currentCoiffeur != null) {
      return CoiffeurProfileScreen(
        key: ValueKey('coiffeur_${_currentCoiffeur!.id}'),
        coiffeur: _currentCoiffeur!,
        onBack: _goBack,
        onBook: _currentSalon == null
            ? null
            : () => _goBook(_currentSalon!, _currentCoiffeur),
      );
    }
    if (_currentSalon != null) {
      return SalonDetailScreen(
        key: ValueKey('salon_${_currentSalon!.id}'),
        salon: _currentSalon!,
        onBack: _goBack,
        onBook: _goBook,
        onGoCoiffeur: _goCoiffeur,
      );
    }

    // ── Main shell ─────────────────────────────────────────────────
    final unread = context.watch<NotificationsController>().unread;
    final role = context.watch<AuthController>().role;

    // Le changement de rôle vient du profil, écran présent dans les trois
    // barres : on y reste. Un onglet absent du nouveau rôle — « موضة » côté
    // client — retombe sur son accueil, au lieu d'un écran vide.
    if (_lastRole != role) {
      _lastRole = role;
      final target = tabAfterRoleChange(_tab, role);
      if (target != _tab) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) setState(() => _tab = target);
        });
      }
    }

    return Scaffold(
      key: const ValueKey('main'),
      backgroundColor: AppColors.bg,
      body: Stack(
        children: [
          _buildMainContent(role),
          Positioned(
            left: 0, right: 0, bottom: 0,
            child: LamssaBottomNav(
              currentIndex: _navIndex,
              role: role,
              badgeCount: unread,
              isGuest: context.watch<AuthController>().status != AuthStatus.loggedIn,
              onTap: (i) {
                final tab = tabsFor(role)[i];
                setState(() => _tab = tab);
                if (tab == LamssaTab.notifications) {
                  context.read<NotificationsController>().load();
                }
              },
            ),
          ),
        ],
      ),
    );
  }

  /// Un seul aiguillage pour tous les rôles : l'onglet dit ce qu'il faut
  /// afficher, indépendamment de sa position dans la barre.
  ///
  /// L'accueil et les reels font exception : ils vivent dans un même glisseur,
  /// pour qu'un mouvement du doigt passe de l'un à l'autre.
  Widget _buildMainContent(AppRole role) {
    // Le premier onglet du rôle : l'accueil du client et du gérant, l'agenda
    // du coiffeur. C'est son écran de départ, et c'est de là qu'on glisse.
    final glissables = [tabsFor(role).first, LamssaTab.reels];
    if (glissables.contains(_tab)) {
      return SwipePager(
        index: glissables.indexOf(_tab),
        onIndexChanged: (i) => setState(() => _tab = glissables[i]),
        builders: [
          (_) => _tabContentOf(glissables[0], role),
          (_) => _reelsContent(),
        ],
      );
    }
    return _tabContent(role);
  }

  /// Va sur un onglet, s'il existe pour le rôle actif.
  ///
  /// Le garde-fou compte : un onglet absent du rôle laisserait la barre sans
  /// sélection et l'écran sur un contenu que la barre ne désigne plus.
  void _allerA(LamssaTab onglet) {
    if (!tabsFor(_auth.role).contains(onglet)) return;
    setState(() => _tab = onglet);
  }

  Widget _homeContent(AppRole role) => role == AppRole.owner
      ? OwnerDashboardScreen(
          onNav: (_) => setState(() => _tab = LamssaTab.dashboard))
      : HomeScreen(
          onGoSalon: _goSalon,
          onGoCoiffeur: _goCoiffeur,
          onNav: _allerA,
          onStyleDna: _goStyleDna,
        );

  Widget _reelsContent() =>
      ReelsScreen(onGoStaff: _goStaffById, onGoSalon: _goSalonById);

  Widget _tabContent(AppRole role) => _tabContentOf(_tab, role);

  Widget _tabContentOf(LamssaTab tab, AppRole role) => switch (tab) {
        LamssaTab.home => _homeContent(role),
        LamssaTab.reels => _reelsContent(),
        LamssaTab.explore => ExploreScreen(onGoSalon: _goSalon),
        LamssaTab.trending => TrendingScreen(
            onGoStaff: _goStaffById, onGoSalon: _goSalonById),
        LamssaTab.dashboard => const CaisseScreen(),
        LamssaTab.agenda => const CoiffeurDashboardScreen(),
        LamssaTab.cash => const CoiffeurDashboardScreen(showAgendaOnly: true),
        LamssaTab.notifications => NotificationsScreen(
            onOpen: (notif) => _openNotification(notif.type, notif.data),
          ),
        LamssaTab.profile => ProfileScreen(
            onSignedOut: _onSignedOut,
            onGoStaff: _goStaffById,
            onGoSalon: _goSalonById,
          ),
      };


  /// Depuis le fil « En vogue » on n'a que l'identifiant du coiffeur : on charge
  /// son profil avant d'ouvrir l'écran, sinon la réservation partirait sans
  /// savoir de quel salon il s'agit.
  Future<void> _goStaffById(String staffId) async {
    try {
      final cible = await resolveStaffForBooking(
          context.read<SalonRepository>(), staffId);
      if (!mounted) return;
      setState(() {
        // Le salon avec le coiffeur : c'est lui qui fait apparaître « احجز مع… »,
        // et le retour depuis le profil y ramène.
        _currentSalon = cible.salon;
        _currentCoiffeur = cible.coiffeur;
      });
      if (cible.salon == null) {
        showAppSnack(context, 'الحجز مع هالحجّام موش متاح توّا');
      }
    } on ApiException catch (e) {
      if (!mounted) return;
      showAppSnack(context, e.message);
    }
  }

  /// Ouvre la fiche d'un salon connu par son seul identifiant.
  ///
  /// Les reels ne portent qu'un `salon_id` : sans cette résolution, le bouton
  /// « احجز » d'un reel de salon n'avait nulle part où aller.
  Future<void> _goSalonById(String salonId) async {
    try {
      final detail = await context.read<SalonRepository>().detail(salonId);
      if (!mounted) return;
      _goSalon(detail.salon);
    } on ApiException catch (e) {
      if (!mounted) return;
      showAppSnack(context, e.message);
    }
  }

  void _onSignedOut() {
    context.read<NotificationsController>().reset();
    // Sans ça, les cœurs « aimé » du compte précédent resteraient allumés
    // pour le suivant, et le mur du coiffeur resterait visible après logout.
    context.read<PortfolioController>().reset();
    context.read<MyPortfolioController>().reset();
    setState(() {
      _screen = _Screen.landing;
      _tab = LamssaTab.home;
      _currentSalon = null;
      _currentCoiffeur = null;
      _inBooking = false;
    });
  }

  Widget _buildConfirmationPage() {
    final booking = _confirmedBooking!;
    return Scaffold(
      backgroundColor: AppColors.bg,
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                width: 100, height: 100,
                decoration: BoxDecoration(
                  color: AppColors.green.withValues(alpha: 0.12),
                  shape: BoxShape.circle,
                ),
                alignment: Alignment.center,
                child: const Text('✅', style: TextStyle(fontSize: 48)),
              ),
              const SizedBox(height: 24),
              Text('تم الحجز!', style: AppTextStyle.playfair(size: 32)),
              const SizedBox(height: 12),
              Text(
                'حجزك تأكد عند ${_currentSalon?.name ?? 'الصالون'}\n'
                '${booking.date} · ${booking.time} · ${booking.price.toStringAsFixed(0)} DT',
                style: AppTextStyle.dmSans(color: AppColors.sub),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 40),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.gold,
                    foregroundColor: Colors.black,
                    minimumSize: const Size.fromHeight(56),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
                  ),
                  onPressed: () {
                    context.read<NotificationsController>().load();
                    setState(() {
                      _inBooking = false;
                      _confirmedBooking = null;
                      _currentSalon = null;
                      _currentCoiffeur = null;
                      _tab = LamssaTab.home;
                    });
                  },
                  child: Text('الرئيسية',
                      style: AppTextStyle.dmSans(
                          color: Colors.black, weight: FontWeight.w700)),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
