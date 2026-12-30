"""Style DNA — contrat de sortie, normalisation et garde-fous d'entrée.

L'appel vision lui-même n'est pas testé ici (il exige une clé API et facture un
appel). Ce qui est testé, c'est tout ce qui l'entoure : le schéma imposé au
modèle, la validation de sa réponse, le filtrage par objectif, et les refus
avant tout appel réseau.
"""
import asyncio

import pytest
from fastapi import HTTPException

from app.models.enums import PresentationStyle, StyleGoal
from app.services.style_dna_service import (
    FACE_SHAPES,
    RESULT_SCHEMA,
    ROLE_BY_GROUP,
    StyleDnaResult,
    analyze_selfie,
    is_configured,
    normalize,
    system_prompt,
)

HOMME = PresentationStyle.MASCULINE


def _item(name, score, *, recommended=False):
    return {
        "name": name,
        "name_ar": name,
        "description_ar": "يبين ملامحك بلا ما يطول الوجه.",
        "match_score": score,
        "tags": ["عصري"],
        "recommended": recommended,
    }


def _reco(goal, items, avoid=None):
    return {
        "goal": goal,
        "title_ar": "",
        "advice_ar": "نصيحة.",
        "items": items,
        "avoid_ar": avoid or [],
    }


VALID_PAYLOAD = {
    "face_detected": True,
    "face_shape": "oval",
    "shape_label_ar": "وجه بيضاوي",
    "confidence": 0.86,
    "analysis_ar": "وجهك أطول شوية من عرضو والفك مدور.",
    "observation": {
        "hair_length": "short",
        "hair_texture": "wavy",
        "hair_color_ar": "أسود",
        "beard": "stubble",
    },
    "recommendations": [
        _reco(
            "haircut",
            [
                _item("Textured Crop", 91, recommended=True),
                _item("Skin Fade", 84),
            ],
            ["شعر طويل مسطح"],
        )
    ],
}


def _result(**surcharge) -> StyleDnaResult:
    return StyleDnaResult.model_validate({**VALID_PAYLOAD, **surcharge})


# ── Schéma imposé au modèle ──────────────────────────────────────────────────
def _walk_objects(node):
    """Parcourt récursivement tous les sous-schémas de type `object`."""
    if isinstance(node, dict):
        if node.get("type") == "object":
            yield node
        for value in node.values():
            yield from _walk_objects(value)
    elif isinstance(node, list):
        for item in node:
            yield from _walk_objects(item)


def test_chaque_objet_interdit_les_champs_libres():
    """`additionalProperties: false` est exigé partout par les structured outputs."""
    for obj in _walk_objects(RESULT_SCHEMA):
        assert obj.get("additionalProperties") is False


def test_chaque_objet_declare_toutes_ses_proprietes_comme_requises():
    for obj in _walk_objects(RESULT_SCHEMA):
        assert set(obj.get("required", [])) == set(obj["properties"])


def test_le_schema_n_utilise_aucune_contrainte_non_supportee():
    """minimum/maximum/minLength… sont rejetés — les bornes sont vérifiées en Python."""
    interdits = {"minimum", "maximum", "exclusiveMinimum", "exclusiveMaximum",
                 "multipleOf", "minLength", "maxLength", "minItems", "maxItems",
                 "pattern", "uniqueItems"}

    def scan(node):
        if isinstance(node, dict):
            assert not (interdits & node.keys()), f"contrainte non supportée: {node}"
            for value in node.values():
                scan(value)
        elif isinstance(node, list):
            for item in node:
                scan(item)

    scan(RESULT_SCHEMA)


def test_les_formes_de_visage_sont_enumerees():
    enum = RESULT_SCHEMA["properties"]["face_shape"]["enum"]
    assert enum == FACE_SHAPES
    assert "oval" in enum and "heart" in enum


def test_le_schema_enumere_tous_les_objectifs():
    """Sinon un objectif ajouté à l'énumération Python resterait irrecevable."""
    enum = RESULT_SCHEMA["properties"]["recommendations"]["items"]["properties"][
        "goal"
    ]["enum"]
    assert set(enum) == {g.value for g in StyleGoal}


def test_le_schema_ne_demande_aucun_attribut_personnel():
    """§9 : le genre n'est jamais déduit, il est choisi. Ni lui ni l'âge ni
    l'origine n'ont de champ où le modèle pourrait les écrire.

    Le test porte sur les *noms de champs*, pas sur le texte : les consignes,
    elles, parlent du genre — pour l'interdire.
    """
    interdits = {"gender", "sex", "sexe", "genre", "age", "ethnicity", "skin_tone"}
    for obj in _walk_objects(RESULT_SCHEMA):
        assert not (interdits & obj["properties"].keys())


# ── Le rôle endossé par le modèle ────────────────────────────────────────────
def test_un_objectif_de_maquillage_ne_parle_pas_a_un_barbier():
    """Le défaut d'origine : barbier pour tout le monde, donc des conseils de
    coupe à qui demandait un maquillage."""
    invite = system_prompt([StyleGoal.MAKEUP])
    assert ROLE_BY_GROUP["makeup"] in invite
    assert "barbier" not in invite


def test_plusieurs_familles_donnent_un_role_generaliste():
    invite = system_prompt([StyleGoal.HAIR_COLOR, StyleGoal.MAKEUP])
    assert "conseiller beauté et style" in invite


def test_l_invite_interdit_de_deduire_le_genre():
    assert "Ne déduis jamais le genre" in system_prompt([StyleGoal.HAIRCUT])


# ── Validation de la réponse ─────────────────────────────────────────────────
def test_une_reponse_conforme_est_acceptee():
    result = _result()
    assert result.face_detected is True
    assert result.face_shape == "oval"
    assert result.observation.hair_length == "short"
    assert len(result.recommendations) == 1


def test_absence_de_visage_reste_exploitable():
    """Le modèle doit pouvoir dire « pas de visage » sans champs superflus."""
    result = StyleDnaResult.model_validate({
        "face_detected": False,
        "face_shape": "",
        "shape_label_ar": "",
        "confidence": 0.0,
        "analysis_ar": "",
        "observation": {
            "hair_length": "unknown",
            "hair_texture": "unknown",
            "hair_color_ar": "",
            "beard": "not_visible",
        },
        "recommendations": [],
    })
    assert result.face_detected is False
    assert result.recommendations == []
    assert result.styles == []


# ── Normalisation ────────────────────────────────────────────────────────────
def test_les_scores_hors_bornes_sont_ramenes():
    result = _result(
        confidence=1.4,
        recommendations=[
            _reco("haircut", [_item("A", 120), _item("B", -5)]),
        ],
    )
    normalize(result, [StyleGoal.HAIRCUT])
    assert result.confidence == 1.0
    assert [i.match_score for i in result.recommendations[0].items] == [100, 0]


def test_les_propositions_sont_triees_par_pertinence():
    result = _result(
        recommendations=[_reco("haircut", [_item("A", 60), _item("B", 95)])]
    )
    normalize(result, [StyleGoal.HAIRCUT])
    assert [s.match_score for s in result.styles] == [95, 60]


def test_chaque_objectif_recoit_sa_propre_reponse():
    """Un brushing et une coloration demandés ensemble donnent deux sections,
    pas une moyenne des deux."""
    result = _result(
        recommendations=[
            _reco("brushing", [_item("Brushing lisse", 90)]),
            _reco("hair_color", [_item("Châtain miel", 88)]),
        ]
    )
    normalize(result, [StyleGoal.BRUSHING, StyleGoal.HAIR_COLOR])
    assert [r.goal for r in result.recommendations] == ["brushing", "hair_color"]


def test_un_objectif_non_demande_est_jete():
    """La consigne l'interdit, rien ne l'empêche techniquement : un conseil de
    coupe renvoyé à qui demandait un maquillage est précisément le bug à tuer."""
    result = _result(
        recommendations=[
            _reco("makeup", [_item("Nude", 90)]),
            _reco("haircut", [_item("Fade", 95)]),
        ]
    )
    normalize(result, [StyleGoal.MAKEUP])
    assert [r.goal for r in result.recommendations] == ["makeup"]
    assert [s.name for s in result.styles] == ["Nude"]


def test_l_ordre_demande_par_la_personne_est_respecte():
    result = _result(
        recommendations=[
            _reco("hair_color", [_item("Châtain", 80)]),
            _reco("haircut", [_item("Fade", 90)]),
        ]
    )
    normalize(result, [StyleGoal.HAIRCUT, StyleGoal.HAIR_COLOR])
    assert [r.goal for r in result.recommendations] == ["haircut", "hair_color"]


def test_un_objectif_repete_n_est_garde_qu_une_fois():
    result = _result(
        recommendations=[
            _reco("haircut", [_item("Fade", 90)]),
            _reco("haircut", [_item("Crop", 70)]),
        ]
    )
    normalize(result, [StyleGoal.HAIRCUT])
    assert len(result.recommendations) == 1


def test_une_tenue_n_est_pas_reservable_et_ne_cherche_aucun_salon():
    """`styles` alimente le rapprochement au catalogue. Y mettre une veste
    ferait chercher un salon qui vend des vêtements — il n'en existe aucun."""
    result = _result(
        recommendations=[
            _reco("fashion", [_item("Veste en lin", 90)]),
            _reco("haircut", [_item("Fade", 85)]),
        ]
    )
    normalize(result, [StyleGoal.FASHION, StyleGoal.HAIRCUT])
    par_objectif = {r.goal: r for r in result.recommendations}
    assert par_objectif["fashion"].bookable is False
    assert par_objectif["haircut"].bookable is True
    assert [s.name for s in result.styles] == ["Fade"]


def test_un_titre_vide_est_rempli_par_le_libelle_de_l_objectif():
    result = _result(recommendations=[_reco("makeup", [_item("Nude", 90)])])
    normalize(result, [StyleGoal.MAKEUP])
    assert result.recommendations[0].title_ar


def test_sans_objectif_demande_rien_n_est_filtre():
    """Analyse libre : la personne n'a rien coché, on garde ce que le modèle dit."""
    result = _result(
        recommendations=[
            _reco("haircut", [_item("Fade", 90)]),
            _reco("beard", [_item("Barbe courte", 80)]),
        ]
    )
    normalize(result, [])
    assert len(result.recommendations) == 2


def test_les_choses_a_eviter_sont_regroupees_sans_doublon():
    result = _result(
        recommendations=[
            _reco("haircut", [_item("Fade", 90)], ["شعر طويل", "فرق وسط"]),
            _reco("beard", [_item("Barbe", 80)], ["شعر طويل"]),
        ]
    )
    normalize(result, [StyleGoal.HAIRCUT, StyleGoal.BEARD])
    assert result.avoid_ar == ["شعر طويل", "فرق وسط"]


def test_la_meme_proposition_dans_deux_objectifs_n_est_cherchee_qu_une_fois():
    result = _result(
        recommendations=[
            _reco("haircut", [_item("Fade", 90)]),
            _reco("brushing", [_item("fade", 70)]),
        ]
    )
    normalize(result, [StyleGoal.HAIRCUT, StyleGoal.BRUSHING])
    assert len(result.styles) == 1


# ── Garde-fous avant tout appel réseau ───────────────────────────────────────
@pytest.fixture
def sans_cle():
    """Force l'absence de clé API.

    Sans ce garde-fou, ces tests dépendaient de la machine : dès qu'une clé
    réelle apparaît dans `.env`, ils partent appeler l'API — un test unitaire
    qui touche au réseau, et qui facture.
    """
    from app.core.config import settings

    original = settings.ANTHROPIC_API_KEY
    settings.ANTHROPIC_API_KEY = ""
    yield
    settings.ANTHROPIC_API_KEY = original


def test_sans_cle_api_le_service_se_declare_indisponible(sans_cle):
    assert is_configured() is False


@pytest.mark.parametrize("media", ["application/pdf", "text/plain", "image/gif"])
def test_format_non_image_refuse(media):
    with pytest.raises(HTTPException) as exc:
        asyncio.run(analyze_selfie(b"x", media, presentation=HOMME))
    assert exc.value.status_code == 415


def test_selfie_trop_lourd_refuse():
    with pytest.raises(HTTPException) as exc:
        asyncio.run(
            analyze_selfie(
                b"x" * (6 * 1024 * 1024), "image/jpeg", presentation=HOMME
            )
        )
    assert exc.value.status_code == 413


def test_sans_cle_api_l_analyse_renvoie_503(sans_cle):
    """La taille et le format sont valides : c'est bien la clé qui manque."""
    with pytest.raises(HTTPException) as exc:
        asyncio.run(
            analyze_selfie(b"fake-jpeg-bytes", "image/jpeg", presentation=HOMME)
        )
    assert exc.value.status_code == 503


def test_la_presentation_est_obligatoire():
    """Pas de valeur par défaut : il n'existe pas de bonne valeur par défaut."""
    with pytest.raises(TypeError):
        asyncio.run(analyze_selfie(b"x", "image/jpeg"))


def test_avec_une_cle_la_fonctionnalite_se_declare_disponible():
    """L'inverse du garde-fou : la présence d'une clé doit suffire à l'annoncer."""
    from app.core.config import settings

    original = settings.ANTHROPIC_API_KEY
    settings.ANTHROPIC_API_KEY = "sk-ant-test"
    try:
        assert is_configured() is True
    finally:
        settings.ANTHROPIC_API_KEY = original
