"""Style DNA (§2.4 « Could », §8.5) — analyse d'un selfie par un modèle vision.

Choix d'architecture : l'analyse tourne **côté serveur**, jamais dans l'app.
Une clé API embarquée dans un binaire mobile est extractible en quelques minutes ;
le selfie transite donc vers le backend, qui seul détient la clé.

Le selfie n'est **jamais** écrit sur disque ni journalisé — l'écran promet
« الصورة ما تتحفظش » (la photo n'est pas conservée) et le code doit tenir cette promesse.
"""
import base64
import json
import logging

from anthropic import (
    APIConnectionError,
    APIStatusError,
    AsyncAnthropic,
    RateLimitError,
)
from fastapi import HTTPException, status
from pydantic import BaseModel, Field, ValidationError

from app.core.config import settings
from app.models.enums import Occasion, PresentationStyle, StyleGoal
from app.services.beauty_service import (
    BOOKABLE_GOALS,
    GOAL_LABEL_AR,
    brief,
    goals_groups,
)

log = logging.getLogger("lamssa.styledna")

ALLOWED_MEDIA = {"image/jpeg", "image/png", "image/webp"}

FACE_SHAPES = ["oval", "round", "square", "heart", "oblong", "diamond", "triangle"]

HAIR_LENGTHS = ["very_short", "short", "medium", "long", "unknown"]
HAIR_TEXTURES = ["straight", "wavy", "curly", "coily", "unknown"]
BEARD_STATES = ["none", "stubble", "medium", "full", "not_visible"]

#: Le métier que le modèle endosse, par famille d'objectif. L'ancien prompt
#: était barbier pour tout le monde : il conseillait un dégradé à quelqu'un qui
#: demandait un maquillage de mariée.
ROLE_BY_GROUP = {
    "hair": "coiffeur-styliste",
    "beard": "barbier",
    "color": "coloriste",
    "makeup": "maquilleur professionnel",
    "beauty": "esthéticien",
    "fashion": "conseiller en style vestimentaire",
}


# ─────────────────────────────────────────────────────────────────────────────
# Contrat de sortie
# ─────────────────────────────────────────────────────────────────────────────
class StyleSuggestion(BaseModel):
    name: str
    name_ar: str
    description_ar: str
    match_score: int
    tags: list[str]
    recommended: bool


class HairObservation(BaseModel):
    """Ce que le modèle voit, pas ce qu'il déduit de la personne.

    La frontière est volontaire (§9) : une longueur de cheveux et une barbe sont
    des éléments nécessaires à la prestation — on ne conseille pas un chignon à
    quelqu'un qui a les cheveux ras. Le genre, l'âge, l'origine et le poids
    n'en sont pas, et ne sont demandés nulle part.
    """
    hair_length: str = "unknown"
    hair_texture: str = "unknown"
    hair_color_ar: str = ""
    beard: str = "not_visible"


class GoalRecommendation(BaseModel):
    """La réponse à **un** objectif.

    Une liste, et pas un champ fusionné : quelqu'un qui demande un brushing et
    une coloration doit recevoir deux conseils séparés, pas une moyenne des
    deux.
    """
    goal: str
    title_ar: str = ""
    advice_ar: str = ""
    items: list[StyleSuggestion] = Field(default_factory=list)
    avoid_ar: list[str] = Field(default_factory=list)

    #: Rempli côté serveur, jamais par le modèle : une tenue ne se réserve pas.
    bookable: bool = True


class StyleDnaResult(BaseModel):
    face_detected: bool
    face_shape: str = ""
    shape_label_ar: str = ""
    confidence: float = 0.0
    analysis_ar: str = ""
    observation: HairObservation = Field(default_factory=HairObservation)
    recommendations: list[GoalRecommendation] = Field(default_factory=list)

    #: Vue à plat des propositions réservables, reconstruite par `normalize`.
    #: Le modèle ne la remplit pas. Elle existe pour `find_matches` et pour
    #: l'écran de résultats, qui lisaient déjà ce champ avant les objectifs :
    #: les garder tels quels évite de réécrire le rapprochement au catalogue.
    styles: list[StyleSuggestion] = Field(default_factory=list)
    avoid_ar: list[str] = Field(default_factory=list)
    model: str = ""

    #: Où obtenir chaque coupe, par nom de coupe (§2.4). Rempli après l'appel
    #: au modèle, à partir du catalogue réel : le modèle ne voit jamais ces
    #: données et ne peut donc pas inventer un coiffeur.
    matches: dict[str, list] = Field(default_factory=dict)


#: Une proposition concrète. Partagée par tous les objectifs : une couleur, une
#: tresse et un fade se décrivent avec les mêmes champs, et l'app n'a donc
#: qu'une seule carte à dessiner.
ITEM_SCHEMA = {
    "type": "object",
    "properties": {
        "name": {
            "type": "string",
            "description": "Nom de la proposition en caractères latins",
        },
        "name_ar": {"type": "string", "description": "Nom en arabe tunisien"},
        "description_ar": {
            "type": "string",
            "description": "1 phrase : pourquoi ça convient à cette personne",
        },
        "match_score": {"type": "integer", "description": "Compatibilité de 0 à 100"},
        "tags": {
            "type": "array",
            "items": {"type": "string"},
            "description": "1 à 3 mots-clés courts en arabe",
        },
        "recommended": {
            "type": "boolean",
            "description": "true pour la meilleure option de cet objectif uniquement",
        },
    },
    "required": [
        "name",
        "name_ar",
        "description_ar",
        "match_score",
        "tags",
        "recommended",
    ],
    "additionalProperties": False,
}

#: Schéma imposé au modèle. Les contraintes numériques (`minimum`/`maximum`) ne
#: sont pas supportées par les structured outputs — les bornes sont donc décrites
#: en langage naturel dans les `description`, puis re-vérifiées côté Python.
RESULT_SCHEMA = {
    "type": "object",
    "properties": {
        "face_detected": {
            "type": "boolean",
            "description": "false si l'image ne montre pas un visage humain exploitable",
        },
        "face_shape": {
            "type": "string",
            "enum": FACE_SHAPES,
            "description": "Forme de visage dominante",
        },
        "shape_label_ar": {
            "type": "string",
            "description": "Nom de la forme en arabe tunisien, ex. « وجه بيضاوي »",
        },
        "confidence": {
            "type": "number",
            "description": "Confiance entre 0 et 1",
        },
        "analysis_ar": {
            "type": "string",
            "description": (
                "2 phrases max en arabe tunisien expliquant les proportions observées "
                "(longueur/largeur, mâchoire, pommettes, front)"
            ),
        },
        "observation": {
            "type": "object",
            "description": (
                "Éléments visibles utiles à la prestation. Uniquement ce qui se "
                "voit sur la photo : rien sur le genre, l'âge ou l'origine."
            ),
            "properties": {
                "hair_length": {
                    "type": "string",
                    "enum": HAIR_LENGTHS,
                    "description": "unknown si les cheveux sont couverts ou hors cadre",
                },
                "hair_texture": {"type": "string", "enum": HAIR_TEXTURES},
                "hair_color_ar": {
                    "type": "string",
                    "description": "Couleur apparente en arabe, ex. « أسود », « أشقر فاتح »",
                },
                "beard": {
                    "type": "string",
                    "enum": BEARD_STATES,
                    "description": "not_visible si le bas du visage n'est pas visible",
                },
            },
            "required": ["hair_length", "hair_texture", "hair_color_ar", "beard"],
            "additionalProperties": False,
        },
        "recommendations": {
            "type": "array",
            "description": (
                "Une entrée par objectif demandé, dans le même ordre, et aucune "
                "entrée pour un objectif non demandé"
            ),
            "items": {
                "type": "object",
                "properties": {
                    "goal": {
                        "type": "string",
                        "enum": [g.value for g in StyleGoal],
                        "description": "L'objectif traité par cette entrée",
                    },
                    "title_ar": {
                        "type": "string",
                        "description": "Titre court en arabe tunisien",
                    },
                    "advice_ar": {
                        "type": "string",
                        "description": "2 phrases max : le conseil propre à cet objectif",
                    },
                    "items": {
                        "type": "array",
                        "description": "2 à 4 propositions concrètes pour cet objectif",
                        "items": ITEM_SCHEMA,
                    },
                    "avoid_ar": {
                        "type": "array",
                        "items": {"type": "string"},
                        "description": "0 à 2 choses à éviter pour cet objectif, en arabe",
                    },
                },
                "required": ["goal", "title_ar", "advice_ar", "items", "avoid_ar"],
                "additionalProperties": False,
            },
        },
    },
    "required": [
        "face_detected",
        "face_shape",
        "shape_label_ar",
        "confidence",
        "analysis_ar",
        "observation",
        "recommendations",
    ],
    "additionalProperties": False,
}

SYSTEM_PROMPT = """Tu es {role}, tunisien et expérimenté, qui conseille dans \
l'application LAMSSA. On te montre la photo d'un client et ce qu'il veut essayer, \
et tu réponds à chacun de ses objectifs.

Méthode d'analyse — raisonne sur les proportions, pas sur l'apparence générale :
- rapport longueur du visage / largeur aux pommettes
- largeur du front comparée aux pommettes et à la mâchoire
- angularité de la mâchoire et forme du menton

Ce que tu peux observer : la longueur, la texture et la couleur apparente des \
cheveux, et l'état de la barbe. Ce sont les éléments nécessaires à la prestation — \
on ne propose pas un chignon à quelqu'un qui a les cheveux ras.

Règles :
- **Ne déduis jamais le genre de la personne de son visage.** Son style de \
présentation t'est donné dans la demande : utilise celui-là, sans le commenter et \
sans le corriger.
- Réponds à chaque objectif demandé, séparément, et à aucun autre. Si on te demande \
un brushing, ne propose pas une coupe ; si on te demande un maquillage, ne parle pas \
de cheveux.
- Pars de ce que la personne a : des conseils réellement réalisables sur sa longueur \
et sa texture actuelles.
- Écris en arabe tunisien (dialecte), pas en arabe littéraire.
- Sois concret : « fade côtés + volume dessus », pas « une coupe moderne ».
- Ne commente jamais l'attractivité, le poids, l'âge, l'origine ou la peau. Tu parles \
uniquement de géométrie du visage, de cheveux, de barbe, de maquillage ou de tenue \
selon ce qui t'est demandé.
- Si l'image ne montre pas un visage humain exploitable (trop floue, de dos, plusieurs \
visages, objet), mets face_detected à false et laisse les autres champs vides ou à zéro."""


def system_prompt(goals: list[StyleGoal]) -> str:
    """Le prompt système, avec le métier adapté aux objectifs.

    Un seul objectif donne son métier exact (« maquilleur professionnel ») ;
    plusieurs donnent un conseiller qui les couvre tous. Dire « barbier » à
    quelqu'un qui demande une coloration et un maquillage oriente toute la
    réponse vers les cheveux — c'était le défaut d'origine.
    """
    familles = goals_groups(goals)
    if len(familles) == 1:
        role = ROLE_BY_GROUP[familles[0]]
    elif familles:
        role = "conseiller beauté et style"
    else:
        role = ROLE_BY_GROUP["hair"]
    return SYSTEM_PROMPT.format(role=role)


def _client() -> AsyncAnthropic:
    if not settings.ANTHROPIC_API_KEY:
        raise HTTPException(
            status.HTTP_503_SERVICE_UNAVAILABLE,
            "Style DNA n'est pas configuré sur ce serveur (ANTHROPIC_API_KEY manquante).",
        )
    return AsyncAnthropic(api_key=settings.ANTHROPIC_API_KEY)


def is_configured() -> bool:
    return bool(settings.ANTHROPIC_API_KEY)


def _extract_json(blocks) -> dict:
    """Récupère le JSON du premier bloc texte de la réponse."""
    for block in blocks:
        if getattr(block, "type", None) == "text":
            return json.loads(block.text)
    raise ValueError("Réponse sans bloc texte")


def normalize(
    result: StyleDnaResult, goals: list[StyleGoal] | None = None
) -> StyleDnaResult:
    """Borne les scores, filtre les objectifs et reconstruit la vue à plat.

    Les structured outputs garantissent la *forme* du JSON, pas des valeurs dans
    l'intervalle attendu : `confidence: 1.4` ou `match_score: 120` passeraient le
    schéma. On les ramène ici plutôt que de laisser l'app afficher 120 %.

    Le filtrage par objectif n'est pas de la défiance gratuite : la consigne dit
    au modèle de ne traiter que ce qui est demandé, mais rien ne l'y oblige
    techniquement. Une entrée « coupe de cheveux » renvoyée à quelqu'un qui
    demandait un maquillage est exactement le comportement que ce lot corrige,
    donc on la jette.
    """
    result.confidence = min(max(result.confidence, 0.0), 1.0)

    demandes = list(goals or [])
    autorises = {g.value for g in demandes}
    retenues: list[GoalRecommendation] = []
    deja: set[str] = set()

    for reco in result.recommendations:
        if autorises and reco.goal not in autorises:
            log.info("Style DNA : objectif non demandé ignoré (%s)", reco.goal)
            continue
        if reco.goal in deja:
            continue
        deja.add(reco.goal)
        for item in reco.items:
            item.match_score = min(max(item.match_score, 0), 100)
        reco.items.sort(key=lambda i: i.match_score, reverse=True)
        try:
            objectif = StyleGoal(reco.goal)
        except ValueError:
            # Hors de l'énumération : le schéma l'interdit, mais le champ reste
            # une chaîne côté Python. On le garde affichable, pas réservable.
            reco.bookable = False
        else:
            reco.bookable = objectif in BOOKABLE_GOALS
            if not reco.title_ar:
                reco.title_ar = GOAL_LABEL_AR[objectif]
        retenues.append(reco)

    # L'ordre demandé par la personne prime sur celui du modèle : c'est l'ordre
    # dans lequel l'app affiche les sections.
    if demandes:
        rang = {g.value: i for i, g in enumerate(demandes)}
        retenues.sort(key=lambda r: rang.get(r.goal, len(rang)))
    result.recommendations = retenues

    result.styles = _flatten_styles(retenues)
    result.avoid_ar = _flatten_avoid(retenues)
    return result


def _flatten_styles(recos: list[GoalRecommendation]) -> list[StyleSuggestion]:
    """Vue à plat des propositions **réservables**, triée par pertinence.

    Les objectifs non réservables en sont exclus : ce champ alimente le
    rapprochement au catalogue des salons, et chercher un salon qui fait une
    « veste en lin » reviendrait à inventer une prestation.
    """
    plat: list[StyleSuggestion] = []
    vus: set[str] = set()
    for reco in recos:
        if not reco.bookable:
            continue
        for item in reco.items:
            cle = item.name.strip().lower()
            if cle in vus:
                continue
            vus.add(cle)
            plat.append(item)
    plat.sort(key=lambda s: s.match_score, reverse=True)
    return plat


def _flatten_avoid(recos: list[GoalRecommendation]) -> list[str]:
    plat: list[str] = []
    for reco in recos:
        for texte in reco.avoid_ar:
            if texte not in plat:
                plat.append(texte)
    return plat


async def analyze_selfie(
    image_bytes: bytes,
    media_type: str,
    *,
    presentation: PresentationStyle,
    custom_label: str = "",
    goals: list[StyleGoal] | None = None,
    occasion: Occasion | None = None,
    answers: dict | None = None,
    hint: str = "",
) -> StyleDnaResult:
    """Analyse une photo et répond aux objectifs demandés.

    `presentation` est obligatoire et vient du profil de la personne : il n'y a
    aucune valeur par défaut, parce qu'il n'existe pas de bonne valeur par
    défaut. L'appelant doit avoir demandé.
    """
    objectifs = list(goals or [])
    if media_type not in ALLOWED_MEDIA:
        raise HTTPException(
            status.HTTP_415_UNSUPPORTED_MEDIA_TYPE, "Format accepté : JPEG, PNG ou WebP"
        )
    if len(image_bytes) > settings.STYLE_DNA_MAX_IMAGE_MB * 1024 * 1024:
        raise HTTPException(
            status.HTTP_413_CONTENT_TOO_LARGE,
            f"Selfie trop lourd (max {settings.STYLE_DNA_MAX_IMAGE_MB} Mo)",
        )

    client = _client()
    prompt = brief(
        goals=objectifs,
        presentation=presentation,
        custom_label=custom_label,
        occasion=occasion,
        answers=answers,
        hint=hint,
    )

    try:
        response = await client.beta.messages.create(
            model=settings.STYLE_DNA_MODEL,
            max_tokens=8000,
            system=system_prompt(objectifs),
            # Fallback serveur : une décision d'un classifieur de sécurité est
            # re-servie par un autre modèle au lieu de renvoyer un refus sec.
            betas=["server-side-fallback-2026-07-01"],
            fallbacks="default",
            output_config={
                "effort": settings.STYLE_DNA_EFFORT,
                "format": {"type": "json_schema", "schema": RESULT_SCHEMA},
            },
            messages=[
                {
                    "role": "user",
                    "content": [
                        {
                            "type": "image",
                            "source": {
                                "type": "base64",
                                "media_type": media_type,
                                "data": base64.standard_b64encode(image_bytes).decode(),
                            },
                        },
                        {"type": "text", "text": prompt},
                    ],
                }
            ],
        )
    except RateLimitError:
        raise HTTPException(
            status.HTTP_429_TOO_MANY_REQUESTS, "Style DNA saturé, réessaie dans un instant."
        )
    except APIConnectionError:
        raise HTTPException(
            status.HTTP_502_BAD_GATEWAY, "Service d'analyse injoignable."
        )
    except APIStatusError as exc:
        log.error("Style DNA %s: %s", exc.status_code, str(exc)[:300])
        raise HTTPException(status.HTTP_502_BAD_GATEWAY, "Analyse indisponible.")
    finally:
        await client.close()

    # Un refus arrive en HTTP 200 : il faut le lire avant `content`.
    if response.stop_reason == "refusal":
        log.warning(
            "Style DNA refus (%s)",
            getattr(response.stop_details, "category", None),
        )
        raise HTTPException(
            status.HTTP_422_UNPROCESSABLE_ENTITY,
            "Cette image ne peut pas être analysée. Essaie un autre selfie.",
        )

    try:
        result = StyleDnaResult.model_validate(_extract_json(response.content))
    except (ValueError, ValidationError) as exc:
        log.error("Style DNA réponse illisible: %s", exc)
        raise HTTPException(status.HTTP_502_BAD_GATEWAY, "Analyse illisible, réessaie.")

    result.model = response.model
    return normalize(result, objectifs)
