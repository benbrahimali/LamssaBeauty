"""Promotions sur les produits et les prestations (§3.10).

Le prix effectif est ce que le client voit et ce que la caisse encaisse :
afficher une remise et encaisser le plein tarif serait une promesse non tenue.
Une promotion vaut par sa période, jamais par une bascule de tâche de fond —
sur un hébergement sans worker permanent, elle resterait affichée après sa fin.
"""
from datetime import datetime, timedelta, timezone
from types import SimpleNamespace

import pytest
from pydantic import ValidationError

from app.models.documents import ALL_DOCUMENTS, Promotion
from app.models.enums import PromotionTarget
from app.schemas.promotion import PromotionCreate, PromotionUpdate
from app.services.promotion_service import (
    discounted_price,
    effective_price,
    overlaps,
    promo_is_live,
    savings,
    savings_pct,
)

MAINTENANT = datetime(2026, 12, 30, 12, tzinfo=timezone.utc)
CIBLE = "64b000000000000000000001"


def promo(*, debut_h=-1, fin_h=1, active=True, pct=None, prix=None):
    return SimpleNamespace(
        active=active,
        starts_at=MAINTENANT + timedelta(hours=debut_h),
        ends_at=MAINTENANT + timedelta(hours=fin_h),
        discount_pct=pct,
        promo_price=prix,
    )


# ── Période ──────────────────────────────────────────────────────────────────
def test_une_promotion_en_cours_s_applique():
    p = promo()
    assert promo_is_live(
        active=p.active, starts_at=p.starts_at, ends_at=p.ends_at, now=MAINTENANT
    )


def test_une_promotion_pas_encore_commencee_ne_s_applique_pas():
    p = promo(debut_h=1, fin_h=5)
    assert not promo_is_live(
        active=p.active, starts_at=p.starts_at, ends_at=p.ends_at, now=MAINTENANT
    )


def test_une_promotion_finie_ne_s_applique_plus():
    """Sans worker pour la basculer, c'est la période qui doit trancher."""
    p = promo(debut_h=-5, fin_h=-1)
    assert not promo_is_live(
        active=p.active, starts_at=p.starts_at, ends_at=p.ends_at, now=MAINTENANT
    )


def test_la_fin_est_exclue():
    p = promo(debut_h=-5, fin_h=0)
    assert not promo_is_live(
        active=p.active, starts_at=p.starts_at, ends_at=p.ends_at, now=MAINTENANT
    )


def test_le_debut_est_inclus():
    p = promo(debut_h=0, fin_h=5)
    assert promo_is_live(
        active=p.active, starts_at=p.starts_at, ends_at=p.ends_at, now=MAINTENANT
    )


def test_une_promotion_annulee_ne_s_applique_pas_meme_dans_sa_periode():
    p = promo(active=False)
    assert not promo_is_live(
        active=p.active, starts_at=p.starts_at, ends_at=p.ends_at, now=MAINTENANT
    )


# ── Prix remisé ──────────────────────────────────────────────────────────────
def test_un_pourcentage_s_applique():
    assert discounted_price(35, discount_pct=20) == 28


def test_un_prix_promis_l_emporte_sur_le_pourcentage():
    """C'est le chiffre que le gérant a écrit noir sur blanc."""
    assert discounted_price(35, discount_pct=50, promo_price=25) == 25


def test_un_prix_promis_plus_cher_est_ramene_au_prix_de_depart():
    """Une « promotion » plus chère n'en est pas une."""
    assert discounted_price(35, promo_price=40) == 35


def test_un_prix_promis_negatif_ne_descend_pas_sous_zero():
    assert discounted_price(35, promo_price=-5) == 0


def test_sans_remise_le_prix_ne_bouge_pas():
    assert discounted_price(35) == 35


def test_les_centimes_ne_derivent_pas():
    assert discounted_price(35, discount_pct=33) == 23.45


# ── Prix effectif ────────────────────────────────────────────────────────────
def test_sans_promotion_le_client_paie_le_prix_catalogue():
    assert effective_price(35, None, MAINTENANT) == 35


def test_avec_une_promotion_en_cours_le_client_paie_moins():
    assert effective_price(35, promo(prix=25), MAINTENANT) == 25


def test_une_promotion_expiree_laisse_le_prix_catalogue():
    assert effective_price(35, promo(debut_h=-5, fin_h=-1, prix=25), MAINTENANT) == 35


def test_une_promotion_annulee_laisse_le_prix_catalogue():
    assert effective_price(35, promo(active=False, prix=25), MAINTENANT) == 35


# ── Ce que le client économise ───────────────────────────────────────────────
def test_l_economie_se_lit_en_dinars_et_en_pourcentage():
    assert savings(35, 25) == 10
    assert savings_pct(35, 28) == 20.0


def test_sans_remise_l_economie_est_nulle():
    assert savings(35, 35) == 0
    assert savings_pct(35, 35) == 0.0


def test_un_prix_de_depart_nul_ne_divise_pas_par_zero():
    assert savings_pct(0, 0) == 0.0


# ── Chevauchement ────────────────────────────────────────────────────────────
def creneau(debut_h, fin_h):
    return MAINTENANT + timedelta(hours=debut_h), MAINTENANT + timedelta(hours=fin_h)


def test_deux_periodes_qui_se_chevauchent_sont_detectees():
    a, b = creneau(0, 10)
    c, d = creneau(5, 15)
    assert overlaps(starts_at=a, ends_at=b, other_start=c, other_end=d)


def test_deux_periodes_qui_se_suivent_ne_se_chevauchent_pas():
    """Une promotion peut commencer à l'instant où la précédente finit."""
    a, b = creneau(0, 10)
    c, d = creneau(10, 20)
    assert not overlaps(starts_at=a, ends_at=b, other_start=c, other_end=d)


def test_une_periode_incluse_dans_une_autre_se_chevauche():
    a, b = creneau(0, 20)
    c, d = creneau(5, 10)
    assert overlaps(starts_at=a, ends_at=b, other_start=c, other_end=d)


# ── Ce que le gérant peut saisir ─────────────────────────────────────────────
def demande(**kw):
    base = dict(
        target=PromotionTarget.PRODUCT,
        target_id=CIBLE,
        starts_at=MAINTENANT,
        ends_at=MAINTENANT + timedelta(days=7),
        discount_pct=20,
    )
    base.update(kw)
    return PromotionCreate(**base)


def test_une_remise_en_pourcentage_est_acceptee():
    assert demande().discount_pct == 20


def test_une_remise_en_prix_est_acceptee():
    assert demande(discount_pct=None, promo_price=25).promo_price == 25


def test_les_deux_a_la_fois_sont_refuses():
    """« -20 % » et « 25 DT » sur 35 DT ne donnent pas le même prix : personne
    ne saurait lequel le client paie."""
    with pytest.raises(ValidationError):
        demande(promo_price=25)


def test_aucune_des_deux_est_refuse():
    with pytest.raises(ValidationError):
        demande(discount_pct=None)


def test_une_periode_a_l_envers_est_refusee():
    with pytest.raises(ValidationError):
        demande(ends_at=MAINTENANT - timedelta(days=1))


def test_une_periode_de_duree_nulle_est_refusee():
    with pytest.raises(ValidationError):
        demande(ends_at=MAINTENANT)


@pytest.mark.parametrize("taux", [0, -5, 95, 101])
def test_un_pourcentage_hors_bornes_est_refuse(taux):
    """Zéro n'est pas une remise, et au-delà de 90 % c'est presque un cadeau :
    on demande au gérant de confirmer par un prix écrit."""
    with pytest.raises(ValidationError):
        demande(discount_pct=taux)


def test_une_modification_vide_est_refusee():
    with pytest.raises(ValidationError):
        PromotionUpdate()


def test_la_cible_ne_se_deplace_pas():
    """Une remise prévue pour un produit ne glisse pas sur un autre."""
    assert "target_id" not in PromotionUpdate.model_fields


def test_annuler_une_promotion_est_une_modification_valide():
    assert PromotionUpdate(active=False).active is False


# ── Enregistrement ───────────────────────────────────────────────────────────
def test_la_collection_est_enregistree():
    assert Promotion in ALL_DOCUMENTS
    assert Promotion.Settings.name == "promotions"
