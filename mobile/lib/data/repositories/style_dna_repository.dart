import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../../core/api_client.dart';

/// Style DNA (§2.4, §8.5) — le selfie est analysé côté serveur.
///
/// L'analyse ne tourne pas dans l'app : la clé du modèle vision resterait
/// extractible depuis l'APK. L'image part vers le backend, qui ne la conserve pas.
class StyleDnaRepository {
  StyleDnaRepository(this._api);

  final ApiClient _api;

  /// L'analyse vision dépasse largement le timeout HTTP par défaut.
  static const _analysisTimeout = Duration(seconds: 90);

  /// La génération d'image est plus lente encore que l'analyse.
  static const _imageTimeout = Duration(seconds: 120);

  /// Vrai si le serveur a une clé configurée — sinon l'app masque la fonctionnalité.
  Future<bool> isAvailable() async => (await status()).analysis;

  /// Les deux fournisseurs sont indépendants : l'analyse peut marcher sans la
  /// génération d'images, et l'app ne doit proposer que ce qui existe.
  Future<StyleDnaStatus> status() async {
    try {
      final data = await _api.get('/style-dna/status') as Map<String, dynamic>;
      return StyleDnaStatus.fromJson(data);
    } catch (_) {
      return const StyleDnaStatus(analysis: false, images: false);
    }
  }

  /// Le style de présentation choisi par la personne, ou `null` si elle n'a pas
  /// encore choisi — l'app pose alors la question avant toute analyse.
  Future<BeautyProfile?> profile() async {
    final data = await _api.get('/style-dna/profile');
    if (data == null) return null;
    return BeautyProfile.fromJson(Map<String, dynamic>.from(data as Map));
  }

  /// Modifiable à tout moment : c'est une préférence, pas une inscription.
  Future<BeautyProfile> setProfile({
    required String presentation,
    String customLabel = '',
  }) async {
    final data = await _api.put(
      '/style-dna/profile',
      body: {'presentation': presentation, 'custom_label': customLabel},
    ) as Map<String, dynamic>;
    return BeautyProfile.fromJson(data);
  }

  /// Droit à l'effacement : c'est la seule donnée que la fonctionnalité garde —
  /// ni les photos ni les analyses ne sont stockées.
  Future<void> deleteProfile() => _api.delete('/style-dna/profile');

  /// Ce qu'on peut essayer. La liste vient du serveur : ajouter un objectif ne
  /// doit pas demander une mise à jour sur le store.
  Future<List<BeautyGoal>> goals() async {
    final data = await _api.get('/style-dna/goals') as List;
    return data
        .map((e) => BeautyGoal.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  /// Les questions utiles à ces objectifs, sans doublon entre eux.
  ///
  /// Déterministes côté serveur : afficher le formulaire ne coûte ni attente ni
  /// appel facturé.
  Future<List<BeautyQuestion>> questions(List<String> goals) async {
    if (goals.isEmpty) return const [];
    final data = await _api.get(
      '/style-dna/questions',
      query: {'goals': goals.join(',')},
    ) as List;
    return data
        .map((e) => BeautyQuestion.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  /// Illustration de référence d'une coupe, sur un visage générique.
  ///
  /// Aucune donnée personnelle n'est envoyée : c'est le rendu que l'on peut
  /// montrer sans rien demander au client. Le style de présentation n'est plus
  /// un paramètre — le serveur le lit dans le profil, justement pour qu'aucun
  /// appelant ne puisse retomber sur une valeur par défaut.
  Future<String> preview({
    required String style,
    String details = '',
  }) async {
    final data = await _api.postForm(
      '/style-dna/preview',
      fields: {'style': style, 'details': details},
      timeout: _imageTimeout,
    ) as Map<String, dynamic>;
    return data['url']?.toString() ?? '';
  }

  /// Applique un look sur la photo du client.
  ///
  /// [items] porte les transformations actives : la coiffure seule, la coiffure
  /// et la couleur, le maquillage seul… Chaque combinaison est un appel
  /// distinct, et c'est ce qui permet de les activer une à une et de comparer
  /// chaque rendu à l'original.
  ///
  /// [consent] doit traduire un accord explicite : la photo part chez un
  /// fournisseur externe, c'est une donnée biométrique. Le serveur refuse en
  /// 403 sans cet accord, et ne conserve ni la photo ni le rendu.
  Future<Uint8List> tryOn({
    required File selfie,
    required List<LookItem> items,
    required bool consent,
  }) async =>
      _api.postMultipartBytes(
        '/style-dna/tryon',
        field: 'file',
        bytes: await selfie.readAsBytes(),
        filename: 'selfie.jpg',
        contentType: _contentTypeOf(selfie.path),
        fields: {
          'items': jsonEncode(items.map((i) => i.toRequest()).toList()),
          'consent': consent.toString(),
        },
        timeout: _imageTimeout,
      );

  /// Les looks gardés, du plus récent au plus ancien.
  ///
  /// Ce sont des mots, jamais un visage : ni le selfie ni le rendu de
  /// l'essayage ne sont conservés côté serveur.
  Future<List<SavedLook>> looks() async {
    final data = await _api.get('/style-dna/looks') as List;
    return data
        .map((e) => SavedLook.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  Future<SavedLook> saveLook({
    required List<LookItem> items,
    String previewUrl = '',
    String occasion = '',
  }) async {
    final data = await _api.post('/style-dna/looks', body: {
      'items': items.map((i) => i.toSaved()).toList(),
      'preview_url': previewUrl,
      'occasion': occasion,
    }) as Map<String, dynamic>;
    return SavedLook.fromJson(data);
  }

  Future<void> deleteLook(String id) => _api.delete('/style-dna/looks/$id');

  /// Les salons qui font réellement les prestations de ce look.
  ///
  /// Posée au moment où on y répond, jamais gardée avec le look : un salon
  /// ferme, change ses prix, retire une prestation. Une réponse stockée
  /// vieillirait en silence.
  Future<LookOffers> offers({
    required List<LookItem> items,
    double? lat,
    double? lng,
  }) async {
    final data = await _api.post(
      '/style-dna/offers',
      body: {'items': items.map((i) => i.toSaved()).toList()},
      query: {
        if (lat != null && lng != null) 'lat': '$lat',
        if (lat != null && lng != null) 'lng': '$lng',
      },
    ) as Map<String, dynamic>;

    return LookOffers(
      located: data['located'] == true,
      matches: ((data['matches'] as Map?) ?? const {}).map(
        (key, value) => MapEntry(
          key.toString(),
          ((value as List?) ?? const [])
              .map((e) => StyleMatch.fromJson(Map<String, dynamic>.from(e as Map)))
              .toList(),
        ),
      ),
    );
  }

  /// Avec [lat]/[lng], le serveur relie chaque proposition réservable aux
  /// salons qui savent la faire autour du client. Sans position, l'analyse
  /// reste un conseil.
  ///
  /// [goals] dit ce que la personne veut essayer, et [answers] ce qu'elle a
  /// répondu au questionnaire. Sans eux, le modèle ramène tout à une coupe de
  /// cheveux — c'était le comportement d'avant.
  Future<StyleDnaResult> analyze(
    File selfie, {
    List<String> goals = const [],
    String? occasion,
    Map<String, List<String>> answers = const {},
    String hint = '',
    double? lat,
    double? lng,
  }) async {
    final bytes = await selfie.readAsBytes();
    final data = await _api.postMultipart(
      '/style-dna/analyze',
      field: 'file',
      bytes: bytes,
      filename: 'selfie.jpg',
      contentType: _contentTypeOf(selfie.path),
      fields: {
        if (goals.isNotEmpty) 'goals': goals.join(','),
        if (occasion != null && occasion.isNotEmpty) 'occasion': occasion,
        // Un choix unique reste une liste d'un élément : le serveur accepte les
        // deux, et une seule forme évite d'avoir à distinguer ici.
        if (answers.isNotEmpty) 'answers': jsonEncode(answers),
        if (hint.trim().isNotEmpty) 'hint': hint.trim(),
        if (lat != null && lng != null) 'lat': '$lat',
        if (lat != null && lng != null) 'lng': '$lng',
      },
      timeout: _analysisTimeout,
    ) as Map<String, dynamic>;
    return StyleDnaResult.fromJson(data);
  }

  /// `image_picker` conserve l'extension d'origine ; le backend n'accepte que
  /// JPEG, PNG et WebP.
  ///
  /// Un type inconnu n'est pas déguisé en JPEG : le fichier part en
  /// `application/octet-stream` et le serveur le refuse en 415, plutôt que de
  /// facturer un appel au modèle sur un fichier qui n'est pas une image.
  static String _contentTypeOf(String path) {
    final lower = path.toLowerCase();
    if (lower.endsWith('.png')) return 'image/png';
    if (lower.endsWith('.webp')) return 'image/webp';
    if (lower.endsWith('.jpg') || lower.endsWith('.jpeg')) return 'image/jpeg';
    return 'application/octet-stream';
  }
}

/// Les styles de présentation, tels que le serveur les nomme.
///
/// Choisis par la personne, jamais déduits de son visage : se tromper là-dessus
/// blesse, et l'app retombait auparavant sur « rجالي » pour tout le monde.
class Presentation {
  static const feminine = 'feminine';
  static const masculine = 'masculine';
  static const mixed = 'mixed';
  static const custom = 'custom';

  static const all = [feminine, masculine, mixed, custom];

  static const labelsAr = {
    feminine: 'نسائي',
    masculine: 'رجالي',
    mixed: 'مشترك',
    custom: 'شخصي',
  };

  static const emojis = {
    feminine: '💃',
    masculine: '🧔',
    mixed: '🌓',
    custom: '✍️',
  };
}

/// Les occasions. Facultatif, mais ça change tout le conseil : un brushing de
/// tous les jours n'est pas un brushing de mariage.
class BeautyOccasion {
  static const all = ['daily', 'wedding', 'engagement', 'evening', 'interview'];

  static const labelsAr = {
    'daily': 'كل نهار',
    'wedding': 'عرس',
    'engagement': 'خطوبة',
    'evening': 'سهرة',
    'interview': 'مقابلة خدمة',
  };
}

class BeautyProfile {
  final String presentation;
  final String customLabel;
  final DateTime? tryonConsentAt;

  const BeautyProfile({
    required this.presentation,
    this.customLabel = '',
    this.tryonConsentAt,
  });

  String get labelAr => presentation == Presentation.custom && customLabel.isNotEmpty
      ? customLabel
      : (Presentation.labelsAr[presentation] ?? presentation);

  factory BeautyProfile.fromJson(Map<String, dynamic> json) => BeautyProfile(
        presentation: json['presentation']?.toString() ?? '',
        customLabel: json['custom_label']?.toString() ?? '',
        tryonConsentAt: DateTime.tryParse(json['tryon_consent_at']?.toString() ?? ''),
      );
}

/// Ce que la personne peut vouloir essayer.
class BeautyGoal {
  final String value;
  final String labelAr;

  /// Faux pour « tenue » : aucun salon ne vend de vêtements. L'écran l'affiche
  /// alors comme une inspiration, sans bouton de réservation.
  final bool bookable;

  const BeautyGoal({
    required this.value,
    this.labelAr = '',
    this.bookable = true,
  });

  factory BeautyGoal.fromJson(Map<String, dynamic> json) => BeautyGoal(
        value: json['value']?.toString() ?? '',
        labelAr: json['label_ar']?.toString() ?? '',
        bookable: json['bookable'] != false,
      );

  static const emojis = {
    'haircut': '✂️',
    'beard': '🪒',
    'brushing': '💨',
    'hairstyle': '🎀',
    'hair_color': '🎨',
    'highlights': '✨',
    'makeup': '💄',
    'beauty': '🧖',
    'fashion': '👗',
  };

  String get emoji => emojis[value] ?? '🧬';
}

class BeautyOption {
  final String value;
  final String labelAr;
  const BeautyOption({required this.value, this.labelAr = ''});

  factory BeautyOption.fromJson(Map<String, dynamic> json) => BeautyOption(
        value: json['value']?.toString() ?? '',
        labelAr: json['label_ar']?.toString() ?? '',
      );
}

class BeautyQuestion {
  final String key;
  final String labelAr;

  /// Vrai quand plusieurs réponses se cumulent (« les yeux » *et* « les lèvres »).
  final bool multi;
  final List<BeautyOption> options;

  const BeautyQuestion({
    required this.key,
    this.labelAr = '',
    this.multi = false,
    this.options = const [],
  });

  factory BeautyQuestion.fromJson(Map<String, dynamic> json) => BeautyQuestion(
        key: json['key']?.toString() ?? '',
        labelAr: json['label_ar']?.toString() ?? '',
        multi: json['multi'] == true,
        options: ((json['options'] as List?) ?? const [])
            .map((e) => BeautyOption.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList(),
      );
}

/// Ce que le modèle a vu, pas ce qu'il a déduit de la personne.
///
/// La longueur et la texture des cheveux sont nécessaires à la prestation : on
/// ne propose pas un chignon à quelqu'un qui a les cheveux ras. Le genre,
/// l'âge et l'origine ne le sont pas, et n'ont aucun champ ici.
class HairObservation {
  final String hairLength;
  final String hairTexture;
  final String hairColorAr;
  final String beard;

  const HairObservation({
    this.hairLength = 'unknown',
    this.hairTexture = 'unknown',
    this.hairColorAr = '',
    this.beard = 'not_visible',
  });

  static const _lengths = {
    'very_short': 'قصير برشا',
    'short': 'قصير',
    'medium': 'متوسط',
    'long': 'طويل',
  };
  static const _textures = {
    'straight': 'أملس',
    'wavy': 'مموّج',
    'curly': 'مجعّد',
    'coily': 'كرزي',
  };
  static const _beards = {
    'none': 'بلا لحية',
    'stubble': 'لحية خفيفة',
    'medium': 'لحية متوسطة',
    'full': 'لحية كاملة',
  };

  /// Ce qui est affichable, dans l'ordre. Un champ `unknown` est tu : une photo
  /// de trois quarts ne montre pas tout, et afficher « inconnu » n'aide pas.
  List<String> get chipsAr => [
        if (_lengths[hairLength] != null) _lengths[hairLength]!,
        if (_textures[hairTexture] != null) _textures[hairTexture]!,
        if (hairColorAr.trim().isNotEmpty) hairColorAr.trim(),
        if (_beards[beard] != null) _beards[beard]!,
      ];

  factory HairObservation.fromJson(Map<String, dynamic> json) => HairObservation(
        hairLength: json['hair_length']?.toString() ?? 'unknown',
        hairTexture: json['hair_texture']?.toString() ?? 'unknown',
        hairColorAr: json['hair_color_ar']?.toString() ?? '',
        beard: json['beard']?.toString() ?? 'not_visible',
      );
}

/// La réponse à **un** objectif. Deux objectifs donnent deux sections, pas une
/// moyenne des deux.
class GoalRecommendation {
  final String goal;
  final String titleAr;
  final String adviceAr;
  final List<StyleSuggestion> items;
  final List<String> avoidAr;

  /// Faux pour une tenue : rien à réserver, et inventer un salon serait pire
  /// que ne rien proposer.
  final bool bookable;

  const GoalRecommendation({
    required this.goal,
    this.titleAr = '',
    this.adviceAr = '',
    this.items = const [],
    this.avoidAr = const [],
    this.bookable = true,
  });

  String get emoji => BeautyGoal.emojis[goal] ?? '🧬';

  factory GoalRecommendation.fromJson(Map<String, dynamic> json) => GoalRecommendation(
        goal: json['goal']?.toString() ?? '',
        titleAr: json['title_ar']?.toString() ?? '',
        adviceAr: json['advice_ar']?.toString() ?? '',
        items: ((json['items'] as List?) ?? const [])
            .map((e) => StyleSuggestion.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList(),
        avoidAr:
            ((json['avoid_ar'] as List?) ?? const []).map((e) => e.toString()).toList(),
        bookable: json['bookable'] != false,
      );
}

/// Une transformation d'un look : un objectif, et quoi faire dessus.
///
/// Sert aux deux sens de la conversation — ce qu'on demande à l'essayage, et ce
/// qu'on garde en favori — parce que c'est la même chose décrite deux fois.
class LookItem {
  final String goal;
  final String name;
  final String nameAr;
  final String descriptionAr;

  const LookItem({
    required this.goal,
    required this.name,
    this.nameAr = '',
    this.descriptionAr = '',
  });

  String get label => nameAr.trim().isNotEmpty ? nameAr : name;
  String get emoji => BeautyGoal.emojis[goal] ?? '🧬';

  /// Ce que l'essayage attend : le nom sert de consigne, la description de
  /// précision.
  Map<String, String> toRequest() =>
      {'goal': goal, 'style': name, 'details': descriptionAr};

  Map<String, String> toSaved() => {
        'goal': goal,
        'name': name,
        'name_ar': nameAr,
        'description_ar': descriptionAr,
      };

  factory LookItem.fromJson(Map<String, dynamic> json) => LookItem(
        goal: json['goal']?.toString() ?? '',
        name: json['name']?.toString() ?? '',
        nameAr: json['name_ar']?.toString() ?? '',
        descriptionAr: json['description_ar']?.toString() ?? '',
      );

  factory LookItem.ofSuggestion(String goal, StyleSuggestion style) => LookItem(
        goal: goal,
        name: style.name,
        nameAr: style.nameAr,
        descriptionAr: style.descriptionAr,
      );

  /// Ce qui se voit sur une photo de visage, donc ce qui s'essaie.
  ///
  /// Une tenue et des soins n'en sont pas : proposer de les « essayer »
  /// produirait une image inventée. Le serveur refuse, l'app ne le propose pas.
  static const tryonable = {
    'haircut',
    'beard',
    'brushing',
    'hairstyle',
    'hair_color',
    'highlights',
    'makeup',
  };

  bool get isTryonable => tryonable.contains(goal);
}

/// Où obtenir un look, et si la question avait un sens.
///
/// `located` sépare « aucun salon du coin ne fait ça » de « on ne sait pas où
/// tu es » : confondre les deux laisserait croire que la fonctionnalité est
/// cassée dans un cas, et que la prestation n'existe pas dans l'autre.
class LookOffers {
  final Map<String, List<StyleMatch>> matches;
  final bool located;

  const LookOffers({this.matches = const {}, this.located = false});

  List<StyleMatch> forItem(LookItem item) => matches[item.name] ?? const [];

  bool get isEmpty => matches.isEmpty;
}

/// Un look mis de côté. Il ne contient aucune photo personnelle : seulement ce
/// qui a été demandé, plus l'URL de l'illustration au visage générique.
class SavedLook {
  final String id;
  final List<LookItem> items;
  final String previewUrl;
  final String presentation;
  final String occasion;
  final DateTime? createdAt;

  const SavedLook({
    required this.id,
    this.items = const [],
    this.previewUrl = '',
    this.presentation = '',
    this.occasion = '',
    this.createdAt,
  });

  String get label => items.map((i) => i.label).join(' + ');

  factory SavedLook.fromJson(Map<String, dynamic> json) => SavedLook(
        id: json['id']?.toString() ?? '',
        items: ((json['items'] as List?) ?? const [])
            .map((e) => LookItem.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList(),
        previewUrl: json['preview_url']?.toString() ?? '',
        presentation: json['presentation']?.toString() ?? '',
        occasion: json['occasion']?.toString() ?? '',
        createdAt: DateTime.tryParse(json['created_at']?.toString() ?? ''),
      );
}

/// Une façon de montrer un look, telle que le serveur la déclare.
///
/// `dimension` est renvoyée par le serveur et pas déduite ici : c'est lui qui
/// sait si un mode produit une image plate ou un volume, et l'app ne doit
/// jamais présenter l'un pour l'autre.
class RenderMode {
  final String kind;
  final bool available;
  final String dimension;
  final bool usesPersonalPhoto;
  final String labelAr;

  const RenderMode({
    required this.kind,
    this.available = false,
    this.dimension = '2d',
    this.usesPersonalPhoto = false,
    this.labelAr = '',
  });

  bool get isThreeD => dimension == '3d';

  factory RenderMode.fromJson(Map<String, dynamic> json) => RenderMode(
        kind: json['kind']?.toString() ?? '',
        available: json['available'] == true,
        dimension: json['dimension']?.toString() ?? '2d',
        usesPersonalPhoto: json['uses_personal_photo'] == true,
        labelAr: json['label_ar']?.toString() ?? '',
      );
}

/// Ce que le serveur sait faire — chaque fournisseur est optionnel.
class StyleDnaStatus {
  final bool analysis;
  final bool images;

  /// Les modes de rendu déclarés, disponibles ou non. Un mode indisponible est
  /// renvoyé lui aussi : l'app peut alors expliquer ce qui manque au lieu de
  /// laisser un trou que personne ne comprend.
  final List<RenderMode> renders;

  const StyleDnaStatus({
    required this.analysis,
    required this.images,
    this.renders = const [],
  });

  RenderMode? modeOf(String kind) {
    for (final mode in renders) {
      if (mode.kind == kind) return mode;
    }
    return null;
  }

  bool can(String kind) => modeOf(kind)?.available == true;

  /// Vrai le jour où un vrai volume existe côté serveur. Faux aujourd'hui, et
  /// rien dans l'app ne doit simuler une rotation en attendant : un selfie de
  /// face ne contient aucune information sur l'arrière du crâne.
  bool get avatar3dReady => can('avatar_3d');

  factory StyleDnaStatus.fromJson(Map<String, dynamic> json) => StyleDnaStatus(
        analysis: json['available'] == true,
        images: json['images_available'] == true,
        renders: ((json['renders'] as List?) ?? const [])
            .map((e) => RenderMode.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList(),
      );
}

class StyleSuggestion {
  final String name;
  final String nameAr;
  final String descriptionAr;
  final int matchScore;
  final List<String> tags;
  final bool recommended;

  const StyleSuggestion({
    required this.name,
    this.nameAr = '',
    this.descriptionAr = '',
    this.matchScore = 0,
    this.tags = const [],
    this.recommended = false,
  });

  factory StyleSuggestion.fromJson(Map<String, dynamic> json) => StyleSuggestion(
        name: json['name']?.toString() ?? '',
        nameAr: json['name_ar']?.toString() ?? '',
        descriptionAr: json['description_ar']?.toString() ?? '',
        matchScore: (json['match_score'] as num?)?.toInt() ?? 0,
        tags: (json['tags'] as List?)?.map((e) => e.toString()).toList() ?? const [],
        recommended: json['recommended'] == true,
      );
}

/// Un endroit concret où obtenir la coupe conseillée (§2.4).
///
/// Ces données ne viennent pas du modèle mais du catalogue en base : le coiffeur
/// et le prix affichés existent réellement et sont réservables.
class StyleMatch {
  final String staffId;
  final String staffName;
  final String salonId;
  final String salonName;
  final String serviceId;
  final String serviceName;
  final String serviceNameAr;
  final double price;
  final int durationMin;
  final double ratingAvg;
  final double? distanceKm;

  /// Ce qui a motivé la proposition — « fade », « Skin fade »…
  final List<String> matchedOn;

  const StyleMatch({
    required this.staffId,
    required this.salonId,
    required this.serviceId,
    this.staffName = '',
    this.salonName = '',
    this.serviceName = '',
    this.serviceNameAr = '',
    this.price = 0,
    this.durationMin = 0,
    this.ratingAvg = 0,
    this.distanceKm,
    this.matchedOn = const [],
  });

  String get label => serviceNameAr.trim().isNotEmpty ? serviceNameAr : serviceName;

  factory StyleMatch.fromJson(Map<String, dynamic> json) => StyleMatch(
        staffId: json['staff_id']?.toString() ?? '',
        staffName: json['staff_name']?.toString() ?? '',
        salonId: json['salon_id']?.toString() ?? '',
        salonName: json['salon_name']?.toString() ?? '',
        serviceId: json['service_id']?.toString() ?? '',
        serviceName: json['service_name']?.toString() ?? '',
        serviceNameAr: json['service_name_ar']?.toString() ?? '',
        price: (json['price'] as num?)?.toDouble() ?? 0,
        durationMin: (json['duration_min'] as num?)?.toInt() ?? 0,
        ratingAvg: (json['rating_avg'] as num?)?.toDouble() ?? 0,
        distanceKm: (json['distance_km'] as num?)?.toDouble(),
        matchedOn: ((json['matched_on'] as List?) ?? const [])
            .map((e) => e.toString())
            .toList(),
      );
}

class StyleDnaResult {
  /// False quand l'image ne montre pas un visage exploitable — l'app doit alors
  /// demander une autre photo plutôt qu'afficher un résultat inventé.
  final bool faceDetected;
  final String faceShape;
  final String shapeLabelAr;
  final double confidence;
  final String analysisAr;

  /// Les éléments visibles utiles à la prestation.
  final HairObservation observation;

  /// Une entrée par objectif demandé, dans l'ordre demandé.
  final List<GoalRecommendation> recommendations;

  /// Vue à plat des propositions réservables — c'est elle qui porte les
  /// correspondances au catalogue. Les objectifs non réservables n'y sont pas.
  final List<StyleSuggestion> styles;
  final List<String> avoidAr;
  final String model;

  /// Offres réelles par nom de coupe. Vide si le client n'a pas partagé sa
  /// position — le serveur préfère ne rien proposer qu'orienter à l'aveugle.
  final Map<String, List<StyleMatch>> matches;

  const StyleDnaResult({
    this.faceDetected = false,
    this.faceShape = '',
    this.shapeLabelAr = '',
    this.confidence = 0,
    this.analysisAr = '',
    this.observation = const HairObservation(),
    this.recommendations = const [],
    this.styles = const [],
    this.avoidAr = const [],
    this.model = '',
    this.matches = const {},
  });

  List<StyleMatch> matchesFor(StyleSuggestion style) => matches[style.name] ?? const [];

  int get confidencePct => (confidence * 100).round().clamp(0, 100);

  factory StyleDnaResult.fromJson(Map<String, dynamic> json) => StyleDnaResult(
        faceDetected: json['face_detected'] == true,
        faceShape: json['face_shape']?.toString() ?? '',
        shapeLabelAr: json['shape_label_ar']?.toString() ?? '',
        confidence: (json['confidence'] as num?)?.toDouble() ?? 0,
        analysisAr: json['analysis_ar']?.toString() ?? '',
        observation: HairObservation.fromJson(
          Map<String, dynamic>.from((json['observation'] as Map?) ?? const {}),
        ),
        recommendations: (json['recommendations'] as List?)
                ?.map((e) =>
                    GoalRecommendation.fromJson(Map<String, dynamic>.from(e as Map)))
                .toList() ??
            const [],
        styles: (json['styles'] as List?)
                ?.map((e) => StyleSuggestion.fromJson(Map<String, dynamic>.from(e as Map)))
                .toList() ??
            const [],
        avoidAr:
            (json['avoid_ar'] as List?)?.map((e) => e.toString()).toList() ?? const [],
        model: json['model']?.toString() ?? '',
        matches: ((json['matches'] as Map?) ?? const {}).map(
          (key, value) => MapEntry(
            key.toString(),
            ((value as List?) ?? const [])
                .map((e) => StyleMatch.fromJson(Map<String, dynamic>.from(e as Map)))
                .toList(),
          ),
        ),
      );
}
