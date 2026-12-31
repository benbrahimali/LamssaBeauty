import 'dart:io';

import '../../core/api_client.dart';
import '../models.dart';
import 'portfolio_repository.dart';

/// Authentification OTP SMS (§3.1 du cahier des charges).
class AuthRepository {
  AuthRepository(this._api);

  final ApiClient _api;

  /// Demande l'envoi d'un code par SMS.
  ///
  /// L'API ne renvoie jamais le code : une réponse HTTP est publique, et le
  /// code n'y a pas sa place. En développement il se tape à la main
  /// (`Env.devOtpCode`) ou se lit dans le log du serveur.
  Future<void> requestOtp(String phone) async {
    await _api.post('/auth/otp/request', body: {'phone': phone});
  }

  /// Vérifie le code et ouvre la session.
  Future<AppUser> verifyOtp({
    required String phone,
    required String code,
    String name = '',
    String locale = 'fr',
  }) async {
    final data = await _api.post('/auth/otp/verify', body: {
      'phone': phone,
      'code': code,
      'name': name,
      'locale': locale,
    }) as Map<String, dynamic>;

    final user = AppUser.fromJson(Map<String, dynamic>.from(data['user'] as Map));
    await _api.tokens.save(
      access: data['access_token'] as String,
      refresh: data['refresh_token'] as String,
      profile: user.toJson(),
    );
    return user;
  }

  /// Profil courant + rattachements (salons possédés, profils coiffeur).
  Future<AccountContext> me() async {
    final data = await _api.get('/auth/me') as Map<String, dynamic>;
    final profiles = (data['staff_profiles'] as List?) ?? const [];
    final owned = (data['owned_salons'] as List?) ?? const [];
    return AccountContext(
      user: AppUser.fromJson(Map<String, dynamic>.from(data['user'] as Map)),
      staffId: profiles.isEmpty ? null : profiles.first['id']?.toString(),
      staffSalonId: profiles.isEmpty ? null : profiles.first['salon_id']?.toString(),
      ownedSalonId: owned.isEmpty ? null : owned.first['id']?.toString(),
      ownedSalonName: owned.isEmpty ? '' : (owned.first['name']?.toString() ?? ''),
      canCreateSalon: data['can_create_salon'] == true,
      ownedSalonVerification: owned.isEmpty
          ? 'verified'
          : (owned.first['verification']?.toString() ?? 'verified'),
      ownedSalonRejectionReason: owned.isEmpty
          ? ''
          : (owned.first['rejection_reason']?.toString() ?? ''),
    );
  }

  /// « عندي صالون » : déclare le compte professionnel pour ouvrir son salon.
  ///
  /// Refusé par le serveur (403) pour un coiffeur employé.
  Future<void> activatePro() => _api.post('/auth/me/pro');

  /// Photo de profil (coiffeurs et gérants). Refusée en 403 pour un client.
  Future<AppUser> uploadAvatar(File image) async {
    final data = await _api.postMultipart(
      '/auth/me/avatar',
      field: 'file',
      bytes: await image.readAsBytes(),
      filename: image.path.split(RegExp(r'[/\\]')).last,
      contentType: PortfolioRepository.contentTypeOf(image.path),
      timeout: const Duration(seconds: 60),
    ) as Map<String, dynamic>;
    return AppUser.fromJson(data);
  }

  Future<AppUser> removeAvatar() async => AppUser.fromJson(
      await _api.delete('/auth/me/avatar') as Map<String, dynamic>);

  Future<void> updateProfile({
    String? name,
    String? locale,
    bool? notifyPromotions,
  }) async {
    await _api.patch('/auth/me', body: {
      if (name != null) 'name': name,
      if (locale != null) 'locale': locale,
      if (notifyPromotions != null) 'notify_promotions': notifyPromotions,
    });
  }

  Future<void> registerDevice(String fcmToken) =>
      _api.post('/auth/me/device', body: {'fcm_token': fcmToken});

  Future<void> unregisterDevice(String fcmToken) =>
      _api.delete('/auth/me/device', body: {'fcm_token': fcmToken});

  Future<void> logout() async {
    final refresh = _api.tokens.refreshToken;
    if (refresh != null) {
      try {
        await _api.post('/auth/logout', body: {'refresh_token': refresh});
      } catch (_) {
        // Déconnexion locale malgré tout : l'utilisateur ne doit jamais rester bloqué.
      }
    }
    await _api.tokens.clear();
  }
}

/// Ce que le compte courant permet de faire — détermine l'espace affiché.
class AccountContext {
  final AppUser user;

  /// Identifiant `StaffMember` si l'utilisateur travaille dans un salon.
  final String? staffId;
  final String? staffSalonId;

  /// Premier salon possédé, s'il est gérant.
  final String? ownedSalonId;
  final String ownedSalonName;

  /// Ce compte a-t-il le droit d'ouvrir un salon ?
  ///
  /// Décidé par le serveur, jamais déduit du rôle ici : l'app ne s'en sert que
  /// pour éviter d'offrir un bouton qui mènerait à un 403. C'est le serveur qui
  /// protège, pas cet indicateur.
  final bool canCreateSalon;

  /// Vérification LAMSSA du salon possédé : `pending`, `verified`, `rejected`.
  ///
  /// Tant qu'il n'est pas vérifié, le salon est invisible des clients.
  final String ownedSalonVerification;
  final String ownedSalonRejectionReason;

  const AccountContext({
    required this.user,
    this.staffId,
    this.staffSalonId,
    this.ownedSalonId,
    this.ownedSalonName = '',
    this.canCreateSalon = false,
    this.ownedSalonVerification = 'verified',
    this.ownedSalonRejectionReason = '',
  });

  /// Le salon sur lequel travailler : celui qu'on possède, sinon celui où l'on est employé.
  String? get activeSalonId => ownedSalonId ?? staffSalonId;

  /// Le salon du gérant est-il encore caché aux clients ?
  bool get ownedSalonHidden =>
      ownedSalonId != null && ownedSalonVerification != 'verified';
}
