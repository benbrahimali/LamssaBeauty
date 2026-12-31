"""La garde qui empêche `python -m app.seed` de vider une base qui compte.

Semer commence par `drop()` sur chaque collection. Un `MONGO_URI` resté pointé
sur Atlas dans le shell suffisait à détruire la production, sans une question.
"""
import pytest

from app.seed import cible_locale, refus_de_semer

ATLAS = (
    "mongodb+srv://utilisateur_demo:MotDeP%40sse@cluster0.exemple.mongodb.net"
    "/lamssa?retryWrites=true&w=majority"
)


@pytest.mark.parametrize(
    "uri",
    [
        "mongodb://localhost:27017",
        "mongodb://localhost:27017/lamssa",
        "mongodb://127.0.0.1:27017/lamssa?retryWrites=true",
        "mongodb://[::1]:27017",
        "mongodb://0.0.0.0:27017",
        "mongodb://localhost",
        "mongodb://localhost:27017,127.0.0.1:27018/lamssa",
    ],
)
def test_une_base_de_cette_machine_est_locale(uri):
    assert cible_locale(uri) is True


@pytest.mark.parametrize(
    "uri",
    [
        ATLAS,
        "mongodb+srv://localhost/lamssa",  # le schéma SRV n'existe pas en local
        "mongodb://db.example.com:27017/lamssa",
        "mongodb://10.0.0.5:27017/lamssa",
        "mongodb://localhost:27017,db.example.com:27017/lamssa",
        "mongodb://admin:motdepasse@localhost:27017/lamssa",  # identifiants : copier-coller
        "mongodb://",
        "",
    ],
)
def test_tout_le_reste_ne_l_est_pas(uri):
    assert cible_locale(uri) is False


def test_le_developpement_local_passe():
    assert refus_de_semer(env="dev", uri="mongodb://localhost:27017", force=False) is None


def test_la_production_est_refusee():
    raison = refus_de_semer(env="prod", uri="mongodb://localhost:27017", force=False)
    assert raison is not None
    assert "environnement de travail" in raison


@pytest.mark.parametrize("env", ["production", "staging", "preprod", "", "Prod"])
def test_un_env_mal_orthographie_est_refuse_aussi(env):
    """Fermé par défaut : un nom inattendu protège au lieu d'ouvrir."""
    assert refus_de_semer(env=env, uri="mongodb://localhost:27017", force=False) is not None


@pytest.mark.parametrize("env", ["dev", "test", "local"])
def test_les_environnements_de_travail_passent(env):
    assert refus_de_semer(env=env, uri="mongodb://localhost:27017", force=False) is None


def test_aucune_option_ne_leve_le_refus_de_la_production():
    """`--force` sert à semer une recette distante, jamais la production."""
    assert refus_de_semer(env="prod", uri=ATLAS, force=True) is not None


def test_une_base_distante_est_refusee_par_defaut():
    raison = refus_de_semer(env="dev", uri=ATLAS, force=False)
    assert raison is not None
    assert "--force" in raison


def test_le_refus_ne_recrache_pas_le_mot_de_passe():
    """Le message part dans un terminal, parfois dans un log de CI."""
    raison = refus_de_semer(env="dev", uri=ATLAS, force=False)
    assert "MotDeP" not in raison
    assert "utilisateur_demo" not in raison
    assert "cluster0.exemple.mongodb.net" in raison  # on dit quand même laquelle


def test_force_autorise_une_recette_distante():
    """`--force` lève la garde de l'URI, jamais celle de l'environnement."""
    assert refus_de_semer(env="dev", uri=ATLAS, force=True) is None
