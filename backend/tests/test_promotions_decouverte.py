"""Trouver les promotions sans savoir où chercher (§3.10).

Pour savoir quel salon faisait une remise, il fallait ouvrir chaque fiche une
par une — autrement dit deviner d'abord. Deux surfaces répondent maintenant :
`GET /promotions/live`, qui liste les remises en cours tous salons confondus,
et le drapeau `has_promotions` de la carte de salon.

Ces tests portent sur ce qui se vérifie sans base : le câblage des routes — un
segment fixe placé après un segment libre se fait avaler, et l'erreur ne se
voit qu'en production — et la forme des réponses.
"""
import pytest
from fastapi.routing import APIRoute

from app.api.v1 import promotions
from app.main import app
from app.schemas.salon import SalonCard


@pytest.fixture(scope="module")
def chemins() -> dict:
    """Ce que le serveur expose réellement, tel que l'app le verra."""
    return app.openapi()["paths"]


def route_de(chemin: str, methode: str = "GET") -> APIRoute:
    """La route déclarée sur le routeur des promotions."""
    for r in promotions.router.routes:
        if isinstance(r, APIRoute) and r.path == chemin and methode in r.methods:
            return r
    raise AssertionError(f"aucune route {methode} {chemin!r}")


class TestCablage:
    def test_la_route_des_promotions_en_cours_est_exposee(self, chemins):
        assert "get" in chemins["/api/v1/promotions/live"]

    def test_elle_mene_bien_a_la_bonne_fonction(self):
        assert route_de("/live").endpoint is promotions.live_promotions

    def test_un_segment_libre_ne_l_avale_pas(self):
        """FastAPI résout dans l'ordre de déclaration : un `/{promotion_id}`
        déclaré avant prendrait « live » pour un identifiant, et la découverte
        renverrait une erreur de validation au lieu d'une liste."""
        ordre = [
            r.path
            for r in promotions.router.routes
            if isinstance(r, APIRoute) and "GET" in r.methods
        ]
        avant = ordre[: ordre.index("/live")]
        assert not [c for c in avant if "{" in c], avant

    def test_elle_n_exige_aucun_salon(self, chemins):
        """C'est tout l'intérêt : on cherche justement lequel."""
        params = chemins["/api/v1/promotions/live"]["get"].get("parameters", [])
        assert [p["name"] for p in params if p.get("required")] == []

    def test_elle_ne_demande_pas_d_etre_connecte(self):
        """Un visiteur sans compte est exactement celui qu'une promotion doit
        convaincre ; la route voisine, elle, identifie le lecteur pour savoir
        si c'est le gérant."""
        assert route_de("/live").dependant.dependencies == []
        assert route_de("").dependant.dependencies != []

    def test_le_rayon_de_recherche_est_borne(self, chemins):
        """Sans borne, un `max_km` arbitraire ramènerait toute la base."""
        params = {
            p["name"]: p["schema"]
            for p in chemins["/api/v1/promotions/live"]["get"]["parameters"]
        }
        assert params["max_km"]["maximum"] == 200
        assert params["limit"]["maximum"] == 100


class TestCarteDeSalon:
    def carte(self, **extra) -> SalonCard:
        return SalonCard(
            id="1",
            name="Rania Beauty Lounge",
            type="femme",
            address="",
            city="Tunis",
            lat=36.8,
            lng=10.1,
            photos=[],
            rating_avg=5.0,
            rating_count=4,
            status="open",
            is_open_now=True,
            **extra,
        )

    def test_la_carte_porte_le_drapeau_des_promotions(self):
        assert self.carte(has_promotions=True).has_promotions is True

    def test_sans_promotion_le_drapeau_est_faux_par_defaut(self):
        """Un salon antérieur au champ ne doit pas s'annoncer en promotion :
        un badge qui ment use la confiance plus vite qu'il ne fait venir."""
        assert self.carte().has_promotions is False


class TestPhotoDeLArticle:
    def test_un_article_sans_photo_ne_ment_pas(self):
        class Sans:
            photos: list = []

        assert promotions._photo_de(Sans()) is None

    def test_une_prestation_n_a_pas_de_photos_du_tout(self):
        """Les services n'ont pas ce champ : l'absence ne doit pas lever."""

        class Service:
            name = "Dégradé"

        assert promotions._photo_de(Service()) is None

    def test_un_produit_illustre_rend_sa_premiere_photo(self):
        class Avec:
            photos = ["/media/a.jpg", "/media/b.jpg"]

        assert promotions._photo_de(Avec()) == "/media/a.jpg"
