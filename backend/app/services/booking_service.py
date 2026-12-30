"""Logique métier réservation : durées, créneaux, verrou anti-conflit, machine à états."""
from datetime import date, datetime, timedelta

from beanie import PydanticObjectId
from fastapi import HTTPException, status
from fastapi.encoders import jsonable_encoder

from app.core.config import settings
from app.core.db import redis
from app.core.timeutils import as_utc, day_key, local_day_bounds, to_local, utcnow
from app.models.documents import (
    Booking,
    DEFAULT_HOURS,
    DayHours,
    Salon,
    Service,
    StaffMember,
    TimeOff,
    User,
)
from app.models.enums import (
    ACTIVE_BOOKING_STATUSES,
    BOOKING_TRANSITIONS,
    BookingSource,
    BookingStatus,
    Role,
    SalonStatus,
)
from app.services.availability import Interval, free_slots, slot_is_free
from app.services.promotion_service import promo_totals


# ─────────────────────────────────────────────────────────────────────────────
# Services & durées
# ─────────────────────────────────────────────────────────────────────────────
async def resolve_services(
    salon_id: PydanticObjectId, service_ids: list[PydanticObjectId]
) -> list[Service]:
    """Charge les services demandés en vérifiant qu'ils appartiennent bien au salon."""
    if not service_ids:
        raise HTTPException(status.HTTP_400_BAD_REQUEST, "Aucun service sélectionné")
    services = await Service.find({"_id": {"$in": service_ids}}).to_list()
    found = {s.id for s in services}
    if len(found) != len(set(service_ids)):
        raise HTTPException(status.HTTP_404_NOT_FOUND, "Service introuvable")
    for s in services:
        if s.salon_id != salon_id:
            raise HTTPException(
                status.HTTP_400_BAD_REQUEST, f"Le service « {s.name} » n'est pas de ce salon"
            )
        if not s.active:
            raise HTTPException(
                status.HTTP_400_BAD_REQUEST, f"Le service « {s.name} » n'est plus proposé"
            )
    return services


def total_duration(services: list[Service]) -> int:
    """Durée bloquée dans l'agenda : somme des durées + buffers (§3.3)."""
    return sum(s.duration_min + s.buffer_min for s in services)


def total_price(services: list[Service]) -> float:
    return round(sum(s.price for s in services), 2)


# ─────────────────────────────────────────────────────────────────────────────
# Disponibilités
# ─────────────────────────────────────────────────────────────────────────────
def salon_day_hours(salon: Salon, day: date) -> DayHours:
    return salon.hours.get(day_key(day)) or DEFAULT_HOURS[day_key(day)]


async def busy_intervals(
    staff_id: PydanticObjectId, window_start: datetime, window_end: datetime
) -> list[Interval]:
    """RDV actifs + congés du coiffeur sur la fenêtre — tout ce qui bloque un créneau."""
    bookings = await Booking.find(
        Booking.staff_id == staff_id,
        {"status": {"$in": ACTIVE_BOOKING_STATUSES}},
        Booking.start < window_end,
        Booking.end > window_start,
    ).to_list()
    time_off = await TimeOff.find(
        TimeOff.staff_id == staff_id,
        TimeOff.start < window_end,
        TimeOff.end > window_start,
    ).to_list()
    return [Interval(as_utc(b.start), as_utc(b.end)) for b in bookings] + [
        Interval(as_utc(t.start), as_utc(t.end)) for t in time_off
    ]


def unavailability_reason(
    *,
    salon_closed: bool,
    staff_unavailable: bool,
    is_day_off: bool,
    slot_count: int,
) -> str | None:
    """Pourquoi un jour n'est pas réservable — du plus structurel au plus
    conjoncturel.

    L'ordre n'est pas décoratif. Un salon fermé explique déjà l'absence de
    créneaux : annoncer « complet » ce jour-là enverrait le client réessayer
    demain alors que le problème est ailleurs. À l'inverse « complet » ne se
    dit que lorsque le coiffeur travaillait vraiment.
    """
    if salon_closed:
        return "salon_closed"
    if staff_unavailable:
        return "staff_unavailable"
    if is_day_off:
        return "day_off"
    if slot_count == 0:
        return "full"
    return None


async def day_availability(
    *,
    staff: StaffMember,
    salon: Salon,
    start_day: date,
    days: int = 14,
    service_ids: list[PydanticObjectId] | None = None,
) -> list[dict]:
    """Disponibilité jour par jour, avec le motif quand il n'y a rien.

    Le calendrier client proposait 14 jours identiques : il fallait taper
    chaque jour pour découvrir qu'il était vide. Pire, « complet » et « le
    coiffeur est en congé » se ressemblaient — le client réessayait au lieu de
    changer de coiffeur. Le motif remonte donc avec la disponibilité.
    """
    resultat: list[dict] = []
    for offset in range(days):
        jour = start_day + timedelta(days=offset)
        creneaux = await available_slots(
            staff=staff, salon=salon, day=jour, service_ids=service_ids
        )
        libres = len(creneaux["slots"])

        motif = unavailability_reason(
            salon_closed=salon.status is SalonStatus.CLOSED
            or salon_day_hours(salon, jour).closed,
            staff_unavailable=not staff.available,
            is_day_off=day_key(jour) in (staff.days_off or []),
            slot_count=libres,
        )

        resultat.append(
            {
                "date": str(jour),
                "available": libres > 0,
                "slot_count": libres,
                "reason": motif,
            }
        )
    return resultat


async def available_slots(
    *,
    staff: StaffMember,
    salon: Salon,
    day: date,
    service_ids: list[PydanticObjectId] | None = None,
) -> dict:
    """Créneaux libres d'un coiffeur pour un jour donné (§6 GET /staff/{id}/slots)."""
    if not staff.available or salon.status is SalonStatus.CLOSED:
        return {"date": str(day), "duration_min": 0, "slots": []}

    # Repos hebdomadaire du coiffeur : le salon peut être ouvert sans que lui
    # le soit.
    if day_key(day) in (staff.days_off or []):
        return {"date": str(day), "duration_min": 0, "slots": []}

    if service_ids:
        services = await resolve_services(salon.id, service_ids)
        _assert_staff_can_perform(staff, service_ids)
        duration = total_duration(services)
    else:
        # Sans service précisé, on montre la grille sur la plus courte prestation.
        catalogue = await Service.find(
            Service.salon_id == salon.id, Service.active == True  # noqa: E712
        ).to_list()
        if not catalogue:
            return {"date": str(day), "duration_min": 0, "slots": []}
        duration = min(s.duration_min + s.buffer_min for s in catalogue)

    start_bound, end_bound = local_day_bounds(day)
    busy = await busy_intervals(staff.id, start_bound, end_bound)
    slots = free_slots(
        day=day,
        hours=salon_day_hours(salon, day),
        busy=busy,
        duration_min=duration,
        step_min=settings.SLOT_STEP_MIN,
        now=utcnow(),
    )
    return {
        "date": str(day),
        "duration_min": duration,
        "slots": [
            {"time": to_local(s).strftime("%H:%M"), "start": s.isoformat()} for s in slots
        ],
    }


def _assert_staff_can_perform(staff: StaffMember, service_ids: list[PydanticObjectId]) -> None:
    """Un coiffeur n'exécute que les services que le gérant lui a autorisés (§3.5)."""
    if not staff.service_ids:
        return  # liste vide = polyvalent
    unauthorized = set(service_ids) - set(staff.service_ids)
    if unauthorized:
        raise HTTPException(
            status.HTTP_400_BAD_REQUEST,
            "Ce coiffeur ne réalise pas l'un des services demandés",
        )


async def suggest_alternatives(
    staff: StaffMember, salon: Salon, around: datetime, service_ids: list[PydanticObjectId]
) -> list[str]:
    """Créneaux de repli renvoyés avec un 409 (§5.3)."""
    day = to_local(around).date()
    result = await available_slots(
        staff=staff, salon=salon, day=day, service_ids=service_ids
    )
    return [s["start"] for s in result["slots"]][:6]


# ─────────────────────────────────────────────────────────────────────────────
# Création
# ─────────────────────────────────────────────────────────────────────────────
async def create_booking(
    *,
    salon: Salon,
    staff: StaffMember,
    client_id: PydanticObjectId | None,
    service_ids: list[PydanticObjectId],
    start: datetime,
    source: BookingSource = BookingSource.APP,
    client_name: str = "",
    client_phone: str = "",
    note: str = "",
    pay_online: bool = False,
) -> Booking:
    """Crée un RDV en garantissant l'absence de double réservation.

    Verrou Redis `SETNX` (course entre requêtes concurrentes) + re-vérification en base
    à l'intérieur du verrou (source de vérité), comme spécifié §4.3.
    """
    start = as_utc(start)
    # Un walk-in décrit un client déjà sur place : il peut donc être saisi en cours de
    # prestation et hors des horaires affichés (ouverture anticipée, service tardif).
    # Le refuser fausserait la caisse, ce que le walk-in existe précisément pour éviter.
    is_walkin = source is BookingSource.WALKIN

    if staff.salon_id != salon.id:
        raise HTTPException(status.HTTP_400_BAD_REQUEST, "Ce coiffeur n'est pas de ce salon")
    if not staff.available and not is_walkin:
        raise HTTPException(status.HTTP_409_CONFLICT, "Ce coiffeur est indisponible")
    if salon.status is SalonStatus.CLOSED and not is_walkin:
        raise HTTPException(status.HTTP_409_CONFLICT, "Ce salon est actuellement fermé")
    if start <= utcnow() and not is_walkin:
        raise HTTPException(status.HTTP_400_BAD_REQUEST, "Créneau dans le passé")

    services = await resolve_services(salon.id, service_ids)
    _assert_staff_can_perform(staff, service_ids)
    duration = total_duration(services)
    end = start + timedelta(minutes=duration)

    lock_key = f"lock:staff:{staff.id}:{start.isoformat()}"
    if not await redis.set(lock_key, "1", nx=True, ex=settings.SLOT_LOCK_TTL_SEC):
        raise HTTPException(
            status.HTTP_409_CONFLICT, "Créneau en cours de réservation, réessayez"
        )
    try:
        busy = await busy_intervals(staff.id, start - timedelta(hours=12), end + timedelta(hours=12))
        if is_walkin:
            # Hors horaires toléré, mais jamais deux clients sur la même chaise.
            free = not any(b.overlaps(start, end) for b in busy)
        else:
            free = slot_is_free(
                start=start,
                duration_min=duration,
                day_hours=salon_day_hours(salon, to_local(start).date()),
                busy=busy,
            )
        if not free:
            raise HTTPException(
                status.HTTP_409_CONFLICT,
                {
                    "message": "Créneau indisponible",
                    "alternatives": await suggest_alternatives(
                        staff, salon, start, service_ids
                    ),
                },
            )

        prix = await promo_totals(salon.id, services)
        booking = Booking(
            salon_id=salon.id,
            staff_id=staff.id,
            client_id=client_id,
            service_ids=service_ids,
            service_names=[s.name for s in services],
            # Prix promotionnel compris, puis figé : une promotion qui se
            # termine demain ne renchérit pas un client qui a déjà réservé.
            # Le prix catalogue du même instant est gardé à côté : lui seul
            # dira plus tard ce que la remise a concédé.
            price_total=prix["final"],
            base_price_total=prix["base"],
            start=start,
            end=end,
            source=source,
            client_name=client_name,
            client_phone=client_phone,
            note=note,
            status=initial_status(source=source, pay_online=pay_online),
        )
        await booking.insert()
        return booking
    finally:
        await redis.delete(lock_key)


def initial_status(*, source: BookingSource, pay_online: bool) -> BookingStatus:
    """Statut d'un RDV à sa création.

    Un RDV payé au salon restait « en attente » sans que personne ne puisse le
    confirmer dans l'app, et la tâche des RDV non payés l'annulait au bout de
    quinze minutes : le salon perdait tous ses clients. Le créneau a été vérifié
    libre à la réservation, il est donc confirmé d'office. Seul un paiement en
    ligne attend : c'est pour lui que l'expiration existe.
    """
    if source is BookingSource.WALKIN or not pay_online:
        return BookingStatus.CONFIRMED
    return BookingStatus.PENDING


# ─────────────────────────────────────────────────────────────────────────────
# Transitions d'état (§5.5)
# ─────────────────────────────────────────────────────────────────────────────
def assert_transition(current: BookingStatus, target: BookingStatus) -> None:
    if target not in BOOKING_TRANSITIONS[current]:
        raise HTTPException(
            status.HTTP_409_CONFLICT, f"Transition {current} → {target} interdite"
        )


async def apply_transition(
    booking: Booking, target: BookingStatus, actor: User | None = None, reason: str = ""
) -> Booking:
    """`actor` est None pour les transitions déclenchées par le système (webhook, worker)."""
    assert_transition(booking.status, target)
    if target is BookingStatus.CANCELLED:
        booking.cancelled_by = actor.id if actor else None
        booking.cancel_reason = reason
    booking.status = target
    booking.updated_at = utcnow()
    await booking.save()
    return booking


async def assert_can_cancel(
    booking: Booking, salon: Salon, actor: User, *, for_salon: bool | None = None
) -> None:
    """Le client respecte la fenêtre d'annulation du salon ; le salon peut toujours annuler.

    `for_salon` dit si l'acteur agit pour CE salon. Le rôle du compte ne le dit
    pas : un gérant qui réserve ailleurs y est un client comme un autre, et
    échappait jusqu'ici au délai d'annulation.
    """
    pour_le_salon = (
        for_salon if for_salon is not None else actor.role in (Role.OWNER, Role.STAFF)
    )
    if pour_le_salon:
        return
    window = timedelta(hours=salon.cancellation_window_h or settings.DEFAULT_CANCEL_WINDOW_H)
    if as_utc(booking.start) - utcnow() < window:
        raise HTTPException(
            status.HTTP_409_CONFLICT,
            f"Annulation impossible à moins de {salon.cancellation_window_h} h du RDV — "
            "contactez le salon",
        )


# ─────────────────────────────────────────────────────────────────────────────
# Identité du client dans l'agenda du salon
# ─────────────────────────────────────────────────────────────────────────────
def attach_client_identity(
    bookings: list[dict], accounts: dict[str, tuple[str, str]]
) -> list[dict]:
    """Complète nom et téléphone des RDV pris dans l'app, depuis le compte client.

    Seuls les walk-in portaient un nom : un RDV réservé dans l'app s'affichait
    « Client », et le salon ne savait pas qui venait ni qui appeler en cas de
    retard. Ce qui a été saisi sur le RDV — walk-in — n'est jamais écrasé.
    """
    resultat = []
    for b in bookings:
        rdv = dict(b)
        compte = accounts.get(str(rdv.get("client_id") or ""))
        if compte:
            nom, telephone = compte
            if not (rdv.get("client_name") or "").strip():
                rdv["client_name"] = nom
            if not (rdv.get("client_phone") or "").strip():
                rdv["client_phone"] = telephone
        resultat.append(rdv)
    return resultat


async def bookings_with_clients(bookings: list[Booking]) -> list[dict]:
    """Les RDV d'un agenda, avec le nom et le téléphone de leur client.

    Lus à l'affichage plutôt que figés à la réservation : les RDV déjà pris
    en profitent, et un client qui corrige son nom apparaît à jour.
    """
    ids = list({b.client_id for b in bookings if b.client_id})
    comptes = (
        {str(u.id): (u.name, u.phone) for u in await User.find({"_id": {"$in": ids}}).to_list()}
        if ids
        else {}
    )
    return attach_client_identity(jsonable_encoder(bookings), comptes)

