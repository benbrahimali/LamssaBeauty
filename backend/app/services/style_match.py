"""Relie les coupes conseillées par Style DNA à l'offre réelle (§2.4, §8.5).

Sans ce pont, l'analyse rend un conseil générique — « un fade avec du volume
dessus » — que le client doit lui-même traduire en salon, coiffeur, service et
prix. Ce module fait le lien avec le catalogue déjà en base : aucun appel de
modèle supplémentaire, donc aucun coût ajouté.
"""
import math
import unicodedata

from beanie import PydanticObjectId
from pydantic import BaseModel

from app.models.documents import PUBLIC_SALON_FILTER, Salon, Service, StaffMember
from app.models.enums import SalonStatus, StyleGoal
from app.services.beauty_service import goal_vocabulary

#: Au-delà, proposer un coiffeur n'a plus de sens pour une coupe de quartier.
DEFAULT_RADIUS_KM = 15.0
MAX_MATCHES_PER_STYLE = 3
#: Nombre de salons examinés autour du client. Large, car tous n'auront pas de
#: coiffeur spécialisé dans la coupe conseillée.
SALON_SCAN_LIMIT = 40


class StyleMatch(BaseModel):
    """Un endroit concret où obtenir la coupe conseillée."""

    staff_id: str
    staff_name: str
    salon_id: str
    salon_name: str
    service_id: str
    service_name: str
    service_name_ar: str
    price: float
    duration_min: int
    rating_avg: float
    distance_km: float | None = None
    #: Ce qui a déclenché la correspondance — affiché tel quel dans l'app.
    matched_on: list[str] = []


#: Variantes d'une même lettre arabe. Un salon écrit « صباغه », un autre
#: « صباغة » : c'est le même mot, et sans cette table l'un des deux ne
#: correspondrait jamais.
_ARABE = str.maketrans({
    "أ": "ا", "إ": "ا", "آ": "ا", "ٱ": "ا",
    "ة": "ه",
    "ى": "ي",
    "ؤ": "و",
    "ئ": "ي",
})


def _fold(value: str) -> str:
    """Compare « Dégradé » et « degrade », « صباغة » et « صباغه ».

    L'ancienne version encodait en ASCII en ignorant le reste : tout mot arabe
    devenait la chaîne vide, donc un salon qui nomme ses prestations en arabe
    ne correspondait à rien. On retire les signes diacritiques — accents
    français et harakat arabes sont les mêmes caractères combinants — sans
    jeter les lettres.
    """
    decompose = unicodedata.normalize("NFKD", value)
    sans_signes = "".join(
        c for c in decompose if not unicodedata.combining(c)
    )
    return sans_signes.translate(_ARABE).lower().strip()


def _terms(style_name: str, tags: list[str]) -> set[str]:
    """Mots-clés d'une coupe, dédupliqués et normalisés."""
    words = {_fold(t) for t in tags}
    words |= {_fold(w) for w in style_name.split() if len(w) > 2}
    return {w for w in words if w}


def _tokens(*values: str) -> set[str]:
    """Découpe en mots entiers.

    La comparaison par sous-chaîne piège : la catégorie « barbershop » contient
    « barbe », ce qui faisait correspondre toute prestation de barbier à une
    coupe de barbe. On compare donc des mots, pas des fragments.
    """
    words: set[str] = set()
    for value in values:
        words |= {w for w in _fold(value).replace("-", " ").split() if w}
    return words


def _same_word(a: str, b: str) -> bool:
    """Égalité tolérante au pluriel : « dégradés » vaut « dégradé »."""
    if not a or not b:
        return False
    return a == b or a.rstrip("s") == b.rstrip("s")


def _matches_any(terms: set[str], words: set[str]) -> bool:
    return any(_same_word(term, word) for term in terms for word in words)


def _service_words(service: Service) -> set[str]:
    """Les mots d'une prestation, dans les deux langues du catalogue.

    `name_ar` en fait partie : un salon qui saisit « صباغة » et rien d'autre
    offre bel et bien une coloration, et l'ignorer revenait à ne jamais trouver
    les salons qui travaillent en arabe.
    """
    return _tokens(service.name, service.name_ar, service.category)


def _score(terms: set[str], staff: StaffMember, service: Service) -> tuple[int, list[str]]:
    """Score de pertinence et libellés ayant déclenché la correspondance.

    La spécialité du coiffeur pèse plus que le nom du service : un salon peut
    appeler « coupe homme » une prestation que seul un de ses coiffeurs sait
    faire en fade.
    """
    hits: list[str] = []
    score = 0

    for specialty in staff.specialties:
        if _matches_any(terms, _tokens(specialty)):
            hits.append(specialty)
            score += 2

    if _matches_any(terms, _service_words(service)):
        hits.append(service.name)
        score += 1

    return score, hits


def serves_goal(service: Service, vocabulary: set[str]) -> bool:
    """Vrai si cette prestation *est* celle que l'objectif demande.

    C'est la question à poser en premier, avant les mots du style : un brushing
    conseillé doit trouver un brushing. Chercher « Nude » dans un catalogue ne
    trouvait rien, alors que « Maquillage soirée » attendait là.
    """
    if not vocabulary:
        return False
    # Le vocabulaire est normalisé ici, pas chez l'appelant : il contient des
    # accents (« mèches ») et des harakat, et comparer un mot brut à un mot
    # normalisé ne correspondrait jamais. Normaliser deux fois ne change rien.
    return _matches_any({_fold(m) for m in vocabulary}, _service_words(service))


def _distance_km(salon: Salon, lat: float, lng: float) -> float:
    """Haversine — suffisant à l'échelle d'une ville, et évite un second appel Mongo."""
    slng, slat = salon.location.coordinates
    radius = 6371.0
    d_lat = math.radians(slat - lat)
    d_lng = math.radians(slng - lng)
    a = (
        math.sin(d_lat / 2) ** 2
        + math.cos(math.radians(lat)) * math.cos(math.radians(slat)) * math.sin(d_lng / 2) ** 2
    )
    return round(radius * 2 * math.asin(math.sqrt(a)), 1)


async def _load_catalogue(lat: float, lng: float, radius_km: float):
    """Le catalogue autour du client, en trois requêtes, une fois pour toutes.

    Trois requêtes quel que soit le nombre d'objectifs conseillés : une analyse
    qui demande une coupe, une couleur et un maquillage ne doit pas scanner la
    base trois fois.
    """
    salons = await Salon.find(
        {
            "status": SalonStatus.OPEN.value,
            **PUBLIC_SALON_FILTER,
            "location": {
                "$nearSphere": {
                    "$geometry": {"type": "Point", "coordinates": [lng, lat]},
                    "$maxDistance": radius_km * 1000,
                }
            },
        }
    ).limit(SALON_SCAN_LIMIT).to_list()

    if not salons:
        return None

    salon_by_id = {s.id: s for s in salons}
    salon_ids = list(salon_by_id)

    staff = await StaffMember.find(
        {"salon_id": {"$in": salon_ids}, "available": True}
    ).to_list()
    services = await Service.find(
        {"salon_id": {"$in": salon_ids}, "active": True}
    ).to_list()
    service_by_id: dict[PydanticObjectId, Service] = {s.id: s for s in services}

    return salon_by_id, staff, service_by_id


def _offers(
    terms: set[str],
    vocabulary: set[str],
    catalogue,
    lat: float,
    lng: float,
) -> list[StyleMatch]:
    """Jusqu'à trois offres réelles pour une proposition.

    Deux régimes, selon qu'on connaît l'objectif :

    - **avec `vocabulary`** (LOT 3) : la prestation doit *être* celle demandée —
      un brushing conseillé cherche un brushing. Les mots du style ne servent
      plus qu'à classer, ce qui met devant le coiffeur spécialisé.
    - **sans** : on retombe sur l'ancienne règle, le nom de la prestation doit
      nommer la coupe. C'est le cas d'une analyse libre, sans objectif coché,
      où l'on ne sait pas de quel métier il s'agit.
    """
    salon_by_id, staff, service_by_id = catalogue
    scored: list[tuple[int, float, float, StyleMatch]] = []

    for member in staff:
        salon = salon_by_id.get(member.salon_id)
        if salon is None:
            continue
        # Un coiffeur sans service assigné ne peut rien exécuter : le proposer
        # mènerait à une réservation impossible.
        allowed = [
            service_by_id[sid] for sid in member.service_ids if sid in service_by_id
        ]
        for service in allowed:
            score, hits = _score(terms, member, service)

            if vocabulary:
                if not serves_goal(service, vocabulary):
                    continue
                # La prestation répond à la demande même si son libellé ne
                # reprend aucun mot du style : c'est elle qu'on réserve, elle
                # doit donc apparaître comme motif.
                if service.name not in hits:
                    hits.append(service.name)
            elif service.name not in hits:
                # On ne réserve pas une spécialité, on réserve un service : il
                # doit donc nommer la coupe. Retenir un coiffeur sur sa seule
                # spécialité menait à proposer « Manucure » pour un fade.
                continue

            distance = _distance_km(salon, lat, lng)
            scored.append((
                score,
                distance,
                service.price,
                StyleMatch(
                    staff_id=str(member.id),
                    staff_name=member.display_name,
                    salon_id=str(salon.id),
                    salon_name=salon.name,
                    service_id=str(service.id),
                    service_name=service.name,
                    service_name_ar=service.name_ar,
                    price=service.price,
                    duration_min=service.duration_min,
                    rating_avg=member.rating_avg,
                    distance_km=distance,
                    matched_on=sorted(set(hits)),
                ),
            ))

    # Spécialiste d'abord, proximité ensuite : un coiffeur dont c'est la
    # spécialité à 3 km vaut mieux qu'un généraliste en bas de la rue. Le prix
    # ne départage qu'à égalité parfaite, pour un classement stable.
    scored.sort(key=lambda row: (-row[0], row[1], row[2]))

    seen: set[str] = set()
    picked: list[StyleMatch] = []
    for _, _, _, match in scored:
        # Un même coiffeur ne remplit pas les trois places.
        if match.staff_id in seen:
            continue
        seen.add(match.staff_id)
        picked.append(match)
        if len(picked) == MAX_MATCHES_PER_STYLE:
            break
    return picked


async def find_matches(
    styles: list,
    *,
    lat: float | None = None,
    lng: float | None = None,
    radius_km: float = DEFAULT_RADIUS_KM,
    goal: StyleGoal | None = None,
) -> dict[str, list[StyleMatch]]:
    """Pour chaque proposition, jusqu'à 3 offres réelles.

    Sans position, on ne renvoie rien : proposer un coiffeur de Sfax à un
    client de Tunis serait pire qu'un conseil générique.
    """
    if not styles or lat is None or lng is None:
        return {}

    catalogue = await _load_catalogue(lat, lng, radius_km)
    if catalogue is None:
        return {}

    vocabulaire = goal_vocabulary(goal) if goal is not None else set()

    results: dict[str, list[StyleMatch]] = {}
    for style in styles:
        picked = _offers(
            _terms(style.name, style.tags), vocabulaire, catalogue, lat, lng
        )
        if picked:
            results[style.name] = picked
    return results


async def find_item_matches(
    items: list[tuple[StyleGoal, str]],
    *,
    lat: float | None = None,
    lng: float | None = None,
    radius_km: float = DEFAULT_RADIUS_KM,
) -> dict[str, list[StyleMatch]]:
    """Les offres réelles pour une liste `(objectif, nom)`.

    Sert aux looks mis de côté : un favori ne garde que des mots, et on veut
    quand même pouvoir le réserver des semaines plus tard. Les salons, eux,
    changent — c'est donc une question qu'on repose au moment où on y répond,
    jamais une réponse qu'on aurait stockée avec le look.
    """
    if not items or lat is None or lng is None:
        return {}

    catalogue = await _load_catalogue(lat, lng, radius_km)
    if catalogue is None:
        return {}

    results: dict[str, list[StyleMatch]] = {}
    for goal, name in items:
        if name in results:
            continue
        vocabulaire = goal_vocabulary(goal)
        if not vocabulaire:
            continue
        picked = _offers(_terms(name, []), vocabulaire, catalogue, lat, lng)
        if picked:
            results[name] = picked
    return results


async def find_goal_matches(
    recommendations: list,
    *,
    lat: float | None = None,
    lng: float | None = None,
    radius_km: float = DEFAULT_RADIUS_KM,
) -> dict[str, list[StyleMatch]]:
    """Les offres réelles, objectif par objectif.

    Ce que l'ancien rapprochement ne pouvait pas faire : il cherchait les mots
    du style dans le catalogue, donc « Nude » ne trouvait jamais « Maquillage
    soirée » et un conseil de maquillage ne menait nulle part. Chaque objectif
    apporte maintenant le vocabulaire de son métier.

    Les objectifs non réservables sont ignorés : aucun salon ne vend de
    vêtements, et en proposer un serait inventer une prestation.
    """
    if not recommendations or lat is None or lng is None:
        return {}

    catalogue = await _load_catalogue(lat, lng, radius_km)
    if catalogue is None:
        return {}

    results: dict[str, list[StyleMatch]] = {}
    for reco in recommendations:
        try:
            goal = StyleGoal(reco.goal)
        except ValueError:
            continue
        vocabulaire = goal_vocabulary(goal)
        if not vocabulaire:
            continue
        for style in reco.items:
            # Une même proposition citée par deux objectifs garde les offres du
            # premier : elles portent déjà le bon métier.
            if style.name in results:
                continue
            picked = _offers(
                _terms(style.name, style.tags), vocabulaire, catalogue, lat, lng
            )
            if picked:
                results[style.name] = picked
    return results
