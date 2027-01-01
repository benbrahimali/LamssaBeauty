/// Produit vendu au comptoir du salon (§3.9).
///
/// À ne pas confondre avec le coût produit d'une prestation : ici, le client
/// achète l'article tel quel.
library;

/// État du rayon, calculé par le serveur à partir du stock. L'app ne le
/// recalcule pas : deux vérités sur le même stock finiraient par diverger.
enum StockState { inStock, low, outOfStock }

extension StockStateExt on StockState {
  static StockState parse(String? value) => switch (value) {
        'low' => StockState.low,
        'out_of_stock' => StockState.outOfStock,
        _ => StockState.inStock,
      };

  /// Ce que le client lit sur le badge.
  String get label => switch (this) {
        StockState.inStock => 'متوفّر',
        StockState.low => 'باقي قليل',
        StockState.outOfStock => 'ما فماش',
      };

  /// Le produit peut-il encore être vendu ?
  bool get sellable => this != StockState.outOfStock;
}

class Product {
  const Product({
    required this.id,
    required this.name,
    this.salonId = '',
    this.nameAr = '',
    this.description = '',
    this.photos = const [],
    this.price = 0,
    this.category = '',
    this.stock = 0,
    this.lowStockThreshold = 0,
    this.stockState = StockState.inStock,
    this.active = true,
    double? finalPrice,
    this.onPromotion = false,
    this.savingsPct = 0,
    this.watching = false,
  }) : finalPrice = finalPrice ?? price;

  final String id;
  final String salonId;
  final String name;
  final String nameAr;
  final String description;
  final List<String> photos;
  final double price;
  final String category;

  /// Quantité en rayon. N'a de sens que pour le salon : un client ne voit que
  /// l'état.
  final int stock;
  final int lowStockThreshold;
  final StockState stockState;
  final bool active;

  /// Ce que le client paie réellement, promotion comprise. Calculé par le
  /// serveur : l'app ne refait jamais le prix.
  final double finalPrice;
  final bool onPromotion;
  final double savingsPct;

  /// Ce client a déjà demandé à être prévenu du retour en rayon. Sans cette
  /// information, le bouton « prévenez-moi » resterait proposé à qui l'a déjà
  /// touché, et on ne saurait pas si la demande est partie.
  final bool watching;

  /// Le nom à afficher : l'arabe s'il est renseigné, sinon le nom saisi.
  String get title => nameAr.trim().isNotEmpty ? nameAr : name;

  bool get hasPhoto => photos.isNotEmpty;
  bool get sellable => active && stockState.sellable;

  /// Proposer d'être prévenu n'a de sens que sur un produit en rupture : sur
  /// un produit disponible, l'attente n'aurait aucun déclencheur.
  bool get canWatch => active && !stockState.sellable;

  Product copyWith({bool? watching}) => Product(
        id: id,
        salonId: salonId,
        name: name,
        nameAr: nameAr,
        description: description,
        photos: photos,
        price: price,
        category: category,
        stock: stock,
        lowStockThreshold: lowStockThreshold,
        stockState: stockState,
        active: active,
        finalPrice: finalPrice,
        onPromotion: onPromotion,
        savingsPct: savingsPct,
        watching: watching ?? this.watching,
      );

  factory Product.fromJson(Map<String, dynamic> json) => Product(
        id: json['id']?.toString() ?? '',
        salonId: json['salon_id']?.toString() ?? '',
        name: json['name']?.toString() ?? '',
        nameAr: json['name_ar']?.toString() ?? '',
        description: json['description']?.toString() ?? '',
        photos:
            (json['photos'] as List?)?.map((e) => e.toString()).toList() ?? const [],
        price: (json['price'] as num?)?.toDouble() ?? 0,
        category: json['category']?.toString() ?? '',
        stock: (json['stock'] as num?)?.toInt() ?? 0,
        lowStockThreshold: (json['low_stock_threshold'] as num?)?.toInt() ?? 0,
        stockState: StockStateExt.parse(json['stock_state']?.toString()),
        active: json['active'] != false,
        finalPrice: (json['final_price'] as num?)?.toDouble(),
        onPromotion: json['on_promotion'] == true,
        savingsPct: (json['savings_pct'] as num?)?.toDouble() ?? 0,
        watching: json['watching'] == true,
      );
}

/// Pourquoi le stock a bougé. Les libellés sont ceux que lit le gérant.
enum StockReason { restock, sale, loss, correction }

extension StockReasonExt on StockReason {
  String get apiValue => switch (this) {
        StockReason.restock => 'restock',
        StockReason.sale => 'sale',
        StockReason.loss => 'loss',
        StockReason.correction => 'correction',
      };

  String get label => switch (this) {
        StockReason.restock => 'زيادة في المخزون',
        StockReason.sale => 'تبيعة',
        StockReason.loss => 'تكسار ولا ضياع',
        StockReason.correction => 'تصحيح الجرد',
      };

  static StockReason parse(String? value) => switch (value) {
        'sale' => StockReason.sale,
        'loss' => StockReason.loss,
        'correction' => StockReason.correction,
        _ => StockReason.restock,
      };
}

/// Une ligne de l'historique du stock.
class StockMovement {
  const StockMovement({
    required this.id,
    required this.delta,
    this.stockAfter = 0,
    this.reason = StockReason.restock,
    this.note = '',
    this.createdAt = '',
  });

  final String id;
  final int delta;
  final int stockAfter;
  final StockReason reason;
  final String note;
  final String createdAt;

  bool get isEntry => delta > 0;

  factory StockMovement.fromJson(Map<String, dynamic> json) => StockMovement(
        id: json['id']?.toString() ?? '',
        delta: (json['delta'] as num?)?.toInt() ?? 0,
        stockAfter: (json['stock_after'] as num?)?.toInt() ?? 0,
        reason: StockReasonExt.parse(json['reason']?.toString()),
        note: json['note']?.toString() ?? '',
        createdAt: json['created_at']?.toString() ?? '',
      );
}

/// Un produit en vente, tel que la vitrine publique le rend (§3.9).
///
/// Le produit seul ne suffit pas : à l'accueil, un client ne sait pas encore
/// de quel salon il s'agit. On lui rend donc l'article **et** sa provenance,
/// parce que c'est souvent le produit qui fait découvrir le salon, pas
/// l'inverse.
///
/// Jumeau volontaire de [LivePromotion] : même forme venue du serveur, même
/// forme ici. Deux parsings différents pour deux sections voisines finiraient
/// par afficher deux choses différentes.
class LiveProduct {
  const LiveProduct({
    required this.product,
    required this.salonId,
    required this.salonName,
    this.salonCity = '',
    this.salonPhoto,
    this.salonRating = 0,
  });

  final Product product;
  final String salonId;
  final String salonName;
  final String salonCity;
  final String? salonPhoto;
  final double salonRating;

  /// Le nom arabe s'il existe, sinon celui que le gérant a saisi.
  String get nom =>
      product.nameAr.trim().isNotEmpty ? product.nameAr.trim() : product.name;

  /// La photo à montrer : celle du produit, sinon celle du salon.
  ///
  /// Un produit sans photo vaut mieux illustré par la vitrine du salon que
  /// par un carré vide.
  String? get photo =>
      product.photos.isNotEmpty ? product.photos.first : salonPhoto;

  factory LiveProduct.fromJson(Map<String, dynamic> json) {
    final salon = Map<String, dynamic>.from((json['salon'] as Map?) ?? const {});
    return LiveProduct(
      product: Product.fromJson(json),
      salonId: json['salon_id']?.toString() ?? salon['id']?.toString() ?? '',
      salonName: salon['name']?.toString() ?? '',
      salonCity: salon['city']?.toString() ?? '',
      salonPhoto: _texteOuNull(salon['photo']),
      salonRating: (salon['rating_avg'] as num?)?.toDouble() ?? 0,
    );
  }

  static String? _texteOuNull(Object? valeur) {
    final texte = valeur?.toString() ?? '';
    return texte.isEmpty ? null : texte;
  }
}

/// Une page de vitrine : les articles, et de quoi demander la suite.
///
/// `nextCursor` nul signifie « il n'y a plus rien », pas « recommence » : un
/// client qui repartirait de zéro boucherait indéfiniment.
class PageProduits {
  const PageProduits({required this.items, this.nextCursor});

  final List<LiveProduct> items;
  final String? nextCursor;

  bool get aUneSuite => nextCursor != null;

  factory PageProduits.fromJson(Map<String, dynamic> json) => PageProduits(
        items: ((json['items'] as List?) ?? const [])
            .map((e) => LiveProduct.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList(),
        nextCursor: (json['next_cursor']?.toString().isEmpty ?? true)
            ? null
            : json['next_cursor'].toString(),
      );
}
