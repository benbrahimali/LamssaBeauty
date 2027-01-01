import 'dart:io';

import '../../core/api_client.dart';
import '../product.dart';
import 'portfolio_repository.dart';

/// Produits du salon (§3.9).
///
/// La lecture est publique — un client voit ce que le salon vend avant de s'y
/// rendre — ; l'écriture est réservée au gérant, le serveur s'en assure.
class ProductRepository {
  ProductRepository(this._api);

  final ApiClient _api;

  /// Le rayon d'un salon. [includeInactive] n'est honoré que pour son gérant.
  Future<List<Product>> ofSalon(String salonId, {bool includeInactive = false}) async {
    final data = await _api.get('/products', query: {
      'salon_id': salonId,
      if (includeInactive) 'include_inactive': true,
    }) as List;
    return data
        .map((e) => Product.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  Future<Product> create(
    String salonId, {
    required String name,
    required double price,
    String nameAr = '',
    String description = '',
    String category = '',
    int stock = 0,
    int lowStockThreshold = 0,
  }) async {
    final data = await _api.post('/products', query: {'salon_id': salonId}, body: {
      'name': name,
      'name_ar': nameAr,
      'description': description,
      'price': price,
      'category': category,
      'stock': stock,
      'low_stock_threshold': lowStockThreshold,
    }) as Map<String, dynamic>;
    return Product.fromJson(data);
  }

  /// Corrige la fiche. Le stock n'en fait pas partie : il passe par
  /// [adjustStock], pour que chaque variation laisse une trace.
  Future<Product> update(
    String productId, {
    String? name,
    String? nameAr,
    String? description,
    double? price,
    String? category,
    int? lowStockThreshold,
    bool? active,
  }) async {
    final data = await _api.patch('/products/$productId', body: {
      if (name != null) 'name': name,
      if (nameAr != null) 'name_ar': nameAr,
      if (description != null) 'description': description,
      if (price != null) 'price': price,
      if (category != null) 'category': category,
      if (lowStockThreshold != null) 'low_stock_threshold': lowStockThreshold,
      if (active != null) 'active': active,
    }) as Map<String, dynamic>;
    return Product.fromJson(data);
  }

  Future<void> remove(String productId) => _api.delete('/products/$productId');

  /// Entrée ou sortie de stock. Le serveur refuse de passer sous zéro.
  Future<Product> adjustStock(
    String productId, {
    required int delta,
    required StockReason reason,
    String note = '',
  }) async {
    final data = await _api.post('/products/$productId/stock', body: {
      'delta': delta,
      'reason': reason.apiValue,
      'note': note,
    }) as Map<String, dynamic>;
    return Product.fromJson(data);
  }

  /// Vend au comptoir : le stock baisse et l'argent entre dans la caisse.
  /// Le prix vient du serveur, l'app ne l'envoie jamais.
  Future<Product> sell(
    String productId, {
    int quantity = 1,
    String method = 'cash',
  }) async {
    final data = await _api.post('/products/$productId/sell', body: {
      'quantity': quantity,
      'method': method,
    }) as Map<String, dynamic>;
    return Product.fromJson(Map<String, dynamic>.from(data['product'] as Map));
  }

  Future<List<StockMovement>> movements(String productId) async {
    final data = await _api.get('/products/$productId/movements') as List;
    return data
        .map((e) => StockMovement.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  /// Demande à être prévenu du retour en rayon. Le serveur refuse sur un
  /// produit disponible : l'attente n'aurait alors aucun déclencheur.
  Future<void> watch(String productId) =>
      _api.post('/products/$productId/watch');

  Future<void> unwatch(String productId) =>
      _api.delete('/products/$productId/watch');

  /// Les rayons des salons alentour, tous salons confondus (§3.9).
  ///
  /// Publique, et paginée : le serveur rend un repère que l'on lui repasse
  /// pour la page suivante. On ne recalcule rien ici — ni le rayon, ni quels
  /// produits sont déjà montrés par la section des remises.
  Future<PageProduits> live({
    double? lat,
    double? lng,
    double maxKm = 25,
    int limit = 20,
    String? cursor,
  }) async {
    final data = await _api.get('/products/live', query: {
      if (lat != null && lng != null) 'near': '$lat,$lng',
      'max_km': maxKm,
      'limit': limit,
      if (cursor != null) 'cursor': cursor,
    }) as Map<String, dynamic>;
    return PageProduits.fromJson(data);
  }

  Future<Product> uploadPhoto(String productId, File image) async {
    final data = await _api.postMultipart(
      '/products/$productId/photos',
      field: 'file',
      bytes: await image.readAsBytes(),
      filename: image.path.split(RegExp(r'[/\\]')).last,
      contentType: PortfolioRepository.contentTypeOf(image.path),
      timeout: const Duration(seconds: 60),
    ) as Map<String, dynamic>;
    return Product.fromJson(data);
  }

  Future<Product> removePhoto(String productId, String url) async {
    final data = await _api
        .delete('/products/$productId/photos', query: {'url': url}) as Map<String, dynamic>;
    return Product.fromJson(data);
  }
}
