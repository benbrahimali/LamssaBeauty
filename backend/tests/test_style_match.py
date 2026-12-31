"""Style DNA → offre réelle (§2.4, §8.5).

L'analyse ne vaut que si elle mène quelque part : ces tests couvrent la logique
de rapprochement entre une coupe conseillée et le catalogue, sans modèle vision
ni base de données.
"""
import pytest

from app.services import style_match


class FakeStaff:
    def __init__(self, specialties, service_ids=(), name="Ahmed"):
        self.specialties = list(specialties)
        self.service_ids = list(service_ids)
        self.display_name = name


class FakeService:
    def __init__(self, name, category="", name_ar=""):
        self.name = name
        self.name_ar = name_ar
        self.category = category


class FakeStyle:
    def __init__(self, name, tags):
        self.name = name
        self.tags = list(tags)


class FakeSalon:
    def __init__(self, lng, lat):
        self.location = type("Loc", (), {"coordinates": [lng, lat]})()


# ── Normalisation ────────────────────────────────────────────────────────────
@pytest.mark.parametrize(
    "saisie,attendu",
    [("Dégradé", "degrade"), ("FADE", "fade"), ("  Barbe  ", "barbe"), ("Coupé", "coupe")],
)
def test_les_accents_et_la_casse_ne_bloquent_pas_la_correspondance(saisie, attendu):
    assert style_match._fold(saisie) == attendu


def test_les_mots_courts_du_nom_sont_ignores():
    """« un », « de » n'identifient aucune coupe et feraient tout correspondre."""
    terms = style_match._terms("Fade de côté", ["taper"])
    assert "de" not in terms
    assert {"fade", "taper"} <= terms


# ── Score ────────────────────────────────────────────────────────────────────
def test_la_specialite_du_coiffeur_pese_plus_que_le_nom_du_service():
    terms = {"fade"}
    specialiste = FakeStaff(["Fade"])
    generaliste = FakeStaff(["Coloration"])

    score_specialiste, _ = style_match._score(terms, specialiste, FakeService("Coupe homme"))
    score_generaliste, _ = style_match._score(terms, generaliste, FakeService("Fade homme"))

    # Un salon peut appeler « coupe homme » ce que seul un coiffeur sait faire
    # en fade : la compétence de la personne prime sur le libellé du catalogue.
    assert score_specialiste > score_generaliste


def test_sans_aucun_recoupement_le_score_est_nul():
    score, hits = style_match._score({"fade"}, FakeStaff(["Coloration"]), FakeService("Brushing"))
    assert score == 0
    assert hits == []


def test_le_motif_ayant_declenche_la_correspondance_est_rapporte():
    """L'app affiche ce libellé : il doit être celui du salon, pas le terme interne."""
    _, hits = style_match._score({"fade"}, FakeStaff(["Fade & dégradé"]), FakeService("Coupe"))
    assert "Fade & dégradé" in hits


def test_un_service_ne_compte_qu_une_fois_meme_avec_plusieurs_termes():
    score, hits = style_match._score(
        {"fade", "coupe"}, FakeStaff([]), FakeService("Fade coupe homme")
    )
    assert score == 1
    assert hits == ["Fade coupe homme"]


def test_barbershop_ne_correspond_pas_a_barbe():
    """Régression : « barbe » est une sous-chaîne de « barbershop ».

    Avec une comparaison par sous-chaîne, toute prestation d'un barbier
    correspondait à une coupe de barbe — y compris « Coupe homme ».
    """
    score, hits = style_match._score(
        {"barbe"}, FakeStaff([]), FakeService("Coupe homme", category="barbershop")
    )
    assert score == 0, hits


def test_le_vrai_service_barbe_correspond_toujours():
    score, _ = style_match._score(
        {"barbe"}, FakeStaff([]), FakeService("Barbe", category="barbershop")
    )
    assert score == 1


@pytest.mark.parametrize(
    "terme,mot,attendu",
    [
        ("degrade", "degrades", True),   # pluriel du catalogue
        ("fade", "fade", True),
        ("barbe", "barbershop", False),  # le piège
        ("coupe", "coupure", False),
        ("fade", "", False),
    ],
)
def test_comparaison_par_mots_entiers(terme, mot, attendu):
    assert style_match._same_word(terme, mot) is attendu


def test_une_specialite_vide_ne_correspond_a_rien():
    """Un coiffeur sans spécialité ne doit pas correspondre à toutes les coupes."""
    score, _ = style_match._score({"fade"}, FakeStaff([""]), FakeService("Brushing"))
    assert score == 0


# ── Distance ─────────────────────────────────────────────────────────────────
def test_la_distance_est_nulle_sur_place():
    salon = FakeSalon(10.1815, 36.8065)
    assert style_match._distance_km(salon, 36.8065, 10.1815) == 0.0


def test_la_distance_tunis_sfax_est_plausible():
    """Repère : ~235 km à vol d'oiseau."""
    sfax = FakeSalon(10.7600, 34.7400)
    distance = style_match._distance_km(sfax, 36.8065, 10.1815)
    assert 220 < distance < 250


# ── Garde-fous ───────────────────────────────────────────────────────────────
@pytest.mark.asyncio
async def test_sans_position_aucune_offre_n_est_proposee():
    """Un coiffeur de Sfax proposé à un client de Tunis serait pire que rien."""
    styles = [FakeStyle("Fade", ["fade"])]
    assert await style_match.find_matches(styles, lat=None, lng=None) == {}
    assert await style_match.find_matches(styles, lat=36.8, lng=None) == {}


@pytest.mark.asyncio
async def test_sans_coupe_conseillee_rien_n_est_cherche():
    assert await style_match.find_matches([], lat=36.8, lng=10.18) == {}


def test_une_specialite_seule_ne_suffit_pas_a_proposer_une_offre():
    """On réserve un service, pas une spécialité.

    Une coiffeuse spécialisée « dégradé » dont le catalogue ne contient que
    « Manucure » ne doit pas être proposée pour un fade : le client cliquerait
    sur une prestation qui n'est pas la coupe conseillée. `find_matches` écarte
    donc les paires dont le service n'apparaît pas dans les correspondances.
    """
    manucure = FakeService("Manucure", category="femme")
    coiffeuse = FakeStaff(["degrade"], name="Rania")

    score, hits = style_match._score({"fade", "degrade"}, coiffeuse, manucure)

    assert score > 0, "la spécialité correspond bien"
    assert manucure.name not in hits, "mais aucun service ne nomme la coupe"


def test_le_rayon_par_defaut_reste_a_l_echelle_d_une_ville():
    assert 5 <= style_match.DEFAULT_RADIUS_KM <= 25


def test_on_ne_propose_pas_plus_de_trois_offres_par_coupe():
    """Au-delà, l'écran devient un annuaire et ne décide plus rien."""
    assert style_match.MAX_MATCHES_PER_STYLE == 3


# ── Du conseil à la prestation réelle (LOT 3) ────────────────────────────────
class FakeReco:
    def __init__(self, goal, items):
        self.goal = goal
        self.items = list(items)


def test_l_arabe_survit_a_la_normalisation():
    """L'ancienne version encodait en ASCII : tout mot arabe devenait vide, donc
    un salon qui saisit son catalogue en arabe ne correspondait à rien."""
    assert style_match._fold("صباغة") != ""
    assert style_match._fold("صِبَاغَة") == style_match._fold("صباغة")


def test_les_variantes_d_une_lettre_arabe_se_rejoignent():
    """Un salon écrit « صباغه », un autre « صباغة » : c'est le même mot."""
    assert style_match._fold("صباغه") == style_match._fold("صباغة")


def test_le_nom_arabe_d_une_prestation_compte():
    """Un salon qui saisit « صباغة » et rien d'autre offre bien une coloration."""
    service = FakeService("Service 3", name_ar="صباغة")
    assert style_match.serves_goal(
        service, {style_match._fold("صباغة")}
    ) is True


def test_un_brushing_conseille_trouve_un_brushing():
    """L'exigence du lot : la recommandation doit atterrir sur la prestation
    correspondante, quel que soit le nom du style."""
    from app.models.enums import StyleGoal
    from app.services.beauty_service import goal_vocabulary

    vocabulaire = {style_match._fold(m) for m in goal_vocabulary(StyleGoal.BRUSHING)}
    assert style_match.serves_goal(FakeService("Brushing"), vocabulaire) is True
    assert style_match.serves_goal(FakeService("Coupe homme"), vocabulaire) is False


def test_un_maquillage_conseille_trouve_un_maquillage():
    """« Nude » n'apparaît dans aucun catalogue, « Maquillage soirée » si.

    C'est précisément ce que l'ancien rapprochement ratait : il cherchait les
    mots du style, donc un conseil de maquillage ne menait nulle part.
    """
    from app.models.enums import StyleGoal
    from app.services.beauty_service import goal_vocabulary

    vocabulaire = {style_match._fold(m) for m in goal_vocabulary(StyleGoal.MAKEUP)}
    assert style_match.serves_goal(FakeService("Maquillage soirée"), vocabulaire) is True
    assert style_match.serves_goal(FakeService("Brushing"), vocabulaire) is False


def test_une_coloration_ne_tombe_pas_sur_une_manucure():
    from app.models.enums import StyleGoal
    from app.services.beauty_service import goal_vocabulary

    vocabulaire = {style_match._fold(m) for m in goal_vocabulary(StyleGoal.HAIR_COLOR)}
    assert style_match.serves_goal(FakeService("Manucure"), vocabulaire) is False
    assert style_match.serves_goal(FakeService("Coloration"), vocabulaire) is True


def test_une_tenue_n_a_aucun_vocabulaire_donc_aucune_offre():
    """Aucun salon ne vend de vêtements : lui inventer un vocabulaire
    reviendrait à chercher une prestation qui n'existe pas."""
    assert style_match.serves_goal(FakeService("Pack mariée complet"), set()) is False


@pytest.mark.asyncio
async def test_sans_position_aucun_objectif_n_est_rapproche():
    recos = [FakeReco("brushing", [FakeStyle("Brushing lisse", ["أملس"])])]
    assert await style_match.find_goal_matches(recos, lat=None, lng=None) == {}


@pytest.mark.asyncio
async def test_sans_recommandation_rien_n_est_cherche():
    assert await style_match.find_goal_matches([], lat=36.8, lng=10.18) == {}


def test_chaque_objectif_reservable_sait_nommer_sa_prestation():
    """Sans vocabulaire, un objectif réservable ne trouverait jamais de salon —
    le conseil resterait sans suite, ce que ce lot corrige."""
    from app.models.enums import StyleGoal
    from app.services.beauty_service import BOOKABLE_GOALS, goal_vocabulary

    for goal in BOOKABLE_GOALS:
        assert goal_vocabulary(goal), goal


def test_une_tenue_n_est_pas_reservable_et_n_a_pas_de_vocabulaire():
    from app.models.enums import StyleGoal
    from app.services.beauty_service import BOOKABLE_GOALS, goal_vocabulary

    assert StyleGoal.FASHION not in BOOKABLE_GOALS
    assert goal_vocabulary(StyleGoal.FASHION) == set()


@pytest.mark.parametrize(
    "objectif,nom,nom_ar,attendu",
    [
        # Le catalogue réel du jeu de démo, dans les deux langues.
        ("haircut", "Coupe homme", "قص شعر", True),
        ("haircut", "Manucure", "مانيكير", False),
        ("beard", "Barbe", "لحية", True),
        ("brushing", "Brushing", "تجفيف", True),
        ("brushing", "Coloration", "صباغة", False),
        ("hair_color", "Coloration", "صباغة", True),
        ("hairstyle", "Chignon", "شينيون", True),
        ("makeup", "Maquillage soirée", "مكياج", True),
        ("makeup", "Soin capillaire", "علاج الشعر", False),
        ("beauty", "Manucure", "مانيكير", True),
        # Saisi en arabe seulement : le salon offre bien la prestation.
        ("hair_color", "Service 3", "صباغة", True),
        ("makeup", "Service 7", "مكياج", True),
    ],
)
def test_le_catalogue_reel_est_rapproche_du_bon_metier(objectif, nom, nom_ar, attendu):
    from app.models.enums import StyleGoal
    from app.services.beauty_service import goal_vocabulary

    service = FakeService(nom, name_ar=nom_ar)
    vocabulaire = goal_vocabulary(StyleGoal(objectif))
    assert style_match.serves_goal(service, vocabulaire) is attendu
