"""Une vraie base MongoDB, jetable, et jamais celle de production.

Les tests de la suite principale se passent de base : ce sont des règles
métier, elles se vérifient sans serveur. Mais certaines promesses ne tiennent
qu'au niveau du serveur — qu'un filtre `{champ: None}` retrouve un document où
le champ est absent, qu'une opération soit vraiment atomique entre deux
requêtes simultanées, qu'une date écrite se relise à l'identique. Un faux ne
peut pas les démontrer ; il peut seulement les supposer. Et une supposition
invérifiée se retourne dans les deux sens : c'est ici qu'on a découvert que la
troncature des dates à la milliseconde, qu'on croyait casser la libération de
marque, ne la casse pas — parce que le pilote tronque aussi la valeur
cherchée. Le faux avait fait craindre un bug ; le vrai serveur a tranché.

Deux garde-fous, dans cet ordre :

1. La cible doit être **locale**. Le refus s'appuie sur `uri_mongo_locale`,
   l'helper qui protège déjà `seed.py` — une variable d'environnement mal
   réglée ne peut donc pas pointer ces tests vers Atlas.
2. La base porte un nom **tiré au hasard** et n'existe que le temps de la
   session. Jamais `lamssa_test`, que deux exécutions simultanées se
   disputeraient.

Si aucun mongod ne répond, les tests se **sautent** plutôt que d'échouer : un
contributeur sans Docker ne doit pas être bloqué par une infrastructure
facultative. C'est l'intégration continue qui en fait une obligation.
"""
import os
import uuid

import pytest
import pytest_asyncio

from app.core.environnement import uri_mongo_locale

#: Surchargeable pour viser un conteneur ailleurs, mais toujours local.
URI_TEST = os.environ.get("MONGO_TEST_URI", "mongodb://localhost:27017")

#: Au-delà, on considère qu'il n'y a pas de serveur en face. Court : l'absence
#: de base doit se conclure en quelques secondes, pas bloquer la suite.
DELAI_CONNEXION_MS = 1500


@pytest.fixture(scope="session")
def uri_locale() -> str:
    """L'URI de test, une fois prouvée locale."""
    if not uri_mongo_locale(URI_TEST):
        pytest.fail(
            f"MONGO_TEST_URI ne désigne pas une base locale ({URI_TEST!r}). "
            "Ces tests créent et suppriment des bases : ils ne doivent jamais "
            "viser un serveur distant."
        )
    return URI_TEST


@pytest_asyncio.fixture
async def base(uri_locale):
    """Une base neuve par test, supprimée ensuite.

    Par test et non par session : un test qui laisse un document derrière lui
    ferait échouer le suivant pour une raison sans rapport, et on chercherait
    longtemps.
    """
    from pymongo import AsyncMongoClient

    nom = f"lamssa_itest_{uuid.uuid4().hex[:12]}"
    client = AsyncMongoClient(
        uri_locale,
        tz_aware=True,  # comme l'application : c'est ce réglage qu'on teste
        serverSelectionTimeoutMS=DELAI_CONNEXION_MS,
    )
    try:
        await client.admin.command("ping")
    except Exception as echec:  # noqa: BLE001 — pas de serveur, pas de test
        await client.close()
        pytest.skip(f"Aucun MongoDB sur {uri_locale} ({type(echec).__name__})")

    try:
        yield client[nom]
    finally:
        await client.drop_database(nom)
        await client.close()


@pytest_asyncio.fixture
async def salons(base):
    """La collection des salons, vide."""
    return base["salons"]


@pytest_asyncio.fixture
async def promotions(base):
    """La collection des promotions, vide."""
    return base["promotions"]
