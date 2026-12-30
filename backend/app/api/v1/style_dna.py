"""AI Beauty & Style — profil, objectifs, questions et analyse (§2.4, §8.5)."""
import json

from fastapi import (
    APIRouter,
    Depends,
    File,
    Form,
    HTTPException,
    Query,
    Response,
    UploadFile,
    status,
)
from pymongo.errors import DuplicateKeyError

from app.core.security import current_user
from app.core.timeutils import utcnow
from app.models.documents import BeautyProfile, User
from app.models.enums import Occasion, PresentationStyle, StyleGoal
from app.schemas.beauty import (
    BeautyProfileIn,
    BeautyProfileOut,
    GoalOut,
    QuestionOut,
)
from app.services import beauty_service, image_gen_service
from app.services.style_match import find_matches
from app.services.style_dna_service import (
    StyleDnaResult,
    analyze_selfie,
    is_configured,
)

router = APIRouter()

#: Le JSON des réponses est borné avant d'être désérialisé : au-delà, c'est
#: forcément autre chose qu'un questionnaire de huit questions.
ANSWERS_MAX_CHARS = 4000


async def _profile(user: User) -> BeautyProfile | None:
    return await BeautyProfile.find_one({"user_id": user.id})


async def _require_profile(user: User) -> BeautyProfile:
    """Le profil, ou une erreur qui dit quoi faire.

    400 et pas un repli silencieux : si on acceptait l'absence de profil, il
    faudrait choisir une présentation à la place de la personne, et c'est
    précisément ce qui produisait des illustrations d'hommes pour des clientes.
    """
    profil = await _profile(user)
    if profil is None:
        raise HTTPException(
            status.HTTP_400_BAD_REQUEST,
            "Choisis d'abord ton style de présentation.",
        )
    return profil


def _parse_goals(brut: str) -> list[StyleGoal]:
    """Les objectifs, en une chaîne séparée par des virgules.

    Pas une liste de champs répétés : un `multipart/form-data` côté Dart est un
    `Map<String, String>`, une clé ne peut donc pas apparaître deux fois. Une
    chaîne traverse les deux transports — formulaire et paramètre d'URL — sans
    que l'app ait à s'y prendre autrement selon la route.

    Un objectif inconnu est une erreur franche plutôt qu'un silence : l'app et
    le serveur tiendraient alors deux listes différentes sans que personne le
    sache.
    """
    objectifs: list[StyleGoal] = []
    for morceau in brut.split(","):
        morceau = morceau.strip()
        if not morceau:
            continue
        try:
            goal = StyleGoal(morceau)
        except ValueError:
            raise HTTPException(
                status.HTTP_422_UNPROCESSABLE_CONTENT,
                f"Objectif inconnu : {morceau}",
            )
        if goal not in objectifs:
            objectifs.append(goal)
    return objectifs


def _parse_answers(brut: str) -> dict:
    if not brut.strip():
        return {}
    if len(brut) > ANSWERS_MAX_CHARS:
        raise HTTPException(status.HTTP_400_BAD_REQUEST, "Réponses trop longues.")
    try:
        charge = json.loads(brut)
    except ValueError:
        raise HTTPException(status.HTTP_400_BAD_REQUEST, "Réponses illisibles.")
    if not isinstance(charge, dict):
        raise HTTPException(status.HTTP_400_BAD_REQUEST, "Réponses illisibles.")
    return charge


@router.get("/status", summary="Style DNA est-il disponible ?")
async def style_dna_status():
    """Permet à l'app de masquer ce que le serveur ne peut pas rendre.

    Les deux fournisseurs sont indépendants : l'analyse peut marcher sans la
    génération d'images, et l'app doit pouvoir n'afficher que ce qui existe.
    """
    return {
        "available": is_configured(),
        "images_available": image_gen_service.is_configured(),
    }


# ─────────────────────────────────────────────────────────────────────────────
# Profil de présentation
# ─────────────────────────────────────────────────────────────────────────────
@router.get(
    "/profile",
    response_model=BeautyProfileOut | None,
    summary="Mon style de présentation",
)
async def get_profile(user: User = Depends(current_user)):
    """`null` tant que la personne n'a pas choisi : l'app pose alors la question."""
    profil = await _profile(user)
    if profil is None:
        return None
    return BeautyProfileOut(
        presentation=profil.presentation,
        custom_label=profil.custom_label,
        tryon_consent_at=profil.tryon_consent_at,
        updated_at=profil.updated_at,
    )


@router.put(
    "/profile", response_model=BeautyProfileOut, summary="Choisir ou changer mon style"
)
async def set_profile(body: BeautyProfileIn, user: User = Depends(current_user)):
    """Modifiable à tout moment — une préférence, pas une inscription."""
    profil = await _profile(user)
    label = body.custom_label.strip() if body.presentation is PresentationStyle.CUSTOM else ""

    if profil is None:
        nouveau = BeautyProfile(
            user_id=user.id, presentation=body.presentation, custom_label=label
        )
        try:
            await nouveau.insert()
            profil = nouveau
        except DuplicateKeyError:
            # Deux requêtes parties ensemble : l'index unique a tranché, on
            # reprend celui qui existe plutôt que de renvoyer une erreur pour un
            # double appui sur un bouton.
            profil = await _require_profile(user)
            profil.presentation = body.presentation
            profil.custom_label = label
            profil.updated_at = utcnow()
            await profil.save()
    else:
        profil.presentation = body.presentation
        profil.custom_label = label
        profil.updated_at = utcnow()
        await profil.save()

    return BeautyProfileOut(
        presentation=profil.presentation,
        custom_label=profil.custom_label,
        tryon_consent_at=profil.tryon_consent_at,
        updated_at=profil.updated_at,
    )


@router.delete(
    "/profile",
    status_code=status.HTTP_204_NO_CONTENT,
    summary="Effacer mon profil beauté",
)
async def delete_profile(user: User = Depends(current_user)):
    """Droit à l'effacement (§9) : le profil part, le compte reste.

    C'est la seule donnée que ce module conserve — ni les photos ni les
    analyses ne sont stockées, il n'y a donc rien d'autre à supprimer.
    """
    profil = await _profile(user)
    if profil is not None:
        await profil.delete()
    return Response(status_code=status.HTTP_204_NO_CONTENT)


# ─────────────────────────────────────────────────────────────────────────────
# Objectifs et questions
# ─────────────────────────────────────────────────────────────────────────────
@router.get(
    "/goals", response_model=list[GoalOut], summary="Ce qu'on peut essayer"
)
async def list_goals(user: User = Depends(current_user)):
    """La liste vient du serveur, pas de l'app : ajouter un objectif ne doit pas
    demander une mise à jour sur le store."""
    return [
        GoalOut(
            value=goal.value,
            label_ar=beauty_service.GOAL_LABEL_AR[goal],
            bookable=beauty_service.is_bookable(goal),
        )
        for goal in StyleGoal
    ]


@router.get(
    "/questions",
    response_model=list[QuestionOut],
    summary="Les questions utiles à ces objectifs",
)
async def list_questions(
    goals: str = Query("", description="Objectifs séparés par des virgules"),
    user: User = Depends(current_user),
):
    """Uniquement les questions nécessaires, sans doublon entre objectifs.

    Déterministe et sans appel à un modèle : afficher un formulaire ne doit
    coûter ni une seconde d'attente ni un centime d'API.
    """
    return [
        QuestionOut.model_validate(q.as_dict())
        for q in beauty_service.questions_for(_parse_goals(goals))
    ]


# ─────────────────────────────────────────────────────────────────────────────
# Images
# ─────────────────────────────────────────────────────────────────────────────
@router.post("/preview", summary="Illustration de référence d'une coupe")
async def style_preview(
    style: str = Form(...),
    details: str = Form(""),
    user: User = Depends(current_user),
):
    """Dessine la coupe sur un visage générique — aucune donnée personnelle.

    La présentation vient du profil de la personne, jamais de la requête : un
    paramètre de formulaire avec une valeur par défaut était justement ce qui
    servait « un homme tunisien » à tout le monde.
    """
    profil = await _require_profile(user)
    url = await image_gen_service.preview(
        style,
        presentation=profil.presentation,
        custom_label=profil.custom_label,
        details=details,
    )
    return {"url": url}


@router.post("/tryon", summary="Essayer une coupe sur son selfie")
async def style_tryon(
    file: UploadFile = File(...),
    style: str = Form(...),
    details: str = Form(""),
    consent: bool = Form(False),
    user: User = Depends(current_user),
):
    """Applique la coupe sur la photo du client.

    Le selfie part chez un fournisseur externe : c'est une donnée biométrique
    (loi 2004-63), donc `consent` doit être explicitement vrai. Ni la photo
    d'origine ni le rendu ne sont conservés — seule la **date** du consentement
    est gardée, pour pouvoir répondre « quand a-t-il accepté ? ».
    """
    payload = await file.read()
    image = await image_gen_service.try_on(
        payload,
        file.content_type or "application/octet-stream",
        style,
        details=details,
        consent=consent,
    )

    # Après l'appel : on n'enregistre un accord que si l'essayage a bien eu
    # lieu. `try_on` refuse sans consentement, donc arriver ici le prouve.
    profil = await _profile(user)
    if profil is not None:
        profil.tryon_consent_at = utcnow()
        profil.updated_at = utcnow()
        await profil.save()

    return Response(content=image, media_type="image/jpeg")


# ─────────────────────────────────────────────────────────────────────────────
# Analyse
# ─────────────────────────────────────────────────────────────────────────────
@router.post("/analyze", response_model=StyleDnaResult, summary="Analyser une photo")
async def analyze(
    file: UploadFile = File(...),
    goals: str = Form(""),
    occasion: Occasion | None = Form(None),
    answers: str = Form(""),
    hint: str = Form(""),
    lat: float | None = Form(None),
    lng: float | None = Form(None),
    user: User = Depends(current_user),
):
    """Répond aux objectifs demandés à partir d'une photo.

    La photo est tenue en mémoire le temps de l'appel puis abandonnée : elle
    n'est ni écrite sur disque, ni journalisée, ni rattachée au compte.

    `goals` est une liste d'objectifs séparés par des virgules, et `answers` un
    objet JSON `{clé: valeur | [valeurs]}` — les réponses au
    questionnaire de `/questions`. Tout ce qui n'y est pas attendu est jeté :
    ces valeurs finissent dans une consigne envoyée à un modèle, et le réseau
    n'a pas à pouvoir y écrire.

    Avec une position, chaque proposition réservable est reliée aux salons qui
    savent la faire autour du client — sinon l'analyse resterait un conseil
    sans suite. Les objectifs non réservables (une tenue) n'y entrent pas : il
    n'existe aucun salon à proposer, et en inventer un serait pire que rien.
    """
    objectifs = _parse_goals(goals)
    profil = await _require_profile(user)
    payload = await file.read()

    result = await analyze_selfie(
        payload,
        file.content_type or "application/octet-stream",
        presentation=profil.presentation,
        custom_label=profil.custom_label,
        goals=objectifs,
        occasion=occasion,
        answers=_parse_answers(answers),
        hint=hint,
    )
    if result.face_detected and result.styles:
        result.matches = await find_matches(result.styles, lat=lat, lng=lng)
    return result
