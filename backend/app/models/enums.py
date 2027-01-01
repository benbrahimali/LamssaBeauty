"""Énumérations du domaine LAMSSA (cf. cahier des charges §4.4)."""
from enum import Enum


class Role(str, Enum):
    CLIENT = "CLIENT"
    STAFF = "STAFF"
    OWNER = "OWNER"


class SalonVerification(str, Enum):
    """Validation d'un salon par LAMSSA avant qu'il ne s'ouvre au public (§2.5).

    Un gérant crée son salon dès l'inscription et le prépare aussitôt ; les
    clients ne le voient qu'une fois vérifié. Les salons antérieurs à cette règle
    n'ont pas le champ et restent visibles : les cacher d'un coup effacerait de
    l'app des salons qui reçoivent déjà des clients.
    """
    PENDING = "pending"
    VERIFIED = "verified"
    REJECTED = "rejected"


class SalonType(str, Enum):
    BARBERSHOP = "barbershop"
    FEMME = "femme"
    MIXTE = "mixte"
    MARIEES = "mariees"


class SalonStatus(str, Enum):
    OPEN = "open"
    CLOSED = "closed"          # fermeture temporaire / congés (§2.4 "Should")


class BookingStatus(str, Enum):
    PENDING = "PENDING"
    CONFIRMED = "CONFIRMED"
    IN_PROGRESS = "IN_PROGRESS"
    DONE = "DONE"
    CANCELLED = "CANCELLED"
    NO_SHOW = "NO_SHOW"


#: Machine à états du RDV (§5.5). Toute transition hors de cette table est refusée.
BOOKING_TRANSITIONS: dict[BookingStatus, set[BookingStatus]] = {
    BookingStatus.PENDING: {BookingStatus.CONFIRMED, BookingStatus.CANCELLED},
    BookingStatus.CONFIRMED: {
        BookingStatus.IN_PROGRESS,
        BookingStatus.CANCELLED,
        BookingStatus.NO_SHOW,
    },
    BookingStatus.IN_PROGRESS: {BookingStatus.DONE, BookingStatus.CANCELLED},
    BookingStatus.DONE: set(),
    BookingStatus.CANCELLED: set(),
    # Un client marqué absent par erreur (ou par la tâche du lendemain) a pu
    # venir : le salon doit pouvoir l'encaisser quand même.
    BookingStatus.NO_SHOW: {BookingStatus.IN_PROGRESS},
}

#: Statuts qui occupent réellement un créneau dans l'agenda.
ACTIVE_BOOKING_STATUSES = [
    BookingStatus.PENDING,
    BookingStatus.CONFIRMED,
    BookingStatus.IN_PROGRESS,
]


class PaymentMethod(str, Enum):
    CASH = "cash"
    CARD = "card"              # TPE du salon
    ONLINE = "online"          # Konnect / Flouci


class PaymentStatus(str, Enum):
    NONE = "none"
    PENDING = "pending"
    PAID = "paid"
    FAILED = "failed"
    REFUNDED = "refunded"


class AdvanceStatus(str, Enum):
    """Cycle de vie d'une tséb9a (avance sur salaire)."""
    PENDING = "pending"
    APPROVED = "approved"
    REJECTED = "rejected"
    SETTLED = "settled"        # déduite lors d'une clôture de caisse


class CommissionType(str, Enum):
    """Modes de split configurables par employé (§3.4)."""
    PERCENT = "percent"        # ex. 50/50, 60/40
    FIXED_PLUS_PERCENT = "fixed_plus_percent"   # fixe garanti + % au-delà
    SALON_KEEPS_ALL = "salon_keeps_all"         # employé salarié


class BookingSource(str, Enum):
    APP = "app"
    WALKIN = "walkin"          # client hors app saisi par le gérant (§3.3)


class ReviewStatus(str, Enum):
    PUBLISHED = "published"
    HIDDEN = "hidden"          # modération basique (§3.8)


class NotificationType(str, Enum):
    BOOKING_CONFIRMED = "booking_confirmed"
    BOOKING_CANCELLED = "booking_cancelled"
    REMINDER_J1 = "reminder_j1"
    REMINDER_H2 = "reminder_h2"
    YOUR_TURN = "your_turn"
    ADVANCE_DECIDED = "advance_decided"
    ADVANCE_REQUESTED = "advance_requested"
    CLOSURE_READY = "closure_ready"
    NEW_PORTFOLIO = "new_portfolio"
    NEW_REVIEW = "new_review"
    REEL_LIKED = "reel_liked"
    SALON_VERIFIED = "salon_verified"
    SALON_REJECTED = "salon_rejected"
    SALON_PENDING = "salon_pending"      # à l'administrateur : un salon attend
    PAYMENT_VOIDED = "payment_voided"    # au coiffeur : un encaissement a été annulé
    PAYROLL_PAID = "payroll_paid"        # au coiffeur : sa paie a été versée
    LOW_STOCK = "low_stock"              # au gérant : un produit s'épuise
    NEW_PROMOTION = "new_promotion"      # au client : une remise commence dans un salon qu'il connaît
    NEW_PRODUCT = "new_product"          # au client : un salon qu'il connaît a garni son rayon
    BACK_IN_STOCK = "back_in_stock"      # au client : le produit qu'il attendait est revenu
    PROMOTION_ENDED = "promotion_ended"  # au gérant : sa promotion vient de se terminer


class StockState(str, Enum):
    """État d'un produit, déduit de son stock — jamais saisi (§3.9).

    Laisser le gérant cocher « disponible » à la main ferait mentir le rayon
    dès la première vente oubliée.
    """
    IN_STOCK = "in_stock"
    LOW = "low"                  # sous le seuil que le gérant a fixé
    OUT_OF_STOCK = "out_of_stock"


class PromotionTarget(str, Enum):
    """Ce sur quoi porte une promotion (§3.10)."""
    PRODUCT = "product"
    SERVICE = "service"


class PresentationStyle(str, Enum):
    """Style de présentation, **choisi par la personne** (§2.4).

    Jamais déduit d'un visage. Déduire le genre de quelqu'un sur une photo,
    c'est se tromper tôt ou tard, et se tromper là-dessus blesse. L'ancien
    système n'avait même pas ce champ : il retombait sur « homme » par défaut,
    et une cliente recevait l'illustration d'un homme.

    Le modèle peut regarder des cheveux et une barbe — ce sont les éléments
    nécessaires à la prestation. Il ne qualifie pas la personne.
    """
    FEMININE = "feminine"
    MASCULINE = "masculine"
    MIXED = "mixed"
    CUSTOM = "custom"      # la personne décrit elle-même ce qu'elle veut voir


class StyleGoal(str, Enum):
    """Ce que la personne veut essayer (§2.4).

    Sans ce champ, toute demande devenait une coupe de cheveux : quelqu'un qui
    voulait un brushing pour un mariage recevait des conseils de dégradé.
    """
    HAIRCUT = "haircut"
    BEARD = "beard"
    BRUSHING = "brushing"
    HAIRSTYLE = "hairstyle"
    HAIR_COLOR = "hair_color"
    HIGHLIGHTS = "highlights"
    MAKEUP = "makeup"
    BEAUTY = "beauty"
    FASHION = "fashion"    # inspiration seule : aucun salon ne vend une tenue


class Occasion(str, Enum):
    """Pour quoi faire. Facultatif, mais il change tout le conseil : un
    brushing de tous les jours n'est pas un brushing de mariage."""
    DAILY = "daily"
    WEDDING = "wedding"
    ENGAGEMENT = "engagement"
    EVENING = "evening"
    INTERVIEW = "interview"


class StockReason(str, Enum):
    """Pourquoi le stock a bougé (§3.9).

    Sans raison, un stock qui baisse ne distingue plus une vente d'une casse,
    et personne ne peut expliquer l'écart en fin de mois.
    """
    RESTOCK = "restock"          # réapprovisionnement
    SALE = "sale"                # vendu au comptoir
    LOSS = "loss"                # casse, péremption, vol
    CORRECTION = "correction"    # inventaire : le rayon fait foi


class ChargePeriod(str, Enum):
    """Rythme d'une charge fixe du salon (§3.4)."""
    WEEKLY = "weekly"
    MONTHLY = "monthly"
    YEARLY = "yearly"


class CashMovementType(str, Enum):
    """Mouvements d'espèces qui ne passent par aucune prestation (§3.4)."""
    OPENING_FLOAT = "opening_float"   # fond de caisse déclaré le matin
    DEPOSIT = "deposit"               # le gérant remet de l'argent dans le tiroir
    WITHDRAWAL = "withdrawal"         # prélèvement, dépôt en banque, achat hors salon


class PaymentSource(str, Enum):
    """D'où sort l'argent d'une dépense ou d'une tséb9a.

    Une charge payée par virement ne touche pas le tiroir : sans cette
    distinction, le solde théorique de la caisse serait faux tous les mois.
    """
    CASH = "cash"                     # du tiroir
    BANK = "bank"                     # virement, chèque, carte du salon


class SubscriptionStatus(str, Enum):
    TRIAL = "trial"
    ACTIVE = "active"
    EXPIRED = "expired"
