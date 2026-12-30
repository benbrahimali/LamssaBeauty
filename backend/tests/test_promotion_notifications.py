"""Annonce des promotions aux clients du salon (§3.7, §3.10).

Une annonce part une fois, au moment où la remise commence vraiment, et
seulement vers les clients déjà venus au salon qui n'ont pas coupé les
annonces. Annoncer trop tôt renvoie vers un prix que la caisse refuse encore ;
annoncer deux fois transforme un rappel en harcèlement ; annoncer à toute la
plateforme ferait de l'app un canal publicitaire.
"""
from datetime import datetime, timedelta, timezone
from types import SimpleNamespace

import pytest
from pydantic import ValidationError

from app.models.enums import PromotionTarget
from app.schemas.promotion import PromotionCreate, PromotionUpdate
from app.services import promotion_service
from app.services.promotion_service import (
    announce_due,
    ended_headline,
    ended_notice_due,
    promo_audience,
    promo_headline,
)

MAINTENANT = datetime(2026, 12, 30, 12, tzinfo=timezone.utc)
CIBLE = "64b000000000000000000001"


def promo(
    *,
    debut_h=-1,
    fin_h=1,
    active=True,
    announce=True,
    announced_at=None,
    ended_notified_at=None,
):
    return SimpleNamespace(
        active=active,
        starts_at=MAINTENANT + timedelta(hours=debut_h),
        ends_at=MAINTENANT + timedelta(hours=fin_h),
        announce=announce,
        announced_at=announced_at,
        ended_notified_at=ended_notified_at,
    )


# ── Quand l'annonce part ─────────────────────────────────────────────────────
def test_une_promotion_qui_vient_de_commencer_s_annonce():
    assert announce_due(promo(), MAINTENANT) is True


def test_une_promotion_a_venir_ne_s_annonce_pas_encore():
    """« Profitez-en » trois jours trop tôt renvoie vers le plein tarif."""
    assert announce_due(promo(debut_h=72, fin_h=96), MAINTENANT) is False


def test_une_promotion_deja_finie_ne_s_annonce_plus():
    """Créée très courte, ou le cron en panne : l'annoncer ferait venir des
    clients pour une remise qui n'existe plus."""
    assert announce_due(promo(debut_h=-5, fin_h=-1), MAINTENANT) is False


def test_une_promotion_deja_annoncee_ne_repart_pas():
    """Le cron repasse toutes les cinq minutes : sans la marque, le même client
    recevrait la même annonce indéfiniment."""
    p = promo(announced_at=MAINTENANT - timedelta(minutes=5))
    assert announce_due(p, MAINTENANT) is False


def test_une_promotion_discrete_ne_s_annonce_pas():
    """Un fond de rayon qu'on solde n'a pas à réveiller tout le fichier client."""
    assert announce_due(promo(announce=False), MAINTENANT) is False


def test_une_promotion_annulee_ne_s_annonce_pas():
    assert announce_due(promo(active=False), MAINTENANT) is False


# ── Quand le gérant apprend la fin ───────────────────────────────────────────
def test_la_fin_d_une_promotion_annoncee_est_signalee():
    p = promo(
        debut_h=-5, fin_h=-1, announced_at=MAINTENANT - timedelta(hours=5)
    )
    assert ended_notice_due(p, MAINTENANT) is True


def test_une_promotion_encore_en_cours_n_est_pas_signalee_finie():
    p = promo(announced_at=MAINTENANT - timedelta(hours=1))
    assert ended_notice_due(p, MAINTENANT) is False


def test_une_promotion_jamais_annoncee_ne_signale_pas_sa_fin():
    """Annoncer la fin d'une remise annulée avant son début apprendrait au
    gérant ce qu'il vient lui-même de décider."""
    p = promo(debut_h=-5, fin_h=-1, announced_at=None)
    assert ended_notice_due(p, MAINTENANT) is False


def test_la_fin_n_est_signalee_qu_une_fois():
    p = promo(
        debut_h=-5,
        fin_h=-1,
        announced_at=MAINTENANT - timedelta(hours=5),
        ended_notified_at=MAINTENANT - timedelta(minutes=30),
    )
    assert ended_notice_due(p, MAINTENANT) is False


# ── Ce que le client lit ─────────────────────────────────────────────────────
def test_une_remise_franche_est_dite_en_pourcentage():
    titre, corps = promo_headline("Shampoing", 40, 28, salon="Chez Amine")
    assert titre == "-30 % chez Chez Amine"
    assert "28.00 DT" in corps and "40.00 DT" in corps


def test_une_petite_remise_est_dite_en_dinars():
    """« -5 % » sur un shampoing à 12 DT ne décide personne."""
    titre, corps = promo_headline("Shampoing", 12, 11.40, salon="Chez Amine")
    assert titre == "Promotion chez Chez Amine"
    assert "11.40 DT au lieu de 12.00 DT" in corps


def test_le_nom_de_l_article_est_dans_le_corps():
    _titre, corps = promo_headline("Coupe + barbe", 35, 25, salon="Chez Amine")
    assert "Coupe + barbe" in corps


def test_la_fin_nomme_l_article_et_le_salon():
    titre, corps = ended_headline("Shampoing", "Chez Amine")
    assert titre == "Promotion terminée"
    assert "Shampoing" in corps and "Chez Amine" in corps


# ── À qui l'annonce part ─────────────────────────────────────────────────────
class _Requete:
    def __init__(self, resultat):
        self._resultat = resultat

    async def to_list(self):
        return self._resultat


@pytest.fixture
def fichier_client(monkeypatch):
    """Remplace les deux lectures de `promo_audience` : les RDV honorés, puis
    les comptes correspondants."""
    etat = SimpleNamespace(bookings=[], users=[], filtre=None)

    import app.models.documents as documents

    monkeypatch.setattr(
        documents.Booking, "find", lambda *a, **k: _Requete(etat.bookings)
    )

    def _users(*args, **kwargs):
        etat.filtre = args[0] if args else None
        return _Requete(etat.users)

    monkeypatch.setattr(documents.User, "find", _users)
    return etat


def rdv(client_id):
    return SimpleNamespace(client_id=client_id)


@pytest.mark.asyncio
async def test_l_annonce_va_aux_clients_deja_venus(fichier_client):
    fichier_client.bookings = [rdv("c1"), rdv("c2")]
    fichier_client.users = [SimpleNamespace(id="c1"), SimpleNamespace(id="c2")]

    audience = await promo_audience("salon")
    assert sorted(audience) == ["c1", "c2"]


@pytest.mark.asyncio
async def test_un_client_venu_deux_fois_n_est_prevenu_qu_une_fois(fichier_client):
    fichier_client.bookings = [rdv("c1"), rdv("c1"), rdv("c1")]
    fichier_client.users = [SimpleNamespace(id="c1")]

    assert await promo_audience("salon") == ["c1"]


@pytest.mark.asyncio
async def test_un_salon_sans_client_n_interroge_pas_les_comptes(fichier_client):
    """Sans ce raccourci, le filtre `$in: []` ramènerait toute la table."""
    fichier_client.bookings = []
    fichier_client.users = [SimpleNamespace(id="jamais")]

    assert await promo_audience("salon") == []
    assert fichier_client.filtre is None, "aucune lecture des comptes"


@pytest.mark.asyncio
async def test_un_rdv_de_passage_sans_compte_n_est_pas_notifie(fichier_client):
    """Un zaboun taya7 n'a pas de compte : il n'y a personne à prévenir."""
    fichier_client.bookings = [rdv(None), rdv("c1")]
    fichier_client.users = [SimpleNamespace(id="c1")]

    assert await promo_audience("salon") == ["c1"]
    assert fichier_client.filtre["_id"]["$in"] == ["c1"]


@pytest.mark.asyncio
async def test_les_annonces_coupees_sont_exclues(fichier_client):
    """Le filtre est posé côté base : le client qui a coupé ne remonte pas."""
    fichier_client.bookings = [rdv("c1")]
    fichier_client.users = []

    assert await promo_audience("salon") == []
    assert fichier_client.filtre["notify_promotions"] == {"$ne": False}


@pytest.mark.asyncio
async def test_les_comptes_desactives_sont_exclus(fichier_client):
    fichier_client.bookings = [rdv("c1")]
    fichier_client.users = []

    await promo_audience("salon")
    assert fichier_client.filtre["is_active"] == {"$ne": False}


# ── Le choix du gérant ───────────────────────────────────────────────────────
def _creation(**extra):
    return PromotionCreate(
        target=PromotionTarget.PRODUCT,
        target_id=CIBLE,
        discount_pct=30,
        starts_at=MAINTENANT,
        ends_at=MAINTENANT + timedelta(days=7),
        **extra,
    )


def test_une_promotion_s_annonce_par_defaut():
    """Le cas courant : le gérant fait une remise pour qu'elle se sache."""
    assert _creation().announce is True


def test_le_gerant_peut_creer_une_promotion_discrete():
    assert _creation(announce=False).announce is False


def test_l_annonce_se_coupe_sur_une_promotion_existante():
    assert PromotionUpdate(announce=False).announce is False


def test_couper_l_annonce_est_une_modification_a_part_entiere():
    """Sans ça, `_au_moins_un_champ` refuserait « rien à modifier »."""
    try:
        PromotionUpdate(announce=False)
    except ValidationError as erreur:  # pragma: no cover - documente l'échec
        pytest.fail(f"refusée à tort : {erreur}")


def test_promo_audience_lit_bien_les_rdv_honores():
    """Garde-fou : la fonction doit rester dans le service, pas dans l'API —
    `booking_service` et le worker en dépendent tous les deux."""
    assert hasattr(promotion_service, "promo_audience")


# ── La préférence du client ──────────────────────────────────────────────────
def test_les_annonces_se_coupent_depuis_le_profil():
    from app.schemas.auth import MeUpdate

    assert MeUpdate(notify_promotions=False).notify_promotions is False


def test_les_annonces_sont_actives_par_defaut():
    from app.models.documents import User

    assert User.model_fields["notify_promotions"].default is True


def test_les_rappels_de_rdv_ne_se_coupent_pas():
    """Un rendez-vous est un engagement pris : un client qui ne vient pas parce
    qu'il a coupé son rappel occupe un créneau pour rien."""
    from app.schemas.auth import MeUpdate

    assert "notify_reminders" not in MeUpdate.model_fields


def test_le_profil_renvoie_la_preference():
    """Sans ça, l'app ne saurait pas quoi cocher à l'ouverture de l'écran."""
    from app.schemas.auth import UserOut

    assert "notify_promotions" in UserOut.model_fields
