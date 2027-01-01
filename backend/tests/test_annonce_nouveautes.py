"""Annonce des nouveautés du rayon aux clients du salon (§3.9).

Un gérant n'ajoute pas un produit : il en ajoute dix d'affilée, le jour où il
reçoit sa commande. Prévenir à chaque insertion enverrait dix notifications à
chacun de ses clients en cinq minutes — la façon la plus sûre de se faire
couper le son, et de perdre du même coup les rappels de rendez-vous.

Le regroupement n'est donc pas un détail de performance : c'est ce qui
distingue un rappel d'un démarchage.
"""
from datetime import datetime, timedelta, timezone

from app.services.annonce_service import (
    FENETRE_NOUVEAUTES_H,
    GRACE_RATTRAPAGE_MIN,
    HORIZON_RATTRAPAGE_H,
    MAX_SALONS_PAR_PASSAGE,
    annonce_nouveaute_due,
    filtre_nouveautes_en_attente,
    nouveaute_headline,
)

MAINTENANT = datetime(2027, 1, 1, 12, tzinfo=timezone.utc)


def il_y_a(heures: float) -> datetime:
    return MAINTENANT - timedelta(hours=heures)


class TestQuandAnnoncer:
    def test_un_salon_qui_n_a_jamais_annonce_annonce_tout_de_suite(self):
        """Le premier produit d'un salon n'attend rien : il n'y a aucun envoi
        récent à ménager."""
        assert annonce_nouveaute_due(None, MAINTENANT) is True

    def test_dix_produits_d_affilee_ne_font_qu_une_annonce(self):
        """Le cas qui motive tout le mécanisme."""
        dernier = None
        envois = 0
        for minute in range(0, 50, 5):
            instant = MAINTENANT + timedelta(minutes=minute)
            if annonce_nouveaute_due(dernier, instant):
                envois += 1
                dernier = instant
        assert envois == 1

    def test_juste_avant_la_fin_de_la_fenetre_on_se_tait(self):
        assert (
            annonce_nouveaute_due(il_y_a(FENETRE_NOUVEAUTES_H - 0.01), MAINTENANT)
            is False
        )

    def test_a_la_fin_exacte_de_la_fenetre_on_peut_repartir(self):
        """Le bord appartient à l'envoi : sinon une horloge à la seconde près
        déciderait du comportement."""
        assert (
            annonce_nouveaute_due(il_y_a(FENETRE_NOUVEAUTES_H), MAINTENANT) is True
        )

    def test_le_lendemain_un_nouveau_produit_est_bien_annonce(self):
        assert annonce_nouveaute_due(il_y_a(24), MAINTENANT) is True

    def test_la_fenetre_se_regle(self):
        """Un salon très actif pourrait mériter un autre rythme : le délai est
        un paramètre, pas une constante enfouie dans la route."""
        assert annonce_nouveaute_due(il_y_a(2), MAINTENANT, fenetre_h=1) is True
        assert annonce_nouveaute_due(il_y_a(2), MAINTENANT, fenetre_h=12) is False

    def test_une_date_dans_le_futur_fait_attendre_plutot_qu_envoyer(self):
        """Horloge remise à l'heure, donnée recopiée d'un autre salon : en cas
        de doute, se taire coûte moins cher que d'inonder."""
        assert annonce_nouveaute_due(MAINTENANT + timedelta(hours=1), MAINTENANT) is False


class TestCeQueLeClientLit:
    def test_le_nom_du_salon_est_dans_le_titre(self):
        """« Nouveau produit » sans dire où n'aide personne à décider."""
        titre, _ = nouveaute_headline("Shampoing argan", salon="Rania Beauty", prix=25)
        assert "Rania Beauty" in titre

    def test_le_prix_est_dans_le_corps(self):
        """Sans chiffre, il faut ouvrir la fiche pour savoir si ça vaut le
        détour — et la plupart ne l'ouvriront pas."""
        _, corps = nouveaute_headline("Shampoing argan", salon="Rania Beauty", prix=25)
        assert "Shampoing argan" in corps
        assert "25 DT" in corps

    def test_un_prix_rond_n_affiche_pas_de_decimales(self):
        _, corps = nouveaute_headline("Baume", salon="X", prix=40.0)
        assert "40 DT" in corps
        assert "40,00" not in corps

    def test_un_prix_a_virgule_garde_ses_centimes(self):
        _, corps = nouveaute_headline("Baume", salon="X", prix=12.5)
        assert "12,50 DT" in corps

    def test_rien_n_est_vide(self):
        titre, corps = nouveaute_headline("Baume", salon="X", prix=1)
        assert titre.strip()
        assert corps.strip()


class TestFenetreDeRattrapage:
    """Ce que le cron va chercher pour rattraper une annonce non partie.

    Une tâche de fond ne survit pas à l'arrêt du processus. Le filet est la
    collection des produits elle-même : un produit créé récemment dont le
    salon ne porte pas de marque est, par construction, un produit dont
    l'annonce n'est pas partie.
    """

    def borne(self, cle: str, **kw) -> datetime:
        return filtre_nouveautes_en_attente(MAINTENANT, **kw)["created_at"][cle]

    def test_le_cron_ne_remonte_pas_au_dela_de_l_horizon(self):
        """Au premier déploiement, sans cette borne, tout l'arrière-catalogue
        des salons existants serait annoncé comme s'il venait d'arriver."""
        assert self.borne("$gte") == MAINTENANT - timedelta(
            hours=HORIZON_RATTRAPAGE_H
        )

    def test_le_cron_laisse_sa_chance_a_la_tache_de_fond(self):
        """Sans ce délai de grâce, le cron doublerait une tâche en plein vol —
        elle n'a pas encore posé sa marque."""
        assert self.borne("$lte") == MAINTENANT - timedelta(
            minutes=GRACE_RATTRAPAGE_MIN
        )

    def test_un_produit_tout_juste_cree_est_hors_fenetre(self):
        filtre = filtre_nouveautes_en_attente(MAINTENANT)["created_at"]
        a_l_instant = MAINTENANT - timedelta(seconds=10)
        assert not (filtre["$gte"] <= a_l_instant <= filtre["$lte"])

    def test_un_produit_d_il_y_a_dix_minutes_est_dans_la_fenetre(self):
        filtre = filtre_nouveautes_en_attente(MAINTENANT)["created_at"]
        candidat = MAINTENANT - timedelta(minutes=10)
        assert filtre["$gte"] <= candidat <= filtre["$lte"]

    def test_un_produit_d_hier_est_hors_fenetre(self):
        """Annoncer « جديد » pour un produit de la veille ferait mentir le mot."""
        filtre = filtre_nouveautes_en_attente(MAINTENANT)["created_at"]
        vieux = MAINTENANT - timedelta(days=1)
        assert not (filtre["$gte"] <= vieux <= filtre["$lte"])

    def test_la_fenetre_se_regle(self):
        assert self.borne("$gte", horizon_h=6) == MAINTENANT - timedelta(hours=6)
        assert self.borne("$lte", grace_min=10) == MAINTENANT - timedelta(minutes=10)

    def test_l_horizon_depasse_largement_l_intervalle_du_cron(self):
        """Le cron passe toutes les cinq minutes : un horizon plus court que
        quelques passages perdrait ce qu'une panne brève a fait rater."""
        assert HORIZON_RATTRAPAGE_H * 60 >= 60

    def test_la_grace_est_plus_courte_que_l_horizon(self):
        """Sinon la fenêtre serait vide et le filet ne rattraperait rien."""
        assert GRACE_RATTRAPAGE_MIN < HORIZON_RATTRAPAGE_H * 60

    def test_le_nombre_de_salons_par_passage_est_borne(self):
        """Le cron est appelé par un service externe qui coupe au bout de
        quelques dizaines de secondes : mieux vaut vingt salons que zéro."""
        assert 0 < MAX_SALONS_PAR_PASSAGE <= 100
