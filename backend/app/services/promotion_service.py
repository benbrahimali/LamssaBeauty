"""Promotions sur les produits et les prestations (§3.10).

Le prix effectif se calcule ici, en fonctions pures : c'est le chiffre que le
client voit et que la caisse encaisse, il n'a droit à aucune approximation.

Une promotion n'est jamais « activée » par une tâche de fond : elle vaut si
l'instant présent tombe dans sa période. Sur un hébergement où rien ne tourne
en continu, une promotion pilotée par un worker resterait affichée après sa
date de fin — ou ne démarrerait jamais.
"""
from datetime import datetime

from beanie import PydanticObjectId

from app.core.timeutils import utcnow
from app.models.documents import Promotion
from app.models.enums import PromotionTarget


def promo_is_live(
    *, active: bool, starts_at: datetime, ends_at: datetime, now: datetime
) -> bool:
    """La promotion s'applique-t-elle maintenant ?

    Le gérant peut l'annuler avant terme (`active`), mais ne peut pas la faire
    déborder de sa période : une remise affichée après sa fin est une promesse
    qu'on ne tient pas en caisse.
    """
    return active and starts_at <= now < ends_at


def discounted_price(
    base: float, *, discount_pct: float | None = None, promo_price: float | None = None
) -> float:
    """Prix après remise.

    Deux façons de la dire : un pourcentage, ou directement le prix promis.
    Le prix promis l'emporte quand les deux sont renseignés — c'est le chiffre
    que le gérant a écrit noir sur blanc.

    Jamais au-dessus du prix de départ : une « promotion » plus chère n'en est
    pas une, et jamais négative.
    """
    if promo_price is not None:
        return round(min(max(promo_price, 0.0), base), 2)
    if discount_pct is not None:
        taux = min(max(discount_pct, 0.0), 100.0)
        return round(base * (100 - taux) / 100, 2)
    return round(base, 2)


def effective_price(base: float, promo, now: datetime) -> float:
    """Prix à afficher et à encaisser, promotion comprise si elle court."""
    if promo is None or not promo_is_live(
        active=promo.active,
        starts_at=promo.starts_at,
        ends_at=promo.ends_at,
        now=now,
    ):
        return round(base, 2)
    return discounted_price(
        base, discount_pct=promo.discount_pct, promo_price=promo.promo_price
    )


def savings(base: float, final: float) -> float:
    """Ce que le client économise. Zéro quand il n'y a pas de remise."""
    return round(max(base - final, 0.0), 2)


def savings_pct(base: float, final: float) -> float:
    """La remise en pourcentage, pour le badge « -30 % »."""
    if base <= 0:
        return 0.0
    return round(100 * savings(base, final) / base, 1)


async def live_promotions_for(
    salon_id: PydanticObjectId, target: PromotionTarget
) -> dict[str, Promotion]:
    """Les promotions en cours d'un salon, indexées par article visé.

    Une seule par article : la création refuse déjà les chevauchements.
    """
    maintenant = utcnow()
    promos = await Promotion.find(
        {
            "salon_id": salon_id,
            "target": target.value,
            "active": True,
            "starts_at": {"$lte": maintenant},
            "ends_at": {"$gt": maintenant},
        }
    ).to_list()
    return {str(p.target_id): p for p in promos}


async def promo_total_price(salon_id: PydanticObjectId, services: list) -> float:
    """Prix d'un rendez-vous, promotions sur les prestations comprises.

    Le total est figé sur le RDV à la réservation : une promotion qui se
    termine entre-temps ne doit pas renchérir un client qui a déjà réservé.
    """
    promos = await live_promotions_for(salon_id, PromotionTarget.SERVICE)
    maintenant = utcnow()
    return round(
        sum(effective_price(s.price, promos.get(str(s.id)), maintenant) for s in services),
        2,
    )


def overlaps(
    *, starts_at: datetime, ends_at: datetime, other_start: datetime, other_end: datetime
) -> bool:
    """Deux périodes se chevauchent-elles ?

    Deux promotions en même temps sur le même article laisseraient le prix au
    hasard de l'ordre de lecture. On refuse la seconde plutôt que de trancher
    à la place du gérant.
    """
    return starts_at < other_end and other_start < ends_at
