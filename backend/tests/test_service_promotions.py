"""Promotions sur les prestations (§3.10).

Le prix promotionnel est figé sur le rendez-vous à la réservation : une
promotion qui se termine entre-temps ne doit pas renchérir un client qui a
déjà réservé, et le partage salon / coiffeur porte sur ce qui est encaissé.
"""
from datetime import datetime, timedelta, timezone
from types import SimpleNamespace

from app.models.enums import CommissionType
from app.services.promotion_service import effective_price
from app.services.split_engine import SplitEngine

MAINTENANT = datetime(2026, 12, 30, 12, tzinfo=timezone.utc)
SALON = SimpleNamespace(default_split_pct=50.0, tip_staff_pct=100.0)


def promo(prix=None, pct=None, fin_h=1):
    return SimpleNamespace(
        active=True,
        starts_at=MAINTENANT - timedelta(hours=1),
        ends_at=MAINTENANT + timedelta(hours=fin_h),
        discount_pct=pct,
        promo_price=prix,
    )


def prestation(prix, taux=None, produit=0.0):
    return SimpleNamespace(price=prix, commission_pct=taux, product_cost=produit)


def coiffeur():
    return SimpleNamespace(
        commission_type=CommissionType.PERCENT,
        commission_pct=50.0,
        commission_fixed=0.0,
    )


# ── Prix du rendez-vous ──────────────────────────────────────────────────────
def test_un_brushing_en_promotion_coute_le_prix_promis():
    assert effective_price(30, promo(prix=20), MAINTENANT) == 20


def test_sans_promotion_le_prix_catalogue_s_applique():
    assert effective_price(30, None, MAINTENANT) == 30


def test_une_promotion_terminee_ne_s_applique_plus_aux_nouvelles_reservations():
    finie = promo(prix=20, fin_h=-1)
    assert effective_price(30, finie, MAINTENANT) == 30


def test_plusieurs_prestations_dont_une_en_promotion():
    """Coupe 25 plein tarif + brushing 30 à 20 : le client paie 45."""
    coupe = effective_price(25, None, MAINTENANT)
    brushing = effective_price(30, promo(prix=20), MAINTENANT)
    assert round(coupe + brushing, 2) == 45


# ── Partage sur le prix réellement encaissé ──────────────────────────────────
def test_le_coiffeur_est_paye_sur_le_prix_promotionnel():
    """La remise est offerte par le salon ET par le coiffeur, au prorata de sa
    commission : le partager sur le plein tarif ferait payer la remise au seul
    salon, qui pourrait y perdre de l'argent."""
    r = SplitEngine.for_services(20, coiffeur(), [prestation(30)], salon=SALON)

    assert r.amount == 20
    assert r.staff_share == 10
    assert r.salon_share == 10


def test_sur_deux_prestations_la_remise_se_repartit_au_prorata():
    """45 encaissés sur 55 au catalogue : chaque prestation garde son taux."""
    r = SplitEngine.for_services(
        45, coiffeur(), [prestation(25), prestation(30)], salon=SALON
    )

    assert r.amount == 45
    assert round(r.salon_share + r.staff_share, 2) == 45, "aucun centime perdu"


def test_le_cout_produit_reste_retenu_malgre_la_remise():
    """Une couleur remisée consomme le même produit : le salon ne le partage
    pas, sinon il paierait la moitié d'un produit acheté seul."""
    r = SplitEngine.for_services(
        40, coiffeur(), [prestation(50, taux=40, produit=12)], salon=SALON
    )

    assert r.product_cost == 12
    assert r.staff_share == round((40 - 12) * 0.4, 2)
