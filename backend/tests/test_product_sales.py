"""Vente d'un produit au comptoir (§3.9).

Une vente baisse le stock et fait entrer de l'argent : si elle n'entrait pas
dans la caisse, le tiroir compté le soir ne correspondrait plus à rien.
"""
from types import SimpleNamespace

import pytest
from pydantic import ValidationError

from app.api.v1.admin import HISTORIQUE
from app.models.documents import ALL_DOCUMENTS, ProductSale
from app.models.enums import PaymentMethod
from app.schemas.product import SaleCreate
from app.services.cash_service import product_totals
from app.services.stock_service import sale_refusal, sale_total


def vente(total, method=PaymentMethod.CASH):
    return SimpleNamespace(total=total, method=method)


# ── Montant ──────────────────────────────────────────────────────────────────
def test_le_montant_est_le_prix_fois_la_quantite():
    assert sale_total(35, 2) == 70


def test_les_centimes_ne_derivent_pas():
    assert sale_total(12.5, 3) == 37.5
    assert sale_total(0.1, 3) == 0.3


# ── Quand la vente est refusée ───────────────────────────────────────────────
def test_une_vente_normale_passe():
    assert sale_refusal(stock=10, quantity=2, day_closed=False) is None


def test_on_ne_vend_pas_un_produit_epuise():
    """C'est la raison d'être du stock."""
    refus = sale_refusal(stock=0, quantity=1, day_closed=False)
    assert refus is not None
    assert "rupture" in refus


def test_on_ne_vend_pas_plus_que_le_stock():
    refus = sale_refusal(stock=2, quantity=5, day_closed=False)
    assert refus is not None
    assert "2" in refus


def test_vendre_tout_le_stock_est_permis():
    assert sale_refusal(stock=3, quantity=3, day_closed=False) is None


def test_une_journee_cloturee_n_accepte_plus_de_vente():
    """Le rapport est déjà remis : une vente de plus le rendrait faux."""
    refus = sale_refusal(stock=10, quantity=1, day_closed=True)
    assert refus is not None
    assert "clôturée" in refus


def test_la_cloture_prime_sur_la_rupture():
    assert "clôturée" in sale_refusal(stock=0, quantity=1, day_closed=True)


@pytest.mark.parametrize("quantite", [0, -1])
def test_une_quantite_nulle_ou_negative_est_refusee(quantite):
    assert sale_refusal(stock=10, quantity=quantite, day_closed=False) is not None


# ── Ce que l'app peut demander ───────────────────────────────────────────────
def test_une_vente_part_d_une_unite_en_especes():
    demande = SaleCreate()
    assert demande.quantity == 1
    assert demande.method is PaymentMethod.CASH


def test_le_prix_ne_vient_jamais_de_l_app():
    """Un montant envoyé par le client pourrait être n'importe lequel."""
    champs = set(SaleCreate.model_fields)
    assert "price" not in champs
    assert "total" not in champs
    assert "unit_price" not in champs


def test_une_quantite_nulle_est_refusee_des_la_validation():
    with pytest.raises(ValidationError):
        SaleCreate(quantity=0)


def test_la_carte_est_acceptee():
    assert SaleCreate(method=PaymentMethod.CARD).method is PaymentMethod.CARD


# ── Effet sur la caisse ──────────────────────────────────────────────────────
def test_sans_vente_le_rayon_n_apporte_rien():
    assert product_totals([]) == {"cash": 0, "card": 0, "total": 0, "count": 0}


def test_especes_et_carte_sont_distinguees():
    """Une carte ne remplit pas le tiroir : les confondre est la première
    cause d'écart au comptage du soir."""
    totaux = product_totals(
        [vente(35), vente(18, PaymentMethod.CARD), vente(10)]
    )
    assert totaux["cash"] == 45
    assert totaux["card"] == 18
    assert totaux["total"] == 63
    assert totaux["count"] == 3


def test_les_centimes_tiennent_sur_plusieurs_ventes():
    assert product_totals([vente(0.1), vente(0.2)])["cash"] == 0.3


# ── Trace ────────────────────────────────────────────────────────────────────
def test_les_ventes_sont_une_collection_enregistree():
    assert ProductSale in ALL_DOCUMENTS
    assert ProductSale.Settings.name == "product_sales"


def test_un_salon_qui_a_vendu_ne_se_supprime_pas():
    assert ProductSale in HISTORIQUE


def test_la_vente_fige_le_nom_et_le_prix():
    """La hausse de demain ne doit pas réécrire la caisse d'hier."""
    champs = set(ProductSale.model_fields)
    assert {"product_name", "unit_price", "total", "quantity"} <= champs


def test_la_vente_sait_qui_l_a_enregistree():
    assert "sold_by" in ProductSale.model_fields


# ── Trace de la remise sur la vente (§3.4, §3.10) ────────────────────────────
def test_la_vente_garde_le_prix_catalogue_et_la_promotion():
    """Recalculée après coup, la remise serait fausse : le tarif aura bougé, et
    une promotion terminée ne se rejoue pas."""
    from app.models.documents import ProductSale

    assert "base_price" in ProductSale.model_fields
    assert "promotion_id" in ProductSale.model_fields


def test_la_vente_enregistre_la_promotion_qui_a_joue():
    """Sans ce lien, on ne pourrait pas dire quelle remise a fait quelle
    vente — seulement qu'une remise a eu lieu quelque part."""
    import inspect

    from app.api.v1 import products

    source = inspect.getsource(products.sell_product)
    assert "promotion_id=promo.id if promo is not None else None" in source
    assert "base_price=round(product.price, 2)" in source
