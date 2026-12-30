"""Produits vendus au comptoir du salon (§3.9).

Le catalogue est public — un client doit pouvoir voir ce que le salon vend
avant de s'y rendre —, mais seul le gérant du salon l'administre. Le stock ne
se modifie jamais directement : chaque variation laisse un mouvement, pour
qu'un écart de rayon reste explicable.
"""
from beanie import PydanticObjectId
from fastapi import APIRouter, Depends, HTTPException, Query, UploadFile, status

from app.core.deps import can_see_salon, get_salon
from app.core.security import current_user, optional_user, require_role
from app.core.timeutils import utcnow
from app.models.documents import Product, Salon, StockMovement, User
from app.models.enums import NotificationType, Role, StockReason
from app.schemas.product import ProductCreate, ProductUpdate, StockAdjust
from app.services import cloudinary_service
from app.services.notification_service import notify
from app.services.stock_service import alert_message, apply_delta, should_alert, stock_state
from app.services.storage_service import save_image

router = APIRouter()

#: Au-delà, la fiche devient un catalogue qu'on ne fait plus défiler.
MAX_PRODUCT_PHOTOS = 5


def product_card(product: Product) -> dict:
    """Le produit tel que l'app l'affiche.

    `stock_state` est calculé et jamais stocké : un drapeau « disponible »
    saisi à la main ment dès la première vente oubliée. Le stock lui-même
    n'intéresse que le salon — l'app publique n'en montre que l'état.
    """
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
    return [product_card(p) for p in produits]


@router.post("", status_code=201, summary="Ajouter un produit")
async def create_product(
    body: ProductCreate,
    salon_id: PydanticObjectId,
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
    return product_card(product)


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
        apres = apply_delta(avant, body.delta)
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

    if should_alert(
        before=avant,
        after=product.stock,
        threshold=product.low_stock_threshold,
        last_alert=product.low_stock_alerted_at,
        now=utcnow(),
    ):
        titre, corps = alert_message(
            product.name, product.stock, product.low_stock_threshold
        )
        product.low_stock_alerted_at = utcnow()
        await product.save()
        await notify(
            user.id,
            NotificationType.LOW_STOCK,
            titre,
            corps,
            {"product_id": str(product.id), "salon_id": str(product.salon_id)},
        )
    return product_card(product)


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
