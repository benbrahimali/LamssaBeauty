"""Deux envoyeurs, une seule annonce (§3.9, §3.10).

Une annonce de promotion peut partir de deux endroits : la tâche de fond
lancée par la création, et le passage du cron. Le cron se protège de lui-même
par un verrou Redis, mais ce verrou ne couvre pas la route — et la tâche de
fond tient un objet chargé *avant* le passage du cron, dont le `announced_at`
en mémoire vaut encore `None`.

C'est le bug que ces tests fixent : le droit d'envoyer s'obtient en posant la
marque, jamais en la lisant. Reproduit avant correction — deux clients
recevaient l'annonce une seconde fois.
"""
from datetime import datetime, timedelta, timezone

import pytest

from app.services.annonce_service import (
    FENETRE_NOUVEAUTES_H,
    filtre_annonce_nouveaute,
    filtre_annonce_promotion,
    filtre_liberation_nouveaute,
    liberer_la_marque,
)
from app.workers import tasks

MAINTENANT = datetime(2027, 1, 1, 12, tzinfo=timezone.utc)


class CollectionFactice:
    """Juste assez de Mongo pour `find_one_and_update`, et observable.

    Reproduit ce qui compte ici : l'opération est atomique, et elle ne rend un
    document que si le filtre correspondait *avant* la modification.
    """

    def __init__(self, documents: dict):
        self.documents = documents
        self.appels: list[dict] = []

    async def find_one_and_update(self, filtre, maj):
        self.appels.append(filtre)
        doc = self.documents.get(filtre["_id"])
        if doc is None or not self._correspond(doc, filtre):
            return None
        avant = dict(doc)
        doc.update(maj["$set"])
        return avant

    @staticmethod
    def _correspond(doc: dict, filtre: dict) -> bool:
        for champ, attendu in filtre.items():
            if champ == "_id":
                continue
            if champ == "$or":
                if not any(
                    CollectionFactice._correspond(doc, clause) for clause in attendu
                ):
                    return False
                continue
            valeur = doc.get(champ)
            if isinstance(attendu, dict):
                if "$lte" in attendu and not (
                    valeur is not None and valeur <= attendu["$lte"]
                ):
                    return False
            elif valeur != attendu:
                return False
        return True


class PromoFactice:
    def __init__(self, announced_at=None):
        self.id = "p1"
        self.salon_id = "s1"
        self.target = type("T", (), {"value": "product"})()
        self.target_id = "a1"
        self.announce = True
        self.active = True
        self.announced_at = announced_at
        self.discount_pct = 20.0
        self.promo_price = None
        self.starts_at = MAINTENANT - timedelta(hours=1)
        self.ends_at = MAINTENANT + timedelta(hours=1)


@pytest.fixture
def annonce_isolee(monkeypatch):
    """Branche l'annonce sur une base factice et recueille les envois."""
    import app.models.documents as documents
    import app.services.promotion_service as promotion_service

    envois: list = []
    collection = CollectionFactice({"p1": {"_id": "p1", "announced_at": None}})

    async def faux_notify(user_id, type_, titre, corps, data):
        envois.append(user_id)

    async def faux_article(_promo):
        return type("A", (), {"name": "Baume", "price": 100.0})()

    async def faux_salon(_id):
        return type("S", (), {"name": "Rania Beauty", "id": "s1"})()

    async def fausse_audience(_salon_id):
        return ["c1", "c2"]

    monkeypatch.setattr(tasks, "notify", faux_notify)
    monkeypatch.setattr(tasks, "_article_of", faux_article)
    monkeypatch.setattr(
        documents.Promotion, "get_pymongo_collection", classmethod(lambda cls: collection)
    )
    monkeypatch.setattr(documents.Salon, "get", staticmethod(faux_salon))
    monkeypatch.setattr(promotion_service, "promo_audience", fausse_audience)
    return envois, collection


class TestPromotionAnnonceeUneSeuleFois:
    @pytest.mark.asyncio
    async def test_une_promotion_neuve_est_annoncee(self, annonce_isolee):
        envois, _ = annonce_isolee
        assert await tasks.announce_promotion(PromoFactice()) is True
        assert envois == ["c1", "c2"]

    @pytest.mark.asyncio
    async def test_un_objet_perime_ne_reannonce_pas(self, annonce_isolee):
        """Le cas reproduit : le cron a déjà annoncé, la tâche de fond de la
        route tient encore un objet dont `announced_at` vaut None en mémoire.

        Avant correction, les deux clients recevaient l'annonce deux fois.
        """
        envois, collection = annonce_isolee
        collection.documents["p1"]["announced_at"] = MAINTENANT  # le cron est passé

        perime = PromoFactice(announced_at=None)  # l'objet de la tâche de fond
        assert await tasks.announce_promotion(perime) is False
        assert envois == []

    @pytest.mark.asyncio
    async def test_deux_envoyeurs_simultanes_n_en_font_qu_un(self, annonce_isolee):
        """Les deux partent du même état, comme deux requêtes qui se croisent."""
        envois, _ = annonce_isolee
        premier = PromoFactice()
        second = PromoFactice()

        resultats = [
            await tasks.announce_promotion(premier),
            await tasks.announce_promotion(second),
        ]
        assert resultats == [True, False]
        assert envois == ["c1", "c2"]

    @pytest.mark.asyncio
    async def test_une_promotion_pas_encore_commencee_n_ecrit_rien(
        self, annonce_isolee
    ):
        """Le tri en mémoire passe avant : inutile d'écrire en base pour une
        remise de la semaine prochaine."""
        envois, collection = annonce_isolee
        future = PromoFactice()
        future.starts_at = MAINTENANT + timedelta(days=7)
        future.ends_at = MAINTENANT + timedelta(days=9)

        assert await tasks.announce_promotion(future) is False
        assert collection.appels == []
        assert envois == []

    @pytest.mark.asyncio
    async def test_l_objet_en_memoire_est_remis_d_accord_avec_la_base(
        self, annonce_isolee
    ):
        """Le cron réutilise l'objet dans sa boucle : le laisser croire qu'il
        n'est pas annoncé rouvrirait la porte au doublon."""
        _, _ = annonce_isolee
        promo = PromoFactice()
        await tasks.announce_promotion(promo)
        assert promo.announced_at is not None

    @pytest.mark.asyncio
    async def test_un_article_supprime_garde_la_marque(self, annonce_isolee, monkeypatch):
        """Plus rien à annoncer, mais la promotion ne doit pas être réexaminée
        à chaque passage du cron."""
        envois, collection = annonce_isolee

        async def plus_d_article(_promo):
            return None

        monkeypatch.setattr(tasks, "_article_of", plus_d_article)
        assert await tasks.announce_promotion(PromoFactice()) is False
        assert collection.documents["p1"]["announced_at"] is not None
        assert envois == []


class TestFiltres:
    def test_le_filtre_de_promotion_exige_une_marque_absente(self):
        assert filtre_annonce_promotion("p1") == {"_id": "p1", "announced_at": None}

    def test_un_salon_jamais_annonce_correspond(self):
        """Les sept salons existants n'ont pas le champ : en Mongo,
        `{champ: None}` couvre aussi le document où il est absent."""
        filtre = filtre_annonce_nouveaute("s1", MAINTENANT)
        assert {"products_announced_at": None} in filtre["$or"]

    def test_un_salon_annonce_il_y_a_longtemps_correspond(self):
        filtre = filtre_annonce_nouveaute("s1", MAINTENANT)
        limite = [c for c in filtre["$or"] if "$lte" in str(c)][0]
        assert limite["products_announced_at"]["$lte"] == MAINTENANT - timedelta(
            hours=FENETRE_NOUVEAUTES_H
        )

    def test_la_fenetre_du_filtre_suit_celle_de_la_regle(self):
        """Deux valeurs qui divergeraient feraient dire à la base autre chose
        qu'à la règle écrite à côté."""
        filtre = filtre_annonce_nouveaute("s1", MAINTENANT, fenetre_h=1)
        limite = [c for c in filtre["$or"] if "$lte" in str(c)][0]
        assert limite["products_announced_at"]["$lte"] == MAINTENANT - timedelta(hours=1)

    def test_la_liberation_ne_vise_que_notre_propre_marque(self):
        """Sans ce garde-fou, rendre la marque écraserait celle qu'un autre
        envoi aurait posée entre-temps."""
        assert filtre_liberation_nouveaute("s1", MAINTENANT) == {
            "_id": "s1",
            "products_announced_at": MAINTENANT,
        }


class TestLiberationApresEchec:
    def test_un_echec_sans_aucun_envoi_rend_la_marque(self):
        """Sinon une panne réseau ferait perdre l'annonce six heures, sans
        rien pour la rattraper — le cron n'annonce pas les nouveautés."""
        assert liberer_la_marque(0) is True

    def test_un_echec_apres_un_envoi_garde_la_marque(self):
        """Rendre la marque re-notifierait ceux qui ont déjà reçu l'annonce."""
        assert liberer_la_marque(1) is False
        assert liberer_la_marque(250) is False


class CollectionSalons(CollectionFactice):
    """La même, plus le `update_one` de la libération."""

    def __init__(self, documents: dict):
        super().__init__(documents)
        self.liberations: list[dict] = []

    async def update_one(self, filtre, maj):
        self.liberations.append(filtre)
        doc = self.documents.get(filtre["_id"])
        if doc is not None and self._correspond(doc, filtre):
            doc.update(maj["$set"])


@pytest.fixture
def nouveaute_isolee(monkeypatch):
    """Branche l'annonce de nouveauté sur une base factice."""
    import app.api.v1.products as produits
    import app.services.promotion_service as promotion_service

    envois: list = []
    # Un salon tel que les sept existants : le champ n'est pas là du tout.
    collection = CollectionSalons({"s1": {"_id": "s1", "name": "Rania Beauty"}})

    async def faux_notify(user_id, type_, titre, corps, data):
        envois.append(user_id)

    async def fausse_audience(_salon_id):
        return ["c1", "c2", "c3"]

    monkeypatch.setattr(produits, "notify", faux_notify)
    monkeypatch.setattr(
        produits.Salon, "get_pymongo_collection", classmethod(lambda cls: collection)
    )
    monkeypatch.setattr(promotion_service, "promo_audience", fausse_audience)
    return produits, envois, collection


def produit(nom: str = "Shampoing argan", prix: float = 25.0):
    return type("P", (), {"id": "prod1", "name": nom, "price": prix})()


class TestNouveauteAnnonceeUneSeuleFois:
    @pytest.mark.asyncio
    async def test_un_salon_sans_le_champ_est_bien_annonce(self, nouveaute_isolee):
        """Le cas des sept salons déjà en base : le champ est absent, pas nul.
        Mongo fait correspondre `{champ: None}` à un champ absent."""
        produits, envois, collection = nouveaute_isolee
        await produits._annoncer_nouveaute("s1", "Rania Beauty", produit())
        assert envois == ["c1", "c2", "c3"]
        assert collection.documents["s1"]["products_announced_at"] is not None

    @pytest.mark.asyncio
    async def test_dix_produits_d_affilee_ne_font_qu_une_annonce(
        self, nouveaute_isolee
    ):
        """Le cas qui motive toute la fenêtre : un réassort complet saisi
        d'une traite, dix tâches de fond qui se suivent."""
        produits, envois, _ = nouveaute_isolee
        for i in range(10):
            await produits._annoncer_nouveaute("s1", "Rania Beauty", produit(f"p{i}"))
        assert envois == ["c1", "c2", "c3"]

    @pytest.mark.asyncio
    async def test_un_salon_annonce_recemment_se_tait(self, nouveaute_isolee):
        produits, envois, collection = nouveaute_isolee
        collection.documents["s1"]["products_announced_at"] = datetime.now(
            timezone.utc
        )
        await produits._annoncer_nouveaute("s1", "Rania Beauty", produit())
        assert envois == []

    @pytest.mark.asyncio
    async def test_apres_la_fenetre_un_nouveau_produit_repart(self, nouveaute_isolee):
        produits, envois, collection = nouveaute_isolee
        collection.documents["s1"]["products_announced_at"] = datetime.now(
            timezone.utc
        ) - timedelta(hours=FENETRE_NOUVEAUTES_H + 1)
        await produits._annoncer_nouveaute("s1", "Rania Beauty", produit())
        assert envois == ["c1", "c2", "c3"]

    @pytest.mark.asyncio
    async def test_la_marque_est_posee_avant_le_premier_envoi(
        self, nouveaute_isolee, monkeypatch
    ):
        """Sinon une seconde tâche, lancée pendant que la première envoie,
        lirait encore « pas annoncé » et enverrait à son tour."""
        import app.services.promotion_service as promotion_service

        produits, _, collection = nouveaute_isolee
        vues: list = []

        async def audience_qui_observe(_salon_id):
            vues.append(collection.documents["s1"].get("products_announced_at"))
            return ["c1"]

        monkeypatch.setattr(
            promotion_service, "promo_audience", audience_qui_observe
        )
        await produits._annoncer_nouveaute("s1", "Rania Beauty", produit())

        assert len(vues) == 1
        assert vues[0] is not None, "la marque n'était pas encore posée"



class TestNouveauteQuandLEnvoiEchoue:
    @pytest.mark.asyncio
    async def test_un_echec_total_rend_la_marque(self, nouveaute_isolee, monkeypatch):
        """Aucun cron ne rattrape les nouveautés : sans cela, une coupure
        réseau ferait perdre l'annonce six heures, en silence."""
        produits, envois, collection = nouveaute_isolee

        async def notify_en_panne(*_a, **_k):
            raise RuntimeError("FCM injoignable")

        monkeypatch.setattr(produits, "notify", notify_en_panne)
        await produits._annoncer_nouveaute("s1", "Rania Beauty", produit())

        assert envois == []
        # La marque est revenue à ce qu'elle était : le champ était absent.
        assert collection.documents["s1"]["products_announced_at"] is None
        assert collection.liberations, "la marque aurait dû être rendue"

    @pytest.mark.asyncio
    async def test_apres_un_echec_total_le_produit_suivant_reessaie(
        self, nouveaute_isolee, monkeypatch
    ):
        produits, envois, _ = nouveaute_isolee
        panne = {"active": True}
        vrai_notify = produits.notify

        async def notify_intermittent(*a, **k):
            if panne["active"]:
                raise RuntimeError("FCM injoignable")
            await vrai_notify(*a, **k)

        monkeypatch.setattr(produits, "notify", notify_intermittent)
        await produits._annoncer_nouveaute("s1", "Rania Beauty", produit("a"))
        assert envois == []

        panne["active"] = False
        await produits._annoncer_nouveaute("s1", "Rania Beauty", produit("b"))
        assert envois == ["c1", "c2", "c3"]

    @pytest.mark.asyncio
    async def test_un_echec_en_cours_de_route_garde_la_marque(
        self, nouveaute_isolee, monkeypatch
    ):
        """Rendre la marque re-notifierait ceux qui ont déjà reçu l'annonce."""
        produits, envois, collection = nouveaute_isolee

        async def notify_qui_lache(user_id, *a, **k):
            if user_id == "c3":
                raise RuntimeError("token mort")
            envois.append(user_id)

        monkeypatch.setattr(produits, "notify", notify_qui_lache)
        await produits._annoncer_nouveaute("s1", "Rania Beauty", produit())

        assert envois == ["c1", "c2"]
        assert collection.documents["s1"]["products_announced_at"] is not None
        assert collection.liberations == []

    @pytest.mark.asyncio
    async def test_une_liberation_ne_touche_pas_la_marque_d_un_autre(
        self, nouveaute_isolee, monkeypatch
    ):
        """Un autre envoi a revendiqué entre-temps : sa marque doit rester."""
        produits, _, collection = nouveaute_isolee
        plus_tard = datetime.now(timezone.utc) + timedelta(minutes=5)

        async def notify_qui_echoue_puis_vole_la_marque(*_a, **_k):
            collection.documents["s1"]["products_announced_at"] = plus_tard
            raise RuntimeError("FCM injoignable")

        monkeypatch.setattr(produits, "notify", notify_qui_echoue_puis_vole_la_marque)
        await produits._annoncer_nouveaute("s1", "Rania Beauty", produit())

        assert collection.documents["s1"]["products_announced_at"] == plus_tard


class TestLeCronNeTouchePasAuxNouveautes:
    """Le cron passe toutes les cinq minutes. S'il annonçait aussi les
    nouveautés, chaque passage rouvrirait la question pour tous les salons —
    et la moindre erreur de fenêtre deviendrait un envoi en boucle.

    La séparation est volontaire : les promotions ont une heure de départ que
    seul un passage régulier peut voir venir ; une nouveauté, elle, n'existe
    qu'au moment où le gérant l'enregistre.
    """

    def test_la_boucle_du_cron_ignore_les_produits(self):
        import inspect

        from app.api.v1 import internal

        source = inspect.getsource(internal.run_cron)
        assert "nouveaute" not in source
        assert "NEW_PRODUCT" not in source

    def test_aucune_tache_de_fond_n_annonce_de_produit(self):
        import inspect

        source = inspect.getsource(tasks)
        assert "NEW_PRODUCT" not in source
        assert "nouveaute" not in source

    @pytest.mark.asyncio
    async def test_le_verrou_redis_du_cron_est_toujours_la(self):
        """Il empêche deux passages simultanés de se marcher dessus. La
        revendication atomique le double maintenant, mais l'enlever ferait
        aussi repartir les rappels de rendez-vous en double."""
        import inspect

        from app.api.v1 import internal

        source = inspect.getsource(internal.run_cron)
        assert "cron:verrou" in source
        assert "nx=True" in source


class TestPrecisionDesDates:
    """MongoDB stocke les dates à la milliseconde, Python les fabrique à la
    microseconde : la date relue ne vaut pas celle qu'on a écrite.

    Un filtre Mongo n'en souffre pas — le pilote tronque aussi la valeur
    cherchée, ce que `tests/integration/test_annonce_mongo.py` établit contre
    un vrai serveur. Ce qui casserait, c'est une comparaison faite en Python
    entre les deux. Tronquer à l'écriture évite d'avoir à s'en souvenir.
    """

    def test_la_troncature_survit_a_un_aller_retour_bson(self):
        import bson
        from bson.codec_options import CodecOptions

        from app.core.timeutils import tronque_ms, utcnow

        # Le client de l'app lit les dates en UTC conscient du fuseau.
        options = CodecOptions(tz_aware=True, tzinfo=timezone.utc)

        def aller_retour(valeur):
            return bson.BSON.encode({"d": valeur}).decode(codec_options=options)["d"]

        brute = utcnow()
        assert aller_retour(brute) != brute, "le piège a disparu, ce test ne sert plus"

        tronquee = tronque_ms(brute)
        assert aller_retour(tronquee) == tronquee

    def test_la_troncature_ne_deplace_pas_la_date(self):
        from app.core.timeutils import tronque_ms

        précise = datetime(2027, 1, 1, 12, 0, 0, 627325, tzinfo=timezone.utc)
        assert tronque_ms(précise) == datetime(
            2027, 1, 1, 12, 0, 0, 627000, tzinfo=timezone.utc
        )

    def test_une_date_deja_ronde_ne_bouge_pas(self):
        from app.core.timeutils import tronque_ms

        assert tronque_ms(MAINTENANT) == MAINTENANT

    def test_le_fuseau_est_conservé(self):
        """Perdre le fuseau ferait comparer un UTC à une heure locale."""
        from app.core.timeutils import tronque_ms

        assert tronque_ms(MAINTENANT).tzinfo == timezone.utc

    @pytest.mark.asyncio
    async def test_la_marque_posee_est_tronquee(self, nouveaute_isolee):
        """La preuve au point d'écriture : si elle ne l'était pas, le filtre
        de libération ne la retrouverait pas."""
        produits, _, collection = nouveaute_isolee
        await produits._annoncer_nouveaute("s1", "Rania Beauty", produit())
        marque = collection.documents["s1"]["products_announced_at"]
        assert marque.microsecond % 1000 == 0
