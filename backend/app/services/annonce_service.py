"""Annonces de nouveautés aux clients d'un salon (§3.9, §3.10).

Un gérant qui garnit son rayon ajoute rarement un produit : il en ajoute dix
d'affilée. Prévenir à chaque insertion enverrait dix notifications à chacun de
ses clients en cinq minutes, et l'app deviendrait la chose qu'on fait taire.
Le délai de regroupement ci-dessous est toute la différence entre un rappel et
du harcèlement.

Règles pures, sans base ni réseau : ce sont des décisions métier, elles se
vérifient sans monter un serveur.
"""
from __future__ import annotations

from datetime import datetime, timedelta

#: Un salon n'annonce pas ses nouveautés plus d'une fois par tranche de six
#: heures. Assez court pour qu'une nouveauté du matin ne soit pas annoncée le
#: soir, assez long pour qu'un réassort complet ne parte qu'en une fois.
FENETRE_NOUVEAUTES_H = 6


def annonce_nouveaute_due(
    dernier_envoi: datetime | None,
    now: datetime,
    *,
    fenetre_h: int = FENETRE_NOUVEAUTES_H,
) -> bool:
    """Ce salon peut-il annoncer une nouveauté maintenant ?

    `None` veut dire « jamais annoncé » : le premier produit part tout de
    suite. Une date dans le futur — horloge remise à l'heure, donnée
    recopiée — fait attendre plutôt qu'envoyer : en cas de doute, se taire.
    """
    if dernier_envoi is None:
        return True
    return now - dernier_envoi >= timedelta(hours=fenetre_h)


def nouveaute_headline(article: str, *, salon: str, prix: float) -> tuple[str, str]:
    """Titre et corps de l'annonce, du point de vue du client.

    Le prix figure dans le corps : « nouveau produit » sans chiffre oblige à
    ouvrir la fiche pour savoir si ça vaut le détour, et la plupart ne
    l'ouvriront pas.
    """
    titre = f"🧴 جديد في {salon}"
    corps = f"{article} — {_dinars(prix)}"
    return titre, corps


def _dinars(montant: float) -> str:
    """Un prix en dinars, sans décimales inutiles."""
    arrondi = round(montant, 2)
    if arrondi == int(arrondi):
        return f"{int(arrondi)} DT"
    return f"{arrondi:.2f} DT".replace(".", ",")
