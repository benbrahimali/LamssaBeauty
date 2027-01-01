"""Ce que seul un vrai MongoDB peut prouver (§3.9, §3.10).

La suite principale vérifie les règles ; ici on vérifie les suppositions que
ces règles font sur le serveur. Chacun de ces tests existe parce qu'une
collection factice avait déjà donné une fausse assurance, ou pouvait en donner
une :

* `{champ: None}` retrouve-t-il un document où le champ est **absent** ? C'est
  la question pour les sept salons déjà en base.
* `find_one_and_update` est-il vraiment atomique entre requêtes simultanées ?
* Une date écrite se relit-elle à l'identique ? Non — mais un filtre Mongo
  s'en moque, et c'est ici qu'on l'a établi plutôt que supposé.
"""
import asyncio
from datetime import datetime, timedelta, timezone

import pytest

from app.core.timeutils import tronque_ms
from app.services.annonce_service import (
    FENETRE_NOUVEAUTES_H,
    GRACE_RATTRAPAGE_MIN,
    HORIZON_RATTRAPAGE_H,
    filtre_annonce_nouveaute,
    filtre_annonce_promotion,
    filtre_liberation_nouveaute,
    filtre_nouveautes_en_attente,
)

pytestmark = pytest.mark.integration


def maintenant() -> datetime:
    return tronque_ms(datetime.now(timezone.utc))


async def revendiquer(salons, salon_id, now) -> bool:
    """La revendication, telle que la route la fait."""
    avant = await salons.find_one_and_update(
        filtre_annonce_nouveaute(salon_id, now),
        {"$set": {"products_announced_at": now}},
    )
    return avant is not None


class TestChampAbsent:
    """Les sept salons existants n'ont pas `products_announced_at` du tout.

    Le code suppose que Mongo fait correspondre `{champ: None}` à un document
    où le champ est absent. C'est documenté, mais aucun test du dépôt ne
    l'exerçait : si c'était faux, aucun salon existant ne serait jamais
    annoncé, et rien ne le dirait.
    """

    async def test_un_salon_sans_le_champ_est_revendicable(self, salons):
        await salons.insert_one({"_id": "s1", "name": "Barbier El Menzah"})

        assert await revendiquer(salons, "s1", maintenant()) is True

        doc = await salons.find_one({"_id": "s1"})
        assert doc["products_announced_at"] is not None

    async def test_un_salon_dont_le_champ_est_nul_aussi(self, salons):
        """L'autre forme possible, selon la façon dont le document a été créé."""
        await salons.insert_one({"_id": "s2", "products_announced_at": None})

        assert await revendiquer(salons, "s2", maintenant()) is True

    async def test_une_promotion_sans_announced_at_est_revendicable(self, promotions):
        await promotions.insert_one({"_id": "p1", "salon_id": "s1"})

        avant = await promotions.find_one_and_update(
            filtre_annonce_promotion("p1"),
            {"$set": {"announced_at": maintenant()}},
        )
        assert avant is not None

    async def test_une_promotion_deja_annoncee_ne_l_est_plus(self, promotions):
        await promotions.insert_one({"_id": "p1", "announced_at": maintenant()})

        avant = await promotions.find_one_and_update(
            filtre_annonce_promotion("p1"),
            {"$set": {"announced_at": maintenant()}},
        )
        assert avant is None


class TestAtomicite:
    """Le cœur du correctif : le droit d'envoyer s'obtient en posant la marque.

    Prouvé contre un vrai serveur, avec des requêtes réellement simultanées —
    la collection factice ne pouvait que le simuler, puisqu'elle s'exécutait
    séquentiellement.
    """

    async def test_vingt_revendications_simultanees_n_en_laissent_passer_qu_une(
        self, salons
    ):
        await salons.insert_one({"_id": "s1", "name": "Rania Beauty"})
        now = maintenant()

        resultats = await asyncio.gather(
            *(revendiquer(salons, "s1", now) for _ in range(20))
        )
        assert sum(resultats) == 1, resultats

    async def test_deux_salons_differents_ne_se_bloquent_pas(self, salons):
        """Le verrou porte sur un salon, pas sur la collection : deux gérants
        qui garnissent leur rayon en même temps doivent tous deux annoncer."""
        await salons.insert_many([{"_id": "s1"}, {"_id": "s2"}])
        now = maintenant()

        resultats = await asyncio.gather(
            revendiquer(salons, "s1", now), revendiquer(salons, "s2", now)
        )
        assert resultats == [True, True]

    async def test_la_revendication_ne_touche_pas_le_reste_du_document(self, salons):
        """`$set` ciblé plutôt que réécriture complète : une modification
        d'horaires faite entre-temps ne doit pas être écrasée."""
        await salons.insert_one(
            {"_id": "s1", "name": "Rania Beauty", "photos": ["/a.jpg"]}
        )
        await revendiquer(salons, "s1", maintenant())

        doc = await salons.find_one({"_id": "s1"})
        assert doc["name"] == "Rania Beauty"
        assert doc["photos"] == ["/a.jpg"]


class TestFenetreAntiSpam:
    """La fenêtre de six heures, comparée par la base et non en mémoire."""

    async def test_un_salon_annonce_a_l_instant_se_tait(self, salons):
        now = maintenant()
        await salons.insert_one({"_id": "s1", "products_announced_at": now})

        assert await revendiquer(salons, "s1", now) is False

    async def test_juste_avant_la_fin_de_la_fenetre_on_se_tait(self, salons):
        now = maintenant()
        await salons.insert_one(
            {
                "_id": "s1",
                "products_announced_at": now
                - timedelta(hours=FENETRE_NOUVEAUTES_H, seconds=-1),
            }
        )
        assert await revendiquer(salons, "s1", now) is False

    async def test_apres_la_fenetre_un_nouveau_produit_repart(self, salons):
        now = maintenant()
        await salons.insert_one(
            {
                "_id": "s1",
                "products_announced_at": now
                - timedelta(hours=FENETRE_NOUVEAUTES_H, seconds=1),
            }
        )
        assert await revendiquer(salons, "s1", now) is True

    async def test_une_marque_dans_le_futur_fait_se_taire(self, salons):
        """Horloge remise à l'heure, donnée recopiée : en cas de doute, se
        taire coûte moins cher que d'inonder."""
        now = maintenant()
        await salons.insert_one(
            {"_id": "s1", "products_announced_at": now + timedelta(hours=1)}
        )
        assert await revendiquer(salons, "s1", now) is False

    async def test_dix_produits_d_affilee_ne_font_qu_une_annonce(self, salons):
        """Le cas qui motive toute la fenêtre, joué sur un vrai serveur."""
        await salons.insert_one({"_id": "s1"})
        instant = maintenant()

        passages = []
        for minute in range(0, 50, 5):
            passages.append(
                await revendiquer(salons, "s1", instant + timedelta(minutes=minute))
            )
        assert sum(passages) == 1


class TestPrecisionDesDates:
    """Ce que la collection factice ne pouvait ni confirmer ni infirmer.

    Mongo stocke les dates à la milliseconde, Python les fabrique à la
    microseconde : la marque relue ne vaut pas celle qu'on a écrite. On en a
    d'abord conclu que le filtre de libération ne retrouverait jamais rien.
    C'était faux, et seul un vrai serveur pouvait le dire : le pilote encode
    aussi la valeur cherchée, donc elle est tronquée de la même façon et les
    deux se retrouvent.

    Ce qui reste vrai, et que ces tests fixent : une comparaison faite en
    Python entre les deux dates échoue. Tronquer à l'écriture évite d'avoir à
    s'en souvenir.
    """

    async def test_une_date_tronquee_se_relit_a_l_identique(self, salons):
        now = maintenant()
        await salons.insert_one({"_id": "s1", "products_announced_at": now})

        doc = await salons.find_one({"_id": "s1"})
        assert doc["products_announced_at"] == now

    async def test_une_date_non_tronquee_ne_se_relit_pas_a_l_identique(self, salons):
        """Le piège lui-même, figé : s'il disparaissait, la troncature
        deviendrait inutile et il faudrait le savoir."""
        précise = datetime.now(timezone.utc).replace(microsecond=627325)
        await salons.insert_one({"_id": "s1", "products_announced_at": précise})

        doc = await salons.find_one({"_id": "s1"})
        assert doc["products_announced_at"] != précise

    async def test_un_filtre_retrouve_meme_une_date_non_tronquee(self, salons):
        """La correction de notre propre erreur d'analyse.

        On avait conclu que la libération ne retrouverait jamais sa marque.
        Non : le pilote encode la valeur cherchée comme il a encodé la valeur
        écrite, donc les deux sont tronquées pareil. Figé ici pour qu'on ne
        refasse pas le raisonnement à l'envers.
        """
        précise = datetime.now(timezone.utc).replace(microsecond=627325)
        await salons.insert_one({"_id": "s1", "products_announced_at": précise})

        resultat = await salons.update_one(
            filtre_liberation_nouveaute("s1", précise),
            {"$set": {"products_announced_at": None}},
        )
        assert resultat.matched_count == 1

    async def test_la_liberation_retrouve_la_marque_posee(self, salons):
        """Le scénario complet : revendiquer, échouer, rendre la marque."""
        await salons.insert_one({"_id": "s1", "name": "Rania Beauty"})
        now = maintenant()

        assert await revendiquer(salons, "s1", now) is True

        resultat = await salons.update_one(
            filtre_liberation_nouveaute("s1", now),
            {"$set": {"products_announced_at": None}},
        )
        assert resultat.matched_count == 1, "la marque posée n'a pas été retrouvée"

        doc = await salons.find_one({"_id": "s1"})
        assert doc["products_announced_at"] is None

    async def test_apres_liberation_le_produit_suivant_repart(self, salons):
        await salons.insert_one({"_id": "s1"})
        now = maintenant()

        await revendiquer(salons, "s1", now)
        await salons.update_one(
            filtre_liberation_nouveaute("s1", now),
            {"$set": {"products_announced_at": None}},
        )
        assert await revendiquer(salons, "s1", now + timedelta(minutes=1)) is True

    async def test_la_liberation_ne_touche_pas_la_marque_d_un_autre(self, salons):
        """Un envoi concurrent a revendiqué entre-temps : sa marque doit
        rester, sinon la libération rouvrirait la porte au doublon."""
        await salons.insert_one({"_id": "s1"})
        notre_marque = maintenant()
        await revendiquer(salons, "s1", notre_marque)

        celle_d_un_autre = notre_marque + timedelta(minutes=5)
        await salons.update_one(
            {"_id": "s1"}, {"$set": {"products_announced_at": celle_d_un_autre}}
        )

        resultat = await salons.update_one(
            filtre_liberation_nouveaute("s1", notre_marque),
            {"$set": {"products_announced_at": None}},
        )
        assert resultat.matched_count == 0

        doc = await salons.find_one({"_id": "s1"})
        assert doc["products_announced_at"] == celle_d_un_autre


class TestGardeFou:
    """La fixture refuse une cible distante. C'est ce qui rend ces tests sûrs
    à lancer : ils créent et suppriment des bases."""

    def test_une_uri_atlas_serait_refusee(self):
        from app.core.environnement import uri_mongo_locale

        assert uri_mongo_locale("mongodb+srv://cluster0.exemple.mongodb.net") is False
        assert uri_mongo_locale("mongodb://u:p@exemple.com:27017") is False

    def test_une_uri_locale_passe(self):
        from app.core.environnement import uri_mongo_locale

        assert uri_mongo_locale("mongodb://localhost:27017") is True
        assert uri_mongo_locale("mongodb://127.0.0.1:27017") is True


class TestFiletDuCron:
    """Le rattrapage, joué contre un vrai serveur.

    Une tâche de fond ne survit pas à l'arrêt du processus : un déploiement,
    un manque de mémoire, une instance gratuite qui s'endort, et l'annonce
    disparaît sans laisser de trace. Le cron repose la question toutes les
    cinq minutes, en cherchant dans la collection des produits — qui lui sert
    de liste d'attente sans en être une.
    """

    async def produits_de(self, base, *ages_minutes):
        """Insère un produit par âge donné, et rend la collection."""
        produits = base["products"]
        now = maintenant()
        await produits.insert_many(
            [
                {
                    "_id": f"p{i}",
                    "salon_id": "s1",
                    "name": f"Produit {i}",
                    "created_at": now - timedelta(minutes=age),
                }
                for i, age in enumerate(ages_minutes)
            ]
        )
        return produits, now

    async def test_un_produit_oublie_est_retrouve(self, base):
        """Le cas qui motive le filet : la tâche de fond n'est jamais passée."""
        produits, now = await self.produits_de(base, 10)

        trouves = await produits.find(filtre_nouveautes_en_attente(now)).to_list(None)
        assert [d["_id"] for d in trouves] == ["p0"]

    async def test_un_produit_tout_juste_cree_est_laisse_a_la_tache_de_fond(
        self, base
    ):
        """Le doubler en plein vol enverrait deux annonces."""
        produits, now = await self.produits_de(base, 0)

        trouves = await produits.find(filtre_nouveautes_en_attente(now)).to_list(None)
        assert trouves == []

    async def test_un_produit_trop_ancien_n_est_plus_une_nouveaute(self, base):
        produits, now = await self.produits_de(
            base, HORIZON_RATTRAPAGE_H * 60 + 30
        )

        trouves = await produits.find(filtre_nouveautes_en_attente(now)).to_list(None)
        assert trouves == []

    async def test_les_deux_bornes_ensemble(self, base):
        """Trop récent, bon, trop vieux — un seul doit sortir."""
        produits, now = await self.produits_de(
            base,
            GRACE_RATTRAPAGE_MIN - 1,
            30,
            HORIZON_RATTRAPAGE_H * 60 + 1,
        )

        trouves = await produits.find(filtre_nouveautes_en_attente(now)).to_list(None)
        assert [d["_id"] for d in trouves] == ["p1"]

    async def test_le_filet_ne_double_pas_ce_qui_est_deja_annonce(self, base, salons):
        """Le cron trouve bien le produit, mais la revendication lui refuse le
        droit d'envoyer : c'est elle qui porte la fenêtre anti-spam, et elle
        seule décide."""
        produits, now = await self.produits_de(base, 10)
        await salons.insert_one({"_id": "s1", "products_announced_at": now})

        trouves = await produits.find(filtre_nouveautes_en_attente(now)).to_list(None)
        assert trouves, "le produit doit bien être candidat"
        assert await revendiquer(salons, "s1", now) is False

    async def test_apres_une_tache_perdue_le_filet_reprend_la_main(
        self, base, salons
    ):
        """Le scénario complet : le salon n'a jamais été marqué, le produit est
        dans la fenêtre, le cron revendique et envoie."""
        produits, now = await self.produits_de(base, 10)
        await salons.insert_one({"_id": "s1", "name": "Rania Beauty"})

        trouves = await produits.find(filtre_nouveautes_en_attente(now)).to_list(None)
        assert trouves
        assert await revendiquer(salons, "s1", now) is True

        # Et le passage suivant, cinq minutes plus tard, ne redouble pas.
        assert await revendiquer(salons, "s1", now + timedelta(minutes=5)) is False
