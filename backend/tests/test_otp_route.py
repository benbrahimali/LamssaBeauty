"""`POST /auth/otp/request`, exercée pour de vrai, sans Mongo ni Redis.

Un Redis factice suffit : ce qui compte ici n'est pas le stockage mais trois
promesses tenues ligne à ligne — rien dans la réponse, rien d'écrit quand on ne
sait pas livrer, rien de laissé derrière quand l'envoi échoue.
"""
import pytest
from fastapi import HTTPException

from app.api.v1 import auth
from app.schemas.auth import OTPRequest

TELEPHONE = "+21612345678"


class FauxRedis:
    """Juste assez de Redis pour cette route, et observable."""

    def __init__(self):
        self.valeurs: dict[str, str] = {}

    async def get(self, cle):
        return self.valeurs.get(cle)

    async def set(self, cle, valeur, ex=None):
        self.valeurs[cle] = valeur

    async def delete(self, *cles):
        for cle in cles:
            self.valeurs.pop(cle, None)

    async def ttl(self, cle):
        return 42

    async def incr(self, cle):
        self.valeurs[cle] = str(int(self.valeurs.get(cle, 0)) + 1)

    async def expire(self, cle, sec):
        pass


@pytest.fixture
def faux_redis(monkeypatch):
    r = FauxRedis()
    monkeypatch.setattr(auth, "redis", r)
    return r


@pytest.fixture
def sms_ok(monkeypatch):
    """Fournisseur disponible, envoi réussi. Mémorise les messages partis."""
    envoyes = []

    async def envoyer(phone, message):
        envoyes.append((phone, message))
        return True

    monkeypatch.setattr(auth, "sms_indisponible", lambda: None)
    monkeypatch.setattr(auth, "send_sms", envoyer)
    return envoyes


@pytest.mark.asyncio
async def test_la_reponse_ne_contient_aucun_code(faux_redis, sms_ok):
    reponse = await auth.request_otp(OTPRequest(phone=TELEPHONE))

    assert reponse == {"sent": True, "expires_in": auth.settings.OTP_TTL_SEC}
    # Le code existe bien, mais seulement en Redis et dans le SMS.
    code = faux_redis.valeurs[auth.OTP_KEY.format(phone=TELEPHONE)]
    assert len(code) == 6
    assert code not in str(reponse)


@pytest.mark.asyncio
async def test_le_code_part_bien_dans_le_sms(faux_redis, sms_ok):
    await auth.request_otp(OTPRequest(phone=TELEPHONE))

    code = faux_redis.valeurs[auth.OTP_KEY.format(phone=TELEPHONE)]
    (destinataire, message), = sms_ok
    assert destinataire == TELEPHONE
    assert code in message


@pytest.mark.asyncio
async def test_sans_fournisseur_la_route_echoue_fermee(faux_redis, monkeypatch):
    """Exigence : échouer de manière sécurisée, pas réussir dans le vide."""
    monkeypatch.setattr(auth, "sms_indisponible", lambda: "fournisseur « console » en prod")

    with pytest.raises(HTTPException) as exc:
        await auth.request_otp(OTPRequest(phone=TELEPHONE))

    assert exc.value.status_code == 503


@pytest.mark.asyncio
async def test_sans_fournisseur_aucun_code_n_est_cree(faux_redis, monkeypatch):
    """Un code qu'on ne sait pas livrer ouvrirait un compte à l'aveugle."""
    monkeypatch.setattr(auth, "sms_indisponible", lambda: "indisponible")

    with pytest.raises(HTTPException):
        await auth.request_otp(OTPRequest(phone=TELEPHONE))

    assert faux_redis.valeurs == {}


@pytest.mark.asyncio
async def test_sans_fournisseur_la_raison_reste_dans_le_log(faux_redis, monkeypatch):
    """Le client apprend que c'est indisponible, pas pourquoi."""
    monkeypatch.setattr(
        auth, "sms_indisponible", lambda: "TWILIO_TOKEN manquant"
    )

    with pytest.raises(HTTPException) as exc:
        await auth.request_otp(OTPRequest(phone=TELEPHONE))

    assert "TWILIO_TOKEN" not in exc.value.detail


@pytest.mark.asyncio
async def test_un_envoi_rate_est_annonce_et_ne_laisse_rien(faux_redis, monkeypatch):
    """L'API répondait « sent: true » sans jamais regarder le résultat."""
    async def echouer(phone, message):
        return False

    monkeypatch.setattr(auth, "sms_indisponible", lambda: None)
    monkeypatch.setattr(auth, "send_sms", echouer)

    with pytest.raises(HTTPException) as exc:
        await auth.request_otp(OTPRequest(phone=TELEPHONE))

    assert exc.value.status_code == 502
    # Ni code ni délai d'attente : l'utilisateur peut réessayer tout de suite.
    assert faux_redis.valeurs == {}


@pytest.mark.asyncio
async def test_le_delai_entre_deux_envois_est_respecte(faux_redis, sms_ok):
    await auth.request_otp(OTPRequest(phone=TELEPHONE))

    with pytest.raises(HTTPException) as exc:
        await auth.request_otp(OTPRequest(phone=TELEPHONE))

    assert exc.value.status_code == 429


# ── /auth/otp/verify : le code fixe face à une base distante ─────────────────
#
# Un mauvais code est refusé avant tout accès à MongoDB : ces tests couvrent donc
# le chemin de sécurité complet sans base.


def base_distante(monkeypatch):
    """Place la configuration dans l'état d'une instance déployée."""
    monkeypatch.setattr(
        auth.settings, "MONGO_URI", "mongodb+srv://u:p@cluster0.exemple.mongodb.net/x"
    )
    monkeypatch.setattr(auth.settings, "ENV", "dev")


@pytest.mark.asyncio
async def test_000000_est_refuse_quand_la_base_est_distante(faux_redis, monkeypatch):
    """Le cas exact de l'instance Render : ENV=dev, mais base sur Atlas."""
    base_distante(monkeypatch)
    assert auth.settings.otp_de_test_autorise is False

    from app.schemas.auth import OTPVerify

    with pytest.raises(HTTPException) as exc:
        await auth.verify_otp(OTPVerify(phone=TELEPHONE, code="000000"))

    assert exc.value.status_code == 401


@pytest.mark.asyncio
async def test_un_refus_compte_dans_les_tentatives(faux_redis, monkeypatch):
    """Sans cela, le code fixe serait testable à l'infini sur l'instance déployée."""
    base_distante(monkeypatch)

    from app.schemas.auth import OTPVerify

    for _ in range(3):
        with pytest.raises(HTTPException):
            await auth.verify_otp(OTPVerify(phone=TELEPHONE, code="000000"))

    assert faux_redis.valeurs[auth.ATTEMPTS_KEY.format(phone=TELEPHONE)] == "3"


@pytest.mark.asyncio
async def test_trop_de_tentatives_bloque_le_numero(faux_redis, monkeypatch):
    base_distante(monkeypatch)
    faux_redis.valeurs[auth.ATTEMPTS_KEY.format(phone=TELEPHONE)] = str(
        auth.settings.OTP_MAX_ATTEMPTS
    )

    from app.schemas.auth import OTPVerify

    with pytest.raises(HTTPException) as exc:
        await auth.verify_otp(OTPVerify(phone=TELEPHONE, code="000000"))

    assert exc.value.status_code == 429


@pytest.mark.asyncio
async def test_un_code_non_ascii_est_refuse_sans_planter(faux_redis, monkeypatch):
    """`compare_digest` sur des chaînes non-ASCII lève une TypeError.

    Des chiffres arabes dans le champ code auraient rendu un 500 au lieu d'un
    refus — et un 500 sur une route d'authentification est un signal exploitable.
    """
    base_distante(monkeypatch)
    faux_redis.valeurs[auth.OTP_KEY.format(phone=TELEPHONE)] = "123456"

    from app.schemas.auth import OTPVerify

    with pytest.raises(HTTPException) as exc:
        await auth.verify_otp(OTPVerify(phone=TELEPHONE, code="١٢٣٤٥٦"))

    assert exc.value.status_code == 401
