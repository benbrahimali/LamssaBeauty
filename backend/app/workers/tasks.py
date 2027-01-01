"""Tâches asynchrones : rappels J-1 / H-2, expiration des PENDING, no-shows, clôture."""
import logging
from datetime import timedelta, datetime

from app.core.config import settings
from app.core.timeutils import local_day_bounds, to_local, tronque_ms, utcnow
from app.models.documents import Booking, CashClosure, Salon, StaffMember, User
from app.models.enums import BookingStatus, NotificationType, PaymentStatus, SalonStatus
from app.services.notification_service import notify, send_sms
from app.workers.celery_app import celery_app, run_async

log = logging.getLogger("lamssa.worker")


# ─────────────────────────────────────────────────────────────────────────────
# Rappels (§3.3)
# ─────────────────────────────────────────────────────────────────────────────
async def _send_reminders() -> dict:
    now = utcnow()
    sent = {"j1": 0, "h2": 0}

    async def _remind(booking: Booking, kind: str, title: str, sms: bool) -> None:
        when = to_local(booking.start).strftime("%d/%m à %H:%M")
        salon = await Salon.get(booking.salon_id)
        body = f"{salon.name if salon else 'Votre salon'} — {when}."
        if booking.client_id:
            await notify(
                booking.client_id,
                NotificationType.REMINDER_J1 if kind == "j1" else NotificationType.REMINDER_H2,
                title,
                body,
                {"booking_id": str(booking.id)},
            )
        if sms:
            phone = booking.client_phone
            if not phone and booking.client_id:
                client = await User.get(booking.client_id)
                phone = client.phone if client else ""
            if phone:
                await send_sms(phone, f"LAMSSA — {title}. {body}")

    # J-1 : fenêtre 23 h à 25 h avant le RDV
    j1 = await Booking.find(
        Booking.status == BookingStatus.CONFIRMED,
        Booking.reminder_j1_sent == False,  # noqa: E712
        Booking.start >= now + timedelta(hours=23),
        Booking.start <= now + timedelta(hours=25),
    ).to_list()
    for booking in j1:
        await _remind(booking, "j1", "Rappel : RDV demain", sms=False)
        booking.reminder_j1_sent = True
        await booking.save()
        sent["j1"] += 1

    # H-2 : rappel court, doublé d'un SMS car c'est le moment critique du no-show
    h2 = await Booking.find(
        Booking.status == BookingStatus.CONFIRMED,
        Booking.reminder_h2_sent == False,  # noqa: E712
        Booking.start >= now + timedelta(hours=1, minutes=30),
        Booking.start <= now + timedelta(hours=2, minutes=30),
    ).to_list()
    for booking in h2:
        await _remind(booking, "h2", "C'est bientôt ton tour", sms=True)
        booking.reminder_h2_sent = True
        await booking.save()
        sent["h2"] += 1

    return sent


@celery_app.task(name="lamssa.send_reminders")
def send_reminders():
    result = run_async(_send_reminders())
    log.info("Rappels envoyés: %s", result)
    return result


# ─────────────────────────────────────────────────────────────────────────────
# Hygiène des RDV (§5.5)
# ─────────────────────────────────────────────────────────────────────────────
async def _expire_pending() -> int:
    """Un PENDING non payé libère son créneau après PENDING_TIMEOUT_MIN."""
    cutoff = utcnow() - timedelta(minutes=settings.PENDING_TIMEOUT_MIN)
    stale = await Booking.find(
        Booking.status == BookingStatus.PENDING,
        Booking.created_at <= cutoff,
        {"payment_status": {"$ne": PaymentStatus.PAID.value}},
    ).to_list()
    for booking in stale:
        booking.status = BookingStatus.CANCELLED
        booking.cancel_reason = "Expiré : non confirmé dans les délais"
        booking.updated_at = utcnow()
        await booking.save()
        if booking.client_id:
            await notify(
                booking.client_id,
                NotificationType.BOOKING_CANCELLED,
                "Réservation expirée",
                "Votre créneau a été libéré faute de confirmation.",
                {"booking_id": str(booking.id)},
            )
    return len(stale)


@celery_app.task(name="lamssa.expire_pending")
def expire_pending():
    count = run_async(_expire_pending())
    log.info("%d RDV PENDING expirés", count)
    return count


def no_show_cutoff(now: datetime):
    """Heure avant laquelle un RDV confirmé non encaissé est déclaré absent.

    NO_SHOW_GRACE_MIN (30 min) après l'heure du RDV : un client en retard de
    plus d'une demi-heure libère le créneau. Déclarer absent un client venu
    mais encaissé plus tard n'est plus bloquant : un RDV « absent » reste
    encaissable, et « خلّص » corrige le statut.
    """
    return now - timedelta(minutes=settings.NO_SHOW_GRACE_MIN)


async def _mark_no_shows() -> int:
    missed = await Booking.find(
        Booking.status == BookingStatus.CONFIRMED, Booking.start < no_show_cutoff(utcnow())
    ).to_list()
    for booking in missed:
        booking.status = BookingStatus.NO_SHOW
        booking.updated_at = utcnow()
        await booking.save()
    return len(missed)


@celery_app.task(name="lamssa.mark_no_shows")
def mark_no_shows():
    count = run_async(_mark_no_shows())
    log.info("%d RDV marqués NO_SHOW", count)
    return count


# ─────────────────────────────────────────────────────────────────────────────
# Rappel de clôture (§3.4)
# ─────────────────────────────────────────────────────────────────────────────
async def _closure_reminder() -> int:
    today = to_local(utcnow()).date()
    start, end = local_day_bounds(today)
    reminded = 0
    salons = await Salon.find(Salon.status == SalonStatus.OPEN).to_list()
    for salon in salons:
        if await CashClosure.find_one(
            CashClosure.salon_id == salon.id, CashClosure.day == today
        ):
            continue
        done = await Booking.find(
            Booking.salon_id == salon.id,
            Booking.status == BookingStatus.DONE,
            Booking.start >= start,
            Booking.start < end,
        ).count()
        if not done:
            continue
        await notify(
            salon.owner_id,
            NotificationType.CLOSURE_READY,
            "Clôture en attente",
            f"{salon.name} : {done} prestation(s) aujourd'hui, la journée n'est pas clôturée.",
            {"salon_id": str(salon.id)},
        )
        reminded += 1
    return reminded


@celery_app.task(name="lamssa.closure_reminder")
def closure_reminder():
    count = run_async(_closure_reminder())
    log.info("%d gérants relancés pour la clôture", count)
    return count


@celery_app.task(name="lamssa.notify_followers_portfolio")
def notify_followers_portfolio(staff_id: str, caption: str):
    """Prévient les clients d'un coiffeur qu'il vient de publier (§3.7)."""

    async def _run() -> int:
        from beanie import PydanticObjectId

        staff = await StaffMember.get(PydanticObjectId(staff_id))
        if not staff:
            return 0
        clients = await Booking.find(
            Booking.staff_id == staff.id, Booking.status == BookingStatus.DONE
        ).to_list()
        audience = {b.client_id for b in clients if b.client_id}
        for client_id in audience:
            await notify(
                client_id,
                NotificationType.NEW_PORTFOLIO,
                f"{staff.display_name} vient de publier",
                caption[:120] or "Découvrez sa dernière réalisation.",
                {"staff_id": staff_id},
            )
        return len(audience)

    return run_async(_run())


# ─────────────────────────────────────────────────────────────────────────────
# Annonces de promotions (§3.7, §3.10)
# ─────────────────────────────────────────────────────────────────────────────
async def _article_of(promo):
    """L'article visé par la promotion, produit ou prestation."""
    from app.models.documents import Product, Service
    from app.models.enums import PromotionTarget

    modele = Product if promo.target is PromotionTarget.PRODUCT else Service
    return await modele.get(promo.target_id)


async def _revendiquer_annonce(promo, now) -> bool:
    """Pose la marque d'annonce, et dit si c'est nous qui l'avons posée.

    En une seule opération, parce que deux envoyeurs peuvent se présenter en
    même temps : la tâche de fond lancée par la création d'une promotion, et
    le passage du cron. Lire puis écrire laisserait chacun croire qu'il est
    le premier — et le gérant comme ses clients verraient deux annonces.

    Un objet chargé avant le passage de l'autre porte encore `announced_at =
    None` en mémoire : seule la base sait la vérité, c'est donc elle qui
    tranche.
    """
    from app.models.documents import Promotion
    from app.services.annonce_service import filtre_annonce_promotion

    avant = await Promotion.get_pymongo_collection().find_one_and_update(
        filtre_annonce_promotion(promo.id), {"$set": {"announced_at": now}}
    )
    if avant is None:
        return False
    # Garder l'objet en mémoire d'accord avec la base : l'appelant peut s'en
    # resservir, et le cron le relit dans la même boucle.
    promo.announced_at = now
    return True


async def announce_promotion(promo) -> bool:
    """Annonce une promotion précise à ceux qui connaissent le salon.

    Extraite de la boucle du cron pour que la création d'une promotion déjà en
    cours puisse l'appeler tout de suite : un gérant qui lance une remise à
    l'instant n'a pas à attendre le prochain passage du cron pour que ses
    clients l'apprennent.

    Le droit d'envoyer s'obtient en posant la marque, jamais en la lisant :
    c'est la base qui n'en accorde qu'un.

    Renvoie vrai si une annonce est effectivement partie.
    """
    from app.models.documents import Salon
    from app.services.promotion_service import (
        announce_due,
        effective_price,
        promo_audience,
        promo_headline,
    )

    # Tronquée à la milliseconde, la précision que Mongo conserve : l'objet en
    # mémoire et la base disent ainsi la même chose.
    now = tronque_ms(utcnow())
    # Premier tri, sur ce que l'objet sait déjà : période, annulation, case
    # « prévenir ». Inutile d'écrire en base pour une promotion de la semaine
    # prochaine.
    if not announce_due(promo, now):
        return False

    # Puis la seule question qui ne se décide pas en mémoire.
    if not await _revendiquer_annonce(promo, now):
        return False

    article = await _article_of(promo)
    salon = await Salon.get(promo.salon_id)
    if article is None or salon is None:
        # L'article a été supprimé depuis : plus rien à annoncer. La marque
        # reste posée, pour ne pas réexaminer cette promotion à chaque passage.
        return False

    titre, corps = promo_headline(
        article.name,
        article.price,
        effective_price(article.price, promo, now),
        salon=salon.name,
    )
    for client_id in await promo_audience(promo.salon_id):
        await notify(
            client_id,
            NotificationType.NEW_PROMOTION,
            titre,
            corps,
            {
                "salon_id": str(promo.salon_id),
                "promotion_id": str(promo.id),
                "target": promo.target.value,
                "target_id": str(promo.target_id),
            },
        )
    return True


async def _announce_promotions() -> int:
    """Prévient les clients des promotions qui viennent de commencer.

    Le filet, pas le chemin principal : une promotion lancée sur-le-champ est
    annoncée par la route elle-même. Restent celles programmées pour plus
    tard, dont l'heure de départ ne peut être connue que par un passage
    régulier, et celles dont l'annonce immédiate a échoué.
    """
    from app.models.documents import Promotion

    now = utcnow()
    candidates = await Promotion.find(
        Promotion.announced_at == None,  # noqa: E711
        Promotion.announce == True,      # noqa: E712
        Promotion.active == True,        # noqa: E712
        Promotion.starts_at <= now,
        Promotion.ends_at > now,
    ).to_list()

    annoncees = 0
    for promo in candidates:
        if await announce_promotion(promo):
            annoncees += 1
    return annoncees


# ─────────────────────────────────────────────────────────────────────────────
# Nouveautés du rayon (§3.9)
# ─────────────────────────────────────────────────────────────────────────────
#
# Vit ici et non dans la route, parce que deux chemins l'appellent : la tâche
# de fond lancée par l'ajout d'un produit, et le rattrapage du cron. Une
# seconde implémentation finirait par diverger de la première, et c'est
# justement sur l'anti-doublon qu'il ne faut pas diverger.


async def _revendiquer_nouveaute(salon_id, now) -> tuple[bool, object]:
    """Pose la marque d'annonce du salon, et dit si c'est nous qui l'avons posée.

    En une seule opération : deux produits ajoutés coup sur coup donnent deux
    tâches de fond qui liraient toutes les deux « pas encore annoncé ». La
    base n'accorde le droit qu'une fois, parce qu'une fois la marque posée le
    filtre ne correspond plus.

    Renvoie aussi la marque précédente, pour pouvoir la rendre si rien ne part.
    """
    from app.models.documents import Salon
    from app.services.annonce_service import filtre_annonce_nouveaute

    avant = await Salon.get_pymongo_collection().find_one_and_update(
        filtre_annonce_nouveaute(salon_id, now),
        {"$set": {"products_announced_at": now}},
    )
    if avant is None:
        return False, None
    return True, avant.get("products_announced_at")


async def _rendre_la_marque(salon_id, notre_marque, precedente) -> None:
    """Remet la marque d'avant, pour qu'un prochain passage puisse réessayer.

    Le filtre ne vise que *notre* marque : si un autre envoi a revendiqué
    entre-temps, on ne touche pas à la sienne.
    """
    from app.models.documents import Salon
    from app.services.annonce_service import filtre_liberation_nouveaute

    await Salon.get_pymongo_collection().update_one(
        filtre_liberation_nouveaute(salon_id, notre_marque),
        {"$set": {"products_announced_at": precedente}},
    )


async def annoncer_nouveaute(salon_id, salon_name: str, product) -> bool:
    """Prévient ceux qui connaissent le salon qu'il a du nouveau.

    Même audience que les promotions : ceux qui y sont déjà venus et n'ont pas
    coupé les annonces. Prévenir toute la plateforme ferait de l'app un canal
    publicitaire.

    Si rien n'est parti, la marque est rendue — le rattrapage du cron pourra
    réessayer. Si l'envoi s'est interrompu en route, elle reste posée :
    re-notifier ceux qui ont déjà reçu coûte plus cher que de laisser les
    derniers sans nouvelle.

    Renvoie vrai si une annonce est effectivement partie.
    """
    from app.services.annonce_service import liberer_la_marque, nouveaute_headline
    from app.services.promotion_service import promo_audience

    # Tronquée à la milliseconde, la forme sous laquelle Mongo la rendra : la
    # marque qu'on garde pour la libération vaut alors exactement celle qui
    # est en base, et toute relecture peut la comparer sans surprise.
    now = tronque_ms(utcnow())
    revendique, precedente = await _revendiquer_nouveaute(salon_id, now)
    if not revendique:
        return False

    envoyes = 0
    try:
        titre, corps = nouveaute_headline(
            product.name, salon=salon_name, prix=product.price
        )
        for client_id in await promo_audience(salon_id):
            await notify(
                client_id,
                NotificationType.NEW_PRODUCT,
                titre,
                corps,
                {"salon_id": str(salon_id), "product_id": str(product.id)},
            )
            envoyes += 1
    except Exception:  # noqa: BLE001 — l'annonce n'est pas le sujet de l'appelant
        log.exception(
            "Annonce du produit %s échouée après %d envoi(s)", product.id, envoyes
        )
        if liberer_la_marque(envoyes):
            await _rendre_la_marque(salon_id, now, precedente)
        return False
    return True


async def _announce_new_products() -> int:
    """Rattrape les annonces de nouveautés qui ne sont pas parties.

    Une tâche de fond ne survit pas à l'arrêt du processus : un déploiement,
    un manque de mémoire, une instance gratuite qui s'endort, et l'annonce
    disparaît sans laisser de trace. Le filet est le même que pour les
    promotions — un passage régulier qui repose la question.

    La liste d'attente, c'est la collection des produits elle-même : un
    produit créé récemment dont le salon ne porte pas de marque est, par
    construction, un produit dont l'annonce n'est pas partie. Le droit
    d'envoyer reste la revendication, qui porte déjà la fenêtre anti-spam —
    ce passage ne peut donc pas doubler ce qui est déjà annoncé.
    """
    from app.models.documents import Product, Salon
    from app.services.annonce_service import (
        MAX_SALONS_PAR_PASSAGE,
        filtre_nouveautes_en_attente,
    )

    now = tronque_ms(utcnow())
    recents = (
        await Product.find(filtre_nouveautes_en_attente(now))
        .sort("-created_at")
        .to_list()
    )

    # Un seul produit par salon : le plus récent, c'est celui qu'on nomme.
    # Annoncer chaque produit séparément reviendrait à enlever la fenêtre.
    par_salon: dict = {}
    for produit in recents:
        par_salon.setdefault(produit.salon_id, produit)

    annonces = 0
    for salon_id, produit in list(par_salon.items())[:MAX_SALONS_PAR_PASSAGE]:
        salon = await Salon.get(salon_id)
        if salon is None:
            continue
        if await annoncer_nouveaute(salon_id, salon.name, produit):
            annonces += 1
    return annonces


async def _close_promotions() -> int:
    """Prévient le gérant que sa promotion est arrivée à son terme.

    Le prix est déjà revenu au tarif plein sans que rien ne soit basculé — la
    promotion ne vaut que dans sa période. Cette notification sert au gérant à
    décider de la reconduire, pas au système à changer d'état.
    """
    from app.models.documents import Promotion, Salon
    from app.services.promotion_service import ended_headline, ended_notice_due

    now = utcnow()
    finies = await Promotion.find(
        Promotion.ended_notified_at == None,  # noqa: E711
        {"announced_at": {"$ne": None}},
        Promotion.ends_at <= now,
    ).to_list()

    prevenus = 0
    for promo in finies:
        if not ended_notice_due(promo, now):
            continue
        promo.ended_notified_at = now
        await promo.save()

        article = await _article_of(promo)
        salon = await Salon.get(promo.salon_id)
        if article is None or salon is None:
            continue
        titre, corps = ended_headline(article.name, salon.name)
        await notify(
            salon.owner_id,
            NotificationType.PROMOTION_ENDED,
            titre,
            corps,
            {"salon_id": str(promo.salon_id), "promotion_id": str(promo.id)},
        )
        prevenus += 1
    return prevenus


@celery_app.task(name="lamssa.announce_promotions")
def announce_promotions():
    count = run_async(_announce_promotions())
    log.info("%d promotion(s) annoncée(s)", count)
    return count


@celery_app.task(name="lamssa.close_promotions")
def close_promotions():
    count = run_async(_close_promotions())
    log.info("%d promotion(s) terminée(s) signalée(s)", count)
    return count
