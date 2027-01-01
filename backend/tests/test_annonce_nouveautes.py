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
    annonce_nouveaute_due,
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
