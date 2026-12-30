"""Stock des produits vendus au comptoir du salon (§3.9).

Les règles vivent ici, en fonctions pures : l'état d'un produit, l'effet d'un
mouvement et le déclenchement d'une alerte se vérifient sans base de données,
comme `drawer_balance` pour la caisse.
"""
from datetime import datetime, timedelta

from app.models.enums import StockState

#: Gravité croissante. Sert à ne prévenir le gérant que quand l'état empire.
_GRAVITE = {
    StockState.IN_STOCK: 0,
    StockState.LOW: 1,
    StockState.OUT_OF_STOCK: 2,
}

#: Deux alertes de stock bas pour le même produit dans la journée n'apprennent
#: rien de plus au gérant, et finissent par être ignorées.
ALERT_COOLDOWN_H = 24


def stock_state(stock: int, low_threshold: int) -> StockState:
    """Disponible, bientôt épuisé, ou en rupture.

    Le seuil appartient à chaque produit : trois shampoings restants n'ont pas
    le même sens que trois tondeuses. Un seuil à zéro désactive l'avertissement
    sans désactiver la rupture.
    """
    if stock <= 0:
        return StockState.OUT_OF_STOCK
    if low_threshold > 0 and stock <= low_threshold:
        return StockState.LOW
    return StockState.IN_STOCK


def apply_delta(stock: int, delta: int) -> int:
    """Stock après un mouvement.

    Un stock négatif n'existe pas dans un rayon : la sortie est refusée plutôt
    que ramenée à zéro, sinon la perte disparaîtrait des comptes sans que
    personne ne le sache.
    """
    nouveau = stock + delta
    if nouveau < 0:
        raise ValueError(
            f"Sortie de {abs(delta)} impossible : il ne reste que {stock} en stock"
        )
    return nouveau


def should_alert(
    *,
    before: int,
    after: int,
    threshold: int,
    last_alert: datetime | None,
    now: datetime,
    cooldown_h: int = ALERT_COOLDOWN_H,
) -> bool:
    """Prévenir le gérant que son stock baisse ?

    Seulement quand l'état empire — disponible vers bas, bas vers rupture. Sans
    cela, chaque vente sous le seuil renverrait la même alerte jusqu'à ce que
    le gérant les ignore toutes.
    """
    avant = _GRAVITE[stock_state(before, threshold)]
    apres = _GRAVITE[stock_state(after, threshold)]
    if apres == 0 or apres <= avant:
        return False
    if last_alert is not None and now - last_alert < timedelta(hours=cooldown_h):
        return False
    return True


def sale_total(unit_price: float, quantity: int) -> float:
    """Montant d'une vente. Le prix est figé à l'instant de la vente : la
    hausse de demain ne doit pas réécrire la caisse d'hier."""
    return round(unit_price * quantity, 2)


def sale_refusal(*, stock: int, quantity: int, day_closed: bool) -> str | None:
    """Pourquoi une vente est refusée — None si elle peut se faire.

    On ne vend pas ce qu'on n'a pas : c'est la raison d'être du stock. Et une
    journée clôturée est arrêtée, comme pour la caisse.
    """
    if day_closed:
        return "La journée est clôturée : enregistrez cette vente demain."
    if quantity <= 0:
        return "La quantité vendue doit être d'au moins un."
    if stock <= 0:
        return "Ce produit est en rupture de stock."
    if quantity > stock:
        return f"Il ne reste que {stock} en stock."
    return None


def alert_message(name: str, stock: int, threshold: int) -> tuple[str, str]:
    """Titre et corps de l'alerte, selon que le produit est bas ou épuisé."""
    if stock_state(stock, threshold) is StockState.OUT_OF_STOCK:
        return (
            "Produit en rupture",
            f"« {name} » est épuisé : les clients ne peuvent plus l'acheter.",
        )
    return (
        "Stock bientôt épuisé",
        f"« {name} » : il n'en reste que {stock}.",
    )


def back_in_stock(before: int, after: int) -> bool:
    """Le produit vient-il de repasser de la rupture à la disponibilité ?

    Au franchissement seulement. Un réassort de 3 à 10 n'intéresse personne :
    le produit était déjà achetable, et prévenir ferait de l'avis d'attente une
    newsletter.
    """
    return before <= 0 < after


def restock_message(name: str, salon_name: str) -> tuple[str, str]:
    """Titre et corps du « c'est revenu », pour le client qui l'attendait."""
    return (
        "De retour en stock",
        f"« {name} » est de nouveau disponible chez {salon_name}.",
    )
