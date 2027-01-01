"""Promotions sur les produits et les prestations (§3.10).

Une promotion n'est jamais basculée par une tâche de fond : elle vaut si
l'instant présent tombe dans sa période. Le serveur reste seul juge du prix —
l'app ne l'envoie jamais, elle l'affiche.
"""
import logging

from beanie import PydanticObjectId
from fastapi import APIRouter, BackgroundTasks, Depends, HTTPException, Query, status

from app.core.deps import can_see_salon, get_salon
from app.core.security import optional_user, require_role
from app.core.timeutils import utcnow
from app.models.documents import (
    PUBLIC_SALON_FILTER,
    Product,
    Promotion,
    Salon,
    Service,
    User,
)
from app.models.enums import PromotionTarget, Role, SalonStatus
from app.schemas.promotion import PromotionCreate, PromotionUpdate
from app.services.promotion_service import (
    announce_due,
    discounted_price,
    effective_price,
    live_promotions_for,
    overlaps,
    promo_is_live,
    savings,
    savings_pct,
)

log = logging.getLogger(__name__)
router = APIRouter()


def promotion_card(promo: Promotion, *, base_price: float | None = None) -> dict:
    """Une promotion telle que l'app l'affiche.

    `live` est calculé, jamais stocké : une promotion marquée active en base
    mais hors de sa période afficherait un prix que la caisse refuserait.
    """
    maintenant = utcnow()
    carte = {
        "id": str(promo.id),
        "salon_id": str(promo.salon_id),
        "target": promo.target.value,
        "target_id": str(promo.target_id),
        "discount_pct": promo.discount_pct,
        "promo_price": promo.promo_price,
        "starts_at": promo.starts_at,
        "ends_at": promo.ends_at,
        "active": promo.active,
        "announce": promo.announce,
        "announced": promo.announced_at is not None,
        "live": promo_is_live(
            active=promo.active,
            starts_at=promo.starts_at,
            ends_at=promo.ends_at,
            now=maintenant,
        ),
        "expired": promo.ends_at <= maintenant,
    }
    if base_price is not None:
        final = effective_price(base_price, promo, maintenant)
        carte["base_price"] = round(base_price, 2)
        carte["final_price"] = final
        carte["savings"] = savings(base_price, final)
        carte["savings_pct"] = savings_pct(base_price, final)
    return carte


async def _owned_salon(salon_id: PydanticObjectId, user: User) -> Salon:
    salon = await get_salon(salon_id)
    if salon.owner_id != user.id:
        raise HTTPException(status.HTTP_403_FORBIDDEN, "Ce salon ne vous appartient pas")
    return salon


async def _target_price(salon: Salon, target: PromotionTarget, target_id) -> float:
    """Prix catalogue de l'article visé, et vérification qu'il est bien du salon.

    Une promotion sur le produit d'un autre salon afficherait une remise que
    personne ne pourrait honorer.
    """
    if target is PromotionTarget.PRODUCT:
        article = await Product.get(target_id)
        introuvable = "Produit introuvable dans ce salon"
    else:
        article = await Service.get(target_id)
        introuvable = "Service introuvable dans ce salon"

    if article is None or article.salon_id != salon.id:
        raise HTTPException(status.HTTP_404_NOT_FOUND, introuvable)
    return article.price


# ─────────────────────────────────────────────────────────────────────────────
# Consultation
# ─────────────────────────────────────────────────────────────────────────────
@router.get("/live", summary="Toutes les promotions en cours, tous salons")
async def live_promotions(
    near: str | None = Query(None, description="lat,lng — ex. 36.8065,10.1815"),
    max_km: float = Query(25, gt=0, le=200),
    limit: int = Query(40, ge=1, le=100),
):
    """Publique, sans salon imposé (§3.10).

    Pour savoir quels salons font une promotion, il fallait ouvrir leurs
    fiches une par une — autrement dit deviner d'abord où chercher. Les
    remises sont justement ce qu'on veut voir avant de choisir.

    Seules les promotions réellement en cours sortent, et seulement pour les
    salons visibles du public : annoncer une remise dans un salon qu'on ne
    peut pas ouvrir serait une impasse.
    """
    maintenant = utcnow()
    promos = (
        await Promotion.find(
            {
                "active": True,
                "starts_at": {"$lte": maintenant},
                "ends_at": {"$gt": maintenant},
            }
        )
        .sort("-starts_at")
        .to_list()
    )
    if not promos:
        return []

    salons = await _salons_visibles({p.salon_id for p in promos}, near, max_km)
    if not salons:
        return []

    articles = await _articles_vises(promos)

    cartes = []
    for promo in promos:
        salon = salons.get(promo.salon_id)
        article = articles.get((promo.target, str(promo.target_id)))
        if salon is None or article is None:
            # Article supprimé, ou salon hors rayon : rien à montrer.
            continue
        carte = promotion_card(promo, base_price=article.price)
        carte["salon"] = {
            "id": str(salon.id),
            "name": salon.name,
            "city": salon.city,
            "photo": salon.photos[0] if salon.photos else None,
            "rating_avg": salon.rating_avg,
        }
        carte["article"] = {
            "name": article.name,
            "name_ar": getattr(article, "name_ar", "") or "",
            "photo": _photo_de(article),
        }
        cartes.append(carte)
        if len(cartes) >= limit:
            break
    return cartes


async def _salons_visibles(
    ids: set[PydanticObjectId], near: str | None, max_km: float
) -> dict[PydanticObjectId, Salon]:
    """Ceux de ces salons qu'un visiteur a le droit de voir, et assez proches.

    Le filtre géographique passe par la base : reproduire une distance
    sphérique ici donnerait un rayon différent de celui de la recherche, et
    deux listes qui se contredisent.
    """
    match: dict = {
        "_id": {"$in": list(ids)},
        "status": SalonStatus.OPEN.value,
        **PUBLIC_SALON_FILTER,
    }
    if not near:
        return {s.id: s for s in await Salon.find(match).to_list()}

    try:
        lat, lng = (float(x) for x in near.split(","))
    except ValueError:
        raise HTTPException(
            status.HTTP_400_BAD_REQUEST, "Paramètre `near` attendu : lat,lng"
        )
    bruts = await Salon.aggregate(
        [
            {
                "$geoNear": {
                    "near": {"type": "Point", "coordinates": [lng, lat]},
                    "distanceField": "distance_m",
                    "maxDistance": max_km * 1000,
                    "query": match,
                    "spherical": True,
                }
            }
        ]
    ).to_list()
    return {s.id: s for s in (Salon.model_validate(d) for d in bruts)}


async def _articles_vises(promos: list[Promotion]) -> dict:
    """Les produits et prestations visés, en deux requêtes plutôt qu'en deux
    cents : une par article ferait tenir la page au nombre de promotions."""
    par_cible: dict[PromotionTarget, list] = {
        PromotionTarget.PRODUCT: [],
        PromotionTarget.SERVICE: [],
    }
    for promo in promos:
        par_cible[promo.target].append(promo.target_id)

    trouves = {}
    for cible, modele in (
        (PromotionTarget.PRODUCT, Product),
        (PromotionTarget.SERVICE, Service),
    ):
        if not par_cible[cible]:
            continue
        for article in await modele.find(
            {"_id": {"$in": par_cible[cible]}}
        ).to_list():
            trouves[(cible, str(article.id))] = article
    return trouves


def _photo_de(article) -> str | None:
    photos = getattr(article, "photos", None) or []
    return photos[0] if photos else None


@router.get("", summary="Promotions d'un salon")
async def list_promotions(
    salon_id: PydanticObjectId,
    only_live: bool = True,
    viewer: User | None = Depends(optional_user),
):
    """Publique. Les clients ne voient que les promotions en cours ; le gérant
    peut demander aussi les passées et les annulées, pour les relire."""
    salon = await get_salon(salon_id)
    if not await can_see_salon(salon, viewer):
        raise HTTPException(status.HTTP_404_NOT_FOUND, "Salon introuvable")

    proprietaire = viewer is not None and salon.owner_id == viewer.id
    promos = (
        await Promotion.find(Promotion.salon_id == salon_id)
        .sort("-starts_at")
        .to_list()
    )

    prix = {
        PromotionTarget.PRODUCT: {
            str(p.id): p.price
            for p in await Product.find(Product.salon_id == salon_id).to_list()
        },
        PromotionTarget.SERVICE: {
            str(s.id): s.price
            for s in await Service.find(Service.salon_id == salon_id).to_list()
        },
    }

    cartes = [
        promotion_card(p, base_price=prix[p.target].get(str(p.target_id)))
        for p in promos
    ]
    if only_live or not proprietaire:
        cartes = [c for c in cartes if c["live"]]
    return cartes


# ─────────────────────────────────────────────────────────────────────────────
# Administration
# ─────────────────────────────────────────────────────────────────────────────
@router.post("", status_code=201, summary="Créer une promotion")
async def create_promotion(
    body: PromotionCreate,
    salon_id: PydanticObjectId,
    background: BackgroundTasks,
    user: User = Depends(require_role(Role.OWNER)),
):
    salon = await _owned_salon(salon_id, user)
    base = await _target_price(salon, body.target, body.target_id)

    final = discounted_price(
        base, discount_pct=body.discount_pct, promo_price=body.promo_price
    )
    if final >= base:
        raise HTTPException(
            status.HTTP_422_UNPROCESSABLE_ENTITY,
            f"Le prix promotionnel doit être inférieur à {base:.2f} DT.",
        )

    # Deux promotions sur le même article en même temps laisseraient le prix au
    # hasard de l'ordre de lecture. On refuse plutôt que de trancher.
    for existante in await Promotion.find(
        Promotion.target_id == body.target_id, Promotion.active == True  # noqa: E712
    ).to_list():
        if overlaps(
            starts_at=body.starts_at,
            ends_at=body.ends_at,
            other_start=existante.starts_at,
            other_end=existante.ends_at,
        ):
            raise HTTPException(
                status.HTTP_409_CONFLICT,
                "Une promotion couvre déjà cette période pour cet article — "
                "annulez-la ou choisissez d'autres dates.",
            )

    promo = Promotion(salon_id=salon.id, **body.model_dump())
    await promo.insert()

    # Une remise qui commence maintenant est annoncée maintenant. En tâche de
    # fond : un salon à cinq cents clients ferait expirer la requête du gérant,
    # et le cron reste le filet si l'envoi échoue — la marque `announced_at`
    # empêche le double envoi. Une promotion programmée pour plus tard sera
    # annoncée par le cron à son heure de départ, pas avant.
    if announce_due(promo, utcnow()):
        background.add_task(_annoncer_en_fond, promo)

    return promotion_card(promo, base_price=base)


async def _annoncer_en_fond(promo: Promotion) -> None:
    """Annonce après avoir répondu au gérant. Un échec ne lui coûte rien :
    le cron repassera."""
    from app.workers.tasks import announce_promotion

    try:
        await announce_promotion(promo)
    except Exception:  # noqa: BLE001 — l'annonce n'est pas le sujet de la requête
        log.exception("Annonce immédiate de la promotion %s échouée", promo.id)


@router.patch("/{promotion_id}", summary="Modifier une promotion")
async def update_promotion(
    promotion_id: PydanticObjectId,
    body: PromotionUpdate,
    user: User = Depends(require_role(Role.OWNER)),
):
    promo = await Promotion.get(promotion_id)
    if not promo:
        raise HTTPException(status.HTTP_404_NOT_FOUND, "Promotion introuvable")
    salon = await _owned_salon(promo.salon_id, user)

    champs = body.model_dump(exclude_none=True)
    # Changer de façon de dire la remise efface l'autre : sans ça, un ancien
    # pourcentage continuerait de s'appliquer à côté du nouveau prix.
    if "promo_price" in champs:
        promo.discount_pct = None
    if "discount_pct" in champs:
        promo.promo_price = None
    for nom, valeur in champs.items():
        setattr(promo, nom, valeur)

    if promo.ends_at <= promo.starts_at:
        raise HTTPException(
            status.HTTP_422_UNPROCESSABLE_ENTITY,
            "La promotion doit finir après avoir commencé",
        )

    base = await _target_price(salon, promo.target, promo.target_id)
    if discounted_price(
        base, discount_pct=promo.discount_pct, promo_price=promo.promo_price
    ) >= base:
        raise HTTPException(
            status.HTTP_422_UNPROCESSABLE_ENTITY,
            f"Le prix promotionnel doit être inférieur à {base:.2f} DT.",
        )

    await promo.save()
    return promotion_card(promo, base_price=base)


@router.delete("/{promotion_id}", summary="Annuler une promotion")
async def cancel_promotion(
    promotion_id: PydanticObjectId, user: User = Depends(require_role(Role.OWNER))
):
    """Annulation, pas suppression : une remise déjà appliquée à des ventes
    doit rester explicable."""
    promo = await Promotion.get(promotion_id)
    if not promo:
        raise HTTPException(status.HTTP_404_NOT_FOUND, "Promotion introuvable")
    await _owned_salon(promo.salon_id, user)
    promo.active = False
    await promo.save()
    return {"cancelled": str(promo.id)}


@router.get("/history", summary="Promotions passées et annulées")
async def promotion_history(
    salon_id: PydanticObjectId,
    limit: int = Query(50, ge=1, le=200),
    user: User = Depends(require_role(Role.OWNER)),
):
    salon = await _owned_salon(salon_id, user)
    promos = (
        await Promotion.find(Promotion.salon_id == salon.id)
        .sort("-starts_at")
        .limit(limit)
        .to_list()
    )
    return [promotion_card(p) for p in promos]
