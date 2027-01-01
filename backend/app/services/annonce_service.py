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

#: Jusqu'où le cron remonte pour rattraper une annonce qui n'est pas partie.
#:
#: Borne la requête, borne la fraîcheur, et surtout : au premier déploiement,
#: empêche d'annoncer tout l'arrière-catalogue des salons existants comme s'il
#: venait d'arriver. Une nouveauté annoncée deux heures tard reste crédible.
HORIZON_RATTRAPAGE_H = 2

#: Le cron ignore ce qui vient d'être créé : la tâche de fond lancée par la
#: route a sa chance d'abord, et ne doit pas être doublée en plein vol.
GRACE_RATTRAPAGE_MIN = 2

#: Au-delà, le reste attend le passage suivant. Le cron est appelé par un
#: service externe qui coupe la requête au bout de quelques dizaines de
#: secondes : mieux vaut rattraper vingt salons à chaque fois que zéro.
MAX_SALONS_PAR_PASSAGE = 20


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


# ─────────────────────────────────────────────────────────────────────────────
# Revendication : qui a le droit d'envoyer
# ─────────────────────────────────────────────────────────────────────────────
#
# Lire la marque, décider, puis l'écrire laisse une fenêtre entre la lecture et
# l'écriture. Deux envoyeurs qui s'y glissent lisent tous les deux « pas encore
# annoncé » et envoient tous les deux. Les filtres ci-dessous font de la pose
# de la marque la condition même de l'envoi : la base n'accorde le droit qu'une
# fois, parce qu'une fois la marque posée le filtre ne correspond plus.


def filtre_annonce_promotion(promotion_id) -> dict:
    """Ne correspond qu'à une promotion pas encore annoncée.

    En Mongo, `{champ: None}` couvre aussi le document où le champ est absent :
    les promotions antérieures au champ sont donc bien candidates.
    """
    return {"_id": promotion_id, "announced_at": None}


def filtre_annonce_nouveaute(
    salon_id, now: datetime, *, fenetre_h: int = FENETRE_NOUVEAUTES_H
) -> dict:
    """Ne correspond qu'à un salon qui a le droit d'annoncer maintenant.

    Même règle que `annonce_nouveaute_due`, dite à la base plutôt qu'en
    mémoire — et c'est la base qui tranche, parce qu'elle seule voit les
    requêtes concurrentes. Une marque dans le futur ne correspond pas : en cas
    de doute, se taire.
    """
    limite = now - timedelta(hours=fenetre_h)
    return {
        "_id": salon_id,
        "$or": [
            {"products_announced_at": None},
            {"products_announced_at": {"$lte": limite}},
        ],
    }


def filtre_liberation_nouveaute(salon_id, marque: datetime) -> dict:
    """Ne correspond qu'au salon portant encore *notre* marque.

    Rendre la marque sans ce garde-fou écraserait celle qu'un autre envoi
    aurait posée entre-temps, et rouvrirait la porte au doublon.
    """
    return {"_id": salon_id, "products_announced_at": marque}


def liberer_la_marque(envoyes: int) -> bool:
    """Faut-il rendre la marque après un échec d'envoi ?

    Seulement si rien n'est parti. Rendre la marque après un envoi partiel
    ferait re-notifier ceux qui ont déjà reçu l'annonce ; la rendre après zéro
    envoi ne peut dupliquer personne, et évite qu'une panne réseau fasse
    perdre l'annonce pour six heures sans que rien ne la rattrape.
    """
    return envoyes == 0


def filtre_nouveautes_en_attente(
    now: datetime,
    *,
    horizon_h: int = HORIZON_RATTRAPAGE_H,
    grace_min: int = GRACE_RATTRAPAGE_MIN,
) -> dict:
    """Les produits dont l'annonce mérite d'être rattrapée.

    La collection des produits sert d'elle-même de liste d'attente : un
    produit créé récemment dont le salon n'a pas été marqué est, par
    construction, un produit dont l'annonce n'est pas partie. Pas de seconde
    collection à tenir, donc rien qui puisse diverger.

    Le tri final n'est pas ici : c'est la revendication qui dit si le salon a
    le droit d'annoncer. Ce filtre ne fait que borner la question.
    """
    return {
        "created_at": {
            "$gte": now - timedelta(hours=horizon_h),
            "$lte": now - timedelta(minutes=grace_min),
        }
    }
