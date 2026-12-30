"""Ce que le rayon et les promotions ont pesé (§3.4, §3.9, §3.10).

Le compte de résultat dit combien le salon a gagné ; il ne dit pas quel produit
se vend, ni si une remise a fait vendre ou seulement coûté de la marge. La
remise accordée est lue là où elle a été inscrite — sur la vente et sur le
rendez-vous — et jamais recalculée depuis les tarifs d'aujourd'hui : un prix
qui bouge ou une promotion terminée rendraient le chiffre faux.
"""
from datetime import datetime, timedelta, timezone
from types import SimpleNamespace

from app.models.enums import PromotionTarget
from app.services.catalog_stats import (
    TOP_N,
    booking_discount,
    name_promotions,
    product_report,
    promotion_rows,
    rank_products,
    sale_discount,
    service_report,
)

MAINTENANT = datetime(2026, 12, 30, 12, tzinfo=timezone.utc)


def vente(
    *,
    produit="p1",
    nom="Shampoing",
    quantite=1,
    prix=20.0,
    base=None,
    promo=None,
):
    return SimpleNamespace(
        product_id=produit,
        product_name=nom,
        quantity=quantite,
        unit_price=prix,
        total=round(prix * quantite, 2),
        base_price=prix if base is None else base,
        promotion_id=promo,
    )


def rdv(*, paye=30.0, base=None, services=("s1",), heures=0):
    return SimpleNamespace(
        price_total=paye,
        base_price_total=paye if base is None else base,
        service_ids=list(services),
        start=MAINTENANT + timedelta(hours=heures),
    )


def promotion(
    *, pid="pr1", cible=PromotionTarget.PRODUCT, article="p1", debut_h=-24, fin_h=24
):
    return SimpleNamespace(
        id=pid,
        target=cible,
        target_id=article,
        starts_at=MAINTENANT + timedelta(hours=debut_h),
        ends_at=MAINTENANT + timedelta(hours=fin_h),
        active=True,
        discount_pct=25.0,
        promo_price=None,
    )


# ── La remise accordée ───────────────────────────────────────────────────────
def test_la_remise_d_une_vente_est_lue_sur_la_vente():
    assert sale_discount(vente(prix=15, base=20, quantite=2)) == 10.0


def test_une_vente_au_plein_tarif_n_a_pas_de_remise():
    assert sale_discount(vente(prix=20, base=20)) == 0.0


def test_une_vente_d_avant_le_suivi_ne_s_invente_pas_de_remise():
    """`base_price` à zéro veut dire « on ne sait pas », pas « gratuit »."""
    assert sale_discount(vente(prix=20, base=0)) == 0.0


def test_un_prix_catalogue_plus_bas_ne_donne_pas_une_remise_negative():
    """N'arrive pas, mais une remise négative n'a aucun sens dans un rapport."""
    assert sale_discount(vente(prix=25, base=20)) == 0.0


def test_la_remise_d_un_rdv_est_lue_sur_le_rdv():
    assert booking_discount(rdv(paye=45, base=55)) == 10.0


def test_un_rdv_d_avant_le_suivi_ne_s_invente_pas_de_remise():
    assert booking_discount(rdv(paye=45, base=0)) == 0.0


# ── Le classement des produits ───────────────────────────────────────────────
def test_les_ventes_du_meme_produit_se_cumulent():
    lignes = rank_products([vente(quantite=2), vente(quantite=3)])

    assert len(lignes) == 1
    assert lignes[0]["units"] == 5
    assert lignes[0]["revenue"] == 100.0
    assert lignes[0]["sales"] == 2, "deux passages en caisse"


def test_le_classement_suit_le_chiffre_pas_la_quantite():
    """Vingt élastiques à 1 DT ne pèsent pas un soin à 60 : c'est le poids dans
    le résultat qui décide d'un réassort."""
    lignes = rank_products([
        vente(produit="elastique", nom="Élastique", prix=1, quantite=20),
        vente(produit="soin", nom="Soin", prix=60, quantite=1),
    ])

    assert [l["name"] for l in lignes] == ["Soin", "Élastique"]


def test_le_nom_vient_de_la_vente_pas_du_produit():
    """Un article renommé — ou supprimé — doit rester lisible dans le rapport
    du mois dernier."""
    lignes = rank_products([vente(nom="Ancien nom")])
    assert lignes[0]["name"] == "Ancien nom"


def test_le_classement_est_tronque_mais_le_total_ne_l_est_pas():
    ventes = [
        vente(produit=f"p{i}", nom=f"Produit {i}", prix=float(100 - i))
        for i in range(TOP_N + 5)
    ]
    rapport = product_report(ventes)

    assert len(rapport["top"]) == TOP_N
    assert rapport["products_sold"] == TOP_N + 5, "le gérant sait que c'est tronqué"
    assert rapport["sales"] == TOP_N + 5
    assert rapport["revenue"] == round(sum(v.total for v in ventes), 2)


def test_un_salon_sans_vente_a_un_rayon_vide_pas_une_erreur():
    rapport = product_report([])

    assert rapport["revenue"] == 0
    assert rapport["units"] == 0
    assert rapport["top"] == []


# ── Les prestations ──────────────────────────────────────────────────────────
def test_le_chiffre_des_prestations_est_celui_encaisse():
    rapport = service_report([rdv(paye=45, base=55), rdv(paye=30)])

    assert rapport["revenue"] == 75.0, "le prix payé, pas le prix catalogue"
    assert rapport["discount"] == 10.0
    assert rapport["bookings"] == 2
    assert rapport["discounted_bookings"] == 1


def test_sans_remise_aucun_rdv_n_est_compte_comme_remise():
    rapport = service_report([rdv(), rdv()])
    assert rapport["discounted_bookings"] == 0


# ── Le bilan d'une promotion ─────────────────────────────────────────────────
def test_une_promotion_produit_se_rattache_par_son_identifiant():
    """Le lien est inscrit sur la vente : c'est exact même si le produit a
    changé de prix depuis."""
    lignes = promotion_rows(
        [promotion()],
        [
            vente(prix=15, base=20, quantite=2, promo="pr1"),
            vente(prix=20, base=20),  # vente au plein tarif, hors promotion
        ],
        [],
        MAINTENANT,
    )

    assert lignes[0]["units"] == 2
    assert lignes[0]["revenue"] == 30.0
    assert lignes[0]["discount"] == 10.0


def test_une_promotion_qui_n_a_rien_vendu_se_voit():
    """C'est précisément ce qui décide de ne pas la reconduire."""
    lignes = promotion_rows([promotion()], [], [], MAINTENANT)

    assert lignes[0]["units"] == 0
    assert lignes[0]["revenue"] == 0.0


def test_les_promotions_sont_classees_par_chiffre():
    lignes = promotion_rows(
        [
            promotion(pid="faible", article="a"),
            promotion(pid="forte", article="b"),
        ],
        [
            vente(produit="a", prix=5, base=10, promo="faible"),
            vente(produit="b", prix=80, base=100, promo="forte"),
        ],
        [],
        MAINTENANT,
    )

    assert [l["id"] for l in lignes] == ["forte", "faible"]


def test_une_promotion_prestation_se_rattache_par_l_article_et_la_periode():
    """Le rendez-vous porte sa remise mais pas la promotion qui l'a causée :
    il peut en cumuler plusieurs."""
    lignes = promotion_rows(
        [promotion(cible=PromotionTarget.SERVICE, article="coupe")],
        [],
        [rdv(paye=20, base=25, services=("coupe",))],
        MAINTENANT,
    )

    assert lignes[0]["units"] == 1
    assert lignes[0]["revenue"] == 20.0
    assert lignes[0]["discount"] == 5.0


def test_un_rdv_hors_de_la_periode_de_la_promotion_ne_lui_est_pas_credite():
    """Sinon une remise de janvier s'attribuerait les rendez-vous de mars."""
    lignes = promotion_rows(
        [promotion(cible=PromotionTarget.SERVICE, article="coupe", fin_h=1)],
        [],
        [rdv(paye=20, base=25, services=("coupe",), heures=5)],
        MAINTENANT,
    )

    assert lignes[0]["units"] == 0


def test_un_rdv_sur_une_autre_prestation_ne_lui_est_pas_credite():
    lignes = promotion_rows(
        [promotion(cible=PromotionTarget.SERVICE, article="coupe")],
        [],
        [rdv(services=("barbe",))],
        MAINTENANT,
    )

    assert lignes[0]["units"] == 0


def test_une_promotion_en_cours_est_signalee_comme_telle():
    lignes = promotion_rows([promotion()], [], [], MAINTENANT)
    assert lignes[0]["live"] is True


def test_une_promotion_terminee_garde_son_bilan():
    """C'est même tout l'intérêt : on vient lire ce qu'elle a donné."""
    lignes = promotion_rows(
        [promotion(debut_h=-72, fin_h=-24)],
        [vente(prix=15, base=20, promo="pr1")],
        [],
        MAINTENANT,
    )

    assert lignes[0]["live"] is False
    assert lignes[0]["revenue"] == 15.0


# ── Les noms ─────────────────────────────────────────────────────────────────
def test_les_identifiants_cedent_la_place_aux_noms():
    lignes = name_promotions(
        [{"target_id": "p1", "revenue": 10}], {"p1": "Shampoing argan"}
    )
    assert lignes[0]["name"] == "Shampoing argan"


def test_un_article_supprime_garde_sa_ligne():
    """Escamoter la ligne ferait disparaître une remise qui a bel et bien
    coûté de la marge."""
    lignes = name_promotions([{"target_id": "disparu", "revenue": 42}], {})

    assert len(lignes) == 1
    assert lignes[0]["revenue"] == 42
    assert "محذوف" in lignes[0]["name"] or "تمسح" in lignes[0]["name"]
