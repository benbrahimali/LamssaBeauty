"""Envoi de SMS — un fournisseur par classe, choisi par `SMS_PROVIDER`.

Ce module ne dépend que de la configuration : ni base, ni Beanie, ni Firebase.
C'est ce qui permet à `config.assert_production_ready` de l'interroger au
démarrage sans charger la moitié de l'application.

Pour brancher un fournisseur tunisien plus tard : une classe, une ligne dans
`SMS_PROVIDERS`. Rien de la mécanique OTP ne bouge.

Chaque fonction accepte une configuration explicite. Sans ce paramètre,
`assert_production_ready` validerait la configuration du processus courant au
lieu de celle qu'on lui demande d'examiner — et ses tests ne prouveraient rien.
"""
import logging
from abc import ABC, abstractmethod

import httpx

from app.core.config import settings

log = logging.getLogger("lamssa.sms")


class SmsProvider(ABC):
    name = "abstract"

    #: Vrai pour un fournisseur qui n'envoie rien pour de vrai. Gratuit, donc
    #: parfait en développement — et inacceptable en production, où il ferait
    #: croire que les codes partent.
    simule = False

    def __init__(self, conf=None):
        self.conf = conf if conf is not None else settings

    @property
    def configure(self) -> bool:
        """Les identifiants nécessaires sont-ils renseignés ?"""
        return True

    @abstractmethod
    async def send(self, phone: str, message: str) -> bool:
        """Retourne False si le SMS n'est pas parti."""


class ConsoleProvider(SmsProvider):
    """Mock gratuit : le code s'écrit dans le log du serveur, nulle part ailleurs.

    C'est ce qui permet de tester inscription et connexion sans un centime de
    crédit SMS. Seul quelqu'un qui a la console du serveur voit passer le code.
    """

    name = "console"
    simule = True

    async def send(self, phone: str, message: str) -> bool:
        log.info("[DEV SMS] %s -> %s", phone, message)
        return True


class TwilioProvider(SmsProvider):
    name = "twilio"

    @property
    def configure(self) -> bool:
        c = self.conf
        return bool(c.TWILIO_SID and c.TWILIO_TOKEN and c.TWILIO_FROM)

    async def send(self, phone: str, message: str) -> bool:
        c = self.conf
        try:
            async with httpx.AsyncClient(timeout=10) as client:
                resp = await client.post(
                    f"https://api.twilio.com/2010-04-01/Accounts/{c.TWILIO_SID}/Messages.json",
                    auth=(c.TWILIO_SID, c.TWILIO_TOKEN),
                    data={"To": phone, "From": c.TWILIO_FROM, "Body": message},
                )
                if resp.status_code >= 400:
                    log.error("Twilio %s: %s", resp.status_code, resp.text[:200])
                return resp.status_code < 400
        except httpx.HTTPError as exc:
            log.error("Twilio injoignable: %s", exc)
            return False


#: Les fournisseurs connus. Ajouter « tunsms » ici le rendra disponible partout.
SMS_PROVIDERS: dict[str, type[SmsProvider]] = {
    "console": ConsoleProvider,
    "twilio": TwilioProvider,
}


def sms_provider(conf=None) -> SmsProvider | None:
    """Le fournisseur configuré, ou `None` si `SMS_PROVIDER` n'en nomme aucun.

    Un nom inconnu ne retombe pas sur la console : ce repli silencieux était
    précisément ce qui faisait croire que les SMS partaient.
    """
    c = conf if conf is not None else settings
    cls = SMS_PROVIDERS.get((c.SMS_PROVIDER or "").strip().lower())
    return cls(c) if cls else None


def sms_indisponible(conf=None) -> str | None:
    """La raison pour laquelle aucun SMS ne peut partir d'ici, ou `None`.

    Appelée avant d'écrire quoi que ce soit : un OTP qu'on ne sait pas livrer ne
    doit pas être créé du tout. C'est aussi ce que vérifie
    `assert_production_ready` au démarrage.
    """
    c = conf if conf is not None else settings
    provider = sms_provider(c)
    if provider is None:
        return f"SMS_PROVIDER « {c.SMS_PROVIDER} » inconnu"
    if not provider.configure:
        return (
            f"SMS_PROVIDER « {provider.name} » non configuré "
            "(identifiants manquants)"
        )
    if provider.simule and c.is_prod:
        return (
            f"SMS_PROVIDER « {provider.name} » ne simule l'envoi "
            "que hors production"
        )
    return None


async def send_sms(phone: str, message: str) -> bool:
    """SMS critique (OTP, rappel H-2). Retourne False si l'envoi a échoué."""
    raison = sms_indisponible()
    if raison:
        log.error("Aucun SMS envoyé à %s — %s", phone, raison)
        return False
    return await sms_provider().send(phone, message)
