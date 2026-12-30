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


async def promo_totals(salon_id: PydanticObjectId, services: list) -> dict:
    """Prix d'un rendez-vous, avant et après promotions sur les prestations.

    Le total est figé sur le RDV à la réservation : une promotion qui se
    termine entre-temps ne doit pas renchérir un client qui a déjà réservé.

    Les deux chiffres sont rendus, pas seulement le prix payé : le prix
    catalogue du même instant est ce qui permettra plus tard de dire ce que la
    remise a concédé. Recalculé après coup, il serait faux — les tarifs
    bougent, et une promotion finie ne se rejoue pas.
    """
    promos = await live_promotions_for(salon_id, PromotionTarget.SERVICE)
    maintenant = utcnow()
    return {
        "base": round(sum(s.price for s in services), 2),
        "final": round(
            sum(
                effective_price(s.price, promos.get(str(s.id)), maintenant)
                for s in services
            ),
            2,
        ),
    }


async def promo_total_price(salon_id: PydanticObjectId, services: list) -> float:
    """Le seul prix payé, pour les appels qui n'ont que faire de la remise."""
    return (await promo_totals(salon_id, services))["final"]


def overlaps(
    *, starts_at: datetime, ends_at: datetime, other_start: datetime, other_end: datetime
) -> bool:
    """Deux périodes se chevauchent-elles ?

    Deux promotions en même temps sur le même article laisseraient le prix au
    hasard de l'ordre de lecture. On refuse la seconde plutôt que de trancher
    à la place du gérant.
    """
    return starts_at < other_end and other_start < ends_at


# ─────────────────────────────────────────────────────────────────────────────
# Annonce aux clients (§3.7, §3.10)
# ─────────────────────────────────────────────────────────────────────────────
def announce_due(promo, now: datetime) -> bool:
    """Faut-il annoncer cette promotion maintenant ?

    Au moment où elle commence réellement, pas à sa création : « profitez-en »
    annoncé trois jours trop tôt renvoie vers un prix que la caisse refuse
    encore.

    Jamais rétroactivement non plus : une promotion déjà finie — créée très
    courte, ou pendant une panne du cron — n'a plus rien à offrir, et
    l'annoncer ferait venir des clients pour rien.
    """
    return (
        promo.announce
        and promo.announced_at is None
        and promo_is_live(
            active=promo.active,
            starts_at=promo.starts_at,
            ends_at=promo.ends_at,
            now=now,
        )
    )


def ended_notice_due(promo, now: datetime) -> bool:
    """Faut-il prévenir le gérant que sa promotion est terminée ?

    Seulement si elle a vécu : annoncer la fin d'une remise annulée avant son
    début apprendrait au gérant ce qu'il vient lui-même de décider.
    """
    return (
        promo.announced_at is not None
        and promo.ended_notified_at is None
        and promo.ends_at <= now
    )


def promo_headline(
    article: str, base: float, final: float, *, salon: str
) -> tuple[str, str]:
    """Titre et corps de l'annonce, du point de vue du client.

    La remise est dite en pourcentage quand elle est franche, en dinars sinon :
    « -5 % » sur un shampoing à 12 DT ne décide personne, « 11,40 DT au lieu de
    12 DT » au moins se comprend.
    """
    pct = savings_pct(base, final)
    if pct >= 10:
        titre = f"-{pct:.0f} % chez {salon}"
    else:
        titre = f"Promotion chez {salon}"
    return (
        titre,
        f"« {article} » : {final:.2f} DT au lieu de {base:.2f} DT.",
    )


def ended_headline(article: str, salon: str) -> tuple[str, str]:
    return (
        "Promotion terminée",
        f"La remise sur « {article} » ({salon}) est arrivée à son terme.",
    )


async def promo_audience(salon_id: PydanticObjectId) -> list[PydanticObjectId]:
    """Les clients à prévenir d'une promotion dans ce salon.

    Ceux qui y sont déjà venus — un rendez-vous honoré —, et qui n'ont pas
    coupé les annonces. Prévenir toute la plateforme ferait de l'app un canal
    publicitaire ; prévenir ceux qui connaissent le salon est un rappel.
    """
    from app.models.documents import Booking, User
    from app.models.enums import BookingStatus

    venus = await Booking.find(
        {"salon_id": salon_id, "status": BookingStatus.DONE.value}
    ).to_list()
    ids = {b.client_id for b in venus if b.client_id}
    if not ids:
        return []

    abonnes = await User.find(
        {
            "_id": {"$in": list(ids)},
            "notify_promotions": {"$ne": False},
            "is_active": {"$ne": False},
        }
    ).to_list()
    return [u.id for u in abonnes]
