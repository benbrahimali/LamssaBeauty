"""Séparation DEV / TEST / PROD de l'authentification OTP.

Trois invariants, et chacun a déjà manqué en vrai :

1. Le code de test n'ouvre un compte que sur un poste local.
2. Aucune réponse HTTP ne contient jamais de code OTP.
3. Sans fournisseur SMS capable d'envoyer, la connexion échoue — fermée.

Le troisième compte autant que les deux autres : une authentification qui
« réussit » sans rien envoyer est pire qu'une qui refuse.
"""
import inspect

import pytest

from app.core.config import Settings
from app.core.environnement import (
    est_environnement_de_travail,
    normalise_env,
    uri_mongo_locale,
)

LOCAL = "mongodb://localhost:27017"
ATLAS = "mongodb+srv://utilisateur_demo:MotDeP%40sse@cluster0.exemple.mongodb.net/lamssa"


def config(**surcharges) -> Settings:
    """Une configuration isolée du `.env` du poste.

    `_env_file=None` : sans cela le test lirait le vrai fichier et passerait ou
    échouerait selon la machine.
    """
    base = {"ENV": "dev", "MONGO_URI": LOCAL, "_env_file": None}
    return Settings(**{**base, **surcharges})


# ── Quel nom d'environnement ouvre le mode de travail ────────────────────────
@pytest.mark.parametrize("env", ["dev", "test", "local", "DEV", " Test "])
def test_les_environnements_de_travail_sont_reconnus(env):
    assert est_environnement_de_travail(env) is True


@pytest.mark.parametrize(
    "env",
    ["prod", "production", "staging", "preprod", "", "   ", None, "développement"],
)
def test_tout_le_reste_est_traite_comme_la_production(env):
    """Fermé par défaut : une faute de frappe doit protéger, pas ouvrir.

    C'est l'inversion qui compte. Avant, seul `ENV == "prod"` armait les
    protections, donc « production » les désarmait toutes en silence.
    """
    assert est_environnement_de_travail(env) is False


def test_normalise_env_ignore_casse_et_espaces():
    assert normalise_env("  PROD \n") == "prod"
    assert normalise_env(None) == ""


# ── is_prod / is_test ────────────────────────────────────────────────────────
@pytest.mark.parametrize("env", ["dev", "test", "local"])
def test_is_prod_est_faux_sur_un_environnement_de_travail(env):
    assert config(ENV=env).is_prod is False


@pytest.mark.parametrize("env", ["prod", "production", "staging", ""])
def test_is_prod_est_vrai_partout_ailleurs(env):
    assert config(ENV=env).is_prod is True


def test_is_test_ne_vaut_que_pour_test():
    assert config(ENV="test").is_test is True
    assert config(ENV="dev").is_test is False
    assert config(ENV="prod").is_test is False


# ── Le code OTP fixe ─────────────────────────────────────────────────────────
def test_le_code_de_test_vaut_en_dev_local():
    assert config(ENV="dev").otp_de_test_autorise is True


def test_le_code_de_test_vaut_dans_les_tests_automatises():
    assert config(ENV="test").otp_de_test_autorise is True


def test_le_code_de_test_ne_vaut_jamais_en_production():
    assert config(ENV="prod").otp_de_test_autorise is False


@pytest.mark.parametrize("env", ["production", "staging", ""])
def test_un_env_mal_orthographie_ferme_aussi_le_code_de_test(env):
    assert config(ENV=env).otp_de_test_autorise is False


def test_une_base_distante_ferme_le_code_de_test_meme_en_dev():
    """La seconde barrière, celle qui protège le déploiement actuel.

    Sur le serveur `ENV` est resté à une valeur non productive. La base, elle,
    est sur Atlas : le code fixe n'y ouvre aucun compte malgré tout.
    """
    assert config(ENV="dev", MONGO_URI=ATLAS).otp_de_test_autorise is False


def test_sans_code_configure_il_n_y_a_pas_de_bypass():
    assert config(ENV="dev", OTP_DEV_CODE="").otp_de_test_autorise is False


# ── Ce que l'API ne doit jamais dire ─────────────────────────────────────────
def test_aucune_reponse_de_l_api_ne_contient_de_code_otp():
    """Garde-fou de régression, volontairement grossier.

    La réponse de `/auth/otp/request` a porté le code pendant des mois, sous
    condition de `ENV` — et `ENV` était faux en production. Le code ne doit plus
    apparaître dans ce module, sous aucune condition.
    """
    from app.api.v1 import auth

    source = inspect.getsource(auth)
    assert "dev_code" not in source
    assert '"code"' not in source.split("def verify_otp")[0]


def test_la_reponse_de_request_otp_n_annonce_que_le_delai():
    from app.api.v1 import auth

    corps = inspect.getsource(auth.request_otp)
    retour = corps[corps.rindex("return {") :]
    assert "sent" in retour and "expires_in" in retour
    assert "code" not in retour


# ── L'environnement réellement actif pendant cette suite ─────────────────────
def test_la_suite_tourne_bien_en_environnement_test():
    """Ce que `tests/conftest.py` garantit, vérifié plutôt que supposé."""
    from app.core.config import settings

    assert settings.ENV == "test"
    assert settings.is_test is True
    assert settings.is_prod is False


def test_la_suite_ne_vise_jamais_une_base_distante():
    from app.core.config import settings

    assert uri_mongo_locale(settings.MONGO_URI) is True


def test_la_suite_n_a_aucune_cle_d_api_payante():
    """Un test ne doit pas pouvoir facturer un appel, même par accident."""
    from app.core.config import settings

    assert settings.ANTHROPIC_API_KEY == ""
    assert settings.GEMINI_API_KEY == ""
