"""Produits et stock du salon (§3.9).

L'état d'un produit se déduit de son stock, jamais d'une case cochée : un
drapeau « disponible » saisi à la main ment dès la première vente oubliée.
Les règles se testent sans base, comme celles de la caisse.
"""
from datetime import datetime, timedelta, timezone

import pytest
from pydantic import ValidationError

from app.api.v1.admin import HISTORIQUE
from app.models.documents import ALL_DOCUMENTS, Product, StockMovement
from app.models.enums import StockReason, StockState
from app.schemas.product import ProductCreate, ProductUpdate, StockAdjust
from app.services.stock_service import (
    ALERT_COOLDOWN_H,
    alert_message,
    apply_delta,
    should_alert,
    stock_state,
)

MAINTENANT = datetime(2026, 12, 30, 10, tzinfo=timezone.utc)


# ── État du produit ──────────────────────────────────────────────────────────
def test_un_produit_en_rayon_est_disponible():
    assert stock_state(12, 3) is StockState.IN_STOCK


def test_un_produit_epuise_est_en_rupture():
    assert stock_state(0, 3) is StockState.OUT_OF_STOCK


def test_le_seuil_du_gerant_declenche_l_avertissement():
    """Trois shampoings restants n'ont pas le même sens que trois tondeuses :
    c'est au gérant de fixer le seuil."""
    assert stock_state(3, 3) is StockState.LOW
    assert stock_state(4, 3) is StockState.IN_STOCK


def test_sans_seuil_un_produit_reste_disponible_jusqu_a_la_rupture():
    assert stock_state(1, 0) is StockState.IN_STOCK
    assert stock_state(0, 0) is StockState.OUT_OF_STOCK


def test_un_stock_negatif_herite_compte_comme_une_rupture():
    """Une donnée abîmée ne doit pas afficher « disponible »."""
    assert stock_state(-2, 3) is StockState.OUT_OF_STOCK


# ── Mouvements ───────────────────────────────────────────────────────────────
def test_un_reapprovisionnement_augmente_le_stock():
    assert apply_delta(4, 10) == 14


def test_une_sortie_diminue_le_stock():
    assert apply_delta(10, -3) == 7


def test_vider_entierement_le_rayon_est_permis():
    assert apply_delta(3, -3) == 0


def test_sortir_plus_que_le_stock_est_refuse():
    """Un stock négatif n'existe pas dans un rayon. Le ramener à zéro ferait
    disparaître la perte des comptes."""
    with pytest.raises(ValueError) as erreur:
        apply_delta(2, -5)
    assert "2" in str(erreur.value)


# ── Alerte au gérant ─────────────────────────────────────────────────────────
def alerte(before, after, threshold=3, last=None, now=MAINTENANT):
    return should_alert(
        before=before, after=after, threshold=threshold, last_alert=last, now=now
    )


def test_le_gerant_est_prevenu_au_franchissement_du_seuil():
    assert alerte(4, 3) is True


def test_la_rupture_previent_meme_depuis_un_stock_bas():
    assert alerte(1, 0) is True


def test_une_vente_de_plus_sous_le_seuil_ne_previent_pas_deux_fois():
    """Sans cette règle, chaque vente renverrait la même alerte jusqu'à ce que
    le gérant les ignore toutes."""
    assert alerte(3, 2) is False


def test_un_reapprovisionnement_ne_declenche_aucune_alerte():
    assert alerte(0, 20) is False


def test_un_stock_confortable_ne_declenche_rien():
    assert alerte(50, 40) is False


def test_pas_deux_alertes_dans_la_journee():
    hier_soir = MAINTENANT - timedelta(hours=ALERT_COOLDOWN_H - 1)
    assert alerte(1, 0, last=hier_soir) is False


def test_l_alerte_repart_le_lendemain():
    avant_hier = MAINTENANT - timedelta(hours=ALERT_COOLDOWN_H + 1)
    assert alerte(1, 0, last=avant_hier) is True


def test_le_message_distingue_rupture_et_stock_bas():
    titre_bas, corps_bas = alert_message("Shampoing", 2, 3)
    titre_vide, _ = alert_message("Shampoing", 0, 3)
    assert "2" in corps_bas
    assert "bientôt" in titre_bas.lower()
    assert "rupture" in titre_vide.lower()


# ── Ce que le gérant peut saisir ─────────────────────────────────────────────
def test_un_produit_a_un_nom_et_un_prix():
    produit = ProductCreate(name="Shampoing argan", price=35)
    assert produit.stock == 0
    assert produit.low_stock_threshold == 0


def test_un_prix_nul_ou_negatif_est_refuse():
    for prix in (0, -5):
        with pytest.raises(ValidationError):
            ProductCreate(name="Shampoing", price=prix)


def test_un_stock_initial_negatif_est_refuse():
    with pytest.raises(ValidationError):
        ProductCreate(name="Shampoing", price=35, stock=-1)


def test_le_stock_ne_se_modifie_pas_par_la_fiche_produit():
    """Il ne change que par un mouvement : sinon un écart de rayon n'aurait
    aucune explication."""
    assert "stock" not in ProductUpdate.model_fields


def test_une_modification_vide_est_refusee():
    with pytest.raises(ValidationError):
        ProductUpdate()


def test_un_mouvement_nul_ne_veut_rien_dire():
    with pytest.raises(ValidationError):
        StockAdjust(delta=0, reason=StockReason.CORRECTION)


def test_un_mouvement_porte_toujours_sa_raison():
    """Sans raison, un stock qui baisse ne distingue plus une vente d'une casse."""
    with pytest.raises(ValidationError):
        StockAdjust(delta=-1)


@pytest.mark.parametrize("raison", list(StockReason))
def test_chaque_raison_est_acceptee(raison):
    assert StockAdjust(delta=-1, reason=raison).reason is raison


# ── Enregistrement ───────────────────────────────────────────────────────────
def test_les_collections_sont_enregistrees():
    """Sans enregistrement au démarrage, la première écriture échouerait."""
    assert Product in ALL_DOCUMENTS
    assert StockMovement in ALL_DOCUMENTS
    assert Product.Settings.name == "products"
    assert StockMovement.Settings.name == "stock_movements"


def test_un_salon_qui_a_des_produits_ne_se_supprime_pas():
    """Le supprimer orphelinerait son rayon et son historique de stock."""
    assert Product in HISTORIQUE


def test_un_produit_neuf_n_a_pas_encore_alerte():
    champ = Product.model_fields["low_stock_alerted_at"]
    assert champ.default is None


def test_le_mouvement_fige_le_stock_obtenu():
    """Le stock d'aujourd'hui ne doit pas réécrire l'historique."""
    assert "stock_after" in StockMovement.model_fields


def test_un_mouvement_sait_qui_l_a_fait():
    assert "created_by" in StockMovement.model_fields
