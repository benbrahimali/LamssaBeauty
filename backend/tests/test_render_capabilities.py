"""Ce que le serveur sait rendre — et ce qu'il refuse de prétendre (§2.4, §8).

L'avatar 3D est annoncé **indisponible**, pas absent. La nuance compte : un
mode tu laisse un trou que l'utilisateur ne comprend pas, un mode déclaré
indisponible permet à l'app d'expliquer.

Ces tests gardent surtout une promesse : rien ne doit un jour se déclarer « 3D »
en faisant tourner une image 2D. C'est explicitement interdit par la spec, et
c'est la pente naturelle quand on veut cocher la case.
"""
import pytest

from app.core.config import settings
from app.services import render_service
from app.services.render_service import RenderKind


@pytest.fixture
def avec_cle_images():
    original = settings.GEMINI_API_KEY
    settings.GEMINI_API_KEY = "test-key"
    yield
    settings.GEMINI_API_KEY = original


@pytest.fixture
def sans_cle_images():
    original = settings.GEMINI_API_KEY
    settings.GEMINI_API_KEY = ""
    yield
    settings.GEMINI_API_KEY = original


# ── Ce que chaque mode est ───────────────────────────────────────────────────
def test_chaque_mode_dit_sa_dimension_et_ce_qu_il_consomme():
    for kind in RenderKind:
        faits = render_service.RENDER_FACTS[kind]
        assert faits["dimension"] in {"2d", "3d"}
        assert isinstance(faits["uses_personal_photo"], bool)
        assert faits["label_ar"]


def test_l_illustration_ne_consomme_aucune_photo_personnelle():
    """C'est tout son intérêt : montrer une coupe sans rien demander."""
    assert (
        render_service.RENDER_FACTS[RenderKind.ILLUSTRATION]["uses_personal_photo"]
        is False
    )


def test_l_essayage_consomme_une_photo_personnelle():
    """L'app doit pouvoir demander un accord explicite : elle a besoin de le
    savoir avant d'afficher le bouton, pas après l'appel."""
    assert (
        render_service.RENDER_FACTS[RenderKind.PHOTO_2D]["uses_personal_photo"] is True
    )


def test_l_essayage_est_annonce_comme_de_la_deux_dimensions():
    """Une image retouchée n'est pas une simulation physique. Le dire dans le
    contrat empêche un écran de la présenter comme un volume."""
    assert render_service.RENDER_FACTS[RenderKind.PHOTO_2D]["dimension"] == "2d"


# ── L'avatar 3D ──────────────────────────────────────────────────────────────
def test_l_avatar_3d_est_indisponible_quelles_que_soient_les_cles(avec_cle_images):
    """Pas « pas encore configuré » : pas construit, et volontairement.

    Une clé d'images ne fabrique pas un volume — un selfie de face ne contient
    aucune information sur l'arrière du crâne.
    """
    assert render_service.is_available(RenderKind.AVATAR_3D) is False


def test_l_avatar_3d_reste_declare_plutot_que_tu():
    """Taire un mode et ne rien dire reviennent au même pour l'utilisateur."""
    modes = {c["kind"] for c in render_service.capabilities()}
    assert RenderKind.AVATAR_3D.value in modes


def test_aucun_mode_disponible_ne_se_declare_en_trois_dimensions():
    """Le garde-fou du lot : rien ne doit se dire « 3D » en faisant tourner une
    image 2D. Si un jour un mode 3D devient disponible, il devra venir d'un
    vrai volume — et ce test devra être réécrit en connaissance de cause."""
    for capacite in render_service.capabilities():
        if capacite["dimension"] == "3d":
            assert capacite["available"] is False


# ── Disponibilité des modes 2D ───────────────────────────────────────────────
def test_sans_cle_d_images_aucun_rendu_n_est_propose(sans_cle_images):
    """Sinon l'app afficherait des boutons qui mènent tous à un 503."""
    assert render_service.is_available(RenderKind.ILLUSTRATION) is False
    assert render_service.is_available(RenderKind.PHOTO_2D) is False


def test_avec_une_cle_les_deux_rendus_2d_sont_proposes(avec_cle_images):
    assert render_service.is_available(RenderKind.ILLUSTRATION) is True
    assert render_service.is_available(RenderKind.PHOTO_2D) is True


# ── Le contrat rendu à l'app ─────────────────────────────────────────────────
def test_le_statut_garde_les_champs_que_l_app_installee_lit():
    """Des versions déjà sur les téléphones lisent ces deux clés : les retirer
    casserait l'écran chez des gens qui n'ont rien demandé."""
    statut = render_service.status()
    assert "available" in statut
    assert "images_available" in statut


def test_le_statut_enumere_tous_les_modes():
    statut = render_service.status()
    assert len(statut["renders"]) == len(RenderKind)


def test_chaque_mode_rendu_porte_sa_disponibilite():
    for capacite in render_service.capabilities():
        assert isinstance(capacite["available"], bool)
