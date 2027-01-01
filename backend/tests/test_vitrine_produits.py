"""La vitrine des rayons : ce qu'elle montre, et surtout ce qu'elle cache (§3.9).

Les règles décidées avec le gérant : seulement l'actif et le disponible, des
salons visibles, les remises dans leur propre section, et jamais un article
deux fois. Chacune tient ici dans une fonction pure — un filtre se relit, une
requête mal formée ne se voit qu'en production.
"""
from datetime import datetime, timedelta, timezone

import pytest
from beanie import PydanticObjectId

from app.services.vitrine_service import (
    LIMITE_DEFAUT,
    LIMITE_MAX,
    MAX_SALONS_VITRINE,
    curseur_decode,
    curseur_encode,
    filtre_produits_vitrine,
    page_et_suite,
)

MAINTENANT = datetime(2027, 1, 1, 12, tzinfo=timezone.utc)
"""Repère figé, réservé aux fonctions pures à qui l'on passe la date.

Rien ici ne lit l'horloge réelle : aucune de ces fonctions ne la consulte.
"""

S1 = PydanticObjectId()
S2 = PydanticObjectId()
P1 = PydanticObjectId()
P2 = PydanticObjectId()


class TestCeQueLaVitrineMontre:
    def test_elle_se_limite_aux_salons_donnes(self):
        filtre = filtre_produits_vitrine([S1, S2])
        assert filtre["salon_id"] == {"$in": [S1, S2]}

    def test_un_produit_retire_de_la_vente_n_y_est_pas(self):
        assert filtre_produits_vitrine([S1])["active"] is True

    def test_un_produit_epuise_n_y_est_pas(self):
        """Règle 2 : la rupture sort de la vitrine.

        Envoyer quelqu'un chercher ce qui n'est plus au rayon coûte plus cher
        qu'une carte en moins.
        """
        assert filtre_produits_vitrine([S1])["stock"] == {"$gt": 0}

    def test_le_stock_bas_reste_visible(self):
        """Seule la rupture exclut. Un dernier flacon se vend encore — et
        c'est même ce qu'on veut écouler."""
        filtre = filtre_produits_vitrine([S1])
        assert filtre["stock"]["$gt"] == 0  # pas `$gte` d'un seuil

    def test_sans_exclusion_aucune_clause_inutile(self):
        """Un `$nin` vide ferait travailler MongoDB pour rien."""
        assert "_id" not in filtre_produits_vitrine([S1])

    def test_sans_curseur_la_premiere_page_ne_porte_pas_de_borne(self):
        assert "$or" not in filtre_produits_vitrine([S1])


class TestJamaisDeuxFois:
    """Règle 6 : un produit remisé appartient à la section des remises."""

    def test_les_produits_en_promotion_sont_ecartes(self):
        filtre = filtre_produits_vitrine([S1], exclus=[P1, P2])
        assert filtre["_id"] == {"$nin": [P1, P2]}

    def test_l_exclusion_vit_dans_la_requete_pas_apres(self):
        """C'est ce qui garde une page pleine.

        Filtrer après coup renverrait des pages à moitié vides, et un curseur
        qui ne sait plus où reprendre : la page suivante repartirait du
        dernier article *rendu*, en sautant ceux qu'on vient d'écarter.
        """
        filtre = filtre_produits_vitrine([S1], exclus=[P1])
        assert "_id" in filtre  # la base fait le tri, pas Python


class TestLaPaginationNeSauteRien:
    def test_le_curseur_fait_l_aller_retour(self):
        brut = curseur_encode(MAINTENANT, P1)
        assert curseur_decode(brut) == (MAINTENANT, P1)

    def test_il_porte_la_date_et_l_identifiant(self):
        """Composite, et pas seulement daté.

        BSON tronque les dates à la milliseconde : un gérant qui ajoute dix
        produits d'affilée en crée plusieurs dans la même. Sur la seule date,
        ces articles-là seraient sautés ou répétés selon le sens de la
        comparaison.
        """
        brut = curseur_encode(MAINTENANT, P1)
        assert str(P1) in brut and MAINTENANT.isoformat() in brut

    def test_la_reprise_suit_exactement_le_tri(self):
        filtre = filtre_produits_vitrine([S1], curseur=(MAINTENANT, P1))
        assert filtre["$or"] == [
            {"created_at": {"$lt": MAINTENANT}},
            {"created_at": MAINTENANT, "_id": {"$lt": P1}},
        ]

    def test_deux_produits_de_la_meme_milliseconde_sont_departages(self):
        """Le cas que le curseur composite existe pour régler."""
        filtre = filtre_produits_vitrine([S1], curseur=(MAINTENANT, P2))
        egalite = filtre["$or"][1]
        assert egalite["created_at"] == MAINTENANT
        assert egalite["_id"] == {"$lt": P2}

    @pytest.mark.parametrize(
        "brut",
        ["", None, "n'importe quoi", "|", "2027-01-01T12:00:00+00:00|",
         "|507f1f77bcf86cd799439011", "pas-une-date|507f1f77bcf86cd799439011",
         "2027-01-01T12:00:00+00:00|pas-un-id"],
    )
    def test_un_curseur_illisible_rend_none(self, brut):
        """Total plutôt que levant : c'est à la route de décider du 400.

        Le lui faire ignorer silencieusement serait pire — un client qui
        pagine en boucle recommencerait indéfiniment la première page.
        """
        assert curseur_decode(brut) is None

    def test_une_date_sans_fuseau_ne_fait_pas_tomber_la_route(self):
        """Comparer une date naïve à une date UTC lève en Python. Un curseur
        fabriqué à la main ne doit pas rendre un 500."""
        decode = curseur_decode(f"2027-01-01T12:00:00|{P1}")
        assert decode is not None
        assert decode[0] == MAINTENANT

    def test_l_element_en_trop_annonce_la_suite(self):
        page, suite = page_et_suite([1, 2, 3, 4], 3)
        assert page == [1, 2, 3] and suite is True

    def test_une_page_incomplete_termine_la_liste(self):
        page, suite = page_et_suite([1, 2], 3)
        assert page == [1, 2] and suite is False

    def test_une_page_exactement_pleine_ne_promet_pas_de_suite(self):
        """Le cas limite : `limit` éléments rendus, donc pas de `limit + 1`.
        Promettre une suite vide ferait charger une page pour rien."""
        page, suite = page_et_suite([1, 2, 3], 3)
        assert page == [1, 2, 3] and suite is False

    def test_une_vitrine_vide_ne_promet_rien(self):
        assert page_et_suite([], 20) == ([], False)


class TestLesBornes:
    def test_la_page_par_defaut_reste_legere(self):
        assert LIMITE_DEFAUT == 20

    def test_la_page_ne_depasse_pas_cinquante(self):
        """Cinquante cartes pèsent déjà une vingtaine de kilo-octets sur une
        connexion mobile tunisienne."""
        assert LIMITE_MAX == 50

    def test_le_nombre_de_salons_est_plafonne(self):
        """Sans ce plafond, un `near` à 200 km construirait un `$in` de
        plusieurs milliers d'identifiants, payé à chaque page."""
        assert MAX_SALONS_VITRINE == 100


class TestLaRouteEstDeclareeAvantLesIdentifiants:
    """`/live` doit précéder toute route `/{product_id}`.

    Sinon FastAPI lit « live » comme un identifiant de produit. On s'est déjà
    fait prendre avec `/promotions/live` ; ce test est là pour que ça ne se
    reproduise pas silencieusement.
    """

    def test_live_precede_les_routes_a_parametre(self):
        from app.api.v1 import products

        chemins = [
            getattr(r, "path", "")
            for r in products.router.routes
            if getattr(r, "path", "")
        ]
        assert "/live" in chemins, chemins
        premier_parametre = next(
            (i for i, c in enumerate(chemins) if c.startswith("/{")), len(chemins)
        )
        assert chemins.index("/live") < premier_parametre

    def test_elle_est_publiee_dans_l_openapi(self):
        from app.main import app

        assert "/api/v1/products/live" in app.openapi()["paths"]

    def test_elle_ne_demande_aucune_authentification(self):
        from app.main import app

        operation = app.openapi()["paths"]["/api/v1/products/live"]["get"]
        assert "security" not in operation

    def test_ses_bornes_sont_declarees(self):
        from app.main import app

        params = {
            p["name"]: p
            for p in app.openapi()["paths"]["/api/v1/products/live"]["get"][
                "parameters"
            ]
        }
        assert params["max_km"]["schema"]["maximum"] == 200
        assert params["limit"]["schema"]["maximum"] == LIMITE_MAX
        assert {"near", "max_km", "limit", "cursor"} <= set(params)


class TestLaRegleGeographiqueNEstEcriteQuUneFois:
    def test_les_promotions_delegent_au_service(self):
        """Deux copies finiraient par dessiner deux cercles différents pour
        le même client."""
        import inspect

        from app.api.v1 import promotions

        source = inspect.getsource(promotions._salons_visibles)
        assert "salons_visibles(" in source
        assert "$geoNear" not in source, "la règle a été recopiée"

    def test_le_service_porte_la_seule_implementation(self):
        import inspect

        from app.services import vitrine_service

        assert "$geoNear" in inspect.getsource(vitrine_service.salons_visibles)


class TestLesRemisesGardentTousLeursSalons:
    def test_la_section_des_remises_leve_le_plafond(self):
        """Elle part d'un ensemble déjà borné par ses promotions : tronquer
        ses salons lui ferait perdre des remises qu'elle affichait avant."""
        import inspect

        from app.api.v1 import promotions

        assert "limite=None" in inspect.getsource(promotions._salons_visibles)


class TestCeQuiNeDoitPasChanger:
    def test_la_fenetre_de_validite_reste_celle_des_promotions(self):
        """La vitrine écarte les produits remisés en relisant la même règle
        que l'affichage des remises : vivante = commencée et pas finie."""
        import inspect

        from app.api.v1 import products

        source = inspect.getsource(products._produits_deja_en_promotion)
        assert '"starts_at": {"$lte": maintenant}' in source
        assert '"ends_at": {"$gt": maintenant}' in source
        assert '"active": True' in source

    def test_elle_ne_regarde_que_les_produits(self):
        """Une remise sur une prestation n'a rien à exclure d'un rayon."""
        import inspect

        from app.api.v1 import products

        source = inspect.getsource(products._produits_deja_en_promotion)
        assert "PromotionTarget.PRODUCT.value" in source

    def test_une_seule_requete_pour_toutes_les_promotions(self):
        """Une par salon ferait tenir la page au nombre de salons."""
        import inspect

        from app.api.v1 import products

        source = inspect.getsource(products._produits_deja_en_promotion)
        assert source.count("await Promotion.find") == 1
        assert '"$in"' in source


class TestLeTriEtLaRepriseSontCoherents:
    def test_la_route_trie_comme_le_curseur_reprend(self):
        """Un tri et une reprise qui divergent, c'est une page qui saute des
        articles sans que personne ne s'en aperçoive."""
        import inspect

        from app.api.v1 import products

        source = inspect.getsource(products.live_products)
        assert '.sort("-created_at", "-_id")' in source

    def test_elle_demande_un_element_de_plus_que_la_page(self):
        import inspect

        from app.api.v1 import products

        assert ".limit(limit + 1)" in inspect.getsource(products.live_products)

    def test_un_curseur_illisible_vaut_un_400(self):
        import inspect

        from app.api.v1 import products

        source = inspect.getsource(products.live_products)
        assert "HTTP_400_BAD_REQUEST" in source

    def test_la_reponse_porte_le_curseur_suivant(self):
        import inspect

        from app.api.v1 import products

        source = inspect.getsource(products.live_products)
        assert '"next_cursor"' in source and '"items"' in source


class TestLeFiltreResisteAuxCasTordus:
    def test_aucun_salon_visible_donne_une_vitrine_vide(self):
        """Un client au milieu de nulle part ne voit rien — et la route le
        dit avant d'interroger les produits."""
        import inspect

        from app.api.v1 import products

        source = inspect.getsource(products.live_products)
        assert "if not salons:" in source

    def test_les_deux_bornes_cohabitent(self):
        """Exclusion et curseur portent tous deux sur `_id` : l'une au
        premier niveau, l'autre dans le `$or`. Les confondre écraserait
        silencieusement la pagination."""
        filtre = filtre_produits_vitrine(
            [S1], exclus=[P1], curseur=(MAINTENANT, P2)
        )
        assert filtre["_id"] == {"$nin": [P1]}
        assert filtre["$or"][1]["_id"] == {"$lt": P2}

    def test_un_curseur_plus_vieux_que_tout_ne_casse_rien(self):
        vieux = MAINTENANT - timedelta(days=3650)
        filtre = filtre_produits_vitrine([S1], curseur=(vieux, P1))
        assert filtre["$or"][0] == {"created_at": {"$lt": vieux}}
