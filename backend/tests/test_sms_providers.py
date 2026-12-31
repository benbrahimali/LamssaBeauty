"""Le fournisseur SMS : un par classe, et jamais de faux succès.

`send_sms` retournait `True` sans rien envoyer dès que `ENV != "prod"` — quelle
que soit la configuration. L'API jurait donc avoir expédié un code que personne
ne recevrait. C'est ce que ces tests interdisent.
"""
import pytest

from app.services import sms
from app.services.sms import (
    SMS_PROVIDERS,
    ConsoleProvider,
    SmsProvider,
    TwilioProvider,
    sms_indisponible,
    sms_provider,
)


@pytest.fixture
def conf(monkeypatch):
    """Règle la configuration vue par le module SMS, champ par champ."""

    def regler(**valeurs):
        for cle, valeur in valeurs.items():
            monkeypatch.setattr(sms.settings, cle, valeur, raising=False)

    return regler


# ── Le registre ──────────────────────────────────────────────────────────────
def test_les_fournisseurs_connus_sont_declares():
    assert set(SMS_PROVIDERS) == {"console", "twilio"}


def test_chaque_fournisseur_respecte_l_interface():
    """Ce qui garantit qu'ajouter « tunsms » ne demandera pas de toucher l'OTP."""
    for cls in SMS_PROVIDERS.values():
        assert issubclass(cls, SmsProvider)
        assert cls.name
        assert callable(cls.send)


def test_le_nom_est_insensible_a_la_casse_et_aux_espaces(conf):
    conf(SMS_PROVIDER=" Console ")
    assert isinstance(sms_provider(), ConsoleProvider)


def test_un_nom_inconnu_ne_retombe_pas_sur_la_console(conf):
    """Le repli silencieux était la cause du faux succès."""
    conf(SMS_PROVIDER="tunsms")
    assert sms_provider() is None


# ── Ce qui empêche un SMS de partir ──────────────────────────────────────────
def test_la_console_est_disponible_en_developpement(conf):
    conf(SMS_PROVIDER="console", ENV="dev")
    assert sms_indisponible() is None


def test_la_console_est_refusee_en_production(conf):
    conf(SMS_PROVIDER="console", ENV="prod")
    raison = sms_indisponible()
    assert raison is not None and "console" in raison


@pytest.mark.parametrize("env", ["production", "staging", ""])
def test_la_console_est_refusee_sur_un_env_mal_orthographie(conf, env):
    conf(SMS_PROVIDER="console", ENV=env)
    assert sms_indisponible() is not None


def test_un_fournisseur_inconnu_est_indisponible(conf):
    conf(SMS_PROVIDER="tunsms", ENV="prod")
    raison = sms_indisponible()
    assert raison is not None and "tunsms" in raison


def test_twilio_sans_identifiants_est_indisponible(conf):
    """Mieux vaut refuser que tenter un appel qui échouera de toute façon."""
    conf(SMS_PROVIDER="twilio", ENV="prod", TWILIO_SID="", TWILIO_TOKEN="", TWILIO_FROM="")
    raison = sms_indisponible()
    assert raison is not None and "non configuré" in raison


def test_twilio_configure_est_disponible(conf):
    conf(
        SMS_PROVIDER="twilio",
        ENV="prod",
        TWILIO_SID="AC000",
        TWILIO_TOKEN="jeton",
        TWILIO_FROM="+15550000000",
    )
    assert sms_indisponible() is None


def test_twilio_exige_les_trois_identifiants(conf):
    conf(SMS_PROVIDER="twilio", ENV="prod", TWILIO_SID="AC000", TWILIO_TOKEN="jeton",
         TWILIO_FROM="")
    assert TwilioProvider().configure is False


# ── L'envoi lui-même ─────────────────────────────────────────────────────────
@pytest.mark.asyncio
async def test_la_console_annonce_un_succes_en_developpement(conf):
    conf(SMS_PROVIDER="console", ENV="dev")
    assert await sms.send_sms("+21612345678", "code 123456") is True


@pytest.mark.asyncio
async def test_aucun_faux_succes_en_production(conf):
    """Le cœur du problème : réussir sans envoyer."""
    conf(SMS_PROVIDER="console", ENV="prod")
    assert await sms.send_sms("+21612345678", "code 123456") is False


@pytest.mark.asyncio
async def test_aucun_faux_succes_avec_un_fournisseur_inconnu(conf):
    conf(SMS_PROVIDER="tunsms", ENV="dev")
    assert await sms.send_sms("+21612345678", "code 123456") is False
