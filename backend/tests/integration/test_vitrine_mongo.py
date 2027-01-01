"""La pagination de la vitrine, contre un vrai MongoDB (§3.9).

Un faux peut confirmer qu'un filtre est bien formé. Il ne peut pas dire si
MongoDB l'interprète comme on l'espère — et c'est là que se cachent les
pannes silencieuses d'une pagination : un article sauté entre deux pages ne
lève aucune erreur, ne noircit aucun log, et ne se remarque que le jour où un
gérant demande pourquoi son produit n'apparaît jamais.

Le cas qui justifie ce fichier à lui seul : **deux produits créés dans la même
milliseconde**. BSON ne garde pas mieux, et un gérant qui vide un carton en
crée dix d'affilée. Sur un curseur daté seul, ces articles-là disparaissent
ou se répètent selon le sens de la comparaison. On le vérifie ici sur un vrai
serveur, parce que c'est le serveur qui compare.
"""
from datetime import datetime, timedelta, timezone

import pytest
import pytest_asyncio
from bson import ObjectId

from app.services.vitrine_service import (
    curseur_decode,
    curseur_encode,
    filtre_produits_vitrine,
    page_et_suite,
)

pytestmark = pytest.mark.integration

MAINTENANT = datetime(2027, 1, 1, 12, tzinfo=timezone.utc)
SALON_A = ObjectId()
SALON_B = ObjectId()
SALON_CACHE = ObjectId()


@pytest_asyncio.fixture
async def produits(base):
    """La collection des produits, vide."""
    return base["products"]


def _produit(salon, nom, *, quand, stock=5, active=True, ident=None):
    return {
        "_id": ident or ObjectId(),
        "salon_id": salon,
        "name": nom,
        "price": 20.0,
        "stock": stock,
        "active": active,
        "created_at": quand,
    }


async def _page(produits, salon_ids, *, limite, curseur=None, exclus=()):
    """Une page de vitrine, exactement comme la route la demande."""
    trouves = (
        await produits.find(
            filtre_produits_vitrine(salon_ids, exclus=exclus, curseur=curseur)
        )
        .sort([("created_at", -1), ("_id", -1)])
        .limit(limite + 1)
        .to_list()
    )
    return page_et_suite(trouves, limite)


class TestCeQueMongoRetientVraiment:
    async def test_un_produit_epuise_ne_sort_pas(self, produits):
        await produits.insert_many(
            [
                _produit(SALON_A, "plein", quand=MAINTENANT, stock=1),
                _produit(SALON_A, "vide", quand=MAINTENANT, stock=0),
            ]
        )
        page, _ = await _page(produits, [SALON_A], limite=10)
        assert [p["name"] for p in page] == ["plein"]

    async def test_un_produit_retire_de_la_vente_ne_sort_pas(self, produits):
        await produits.insert_many(
            [
                _produit(SALON_A, "en vente", quand=MAINTENANT),
                _produit(SALON_A, "retire", quand=MAINTENANT, active=False),
            ]
        )
        page, _ = await _page(produits, [SALON_A], limite=10)
        assert [p["name"] for p in page] == ["en vente"]

    async def test_un_salon_absent_de_la_liste_ne_sort_pas(self, produits):
        await produits.insert_many(
            [
                _produit(SALON_A, "visible", quand=MAINTENANT),
                _produit(SALON_CACHE, "cache", quand=MAINTENANT),
            ]
        )
        page, _ = await _page(produits, [SALON_A, SALON_B], limite=10)
        assert [p["name"] for p in page] == ["visible"]

    async def test_un_produit_en_promotion_est_ecarte(self, produits):
        promu = ObjectId()
        await produits.insert_many(
            [
                _produit(SALON_A, "ordinaire", quand=MAINTENANT),
                _produit(SALON_A, "remise", quand=MAINTENANT, ident=promu),
            ]
        )
        page, _ = await _page(produits, [SALON_A], limite=10, exclus=[promu])
        assert [p["name"] for p in page] == ["ordinaire"]

    async def test_les_deux_bornes_sur_id_cohabitent(self, produits):
        """Exclusion au premier niveau, curseur dans le `$or` : MongoDB doit
        honorer les deux. Si l'une écrasait l'autre, la pagination sauterait
        sans bruit."""
        promu = ObjectId()
        ancien = MAINTENANT - timedelta(hours=1)
        await produits.insert_many(
            [
                _produit(SALON_A, "recent", quand=MAINTENANT),
                _produit(SALON_A, "remise", quand=ancien, ident=promu),
                _produit(SALON_A, "ancien", quand=ancien),
            ]
        )
        page, _ = await _page(
            produits,
            [SALON_A],
            limite=10,
            exclus=[promu],
            curseur=(MAINTENANT, ObjectId("0" * 24)),
        )
        assert [p["name"] for p in page] == ["ancien"]


class TestLaPaginationNeSauteNiNeRepete:
    async def test_deux_pages_couvrent_tout_sans_doublon(self, produits):
        base_temps = MAINTENANT
        attendus = [
            _produit(SALON_A, f"p{i}", quand=base_temps - timedelta(minutes=i))
            for i in range(7)
        ]
        await produits.insert_many(attendus)

        vus, curseur = [], None
        for _ in range(5):  # garde-fou : jamais de boucle infinie
            page, suite = await _page(
                produits, [SALON_A], limite=3, curseur=curseur
            )
            vus += [p["name"] for p in page]
            if not suite:
                break
            curseur = curseur_decode(
                curseur_encode(page[-1]["created_at"], page[-1]["_id"])
            )

        assert vus == [f"p{i}" for i in range(7)]
        assert len(set(vus)) == 7, "un article est revenu deux fois"

    async def test_la_frontiere_de_page_ne_perd_rien(self, produits):
        """Trois articles, deux par page : le troisième doit survivre au
        passage."""
        await produits.insert_many(
            [
                _produit(SALON_A, f"p{i}", quand=MAINTENANT - timedelta(minutes=i))
                for i in range(3)
            ]
        )
        page1, suite = await _page(produits, [SALON_A], limite=2)
        assert [p["name"] for p in page1] == ["p0", "p1"] and suite is True

        curseur = (page1[-1]["created_at"], page1[-1]["_id"])
        page2, suite = await _page(produits, [SALON_A], limite=2, curseur=curseur)
        assert [p["name"] for p in page2] == ["p2"] and suite is False

    async def test_une_page_exactement_pleine_ne_promet_pas_de_suite(
        self, produits
    ):
        await produits.insert_many(
            [
                _produit(SALON_A, f"p{i}", quand=MAINTENANT - timedelta(minutes=i))
                for i in range(2)
            ]
        )
        page, suite = await _page(produits, [SALON_A], limite=2)
        assert len(page) == 2 and suite is False


class TestLaMemeMilliseconde:
    """Le cas qui justifie un curseur composite.

    BSON tronque à la milliseconde et un gérant vide son carton d'un trait :
    plusieurs produits portent alors exactement la même date.
    """

    async def test_cinq_produits_nes_ensemble_sont_tous_rendus(self, produits):
        await produits.insert_many(
            [_produit(SALON_A, f"jumeau{i}", quand=MAINTENANT) for i in range(5)]
        )

        vus, curseur = [], None
        for _ in range(6):
            page, suite = await _page(
                produits, [SALON_A], limite=2, curseur=curseur
            )
            vus += [p["name"] for p in page]
            if not suite:
                break
            curseur = (page[-1]["created_at"], page[-1]["_id"])

        assert sorted(vus) == [f"jumeau{i}" for i in range(5)]
        assert len(set(vus)) == 5, "la même milliseconde a fait doublon"

    async def test_le_tri_reste_stable_entre_deux_appels(self, produits):
        """Sans départage par `_id`, MongoDB est libre de rendre les ex aequo
        dans n'importe quel ordre — et la page 2 ne recollerait pas."""
        await produits.insert_many(
            [_produit(SALON_A, f"jumeau{i}", quand=MAINTENANT) for i in range(6)]
        )
        premier, _ = await _page(produits, [SALON_A], limite=6)
        second, _ = await _page(produits, [SALON_A], limite=6)
        assert [p["_id"] for p in premier] == [p["_id"] for p in second]

    async def test_la_date_ecrite_se_relit_a_l_identique(self, produits):
        """Le curseur compare une date relue à une date stockée : si l'écriture
        altérait la valeur, la reprise viserait à côté."""
        ident = ObjectId()
        await produits.insert_one(
            _produit(SALON_A, "unique", quand=MAINTENANT, ident=ident)
        )
        relu = await produits.find_one({"_id": ident})
        assert relu["created_at"] == MAINTENANT

        brut = curseur_encode(relu["created_at"], relu["_id"])
        assert curseur_decode(brut) == (MAINTENANT, ident)


class TestLIndexSertVraimentLaRequete:
    async def test_mongo_utilise_l_index_de_la_vitrine(self, produits):
        """Un index déclaré mais ignoré du planificateur ne coûte que des
        écritures. On vérifie qu'il sert."""
        await produits.create_index(
            [("salon_id", 1), ("active", 1), ("created_at", -1)]
        )
        await produits.insert_many(
            [
                _produit(SALON_A, f"p{i}", quand=MAINTENANT - timedelta(minutes=i))
                for i in range(20)
            ]
        )
        plan = await produits.find(
            filtre_produits_vitrine([SALON_A])
        ).sort([("created_at", -1), ("_id", -1)]).explain()

        gagnant = str(plan["queryPlanner"]["winningPlan"])
        assert "IXSCAN" in gagnant, "la vitrine fait un balayage de collection"

    async def test_sans_salon_la_requete_ne_rend_rien(self, produits):
        """Un client hors de tout rayon : la route coupe avant, mais le filtre
        seul ne doit pas tout rendre par accident."""
        await produits.insert_one(_produit(SALON_A, "p", quand=MAINTENANT))
        page, _ = await _page(produits, [], limite=10)
        assert page == []
