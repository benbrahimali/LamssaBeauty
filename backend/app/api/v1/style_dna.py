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

from beanie import PydanticObjectId

from app.core.security import current_user
from app.core.timeutils import utcnow
from app.models.documents import (
    BeautyProfile,
    LookItemEmbedded,
    SavedLook,
    User,
)
from app.models.enums import Occasion, PresentationStyle, StyleGoal
from app.schemas.beauty import (
    BeautyProfileIn,
    BeautyProfileOut,
    GoalOut,
    LookItemIn,
    QuestionOut,
    SavedLookIn,
    SavedLookOut,
)
from app.services import beauty_service, image_gen_service, render_service
from app.services.style_match import (
    find_goal_matches,
    find_item_matches,
    find_matches,
)
from app.services.style_dna_service import StyleDnaResult, analyze_selfie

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
        goal = _goal_of(morceau)
        if goal not in objectifs:
            objectifs.append(goal)
    return objectifs


def _parse_items(
    brut: str, *, style: str = "", details: str = "", goal: str = ""
) -> list[beauty_service.LookItem]:
    """Les transformations à appliquer, depuis `items` ou depuis un couple
    `goal`/`style`.

    Un objectif qui ne se voit pas sur une photo de visage est refusé : essayer
    une tenue ou un soin des ongles sur un portrait produirait une image
    inventée, et c'est exactement ce qu'on s'interdit.
    """
    bruts: list[dict] = []
    if brut.strip():
        if len(brut) > ANSWERS_MAX_CHARS:
            raise HTTPException(status.HTTP_400_BAD_REQUEST, "Demande trop longue.")
        try:
            charge = json.loads(brut)
        except ValueError:
            raise HTTPException(status.HTTP_400_BAD_REQUEST, "Demande illisible.")
        if not isinstance(charge, list):
            raise HTTPException(status.HTTP_400_BAD_REQUEST, "Demande illisible.")
        bruts = [c for c in charge if isinstance(c, dict)]
    elif style.strip():
        bruts = [{"goal": goal, "style": style, "details": details}]

    if not bruts:
        raise HTTPException(
            status.HTTP_400_BAD_REQUEST, "Choisis au moins une transformation."
        )
    if len(bruts) > beauty_service.LOOK_MAX_ITEMS:
        # Au-delà, le modèle laisse tomber une partie de la consigne sans le
        # dire : un refus lisible vaut mieux qu'un rendu incomplet.
        raise HTTPException(
            status.HTTP_400_BAD_REQUEST,
            f"{beauty_service.LOOK_MAX_ITEMS} transformations au maximum à la fois.",
        )

    transformations: list[beauty_service.LookItem] = []
    for cru in bruts:
        objectif = _goal_of(str(cru.get("goal") or ""))
        if not beauty_service.is_tryonable(objectif):
            raise HTTPException(
                status.HTTP_400_BAD_REQUEST,
                f"« {beauty_service.GOAL_LABEL_AR[objectif]} » ne s'essaie pas "
                "sur une photo.",
            )
        nom = str(cru.get("style") or "").strip()
        if not nom:
            raise HTTPException(
                status.HTTP_400_BAD_REQUEST, "Chaque transformation a besoin d'un nom."
            )
        transformations.append(
            beauty_service.LookItem(
                objectif, nom, str(cru.get("details") or "")
            )
        )
    return transformations


def _goal_of(brut: str) -> StyleGoal:
    try:
        return StyleGoal(brut.strip())
    except ValueError:
        raise HTTPException(
            status.HTTP_422_UNPROCESSABLE_CONTENT, f"Objectif inconnu : {brut}"
        )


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

    Les fournisseurs sont indépendants : l'analyse peut marcher sans la
    génération d'images, et l'app doit pouvoir n'afficher que ce qui existe.

    `renders` énumère les modes de rendu avec leur disponibilité — y compris
    l'avatar 3D, annoncé indisponible plutôt que passé sous silence. C'est là
    qu'un fournisseur de volume se brancherait, sans rien changer d'autre.
    """
    return render_service.status()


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
    """Droit à l'effacement (§9) : tout ce que Beauty garde part, le compte reste.

    Le profil **et** les looks mis de côté : ce sont les deux seules choses que
    ce module conserve. Ni les photos ni les analyses ne sont stockées, il n'y a
    donc rien d'autre à supprimer.

    Les deux ensemble, parce que « efface mon profil beauté » veut dire « oublie
    ce que tu sais de moi ici » — laisser les favoris derrière serait une
    demi-suppression que personne n'a demandée.
    """
    profil = await _profile(user)
    if profil is not None:
        await profil.delete()
    await SavedLook.find({"user_id": user.id}).delete()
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


@router.post("/tryon", summary="Essayer un look sur sa photo")
async def style_tryon(
    file: UploadFile = File(...),
    items: str = Form(""),
    style: str = Form(""),
    details: str = Form(""),
    goal: str = Form(StyleGoal.HAIRCUT.value),
    consent: bool = Form(False),
    user: User = Depends(current_user),
):
    """Applique un look sur la photo du client.

    `items` est un tableau JSON `[{goal, style, details}]` : c'est ce qui permet
    d'activer et de désactiver chaque transformation séparément. La coiffure
    seule, la coiffure et la couleur, ou le maquillage seul sont trois appels
    différents, et chacun rend une image distincte à comparer à l'originale.

    Les champs `style`/`goal` restent acceptés pour une transformation unique.

    La photo part chez un fournisseur externe : c'est une donnée biométrique
    (loi 2004-63), donc `consent` doit être explicitement vrai. Ni la photo
    d'origine ni le rendu ne sont conservés — seule la **date** du consentement
    est gardée, pour pouvoir répondre « quand a-t-il accepté ? ».
    """
    transformations = _parse_items(items, style=style, details=details, goal=goal)

    payload = await file.read()
    image = await image_gen_service.try_on(
        payload,
        file.content_type or "application/octet-stream",
        instruction=beauty_service.tryon_instruction(transformations),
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
# Les looks mis de côté
# ─────────────────────────────────────────────────────────────────────────────
#: Un plafond par personne. Sans lui, la collection grossit sans fin pour un
#: écran qui ne montrera jamais cinquante looks.
LOOKS_MAX = 30


def _look_out(look: SavedLook) -> SavedLookOut:
    return SavedLookOut(
        id=str(look.id),
        items=[LookItemIn(**item.model_dump()) for item in look.items],
        preview_url=look.preview_url,
        presentation=look.presentation,
        occasion=look.occasion,
        created_at=look.created_at,
    )


@router.get(
    "/looks", response_model=list[SavedLookOut], summary="Mes looks enregistrés"
)
async def list_looks(user: User = Depends(current_user)):
    """Du plus récent au plus ancien.

    Ce que l'app relit ici, ce sont des mots — jamais un visage : aucun selfie
    ni rendu d'essayage n'est conservé (§9).
    """
    looks = (
        await SavedLook.find({"user_id": user.id})
        .sort("-created_at")
        .limit(LOOKS_MAX)
        .to_list()
    )
    return [_look_out(look) for look in looks]


@router.post(
    "/looks",
    response_model=SavedLookOut,
    status_code=status.HTTP_201_CREATED,
    summary="Garder ce look",
)
async def save_look(body: SavedLookIn, user: User = Depends(current_user)):
    """Enregistre un look : ses transformations, et rien d'autre.

    L'illustration gardée est celle du visage générique, déjà en cache et
    partagée entre clients. Le rendu de l'essayage, lui, n'est pas conservé —
    le garder reviendrait à tenir un album de visages pour un gain que le texte
    du look donne déjà.
    """
    for item in body.items:
        _goal_of(item.goal)  # un objectif inventé n'entre pas en base

    profil = await _profile(user)

    # Le plus ancien cède la place : un plafond qui refuse l'ajout ferait
    # buter la personne sur un message au lieu de garder ce qu'elle vient de
    # choisir.
    total = await SavedLook.find({"user_id": user.id}).count()
    if total >= LOOKS_MAX:
        anciens = (
            await SavedLook.find({"user_id": user.id})
            .sort("+created_at")
            .limit(total - LOOKS_MAX + 1)
            .to_list()
        )
        for vieux in anciens:
            await vieux.delete()

    look = SavedLook(
        user_id=user.id,
        items=[LookItemEmbedded(**item.model_dump()) for item in body.items],
        preview_url=body.preview_url,
        presentation=profil.presentation if profil else None,
        occasion=body.occasion,
    )
    await look.insert()
    return _look_out(look)


@router.post(
    "/offers",
    summary="Où obtenir ce look",
)
async def look_offers(
    body: SavedLookIn,
    lat: float | None = Query(None),
    lng: float | None = Query(None),
    user: User = Depends(current_user),
):
    """Les salons qui font réellement les prestations de ce look.

    Reposée à chaque fois, jamais stockée avec le look : un salon ferme, change
    ses tarifs, retire une prestation. Une réponse gardée vieillirait en
    silence et enverrait le client chez quelqu'un qui ne fait plus la chose.

    Sans position, on ne renvoie rien — proposer un salon de Sfax à un client
    de Tunis serait pire qu'un conseil sans suite.
    """
    demandes = []
    for item in body.items:
        objectif = _goal_of(item.goal)
        if beauty_service.is_bookable(objectif):
            demandes.append((objectif, item.name))

    offres = await find_item_matches(demandes, lat=lat, lng=lng)
    return {
        "matches": {nom: [m.model_dump() for m in liste] for nom, liste in offres.items()},
        # L'app doit pouvoir distinguer « aucun salon ne fait ça » de « on ne
        # sait pas où tu es » : ce ne sont pas le même message.
        "located": lat is not None and lng is not None,
    }


@router.delete(
    "/looks/{look_id}",
    status_code=status.HTTP_204_NO_CONTENT,
    summary="Oublier ce look",
)
async def delete_look(look_id: PydanticObjectId, user: User = Depends(current_user)):
    """Droit à l'effacement (§9). Filtré sur `user_id` : connaître l'identifiant
    d'un look ne doit pas suffire à supprimer celui de quelqu'un d'autre."""
    look = await SavedLook.find_one({"_id": look_id, "user_id": user.id})
    if look is None:
        raise HTTPException(status.HTTP_404_NOT_FOUND, "Look introuvable.")
    await look.delete()
    return Response(status_code=status.HTTP_204_NO_CONTENT)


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
    if result.face_detected:
        # Avec des objectifs, chaque proposition est rapprochée du *métier*
        # demandé : un brushing conseillé cherche un brushing, pas un service
        # dont le nom reprendrait le mot « brushing ». Sans objectif, l'analyse
        # est libre et on retombe sur le rapprochement par les mots.
        if result.recommendations:
            result.matches = await find_goal_matches(
                result.recommendations, lat=lat, lng=lng
            )
        elif result.styles:
            result.matches = await find_matches(result.styles, lat=lat, lng=lng)
    return result
