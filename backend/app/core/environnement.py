"""Ce qui distingue un poste de développement d'une instance déployée.

Ces fonctions sont pures et n'importent rien du projet : `config.py` et
`seed.py` en dépendent toutes les deux, et `config.py` ne peut dépendre de rien
qui dépende de lui.

Le principe est partout le même : **on ferme par défaut**. Un environnement
n'est permissif que s'il le dit avec un mot exact. Une variable oubliée, une
faute de frappe, une valeur vide donnent le comportement de production — celui
qui ne laisse rien passer.
"""

#: Les seuls noms d'environnement qui ouvrent le mode de travail gratuit.
#:
#: Tout le reste — « prod », « production », « staging », « Dev » mal cassé,
#: une variable absente du serveur — est traité comme la production.
ENVIRONNEMENTS_DE_TRAVAIL = frozenset({"dev", "test", "local"})

#: Hôtes qui désignent la machine courante.
HOTES_LOCAUX = frozenset({"localhost", "127.0.0.1", "::1", "0.0.0.0"})


def normalise_env(env: str | None) -> str:
    """Le nom d'environnement, comparable : espaces retirés, en minuscules."""
    return (env or "").strip().lower()


def est_environnement_de_travail(env: str | None) -> bool:
    """Vrai seulement pour un nom explicitement listé comme non productif."""
    return normalise_env(env) in ENVIRONNEMENTS_DE_TRAVAIL


def _hote(entree: str) -> str:
    """Le nom d'hôte seul, port et crochets IPv6 retirés."""
    e = entree.strip()
    if e.startswith("["):  # IPv6 littéral : [::1]:27017
        return e[1 : e.index("]")] if "]" in e else e[1:]
    return e.rsplit(":", 1)[0] if ":" in e else e


def uri_mongo_locale(uri: str | None) -> bool:
    """Vrai si l'URI désigne une base MongoDB sur cette machine.

    `mongodb+srv://` est toujours distant : ce schéma n'existe que pour résoudre
    un enregistrement DNS SRV, ce qu'une base locale n'a pas. Des identifiants
    dans l'URI font aussi échouer le test — une base de développement n'en
    demande pas, et une URI qui en porte vient presque toujours d'un copier
    coller depuis la console de l'hébergeur.
    """
    prefixe = "mongodb://"
    if not uri or not uri.startswith(prefixe):
        return False
    autorite = uri[len(prefixe) :].split("/", 1)[0].split("?", 1)[0]
    if "@" in autorite:
        return False
    entrees = [e for e in autorite.split(",") if e.strip()]  # jeu de réplicas
    if not entrees:
        return False
    return all(_hote(e) in HOTES_LOCAUX for e in entrees)
