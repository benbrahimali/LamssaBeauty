"""Produits vendus au comptoir du salon (§3.9).

Le catalogue est public — un client doit pouvoir voir ce que le salon vend
avant de s'y rendre —, mais seul le gérant du salon l'administre. Le stock ne
se modifie jamais directement : chaque variation laisse un mouvement, pour
qu'un écart de rayon reste explicable.
"""
import logging

from beanie import PydanticObjectId
from fastapi import (
    APIRouter,
    BackgroundTasks,
    Depends,
    HTTPException,
    Query,
    UploadFile,
    status,
)

from app.core.deps import can_see_salon, get_salon
from app.core.security import current_user, optional_user, require_role
from app.core.timeutils import to_local, tronque_ms, utcnow
from app.models.documents import (
    CashClosure,
    Product,
    ProductSale,
    Salon,
    StockMovement,
    StockWatch,
    User,
)
from app.models.enums import NotificationType, PromotionTarget, Role, StockReason
from app.schemas.product import ProductCreate, ProductUpdate, SaleCreate, StockAdjust
from app.services import cloudinary_service
from app.services.annonce_service import (
    annonce_nouveaute_due,
    filtre_annonce_nouveaute,
    filtre_liberation_nouveaute,
    liberer_la_marque,
    nouveaute_headline,
)
from app.services.catalog_stats import sale_discount
from app.services.notification_service import notify
from app.services.promotion_service import (
    effective_price,
    live_promotions_for,
    savings_pct,
)
from app.services.stock_service import (
    alert_message,
    apply_delta,
    back_in_stock,
    restock_message,
    sale_refusal,
    sale_total,
    should_alert,
    stock_state,
)
from app.services.storage_service import save_image

log = logging.getLogger(__name__)
router = APIRouter()

#: Au-delà, la fiche devient un catalogue qu'on ne fait plus défiler.
MAX_PRODUCT_PHOTOS = 5


def product_card(product: Product, promo=None, *, watching: bool = False) -> dict:
    """Le produit tel que l'app l'affiche.

    `stock_state` est calculé et jamais stocké : un drapeau « disponible »
    saisi à la main ment dès la première vente oubliée. Le stock lui-même
    n'intéresse que le salon — l'app publique n'en montre que l'état.

    `price` reste le prix catalogue et `final_price` celui que le client paie :
    afficher les deux est tout l'intérêt d'une promotion.
    """
    final = effective_price(product.price, promo, utcnow())
    return {
        "id": str(product.id),
        "salon_id": str(product.salon_id),
        "name": product.name,
        "name_ar": product.name_ar,
        "description": product.description,
        "photos": product.photos,
        "price": round(product.price, 2),
        "category": product.category,
        "stock": product.stock,
        "low_stock_threshold": product.low_stock_threshold,
        "stock_state": stock_state(product.stock, product.low_stock_threshold).value,
        "active": product.active,
        "final_price": final,
        "on_promotion": final < round(product.price, 2),
        "savings_pct": savings_pct(product.price, final),
        "promotion_ends_at": promo.ends_at if final < round(product.price, 2) else None,
        # Le client voit s'il est déjà inscrit à l'attente de réassort : sans
        # ça, le bouton « prévenez-moi » reste proposé à qui l'a déjà demandé.
        "watching": watching,
    }


async def _owned_product(product_id: PydanticObjectId, user: User) -> Product:
    """Le produit, à condition qu'il appartienne à un salon de cet utilisateur."""
    product = await Product.get(product_id)
    if not product:
        raise HTTPException(status.HTTP_404_NOT_FOUND, "Produit introuvable")
    salon = await Salon.get(product.salon_id)
    if not salon or salon.owner_id != user.id:
        raise HTTPException(status.HTTP_403_FORBIDDEN, "Ce produit n'est pas de votre salon")
    return product


async def _owned_salon(salon_id: PydanticObjectId, user: User) -> Salon:
    salon = await get_salon(salon_id)
    if salon.owner_id != user.id:
        raise HTTPException(status.HTTP_403_FORBIDDEN, "Ce salon ne vous appartient pas")
    return salon


def _sale_card(sale: ProductSale) -> dict:
    return {
        "id": str(sale.id),
        "product_id": str(sale.product_id),
        "product_name": sale.product_name,
        "quantity": sale.quantity,
        "unit_price": round(sale.unit_price, 2),
        "total": round(sale.total, 2),
        # Zéro sur les ventes d'avant le suivi des remises : on ne devine pas
        # une promotion qui n'a pas été enregistrée.
        "discount": sale_discount(sale),
        "on_promotion": sale.promotion_id is not None,
        "method": sale.method.value,
        "sold_at": sale.sold_at,
    }


async def _alert_if_low(product: Product, before: int, user: User) -> None:
    """Prévient le gérant quand son stock vient de passer sous le seuil.

    Au franchissement seulement, et une fois par jour : sinon chaque vente
    renverrait la même alerte jusqu'à ce qu'on les ignore toutes.
    """
    if not should_alert(
        before=before,
        after=product.stock,
        threshold=product.low_stock_threshold,
        last_alert=product.low_stock_alerted_at,
        now=utcnow(),
    ):
        return

    titre, corps = alert_message(product.name, product.stock, product.low_stock_threshold)
    product.low_stock_alerted_at = utcnow()
    await product.save()
    await notify(
        user.id,
        NotificationType.LOW_STOCK,
        titre,
        corps,
        {"product_id": str(product.id), "salon_id": str(product.salon_id)},
    )


async def _tell_waiting_clients(product: Product, before: int) -> int:
    """Prévient ceux qui attendaient ce produit, puis clôt leur attente.

    Seulement au retour de la rupture : un réassort de 3 à 10 n'apprend rien à
    personne, le produit était déjà achetable. L'attente est supprimée après
    l'envoi — elle a été honorée, la garder ferait une seconde notification au
    prochain réassort sans que le client l'ait redemandé.
    """
    if not back_in_stock(before, product.stock):
        return 0

    attentes = await StockWatch.find(StockWatch.product_id == product.id).to_list()
    if not attentes:
        return 0

    salon = await Salon.get(product.salon_id)
    titre, corps = restock_message(product.name, salon.name if salon else "le salon")
    for attente in attentes:
        await notify(
            attente.user_id,
            NotificationType.BACK_IN_STOCK,
            titre,
            corps,
            {"product_id": str(product.id), "salon_id": str(product.salon_id)},
        )
    await StockWatch.find(StockWatch.product_id == product.id).delete()
    return len(attentes)


# ─────────────────────────────────────────────────────────────────────────────
# Catalogue
# ─────────────────────────────────────────────────────────────────────────────
@router.get("", summary="Produits d'un salon")
async def list_products(
    salon_id: PydanticObjectId,
    include_inactive: bool = False,
    viewer: User | None = Depends(optional_user),
):
    """Public. Un salon en attente de vérification ne montre rien, comme sa fiche.

    `include_inactive` n'est honoré que pour le gérant : un client n'a rien à
    faire des produits retirés de la vente.
    """
    salon = await get_salon(salon_id)
    if not await can_see_salon(salon, viewer):
        raise HTTPException(status.HTTP_404_NOT_FOUND, "Salon introuvable")

    proprietaire = viewer is not None and salon.owner_id == viewer.id
    query: dict = {"salon_id": salon_id}
    if not (include_inactive and proprietaire):
        query["active"] = True

    produits = await Product.find(query).sort("-created_at").to_list()
    promos = await live_promotions_for(salon_id, PromotionTarget.PRODUCT)

    attentes: set[str] = set()
    if viewer is not None:
        attentes = {
            str(w.product_id)
            for w in await StockWatch.find(
                StockWatch.user_id == viewer.id, StockWatch.salon_id == salon_id
            ).to_list()
        }

    return [
        product_card(p, promos.get(str(p.id)), watching=str(p.id) in attentes)
        for p in produits
    ]


@router.post("", status_code=201, summary="Ajouter un produit")
async def create_product(
    body: ProductCreate,
    salon_id: PydanticObjectId,
    background: BackgroundTasks,
    user: User = Depends(require_role(Role.OWNER)),
):
    salon = await _owned_salon(salon_id, user)
    data = body.model_dump()
    stock_initial = data.pop("stock")

    product = Product(salon_id=salon.id, stock=stock_initial, **data)
    await product.insert()

    # Même le stock de départ laisse une trace : sinon l'historique commencerait
    # par un chiffre venu de nulle part.
    if stock_initial:
        await StockMovement(
            salon_id=salon.id,
            product_id=product.id,
            delta=stock_initial,
            stock_after=stock_initial,
            reason=StockReason.RESTOCK,
            note="stock initial",
            created_by=user.id,
        ).insert()

    # Les clients du salon l'apprennent tout de suite, mais pas dix fois : un
    # gérant garnit son rayon d'une traite, et dix notifications coup sur coup
    # font désinstaller l'app. En tâche de fond, comme pour les promotions —
    # la réponse au gérant ne doit pas attendre cinq cents envois.
    #
    # Le premier tri se fait ici sur ce qu'on a déjà lu, pour ne pas écrire en
    # base à chaque produit d'un réassort ; la décision, elle, se prend dans
    # la tâche de fond, où la base tranche. La revendication n'y est pas posée
    # avant parce qu'un processus arrêté entre la réponse et la tâche — Render
    # gratuit s'endort — laisserait une marque posée sans que rien ne parte.
    if annonce_nouveaute_due(salon.products_announced_at, utcnow()):
        background.add_task(_annoncer_nouveaute, salon.id, salon.name, product)

    return product_card(product)


async def _revendiquer_nouveaute(salon_id, now) -> tuple[bool, object]:
    """Pose la marque d'annonce du salon, et dit si c'est nous qui l'avons posée.

    En une seule opération : deux produits ajoutés coup sur coup donnent deux
    tâches de fond qui liraient toutes les deux « pas encore annoncé ». La
    base n'accorde le droit qu'une fois, parce qu'une fois la marque posée le
    filtre ne correspond plus.

    Renvoie aussi la marque précédente, pour pouvoir la rendre si rien ne part.
    """
    avant = await Salon.get_pymongo_collection().find_one_and_update(
        filtre_annonce_nouveaute(salon_id, now),
        {"$set": {"products_announced_at": now}},
    )
    if avant is None:
        return False, None
    return True, avant.get("products_announced_at")


async def _rendre_la_marque(salon_id, notre_marque, precedente) -> None:
    """Remet la marque d'avant, pour qu'un prochain produit puisse réessayer.

    Le filtre ne vise que *notre* marque : si un autre envoi a revendiqué
    entre-temps, on ne touche pas à la sienne.
    """
    await Salon.get_pymongo_collection().update_one(
        filtre_liberation_nouveaute(salon_id, notre_marque),
        {"$set": {"products_announced_at": precedente}},
    )


async def _annoncer_nouveaute(salon_id, salon_name: str, product: Product) -> None:
    """Prévient ceux qui connaissent le salon qu'il a du nouveau.

    Même audience que les promotions : ceux qui y sont déjà venus et n'ont pas
    coupé les annonces. Prévenir toute la plateforme ferait de l'app un canal
    publicitaire.

    Aucun cron ne rattrape les nouveautés — contrairement aux promotions. Si
    rien n'est parti, la marque est donc rendue : sans cela une coupure
    réseau ferait perdre l'annonce pour six heures en silence. Si l'envoi
    s'est interrompu en route, elle reste posée : re-notifier ceux qui ont
    déjà reçu coûte plus cher que de laisser les derniers sans nouvelle.
    """
    from app.services.promotion_service import promo_audience

    # Tronquée à la milliseconde, la forme sous laquelle Mongo la rendra :
    # la marque qu'on garde pour la libération vaut alors exactement celle
    # qui est en base, et toute relecture peut la comparer sans surprise.
    now = tronque_ms(utcnow())
    revendique, precedente = await _revendiquer_nouveaute(salon_id, now)
    if not revendique:
        return

    envoyes = 0
    try:
        titre, corps = nouveaute_headline(
            product.name, salon=salon_name, prix=product.price
        )
        for client_id in await promo_audience(salon_id):
            await notify(
                client_id,
                NotificationType.NEW_PRODUCT,
                titre,
                corps,
                {"salon_id": str(salon_id), "product_id": str(product.id)},
            )
            envoyes += 1
    except Exception:  # noqa: BLE001 — l'annonce n'est pas le sujet de la requête
        log.exception(
            "Annonce du produit %s échouée après %d envoi(s)", product.id, envoyes
        )
        if liberer_la_marque(envoyes):
            await _rendre_la_marque(salon_id, now, precedente)


@router.patch("/{product_id}", summary="Modifier un produit")
async def update_product(
    product_id: PydanticObjectId,
    body: ProductUpdate,
    user: User = Depends(require_role(Role.OWNER)),
):
    product = await _owned_product(product_id, user)
    for champ, valeur in body.model_dump(exclude_none=True).items():
        setattr(product, champ, valeur.strip() if isinstance(valeur, str) else valeur)
    await product.save()
    return product_card(product)


@router.delete("/{product_id}", summary="Retirer un produit de la vente")
async def delete_product(
    product_id: PydanticObjectId, user: User = Depends(require_role(Role.OWNER))
):
    """Désactivation logique : l'historique des mouvements doit rester lisible,
    comme pour les services."""
    product = await _owned_product(product_id, user)
    product.active = False
    await product.save()
    return {"deactivated": str(product.id)}


# ─────────────────────────────────────────────────────────────────────────────
# Photos
# ─────────────────────────────────────────────────────────────────────────────
@router.post("/{product_id}/photos", summary="Ajouter une photo au produit")
async def upload_photo(
    product_id: PydanticObjectId,
    file: UploadFile,
    user: User = Depends(require_role(Role.OWNER)),
):
    product = await _owned_product(product_id, user)
    if len(product.photos) >= MAX_PRODUCT_PHOTOS:
        raise HTTPException(
            status.HTTP_409_CONFLICT,
            f"Maximum {MAX_PRODUCT_PHOTOS} photos — supprimez-en une d'abord.",
        )
    url = await save_image(file, f"products/{product.salon_id}")
    product.photos.append(url)
    await product.save()
    return product_card(product)


@router.delete("/{product_id}/photos", summary="Retirer une photo du produit")
async def delete_photo(
    product_id: PydanticObjectId,
    url: str,
    user: User = Depends(require_role(Role.OWNER)),
):
    product = await _owned_product(product_id, user)
    if url not in product.photos:
        raise HTTPException(status.HTTP_404_NOT_FOUND, "Photo introuvable")
    product.photos.remove(url)
    await product.save()
    await cloudinary_service.destroy(cloudinary_service.public_id_from_url(url) or "")
    return product_card(product)


# ─────────────────────────────────────────────────────────────────────────────
# Stock
# ─────────────────────────────────────────────────────────────────────────────
@router.post("/{product_id}/stock", summary="Entrée ou sortie de stock")
async def adjust_stock(
    product_id: PydanticObjectId,
    body: StockAdjust,
    user: User = Depends(require_role(Role.OWNER)),
):
    """Réapprovisionnement, casse, inventaire.

    Le décrément est atomique et conditionné au stock disponible : deux sorties
    simultanées ne peuvent pas faire passer le rayon sous zéro, chacune lisant
    le stock avant l'autre.
    """
    product = await _owned_product(product_id, user)
    avant = product.stock
    try:
        # Refuse une sortie plus grande que le stock ; la valeur obtenue vient
        # ensuite de la base, qui fait foi.
        apply_delta(avant, body.delta)
    except ValueError as erreur:
        raise HTTPException(status.HTTP_409_CONFLICT, str(erreur))

    maj = await Product.find_one(
        Product.id == product.id, {"stock": {"$gte": max(-body.delta, 0)}}
    ).update({"$inc": {"stock": body.delta}})
    if maj.modified_count == 0:
        raise HTTPException(
            status.HTTP_409_CONFLICT,
            "Le stock vient de changer — rechargez avant de recommencer.",
        )

    product = await Product.get(product.id)
    await StockMovement(
        salon_id=product.salon_id,
        product_id=product.id,
        delta=body.delta,
        stock_after=product.stock,
        reason=body.reason,
        note=body.note.strip(),
        created_by=user.id,
    ).insert()

    await _alert_if_low(product, avant, user)
    await _tell_waiting_clients(product, avant)
    return product_card(product)


# ─────────────────────────────────────────────────────────────────────────────
# Vente au comptoir
# ─────────────────────────────────────────────────────────────────────────────
@router.post("/{product_id}/sell", status_code=201, summary="Vendre un produit")
async def sell_product(
    product_id: PydanticObjectId,
    body: SaleCreate,
    user: User = Depends(require_role(Role.OWNER)),
):
    """Enregistre une vente : le stock baisse et l'argent entre dans la caisse.

    Le prix vient du produit, jamais de l'app : un montant envoyé par le client
    pourrait être n'importe lequel. Le décrément est conditionné au stock
    disponible, pour que deux ventes simultanées ne vident pas un rayon vide.
    """
    product = await _owned_product(product_id, user)
    cloture = await CashClosure.find_one(
        CashClosure.salon_id == product.salon_id,
        CashClosure.day == to_local(utcnow()).date(),
    )
    refus = sale_refusal(
        stock=product.stock, quantity=body.quantity, day_closed=cloture is not None
    )
    if refus:
        raise HTTPException(status.HTTP_409_CONFLICT, refus)

    maj = await Product.find_one(
        Product.id == product.id, {"stock": {"$gte": body.quantity}}
    ).update({"$inc": {"stock": -body.quantity}})
    if maj.modified_count == 0:
        raise HTTPException(
            status.HTTP_409_CONFLICT,
            "Le stock vient de changer — rechargez avant de recommencer.",
        )

    avant = product.stock
    product = await Product.get(product.id)

    # Le client paie le prix promotionnel s'il y en a un : afficher une remise
    # et encaisser le plein tarif serait une promesse non tenue.
    promos = await live_promotions_for(product.salon_id, PromotionTarget.PRODUCT)
    promo = promos.get(str(product.id))
    prix = effective_price(product.price, promo, utcnow())

    vente = ProductSale(
        salon_id=product.salon_id,
        product_id=product.id,
        # Nom et prix figés : la hausse de demain ne réécrit pas la caisse
        # d'aujourd'hui.
        product_name=product.name,
        quantity=body.quantity,
        unit_price=prix,
        total=sale_total(prix, body.quantity),
        # Le prix catalogue du jour et la promotion qui a joué : seuls eux
        # diront plus tard ce que la remise a concédé. Recalculée après coup,
        # la remise serait fausse — le tarif aura bougé, et une promotion
        # terminée ne se rejoue pas.
        base_price=round(product.price, 2),
        promotion_id=promo.id if promo is not None else None,
        method=body.method,
        sold_by=user.id,
    )
    await vente.insert()
    await StockMovement(
        salon_id=product.salon_id,
        product_id=product.id,
        delta=-body.quantity,
        stock_after=product.stock,
        reason=StockReason.SALE,
        note=f"vente {vente.total:.2f} DT",
        created_by=user.id,
    ).insert()

    await _alert_if_low(product, avant, user)
    return {"sale": _sale_card(vente), "product": product_card(product)}


@router.get("/sales/list", summary="Ventes de produits du salon")
async def list_sales(
    salon_id: PydanticObjectId,
    limit: int = Query(50, ge=1, le=200),
    user: User = Depends(require_role(Role.OWNER)),
):
    salon = await _owned_salon(salon_id, user)
    ventes = (
        await ProductSale.find(ProductSale.salon_id == salon.id)
        .sort("-sold_at")
        .limit(limit)
        .to_list()
    )
    return [_sale_card(v) for v in ventes]


@router.delete("/sales/{sale_id}", summary="Annuler une vente")
async def cancel_sale(
    sale_id: PydanticObjectId, user: User = Depends(require_role(Role.OWNER))
):
    """Vente saisie par erreur : le produit retourne en rayon et l'argent sort
    de la caisse. Refusé une fois la journée clôturée, comme un encaissement."""
    vente = await ProductSale.get(sale_id)
    if not vente:
        raise HTTPException(status.HTTP_404_NOT_FOUND, "Vente introuvable")
    await _owned_salon(vente.salon_id, user)

    if await CashClosure.find_one(
        CashClosure.salon_id == vente.salon_id,
        CashClosure.day == to_local(vente.sold_at).date(),
    ):
        raise HTTPException(
            status.HTTP_409_CONFLICT,
            "Journée clôturée : cette vente est figée dans le rapport.",
        )

    await Product.find_one(Product.id == vente.product_id).update(
        {"$inc": {"stock": vente.quantity}}
    )
    product = await Product.get(vente.product_id)
    if product:
        await StockMovement(
            salon_id=vente.salon_id,
            product_id=vente.product_id,
            delta=vente.quantity,
            stock_after=product.stock,
            reason=StockReason.CORRECTION,
            note="vente annulée",
            created_by=user.id,
        ).insert()
        # Une vente saisie par erreur a pu vider le rayon et faire s'inscrire
        # des clients en attente : la correction les concerne autant qu'un
        # vrai réassort.
        await _tell_waiting_clients(product, product.stock - vente.quantity)
    await vente.delete()
    return {"cancelled": str(sale_id)}


@router.get("/{product_id}/movements", summary="Historique du stock d'un produit")
async def list_movements(
    product_id: PydanticObjectId,
    limit: int = Query(50, ge=1, le=200),
    user: User = Depends(require_role(Role.OWNER)),
):
    product = await _owned_product(product_id, user)
    mouvements = (
        await StockMovement.find(StockMovement.product_id == product.id)
        .sort("-created_at")
        .limit(limit)
        .to_list()
    )
    return [
        {
            "id": str(m.id),
            "delta": m.delta,
            "stock_after": m.stock_after,
            "reason": m.reason.value,
            "note": m.note,
            "created_at": m.created_at,
        }
        for m in mouvements
    ]


# ─────────────────────────────────────────────────────────────────────────────
# Attente de réassort (§3.9)
# ─────────────────────────────────────────────────────────────────────────────
@router.post("/{product_id}/watch", status_code=201, summary="Me prévenir du retour")
async def watch_product(
    product_id: PydanticObjectId, user: User = Depends(current_user)
):
    """Le client demande à être prévenu quand le produit revient en rayon.

    Réservé aux produits réellement en rupture : sur un produit disponible, la
    demande n'aurait aucun déclencheur et le client attendrait une notification
    qui ne partirait jamais.

    Rejouable sans dommage : redemander alors qu'on est déjà inscrit renvoie le
    même résultat plutôt qu'une erreur — du point de vue du client, c'est la
    même intention.
    """
    product = await Product.get(product_id)
    if not product or not product.active:
        raise HTTPException(status.HTTP_404_NOT_FOUND, "Produit introuvable")
    salon = await Salon.get(product.salon_id)
    if not salon or not await can_see_salon(salon, user):
        raise HTTPException(status.HTTP_404_NOT_FOUND, "Produit introuvable")

    if product.stock > 0:
        raise HTTPException(
            status.HTTP_409_CONFLICT,
            "Ce produit est disponible — vous pouvez l'acheter au salon.",
        )

    existante = await StockWatch.find_one(
        StockWatch.product_id == product.id, StockWatch.user_id == user.id
    )
    if existante is None:
        await StockWatch(
            salon_id=product.salon_id, product_id=product.id, user_id=user.id
        ).insert()
    return {"watching": True, "product_id": str(product.id)}


@router.delete("/{product_id}/watch", summary="Ne plus me prévenir")
async def unwatch_product(
    product_id: PydanticObjectId, user: User = Depends(current_user)
):
    await StockWatch.find(
        StockWatch.product_id == product_id, StockWatch.user_id == user.id
    ).delete()
    return {"watching": False, "product_id": str(product_id)}
