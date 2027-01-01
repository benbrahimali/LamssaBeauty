"""La vitrine : ce qu'un client voit sans avoir choisi de salon (§3.9, §3.10).

Deux sections la composent — les remises et les rayons — et elles partagent le
même préalable : quels salons ce visiteur a-t-il le droit de voir, et lesquels
sont assez proches. Cette question se résout une fois, ici, parce que deux
réponses différentes donneraient deux listes qui se contredisent à l'écran.

Le reste du module est volontairement pur : construire un filtre et encoder un
curseur ne demandent pas de base de données, et ce sont les deux endroits où
une erreur passe inaperçue — un produit épuisé qui s'affiche, une page qui
saute discrètement un article.
"""
from __future__ import annotations

from datetime import datetime, timezone

from beanie import PydanticObjectId
from bson.errors import InvalidId

#: Plafond du nombre de salons retenus pour une vitrine. Sans lui, un `near`
#: à 200 km construirait un `$in` de plusieurs milliers d'identifiants, que
#: MongoDB paierait à chaque page.
MAX_SALONS_VITRINE = 100

#: Bornes de la page. Cinquante cartes pèsent déjà une vingtaine de kilo-octets
#: sur une connexion mobile tunisienne : au-delà, la page coûte plus cher à
#: charger qu'elle ne rapporte à lire.
LIMITE_DEFAUT = 20
LIMITE_MAX = 50


def filtre_produits_vitrine(
    salon_ids,
    *,
    exclus=(),
    curseur: tuple[datetime, PydanticObjectId] | None = None,
) -> dict:
    """Les produits montrables, dans la page demandée.

    Trois conditions tiennent à la vente elle-même : le salon doit être
    visible, le produit en vente, et le stock non nul. Un produit épuisé qui
    s'affiche envoie un client chercher ce qui n'est plus là.

    `exclus` porte les produits déjà montrés par la section des remises. Les
    écarter **dans la requête** et non après coup est ce qui garde une page
    pleine : filtrer ensuite renverrait des pages à moitié vides, et un
    curseur qui ne sait plus où reprendre.
    """
    filtre: dict = {
        "salon_id": {"$in": list(salon_ids)},
        "active": True,
        "stock": {"$gt": 0},
    }
    if exclus:
        filtre["_id"] = {"$nin": list(exclus)}
    if curseur is not None:
        quand, dernier = curseur
        # Le tri est « created_at décroissant, puis _id décroissant » : la
        # reprise doit suivre exactement la même règle, sinon elle saute ou
        # répète des articles à la frontière des pages.
        filtre["$or"] = [
            {"created_at": {"$lt": quand}},
            {"created_at": quand, "_id": {"$lt": dernier}},
        ]
    return filtre


def curseur_encode(quand: datetime, dernier: PydanticObjectId) -> str:
    """Repère de reprise, porté par le client d'une page à l'autre.

    Composite, et pas seulement daté : BSON tronque les dates à la
    milliseconde, et un gérant qui ajoute dix produits d'affilée en crée
    plusieurs dans la même. Sur la seule date, ces articles-là seraient sautés
    ou répétés selon le sens de la comparaison.
    """
    return f"{quand.isoformat()}|{dernier}"


def curseur_decode(brut: str | None) -> tuple[datetime, PydanticObjectId] | None:
    """Relit un curseur, ou rend `None` s'il ne veut rien dire.

    Rendre `None` plutôt que lever : la fonction reste totale et testable, et
    c'est à la route de décider qu'un curseur illisible mérite un 400. Le lui
    faire ignorer silencieusement serait pire — un client qui pagine en
    boucle recommencerait indéfiniment la première page.
    """
    if not brut:
        return None
    date_brute, _, id_brut = brut.partition("|")
    if not date_brute or not id_brut:
        return None
    try:
        quand = datetime.fromisoformat(date_brute)
        dernier = PydanticObjectId(id_brut)
    except (ValueError, TypeError, InvalidId):
        # `InvalidId` n'hérite ni de `ValueError` ni de `TypeError` : sans
        # elle dans cette liste, un identifiant malformé traversait la
        # fonction et remontait en 500. Le test l'a attrapé avant la
        # production.
        return None
    if quand.tzinfo is None:
        # Une date sans fuseau comparée à une date UTC lève en Python. Le
        # client nous rend ce qu'on lui a donné, mais un curseur fabriqué à
        # la main ne doit pas faire tomber la route.
        quand = quand.replace(tzinfo=timezone.utc)
    return quand, dernier


def page_et_suite(documents: list, limite: int) -> tuple[list, bool]:
    """Coupe la page et dit s'il en existe une autre.

    On demande toujours un élément de plus que la page : sa présence répond à
    « y a-t-il une suite ? » sans compter la collection, ce qu'aucun index ne
    rendrait gratuit.
    """
    if len(documents) > limite:
        return documents[:limite], True
    return documents, False


async def salons_visibles(
    near: str | None,
    max_km: float,
    *,
    ids=None,
    limite: int | None = MAX_SALONS_VITRINE,
) -> dict:
    """Les salons qu'un visiteur a le droit de voir, et assez proches.

    `ids` restreint à un ensemble connu — ce que fait la section des remises,
    qui part des promotions et remonte à leurs salons. Sans `ids`, on part des
    salons eux-mêmes : c'est ce dont la section des rayons a besoin, parce
    qu'elle doit paginer, et qu'on ne pagine pas ce qu'on filtre après coup.

    Le rayon passe par la base. Recalculer une distance sphérique en Python
    donnerait un cercle légèrement différent de celui de la recherche, et deux
    écrans qui se contredisent pour le même salon.

    `limite=None` lève le plafond : la section des remises part d'un ensemble
    déjà borné par ses promotions, et tronquer ses salons lui ferait perdre
    des remises qu'elle affichait avant.

    Lève un 400 si `near` n'est pas lisible : une coordonnée fausse est une
    erreur du client, pas une liste vide.
    """
    from fastapi import HTTPException, status as http

    from app.models.documents import PUBLIC_SALON_FILTER, Salon
    from app.models.enums import SalonStatus

    match: dict = {"status": SalonStatus.OPEN.value, **PUBLIC_SALON_FILTER}
    if ids is not None:
        match["_id"] = {"$in": list(ids)}

    if not near:
        # Sans position, l'ordre doit rester stable d'un appel à l'autre,
        # sinon la pagination rebat les cartes entre deux pages.
        requete = Salon.find(match).sort("-rating_avg", "_id")
        if limite is not None:
            requete = requete.limit(limite)
        return {s.id: s for s in await requete.to_list()}

    try:
        lat, lng = (float(x) for x in near.split(","))
    except ValueError:
        raise HTTPException(
            http.HTTP_400_BAD_REQUEST, "Paramètre `near` attendu : lat,lng"
        )

    bruts = await Salon.aggregate(
        [
            {
                "$geoNear": {
                    "near": {"type": "Point", "coordinates": [lng, lat]},
                    "distanceField": "distance_m",
                    "maxDistance": max_km * 1000,
                    "query": match,
                    "spherical": True,
                }
            },
        ]
        # `$geoNear` trie déjà du plus proche au plus loin : couper ici garde
        # les plus proches, ceux pour qui la vitrine a un sens.
        + ([{"$limit": limite}] if limite is not None else [])
    ).to_list()
    return {s.id: s for s in (Salon.model_validate(d) for d in bruts)}
