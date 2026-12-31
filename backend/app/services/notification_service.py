"""Notifications (§3.7) : push FCM + SMS critique, avec historique en base.

En dev (`SMS_PROVIDER=console`, `FCM_CREDENTIALS_FILE` vide) tout est loggé au lieu
d'être envoyé : l'API reste utilisable sans compte Firebase ni crédit SMS.

L'envoi de SMS lui-même a déménagé dans `app.services.sms`.
"""
import logging

from beanie import PydanticObjectId

from app.core.config import settings
from app.models.documents import Notification, User
from app.models.enums import NotificationType
from app.services import fcm, sms

log = logging.getLogger("lamssa.notify")


async def push_to_tokens(tokens: list[str], title: str, body: str, data: dict) -> list[str]:
    """Pousse la notification et renvoie les tokens que FCM a définitivement rejetés."""
    if not tokens:
        return []
    if fcm.credentials() is None:
        log.info("[DEV push] %s | %s -> %d device(s)", title, body, len(tokens))
        return []
    return await fcm.send(
        tokens, title, body, {k: str(v) for k, v in data.items()}
    )


async def notify(
    user_id: PydanticObjectId,
    type_: NotificationType,
    title: str,
    body: str,
    data: dict | None = None,
) -> Notification:
    """Enregistre la notification (onglet Notifications de l'app) puis pousse en FCM."""
    data = data or {}
    notif = Notification(
        user_id=user_id, type=type_, title=title, body=body, data=data
    )
    await notif.insert()

    user = await User.get(user_id)
    if user and user.fcm_tokens:
        dead = await push_to_tokens(
            user.fcm_tokens, title, body, {**data, "type": type_.value}
        )
        if dead:
            # Sans cette purge, la liste enfle indéfiniment d'appareils
            # désinstallés et chaque notification paie leur échec.
            user.fcm_tokens = [t for t in user.fcm_tokens if t not in dead]
            await user.save()
    return notif


async def notify_many(
    user_ids: list[PydanticObjectId],
    type_: NotificationType,
    title: str,
    body: str,
    data: dict | None = None,
) -> None:
    for uid in {u for u in user_ids if u}:
        await notify(uid, type_, title, body, data)


#: Le SMS vit dans `app.services.sms`, qui ne dépend que de la configuration.
#: Réexporté ici parce que les appelants historiques l'importent depuis ce
#: module — leur demander de changer d'import n'apporterait rien.
send_sms = sms.send_sms
