"""Ce que le rayon et les promotions pèsent dans le résultat (§3.4, §3.9, §3.10).

Le compte de résultat dit combien le salon a gagné ; il ne dit pas quel produit
se vend, ni si une remise a fait vendre ou seulement coûté de la marge. C'est
la seule question que le gérant se pose vraiment avant de reconduire une
promotion.

Les règles sont ici en fonctions pures : rien n'est recalculé à partir des
tarifs d'aujourd'hui. La remise accordée est lue sur la vente et sur le
rendez-vous, où elle a été inscrite au moment où elle a joué — un tarif qui
bouge ou une promotion terminée rendraient tout calcul rétroactif faux.
"""
from datetime import datetime

from beanie import PydanticObjectId

from app.core.timeutils import utcnow
from app.models.documents import Booking, ProductSale, Promotion
from app.models.enums import BookingStatus, PromotionTarget
from app.services.promotion_service import promo_is_live

#: Au-delà, le classement cesse d'être lisible — et la queue n'apprend rien.
TOP_N = 8


def sale_discount(sale) -> float:
    """Remise accordée sur une vente, en dinars.

    Zéro quand la vente est antérieure au suivi des remises : `base_price` vaut
    alors 0, et on ne devine pas une promotion qui n'a pas été enregistrée.
    Zéro aussi si le prix catalogue était plus bas — cela n'arrive pas, mais
    une remise négative n'aurait aucun sens dans un rapport.
    """
    base = getattr(sale, "base_price", 0.0) or 0.0
    if base <= 0:
        return 0.0
    return round(max(base - sale.unit_price, 0.0) * sale.quantity, 2)


def booking_discount(booking) -> float:
    """Remise accordée sur un rendez-vous, en dinars.

    Même principe : `base_price_total` à zéro signifie « pas d'information »,
    pas « rendez-vous gratuit ».
    """
    base = getattr(booking, "base_price_total", 0.0) or 0.0
    if base <= 0:
        return 0.0
    return round(max(base - booking.price_total, 0.0), 2)


def rank_products(sales: list) -> list[dict]:
    """Les produits vendus sur la période, du plus gros chiffre au plus petit.

    Classés par chiffre d'affaires et non par quantité : vingt élastiques à
    1 DT ne pèsent pas autant qu'un soin à 60, et c'est le poids dans le
    résultat qui décide d'un réassort.

    Le nom vient de la vente, pas du produit : un article renommé depuis — ou
    supprimé — doit rester lisible dans le rapport du mois dernier.
    """
    lignes: dict[str, dict] = {}
    for vente in sales:
        cle = str(vente.product_id)
        ligne = lignes.setdefault(
            cle,
            {
                "product_id": cle,
                "name": vente.product_name,
                "units": 0,
                "revenue": 0.0,
                "discount": 0.0,
                "sales": 0,
            },
        )
        ligne["units"] += vente.quantity
        ligne["revenue"] = round(ligne["revenue"] + vente.total, 2)
        ligne["discount"] = round(ligne["discount"] + sale_discount(vente), 2)
        ligne["sales"] += 1

    return sorted(lignes.values(), key=lambda l: (-l["revenue"], l["name"]))


def product_report(sales: list) -> dict:
    """Le rayon sur la période : totaux, et le classement des produits."""
    classement = rank_products(sales)
    return {
        "revenue": round(sum(v.total for v in sales), 2),
        "units": sum(v.quantity for v in sales),
        "sales": len(sales),
        "discount": round(sum(sale_discount(v) for v in sales), 2),
        "top": classement[:TOP_N],
        # Le gérant doit savoir si le classement est tronqué : « mes trois
        # produits » et « mes trois meilleurs sur quarante » ne se lisent pas
        # pareil.
        "products_sold": len(classement),
    }


def service_report(bookings: list) -> dict:
    """Les prestations encaissées sur la période, et la remise concédée."""
    return {
        "revenue": round(sum(b.price_total for b in bookings), 2),
        "bookings": len(bookings),
        "discount": round(sum(booking_discount(b) for b in bookings), 2),
        "discounted_bookings": sum(1 for b in bookings if booking_discount(b) > 0),
    }


def promotion_rows(
    promos: list, sales: list, bookings: list, now: datetime
) -> list[dict]:
    """Ce que chaque promotion a produit, du plus efficace au moins.

    Une promotion sur un produit se rattache à ses ventes par l'identifiant
    inscrit sur chacune. Une promotion sur une prestation n'a pas ce lien : le
    rendez-vous porte sa remise mais pas la promotion qui l'a causée — il peut
    en cumuler plusieurs, sur plusieurs prestations. On rattache donc par la
    prestation visée et la période, ce qui est exact tant qu'une seule
    promotion court à la fois sur un article — ce que la création garantit.

    Classement par chiffre d'affaires : une remise qui n'a rien vendu doit se
    voir en bas, c'est ce qui décide de ne pas la reconduire.
    """
    ventes_par_promo: dict[str, list] = {}
    for vente in sales:
        if vente.promotion_id is not None:
            ventes_par_promo.setdefault(str(vente.promotion_id), []).append(vente)

    lignes = []
    for promo in promos:
        if promo.target is PromotionTarget.PRODUCT:
            concernees = ventes_par_promo.get(str(promo.id), [])
            revenu = round(sum(v.total for v in concernees), 2)
            remise = round(sum(sale_discount(v) for v in concernees), 2)
            volume = sum(v.quantity for v in concernees)
        else:
            concernes = [
                b
                for b in bookings
                if promo.target_id in b.service_ids
                and promo.starts_at <= b.start < promo.ends_at
            ]
            revenu = round(sum(b.price_total for b in concernes), 2)
            remise = round(sum(booking_discount(b) for b in concernes), 2)
            volume = len(concernes)

        lignes.append(
            {
                "id": str(promo.id),
                "target": promo.target.value,
                "target_id": str(promo.target_id),
                "starts_at": promo.starts_at,
                "ends_at": promo.ends_at,
                "live": promo_is_live(
                    active=promo.active,
                    starts_at=promo.starts_at,
                    ends_at=promo.ends_at,
                    now=now,
                ),
                "discount_pct": promo.discount_pct,
                "promo_price": promo.promo_price,
                "units": volume,
                "revenue": revenu,
                "discount": remise,
            }
        )

    return sorted(lignes, key=lambda l: (-l["revenue"], -l["units"]))


def name_promotions(rows: list[dict], names: dict[str, str]) -> list[dict]:
    """Remplace les identifiants par les noms des articles visés.

    Un article supprimé depuis garde une ligne : « عرض محذوف » dit la vérité,
    alors qu'escamoter la ligne ferait disparaître une remise qui a bel et bien
    coûté de la marge.
    """
    return [
        {**ligne, "name": names.get(ligne["target_id"], "عرض على حاجة تمسحت")}
        for ligne in rows
    ]


async def catalog_stats(
    salon_id: PydanticObjectId, start: datetime, end: datetime
) -> dict:
    """Rayon et promotions sur une période, pour l'écran « الميزانية ».

    Seuls les rendez-vous honorés comptent : un RDV annulé n'a rien encaissé,
    et une promotion ne doit pas se voir créditer une vente qui n'a pas eu
    lieu.

    Les promotions retenues sont celles qui ont chevauché la période, même
    terminées : c'est précisément leur bilan qu'on vient lire.
    """
    ventes = await ProductSale.find(
        {"salon_id": salon_id, "sold_at": {"$gte": start, "$lt": end}}
    ).to_list()
    rdv = await Booking.find(
        {
            "salon_id": salon_id,
            "status": BookingStatus.DONE.value,
            "start": {"$gte": start, "$lt": end},
        }
    ).to_list()
    promos = await Promotion.find(
        {
            "salon_id": salon_id,
            "starts_at": {"$lt": end},
            "ends_at": {"$gte": start},
        }
    ).to_list()

    lignes = promotion_rows(promos, ventes, rdv, utcnow())
    return {
        "start": start.isoformat(),
        "end": end.isoformat(),
        "products": product_report(ventes),
        "services": service_report(rdv),
        "promotions": name_promotions(lignes, await _article_names(promos)),
    }


async def _article_names(promos: list) -> dict[str, str]:
    """Nom de chaque article visé, produit ou prestation, en deux lectures."""
    from app.models.documents import Product, Service

    produits = [p.target_id for p in promos if p.target is PromotionTarget.PRODUCT]
    services = [p.target_id for p in promos if p.target is PromotionTarget.SERVICE]

    noms: dict[str, str] = {}
    if produits:
        for article in await Product.find({"_id": {"$in": produits}}).to_list():
            noms[str(article.id)] = article.name
    if services:
        for article in await Service.find({"_id": {"$in": services}}).to_list():
            noms[str(article.id)] = article.name
    return noms
