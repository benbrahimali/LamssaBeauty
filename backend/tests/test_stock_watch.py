"""Retour en stock : le client qui attendait est prévenu (§3.9).

Un produit épuisé n'est pas une impasse : le client demande à être prévenu, et
seul lui l'est. Sans cette liste d'attente, « retour en stock » n'aurait
personne à qui s'adresser — on annoncerait le réassort à tout le fichier
client, ce qui est de la publicité, pas une réponse à une demande.
"""
from app.models.documents import ALL_DOCUMENTS, StockWatch
from app.services.stock_service import back_in_stock, restock_message, stock_state
from app.models.enums import StockState


# ── Le franchissement ────────────────────────────────────────────────────────
def test_un_produit_qui_revient_en_rayon_declenche_l_envoi():
    assert back_in_stock(0, 12) is True


def test_un_reassort_sur_un_produit_deja_disponible_ne_declenche_rien():
    """De 3 à 10, le produit était déjà achetable : prévenir ferait de l'avis
    d'attente une newsletter."""
    assert back_in_stock(3, 10) is False


def test_une_sortie_de_stock_ne_declenche_rien():
    assert back_in_stock(10, 3) is False


def test_un_produit_qui_reste_epuise_ne_declenche_rien():
    """Un mouvement de correction à zéro n'est pas un retour."""
    assert back_in_stock(0, 0) is False


def test_un_stock_negatif_corrige_vers_le_positif_declenche_l_envoi():
    """Un inventaire peut repartir d'un stock faux : ce qui compte est que le
    produit soit redevenu achetable."""
    assert back_in_stock(-2, 5) is True


def test_le_retour_coincide_avec_l_etat_affiche():
    """Le client est prévenu quand le rayon dit « disponible », pas avant."""
    assert back_in_stock(0, 1) is True
    assert stock_state(1, 0) is StockState.IN_STOCK


# ── Ce que le client lit ─────────────────────────────────────────────────────
def test_le_message_nomme_le_produit_et_le_salon():
    titre, corps = restock_message("Shampoing argan", "Chez Amine")
    assert titre == "De retour en stock"
    assert "Shampoing argan" in corps
    assert "Chez Amine" in corps


# ── L'attente elle-même ──────────────────────────────────────────────────────
def test_l_attente_est_une_collection_a_part_entiere():
    """Enregistrée, pas déduite : sans trace, un client qui ferme l'app a perdu
    sa demande."""
    assert StockWatch in ALL_DOCUMENTS
    assert StockWatch.Settings.name == "stock_watches"


def test_deux_demandes_du_meme_client_sont_impossibles():
    """Sinon le même client recevrait deux fois la même notification."""
    index = StockWatch.Settings.indexes[0]
    assert index.document["unique"] is True
    assert list(index.document["key"]) == ["product_id", "user_id"]


def test_l_attente_porte_le_salon():
    """Le salon est repris sur l'attente pour lister d'un coup ce qu'un client
    attend dans une boutique, sans relire chaque produit."""
    assert "salon_id" in StockWatch.model_fields
    assert "product_id" in StockWatch.model_fields
    assert "user_id" in StockWatch.model_fields
