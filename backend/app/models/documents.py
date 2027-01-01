"""Documents Beanie — collections MongoDB (cf. cahier des charges §4.4)."""
from datetime import date, datetime, timezone

import pymongo
from beanie import Document, PydanticObjectId
from pydantic import BaseModel, Field
from pymongo import IndexModel

from app.models.enums import (
    AdvanceStatus,
    ChargePeriod,
    BookingSource,
    BookingStatus,
    CashMovementType,
    CommissionType,
    NotificationType,
    PaymentMethod,
    PaymentSource,
    PaymentStatus,
    PresentationStyle,
    ReviewStatus,
    Role,
    SalonStatus,
    SalonType,
    PromotionTarget,
    SalonVerification,
    StockReason,
    SubscriptionStatus,
)


def utcnow() -> datetime:
    return datetime.now(timezone.utc)


class GeoPoint(BaseModel):
    """GeoJSON Point — attention à l'ordre MongoDB : [longitude, latitude]."""
    type: str = "Point"
    coordinates: list[float]

    @property
    def lng(self) -> float:
        return self.coordinates[0]

    @property
    def lat(self) -> float:
        return self.coordinates[1]


class DayHours(BaseModel):
    """Horaires d'une journée. `closed=True` => le salon ne travaille pas ce jour."""
    closed: bool = False
    open: str = "09:00"
    close: str = "19:00"
    # Pause déjeuner optionnelle, ex. ("12:30", "13:30")
    break_start: str | None = None
    break_end: str | None = None


DEFAULT_HOURS: dict[str, DayHours] = {
    d: DayHours() for d in ("mon", "tue", "wed", "thu", "fri", "sat")
} | {"sun": DayHours(closed=True)}


# ─────────────────────────────────────────────────────────────────────────────
# Utilisateurs & salons
# ─────────────────────────────────────────────────────────────────────────────
def may_open_salon(
    *,
    role: Role,
    pro_access: bool,
    pro_access_until: datetime | None = None,
    now: datetime | None = None,
) -> bool:
    """Ce compte peut-il ouvrir un salon ?

    La règle ne peut pas reposer sur le rôle seul : on ne devient gérant qu'en
    créant un salon, donc exiger d'être gérant pour en créer un serait
    circulaire et plus aucun salon ne pourrait naître. Elle repose sur une
    capacité portée par le compte — accordée aujourd'hui par l'administration,
    demain par un abonnement payé.

    Un gérant installé garde le droit quoi qu'il arrive : son salon existe, le
    lui refuser l'empêcherait seulement d'en ouvrir un second. Lui facturer un
    abonnement est un sujet ; lui retirer son outil de travail en est un autre.

    Fonction libre plutôt que méthode : elle se teste sans connexion à la base,
    comme les autres règles du domaine.
    """
    if role is Role.OWNER:
        return True
    if not pro_access:
        return False
    if pro_access_until is None:
        return True
    # Un abonnement expiré ne vaut pas mieux qu'aucun abonnement.
    return pro_access_until > (now or utcnow())


def may_self_activate_pro(*, has_staff_profile: bool) -> bool:
    """Un compte peut-il se déclarer professionnel lui-même (« عندي صالون ») ?

    Le gérant ouvre son salon dès l'inscription : c'est la vérification du
    salon, pas l'accès au formulaire, qui protège les clients. Un coiffeur
    employé en est exclu — travailler dans un salon ne fait pas de lui le
    gérant d'un autre, et le laisser s'activer seul viderait la règle.
    """
    return not has_staff_profile


def may_have_avatar(*, role: Role, has_staff_profile: bool) -> bool:
    """Photo de profil réservée aux coiffeurs et aux gérants.

    Ce sont eux qu'on voit dans les cartes : les visages d'un salon font partie
    de sa vitrine. Un client n'est affiché nulle part — lui ouvrir l'envoi
    ferait stocker, et modérer, des photos que personne ne regarde.
    """
    return role is Role.OWNER or has_staff_profile


#: Statuts qui tiennent un salon hors de la vue du public.
HIDDEN_VERIFICATION = (SalonVerification.PENDING.value, SalonVerification.REJECTED.value)

#: Filtre Mongo des salons visibles du public.
#:
#: `$nin` plutôt que `== "verified"` : un salon antérieur à la vérification n'a
#: pas le champ, et il doit rester visible.
PUBLIC_SALON_FILTER = {"verification_status": {"$nin": list(HIDDEN_VERIFICATION)}}


def salon_is_public(verification_status: SalonVerification | str | None) -> bool:
    """Même règle que `PUBLIC_SALON_FILTER`, pour un salon déjà chargé."""
    return verification_status not in HIDDEN_VERIFICATION


def salons_hidden_from(
    hidden: list[tuple[PydanticObjectId, PydanticObjectId]],
    *,
    viewer_id: PydanticObjectId | None,
    is_admin: bool = False,
    member_of: set[PydanticObjectId] = frozenset(),
) -> list[PydanticObjectId]:
    """Parmi les salons non vérifiés `(salon_id, owner_id)`, ceux que ce
    visiteur ne doit pas voir.

    Le gérant, son équipe et l'administration voient le salon en préparation :
    sans cela, le gérant ne pourrait pas vérifier ce qu'il met en place.
    """
    if is_admin:
        return []
    return [
        salon_id
        for salon_id, owner_id in hidden
        if viewer_id is None or (owner_id != viewer_id and salon_id not in member_of)
    ]


class User(Document):
    phone: str
    name: str = ""
    role: Role = Role.CLIENT

    # Administrateur de la plateforme.
    #
    # Volontairement distinct de `role` : celui-ci décrit la place d'un compte
    # DANS un salon (client, coiffeur, gérant) et toute l'app en dépend. Y
    # ajouter un quatrième rôle aurait forcé chaque écran mobile à gérer un cas
    # qui ne le concerne pas. Un administrateur reste donc un client ordinaire
    # côté application ; le drapeau n'ouvre que la console.
    is_admin: bool = False

    # Droit d'ouvrir un salon sur la plateforme.
    #
    # Volontairement distinct de `role` : le rôle décrit la place d'un compte
    # DANS un salon (client, coiffeur, gérant), cette capacité décrit l'accès à
    # l'offre professionnelle. Les confondre rendrait la règle circulaire — on
    # ne deviendrait gérant qu'en créant un salon, et créer un salon exigerait
    # d'être gérant : plus aucun salon ne pourrait naître.
    #
    # Aujourd'hui accordée par l'administration ; demain par un abonnement
    # payé. Seule la façon de l'accorder changera, pas le point de contrôle —
    # d'où la date d'échéance, déjà là pour l'abonnement à venir.
    pro_access: bool = False
    pro_access_until: datetime | None = None
    locale: str = "fr"                       # ar | fr (§2.5)
    avatar_url: str | None = None
    fcm_tokens: list[str] = []

    # Annonces de promotions (§3.10). Les rappels de rendez-vous, eux, ne se
    # coupent pas : ce sont des engagements pris, pas de la publicité.
    notify_promotions: bool = True
    is_active: bool = True
    created_at: datetime = Field(default_factory=utcnow)

    def may_open_salon(self, now: datetime | None = None) -> bool:
        """Ce compte peut-il ouvrir un salon ? Voir `may_open_salon`."""
        return may_open_salon(
            role=self.role,
            pro_access=self.pro_access,
            pro_access_until=self.pro_access_until,
            now=now,
        )

    class Settings:
        name = "users"
        indexes = [IndexModel([("phone", pymongo.ASCENDING)], unique=True)]


class Salon(Document):
    owner_id: PydanticObjectId
    name: str
    type: SalonType
    location: GeoPoint
    address: str = ""
    city: str = ""
    phone: str = ""
    photos: list[str] = []
    description: str = ""
    hours: dict[str, DayHours] = Field(default_factory=lambda: dict(DEFAULT_HOURS))

    # Caisse (§3.4)
    default_split_pct: float = 50.0

    # Part du pourboire revenant à l'employé. 100 % par défaut — c'est l'usage,
    # mais certains salons les mettent en commun ou les partagent.
    tip_staff_pct: float = 100.0

    # Objectif de chiffre d'affaires mensuel, fixé par le gérant. Zéro = pas
    # d'objectif : on n'invente pas une cible à sa place, il n'y aurait aucune
    # raison de la croire.
    monthly_revenue_target: float = 0.0

    # Chaque salon nomme ses postes de dépense comme il les tient dans son
    # cahier : imposer une liste unique obligerait à tout ranger dans « autre ».
    expense_categories: list[str] = Field(
        default_factory=lambda: ["produits", "loyer", "électricité", "eau",
                                 "entretien", "taxes", "autre"]
    )
    # Réservation (§3.3)
    cancellation_window_h: int = 2
    status: SalonStatus = SalonStatus.OPEN
    closed_until: datetime | None = None      # mode "salon fermé / congés"

    # Partage (§3.2, §8.3) — code court imprimé en QR sur la vitrine et
    # partagé sur WhatsApp. Volontairement lisible à l'œil : un client qui
    # n'arrive pas à scanner doit pouvoir le taper.
    public_code: str = ""

    # Dernière annonce de nouveauté envoyée aux clients du salon (§3.9).
    # Sans cette marque, un gérant qui saisit dix produits d'affilée enverrait
    # dix notifications à chacun de ses clients.
    products_announced_at: datetime | None = None

    # Avis (§3.8) — dénormalisés pour trier sans agrégation
    rating_avg: float = 0.0
    rating_count: int = 0

    # Abonnement plateforme (§3.6)
    subscription_status: SubscriptionStatus = SubscriptionStatus.TRIAL
    trial_ends_at: datetime | None = None

    # Vérification LAMSSA (§2.5). `None` = salon antérieur à la règle, visible :
    # un défaut à PENDING cacherait d'un coup tous les salons existants. Seule
    # la création pose PENDING explicitement.
    verification_status: SalonVerification | None = None
    verified_at: datetime | None = None
    rejection_reason: str = ""

    created_at: datetime = Field(default_factory=utcnow)

    class Settings:
        name = "salons"
        indexes = [
            IndexModel([("location", pymongo.GEOSPHERE)]),
            IndexModel([("type", pymongo.ASCENDING), ("status", pymongo.ASCENDING)]),
            IndexModel([("owner_id", pymongo.ASCENDING)]),
            # `partial` : les salons créés avant l'ajout du code ont une chaîne
            # vide, qu'un index unique classique refuserait en double.
            IndexModel(
                [("public_code", pymongo.ASCENDING)],
                unique=True,
                partialFilterExpression={"public_code": {"$gt": ""}},
            ),
        ]


class StaffMember(Document):
    """Un coiffeur/esthéticienne rattaché à un salon, avec sa chaise et sa commission."""
    salon_id: PydanticObjectId
    user_id: PydanticObjectId
    display_name: str = ""
    chair_number: int = 1
    service_ids: list[PydanticObjectId] = []   # services qu'il est autorisé à exécuter

    # Split configurable par employé (§3.4)
    commission_type: CommissionType = CommissionType.PERCENT
    commission_pct: float = 50.0
    commission_fixed: float = 0.0              # part fixe garantie par prestation

    bio: str = ""
    specialties: list[str] = []
    available: bool = True                     # false => congé / suspendu

    # Jours de repos hebdomadaires ('mon'..'sun'). Le salon peut ouvrir 6j/7
    # pendant qu'un coiffeur se repose le lundi : sans cette liste, ses
    # créneaux du lundi restaient réservables et le client se présentait pour
    # rien.
    days_off: list[str] = []
    is_owner: bool = False                     # un OWNER peut aussi couper (§3.1)

    # Statistiques publiques (§3.2)
    cuts_count: int = 0
    rating_avg: float = 0.0
    rating_count: int = 0
    portfolio_count: int = 0

    created_at: datetime = Field(default_factory=utcnow)

    class Settings:
        name = "staff_members"
        indexes = [
            IndexModel(
                [("salon_id", pymongo.ASCENDING), ("user_id", pymongo.ASCENDING)],
                unique=True,
            ),
            IndexModel([("user_id", pymongo.ASCENDING)]),
        ]


class Service(Document):
    salon_id: PydanticObjectId
    name: str
    name_ar: str = ""
    price: float
    duration_min: int

    # Commission propre à cette prestation. None = on retombe sur le taux du
    # coiffeur, puis sur celui du salon. Une couleur laisse moins de marge
    # qu'une coupe : imposer un taux unique fausserait l'un ou l'autre.
    commission_pct: float | None = None

    # Coût du produit consommé, retenu par le salon avant partage. Sans lui,
    # le salon paierait la moitié d'un produit qu'il a acheté seul.
    product_cost: float = 0.0
    buffer_min: int = 10                       # temps de battement (§3.3)
    category: str = ""
    description: str = ""
    active: bool = True

    class Settings:
        name = "services"
        indexes = [IndexModel([("salon_id", pymongo.ASCENDING), ("active", pymongo.ASCENDING)])]


class Product(Document):
    """Produit vendu au comptoir du salon (§3.9).

    À ne pas confondre avec `Service.product_cost`, qui est le coût d'un
    produit consommé pendant une prestation : ici, le produit est vendu tel
    quel au client, et il a son propre stock.
    """
    salon_id: PydanticObjectId
    name: str
    name_ar: str = ""
    description: str = ""
    photos: list[str] = []
    price: float
    category: str = ""

    # Le stock ne se modifie jamais directement : chaque variation passe par un
    # `StockMovement`, sinon un écart de rayon serait inexplicable.
    stock: int = 0

    # Au-dessous, le gérant est prévenu. Zéro = pas d'avertissement, mais la
    # rupture reste détectée.
    low_stock_threshold: int = 0

    # Dernière alerte envoyée : sans elle, chaque vente sous le seuil
    # renverrait la même notification jusqu'à ce qu'on les ignore toutes.
    low_stock_alerted_at: datetime | None = None

    active: bool = True
    created_at: datetime = Field(default_factory=utcnow)

    class Settings:
        name = "products"
        indexes = [
            IndexModel([("salon_id", pymongo.ASCENDING), ("active", pymongo.ASCENDING)]),
            # Le cron balaie les produits créés dans les deux dernières heures
            # pour rattraper les annonces non parties : sans cet index il
            # relirait toute la collection à chaque passage.
            IndexModel([("created_at", pymongo.DESCENDING)]),
            # La vitrine publique interroge les rayons de plusieurs salons à
            # la fois, triés du plus récent au plus ancien. `stock` n'y est
            # pas : il change à chaque vente, et l'index coûterait plus en
            # écriture qu'il ne rapporterait en lecture.
            IndexModel(
                [
                    ("salon_id", pymongo.ASCENDING),
                    ("active", pymongo.ASCENDING),
                    ("created_at", pymongo.DESCENDING),
                ]
            ),
        ]


class StockMovement(Document):
    """Entrée ou sortie de stock, avec sa raison (§3.9).

    Même principe que les mouvements de caisse : un stock qui a bougé sans
    trace est un stock que personne ne peut expliquer en fin de mois.
    """
    salon_id: PydanticObjectId
    product_id: PydanticObjectId

    #: Positif pour une entrée, négatif pour une sortie.
    delta: int

    #: Stock obtenu après le mouvement, figé : le prix et le stock d'aujourd'hui
    #: ne doivent pas réécrire l'historique.
    stock_after: int
    reason: StockReason
    note: str = ""
    created_by: PydanticObjectId
    created_at: datetime = Field(default_factory=utcnow)

    class Settings:
        name = "stock_movements"
        indexes = [
            IndexModel([("product_id", pymongo.ASCENDING), ("created_at", pymongo.DESCENDING)]),
            IndexModel([("salon_id", pymongo.ASCENDING), ("created_at", pymongo.DESCENDING)]),
        ]


class Promotion(Document):
    """Remise à durée limitée sur un produit ou une prestation (§3.10).

    Elle ne s'« active » pas : elle vaut si l'instant présent tombe dans sa
    période. Sur un hébergement sans worker permanent, une promotion pilotée
    par une tâche de fond resterait affichée après sa date de fin.
    """
    salon_id: PydanticObjectId
    target: PromotionTarget
    target_id: PydanticObjectId

    #: Deux façons de dire la remise. Le prix promis l'emporte quand les deux
    #: sont là : c'est le chiffre que le gérant a écrit.
    discount_pct: float | None = None
    promo_price: float | None = None

    starts_at: datetime
    ends_at: datetime

    #: Annulée avant terme par le gérant. La période, elle, ne se contourne pas.
    active: bool = True

    #: Le gérant veut-il prévenir ses clients ? Une remise discrète, pour
    #: écouler un fond de rayon, n'a pas à réveiller tout le fichier client.
    announce: bool = True

    #: Marques d'envoi. Sans elles, le cron qui tourne toutes les cinq minutes
    #: réexpédierait la même annonce à chaque passage.
    announced_at: datetime | None = None
    ended_notified_at: datetime | None = None

    created_at: datetime = Field(default_factory=utcnow)

    class Settings:
        name = "promotions"
        indexes = [
            IndexModel([("salon_id", pymongo.ASCENDING), ("ends_at", pymongo.DESCENDING)]),
            IndexModel([("target_id", pymongo.ASCENDING), ("active", pymongo.ASCENDING)]),
        ]


class BeautyProfile(Document):
    """Comment la personne veut être représentée (§2.4).

    Une collection à part, et pas un champ de `User` : c'est une préférence
    d'essayage, pas une donnée d'identité. La distinction compte — `User` est lu
    à chaque requête authentifiée, et personne n'a besoin de savoir comment un
    client se présente pour encaisser son rendez-vous.

    Le choix est volontaire, modifiable à tout moment, et jamais déduit d'une
    photo. Avant cette collection, la génération d'images retombait sur
    « homme » par défaut à trois endroits du code.
    """
    user_id: PydanticObjectId

    presentation: PresentationStyle

    #: Quand la personne choisit « شخصي » : ses propres mots, repris tels quels
    #: dans la consigne d'illustration. Borné, parce qu'il part dans un prompt.
    custom_label: str = ""

    #: Consentement à l'essayage sur sa propre photo, horodaté. Le booléen de
    #: la requête ne prouve rien une fois la requête finie : c'est ici qu'on
    #: peut répondre « quand a-t-il accepté ? ».
    tryon_consent_at: datetime | None = None

    created_at: datetime = Field(default_factory=utcnow)
    updated_at: datetime = Field(default_factory=utcnow)

    class Settings:
        name = "beauty_profiles"
        indexes = [IndexModel([("user_id", pymongo.ASCENDING)], unique=True)]


class LookItemEmbedded(BaseModel):
    """Une transformation gardée dans un look favori.

    Ce sont les *mots* d'une proposition, pas une image : « fade côtés + volume
    dessus », le nom en arabe, et l'objectif. De quoi réafficher le look, le
    réessayer, et chercher le salon qui le fait.
    """
    goal: str
    name: str
    name_ar: str = ""
    description_ar: str = ""


class SavedLook(Document):
    """Un look mis de côté (§2.4 — LOT 2).

    **Aucune photo personnelle n'est stockée ici.** Ni le selfie, ni le rendu de
    l'essayage : seulement ce qui a été demandé, plus l'URL de l'illustration
    générique — un visage inventé, déjà en cache sur disque, partagé par tous
    les clients à qui la même coupe est conseillée.

    C'est le point important de ce document : garder un favori ne doit pas
    transformer la fonctionnalité en album de visages. Conserver le rendu
    obligerait à conserver un visage, donc à le protéger, le purger et le
    justifier — pour un gain que le texte du look suffit à donner.
    """
    user_id: PydanticObjectId

    #: Ce que la personne a mis de côté, dans l'ordre affiché.
    items: list[LookItemEmbedded] = Field(default_factory=list)

    #: L'illustration générique, quand elle avait été générée. Vide sinon : un
    #: look reste valable sans image, il est d'abord un conseil écrit.
    preview_url: str = ""

    #: Le style de présentation au moment de l'enregistrement. Gardé parce que
    #: l'illustration en dépend : changer de style plus tard ne doit pas faire
    #: croire que l'image montre autre chose que ce qu'elle montre.
    presentation: PresentationStyle | None = None

    occasion: str = ""
    created_at: datetime = Field(default_factory=utcnow)

    class Settings:
        name = "saved_looks"
        indexes = [
            IndexModel([("user_id", pymongo.ASCENDING),
                        ("created_at", pymongo.DESCENDING)]),
        ]


class StockWatch(Document):
    """Un client attend le retour d'un produit en rupture (§3.9).

    Sans cette liste, « retour en stock » n'aurait personne à prévenir : on
    annoncerait le réassort à tout le fichier client, ce qui est de la
    publicité, pas une réponse à une demande. Ici, seul celui qui a demandé
    reçoit la notification — et une seule fois, l'attente étant close par
    l'envoi.
    """
    salon_id: PydanticObjectId
    product_id: PydanticObjectId
    user_id: PydanticObjectId
    created_at: datetime = Field(default_factory=utcnow)

    class Settings:
        name = "stock_watches"
        indexes = [
            # Deux demandes du même client sur le même produit le feraient
            # prévenir deux fois.
            IndexModel(
                [("product_id", pymongo.ASCENDING), ("user_id", pymongo.ASCENDING)],
                unique=True,
            ),
        ]


class ProductSale(Document):
    """Produit vendu au comptoir (§3.9).

    Distincte d'une `Transaction`, qui est toujours adossée à un rendez-vous :
    un client peut acheter un shampoing sans prestation. Le nom et le prix
    sont figés, pour que la hausse de demain ne réécrive pas la caisse d'hier.
    """
    salon_id: PydanticObjectId
    product_id: PydanticObjectId
    product_name: str
    quantity: int
    unit_price: float
    total: float

    #: Prix catalogue au moment de la vente, et promotion appliquée s'il y en
    #: avait une. Enregistrés plutôt que recalculés : le prix du produit peut
    #: changer demain, et une promotion finie ne se rejoue pas — sans cette
    #: trace, on ne saurait plus ce qu'une remise a réellement coûté.
    base_price: float = 0.0
    promotion_id: PydanticObjectId | None = None

    #: Espèces ou carte. Pas de paiement en ligne : la vente se fait au salon.
    method: PaymentMethod = PaymentMethod.CASH
    sold_by: PydanticObjectId
    sold_at: datetime = Field(default_factory=utcnow)

    class Settings:
        name = "product_sales"
        indexes = [
            IndexModel([("salon_id", pymongo.ASCENDING), ("sold_at", pymongo.ASCENDING)]),
            IndexModel([("product_id", pymongo.ASCENDING), ("sold_at", pymongo.DESCENDING)]),
        ]


class TimeOff(Document):
    """Congé / absence d'un coiffeur — bloque automatiquement ses créneaux (§3.5)."""
    salon_id: PydanticObjectId
    staff_id: PydanticObjectId
    start: datetime
    end: datetime
    reason: str = ""
    created_at: datetime = Field(default_factory=utcnow)

    class Settings:
        name = "time_off"
        indexes = [IndexModel([("staff_id", pymongo.ASCENDING), ("start", pymongo.ASCENDING)])]


# ─────────────────────────────────────────────────────────────────────────────
# Réservation & caisse
# ─────────────────────────────────────────────────────────────────────────────
class Booking(Document):
    salon_id: PydanticObjectId
    staff_id: PydanticObjectId
    client_id: PydanticObjectId | None = None  # None => walk-in
    service_ids: list[PydanticObjectId]

    start: datetime
    end: datetime
    status: BookingStatus = BookingStatus.PENDING
    source: BookingSource = BookingSource.APP

    # Snapshot du prix au moment de la réservation (les tarifs peuvent bouger)
    price_total: float = 0.0

    # Prix catalogue du même instant, avant promotion. Égal à `price_total`
    # quand aucune remise ne courait. Sa raison d'être est le rapport : sans
    # lui, une promotion terminée ne laisserait aucune trace de ce qu'elle a
    # concédé, et le gérant ne saurait pas si elle valait le coup.
    base_price_total: float = 0.0
    service_names: list[str] = []

    # Identité du client walk-in (pas de compte)
    client_name: str = ""
    client_phone: str = ""
    note: str = ""

    payment_status: PaymentStatus = PaymentStatus.NONE
    payment_id: PydanticObjectId | None = None

    cancelled_by: PydanticObjectId | None = None
    cancel_reason: str = ""

    reminder_j1_sent: bool = False
    reminder_h2_sent: bool = False

    created_at: datetime = Field(default_factory=utcnow)
    updated_at: datetime = Field(default_factory=utcnow)

    class Settings:
        name = "bookings"
        indexes = [
            IndexModel([("staff_id", pymongo.ASCENDING), ("start", pymongo.ASCENDING)]),
            IndexModel([("salon_id", pymongo.ASCENDING), ("start", pymongo.ASCENDING)]),
            IndexModel([("client_id", pymongo.ASCENDING), ("start", pymongo.DESCENDING)]),
            IndexModel([("status", pymongo.ASCENDING), ("start", pymongo.ASCENDING)]),
        ]


class Transaction(Document):
    """Générée à la clôture d'un service (§3.4). Porte le split salon/employé."""
    booking_id: PydanticObjectId
    salon_id: PydanticObjectId
    staff_id: PydanticObjectId
    amount: float
    method: PaymentMethod
    salon_share: float
    staff_share: float

    # Part du pourboire gardée par le salon quand il ne les laisse pas
    # entièrement à l'employé. Sans ce champ, cet argent disparaîtrait des
    # comptes alors que le client l'a bien payé.
    salon_tip: float = 0.0
    tip: float = 0.0                           # part du pourboire revenant à l'employé
    paid_at: datetime = Field(default_factory=utcnow)
    closed: bool = False                       # verrouillée par une clôture
    closure_id: PydanticObjectId | None = None

    class Settings:
        name = "transactions"
        indexes = [
            IndexModel([("salon_id", pymongo.ASCENDING), ("paid_at", pymongo.ASCENDING)]),
            IndexModel([("staff_id", pymongo.ASCENDING), ("paid_at", pymongo.ASCENDING)]),
            IndexModel([("booking_id", pymongo.ASCENDING)], unique=True),
        ]


class Advance(Document):
    """Tséb9a — avance sur salaire demandée par le staff, validée par le gérant."""
    salon_id: PydanticObjectId
    staff_id: PydanticObjectId
    amount: float
    reason: str = ""
    paid_from: PaymentSource = PaymentSource.CASH
    status: AdvanceStatus = AdvanceStatus.PENDING
    requested_at: datetime = Field(default_factory=utcnow)
    decided_at: datetime | None = None
    decided_by: PydanticObjectId | None = None
    settled_at: datetime | None = None
    settled_closure_id: PydanticObjectId | None = None

    class Settings:
        name = "advances"
        indexes = [
            IndexModel([("salon_id", pymongo.ASCENDING), ("status", pymongo.ASCENDING)]),
            IndexModel([("staff_id", pymongo.ASCENDING), ("requested_at", pymongo.DESCENDING)]),
        ]


class Expense(Document):
    """Dépense salon (loyer, produits…) pour le P&L mensuel simple (§3.4)."""
    salon_id: PydanticObjectId
    label: str
    amount: float
    category: str = "autre"
    # Une dépense réglée par virement ne vide pas le tiroir : sans cette
    # distinction le solde théorique de la caisse dérive dès le premier loyer.
    paid_from: PaymentSource = PaymentSource.CASH
    spent_at: datetime = Field(default_factory=utcnow)
    created_by: PydanticObjectId | None = None
    # Photo du ticket : la preuve que le comptable demandera, et le seul moyen
    # de retrouver ce qu'une dépense de 45 DT « produits » contenait vraiment.
    receipt_url: str | None = None

    class Settings:
        name = "expenses"
        indexes = [IndexModel([("salon_id", pymongo.ASCENDING), ("spent_at", pymongo.ASCENDING)])]


class CashClosure(Document):
    """Clôture de journée : fige les transactions et produit le rapport (§5.4)."""
    salon_id: PydanticObjectId
    day: date
    total: float
    salon_total: float
    staff_total: float
    tips_total: float = 0.0
    expenses_total: float = 0.0
    advances_deducted: float = 0.0
    net_salon: float = 0.0                     # salon_total - dépenses du jour
    by_method: dict[str, float] = {}
    by_staff: dict[str, dict] = {}
    transaction_count: int = 0

    # Trésorerie : ce que le tiroir devait contenir, ce qu'il contenait
    # vraiment, et ce que le gérant en a sorti. `counted_cash` reste None
    # quand personne n'a compté — on n'invente pas un écart de zéro.
    opening_float: float = 0.0
    expected_cash: float = 0.0
    counted_cash: float | None = None
    cash_variance: float = 0.0
    variance_reason: str = ""
    withdrawal: float = 0.0
    closing_float: float = 0.0
    bank_total: float = 0.0

    locked: bool = True
    report_path: str | None = None
    created_by: PydanticObjectId | None = None
    created_at: datetime = Field(default_factory=utcnow)

    class Settings:
        name = "cash_closures"
        indexes = [
            IndexModel(
                [("salon_id", pymongo.ASCENDING), ("day", pymongo.ASCENDING)], unique=True
            )
        ]


class CashMovement(Document):
    """Entrée ou sortie d'espèces sans prestation : fond de caisse, apport,
    prélèvement (§3.4).

    Le montant est toujours positif ; c'est le type qui donne le sens. Le
    rattachement se fait à une journée locale et non à un instant, parce que
    c'est la journée que le gérant clôture.
    """
    salon_id: PydanticObjectId
    type: CashMovementType
    amount: float
    label: str = ""
    day: date
    created_by: PydanticObjectId | None = None
    created_at: datetime = Field(default_factory=utcnow)

    class Settings:
        name = "cash_movements"
        indexes = [IndexModel([("salon_id", pymongo.ASCENDING), ("day", pymongo.ASCENDING)])]


class Payment(Document):
    """Paiement en ligne via PSP local (Konnect / Flouci) — §3.6."""
    booking_id: PydanticObjectId
    salon_id: PydanticObjectId
    client_id: PydanticObjectId | None = None
    amount: float
    platform_fee: float = 0.0
    currency: str = "TND"
    provider: str = "mock"
    provider_ref: str = ""
    checkout_url: str = ""
    status: PaymentStatus = PaymentStatus.PENDING
    raw: dict = {}
    created_at: datetime = Field(default_factory=utcnow)
    paid_at: datetime | None = None
    refunded_at: datetime | None = None

    class Settings:
        name = "payments"
        indexes = [
            IndexModel([("booking_id", pymongo.ASCENDING)]),
            IndexModel([("provider_ref", pymongo.ASCENDING)]),
        ]


# ─────────────────────────────────────────────────────────────────────────────
# Social : avis, portfolio, notifications
# ─────────────────────────────────────────────────────────────────────────────
class Review(Document):
    """Avis post-RDV — un seul par booking, et uniquement si le RDV est DONE."""
    booking_id: PydanticObjectId
    salon_id: PydanticObjectId
    staff_id: PydanticObjectId
    client_id: PydanticObjectId
    rating: int                                # 1..5
    comment: str = ""
    status: ReviewStatus = ReviewStatus.PUBLISHED
    created_at: datetime = Field(default_factory=utcnow)

    class Settings:
        name = "reviews"
        indexes = [
            IndexModel([("booking_id", pymongo.ASCENDING)], unique=True),
            IndexModel([("salon_id", pymongo.ASCENDING), ("created_at", pymongo.DESCENDING)]),
            IndexModel([("staff_id", pymongo.ASCENDING), ("created_at", pymongo.DESCENDING)]),
        ]


class PortfolioItem(Document):
    """Réalisation publiée par un coiffeur — alimente le fil « En vogue » (§3.8)."""
    staff_id: PydanticObjectId
    salon_id: PydanticObjectId
    image_url: str
    before_url: str | None = None
    caption: str = ""
    tags: list[str] = []
    likes: int = 0
    liked_by: list[PydanticObjectId] = []
    created_at: datetime = Field(default_factory=utcnow)

    class Settings:
        name = "portfolio_items"
        indexes = [
            IndexModel([("staff_id", pymongo.ASCENDING), ("created_at", pymongo.DESCENDING)]),
            IndexModel([("created_at", pymongo.DESCENDING), ("likes", pymongo.DESCENDING)]),
            IndexModel([("tags", pymongo.ASCENDING)]),
        ]


class Reel(Document):
    """Vidéo courte publiée par un coiffeur ou un salon (§3.8).

    Publique par construction : c'est ce qui la rend utile — un visiteur sans
    compte doit pouvoir la regarder, sinon elle n'attire personne.

    Un reel appartient soit à un coiffeur, soit au salon lui-même (compte du
    gérant) : `staff_id` est donc facultatif, `salon_id` ne l'est jamais.
    """
    salon_id: PydanticObjectId
    staff_id: PydanticObjectId | None = None
    author_id: PydanticObjectId                # utilisateur qui a publié

    video_url: str
    thumbnail_url: str = ""
    public_id: str = ""                        # référence Cloudinary, pour la suppression
    duration_sec: float = 0.0                  # mesurée par le fournisseur, pas déclarée

    caption: str = ""
    tags: list[str] = []
    views: int = 0
    likes: int = 0
    liked_by: list[PydanticObjectId] = []
    created_at: datetime = Field(default_factory=utcnow)

    class Settings:
        name = "reels"
        indexes = [
            # Fil « En vogue » : récents d'abord, puis les plus aimés.
            IndexModel([("created_at", pymongo.DESCENDING), ("likes", pymongo.DESCENDING)]),
            IndexModel([("salon_id", pymongo.ASCENDING), ("created_at", pymongo.DESCENDING)]),
            IndexModel([("staff_id", pymongo.ASCENDING), ("created_at", pymongo.DESCENDING)]),
            IndexModel([("tags", pymongo.ASCENDING)]),
        ]


class RecurringCharge(Document):
    """Charge fixe du salon : loyer, salaire, abonnement, taxe (§3.4).

    Chaque salon décrit ses propres charges avec leur rythme. Sans elles, le
    « net » de la caisse ne dit rien du résultat réel : un salon peut encaisser
    3 000 DT dans le mois et perdre de l'argent une fois le loyer payé.
    """
    salon_id: PydanticObjectId
    label: str
    amount: float
    category: str = "autre"
    period: ChargePeriod = ChargePeriod.MONTHLY

    # Une charge supprimée fausserait l'historique : on la désactive, et les
    # périodes déjà analysées gardent le montant qui s'y appliquait.
    active: bool = True
    started_at: datetime = Field(default_factory=utcnow)
    ended_at: datetime | None = None

    created_at: datetime = Field(default_factory=utcnow)

    class Settings:
        name = "recurring_charges"
        indexes = [
            IndexModel([("salon_id", pymongo.ASCENDING), ("active", pymongo.ASCENDING)]),
        ]


class Notification(Document):
    user_id: PydanticObjectId
    type: NotificationType
    title: str
    body: str
    data: dict = {}
    read: bool = False
    created_at: datetime = Field(default_factory=utcnow)

    class Settings:
        name = "notifications"
        indexes = [
            IndexModel([("user_id", pymongo.ASCENDING), ("created_at", pymongo.DESCENDING)])
        ]


class StaffPayout(Document):
    """Paie versée à un coiffeur pour une semaine (§3.4).

    La paie était calculée mais jamais enregistrée : rien ne disait qui avait
    été payé, ni quand, et une paie en espèces ne sortait pas du tiroir. Une
    semaine peut compter plusieurs versements — un coiffeur payé mercredi qui
    travaille encore jeudi a droit au reste.
    """
    salon_id: PydanticObjectId
    staff_id: PydanticObjectId
    week_start: date
    week_end: date
    amount: float
    paid_from: PaymentSource = PaymentSource.CASH
    # Jour local du versement : c'est lui, pas la semaine payée, qui touche le
    # tiroir et le total banque.
    day: date
    paid_at: datetime = Field(default_factory=utcnow)
    paid_by: PydanticObjectId
    note: str = ""

    class Settings:
        name = "staff_payouts"
        indexes = [
            IndexModel([("staff_id", pymongo.ASCENDING), ("week_start", pymongo.ASCENDING)]),
            IndexModel([("salon_id", pymongo.ASCENDING), ("day", pymongo.ASCENDING)]),
        ]


class VoidedTransaction(Document):
    """Encaissement annulé par le gérant (§3.4).

    Une erreur de saisie — 250 DT au lieu de 25 — faussait la caisse, la part
    du coiffeur, la clôture et la paie, sans aucun moyen de la corriger.
    L'encaissement fautif quitte les transactions, qui ne contiennent donc
    jamais que de l'argent réellement reçu : aucun calcul n'a à le filtrer.
    Il est conservé ici, avec l'auteur et la raison, pour qu'une annulation ne
    puisse jamais effacer une trace.
    """
    transaction_id: PydanticObjectId
    booking_id: PydanticObjectId
    salon_id: PydanticObjectId
    staff_id: PydanticObjectId
    amount: float
    method: PaymentMethod
    salon_share: float
    staff_share: float
    salon_tip: float = 0.0
    tip: float = 0.0
    paid_at: datetime
    voided_at: datetime = Field(default_factory=utcnow)
    voided_by: PydanticObjectId
    reason: str

    class Settings:
        name = "voided_transactions"
        indexes = [
            IndexModel([("salon_id", pymongo.ASCENDING), ("voided_at", pymongo.ASCENDING)]),
        ]


ALL_DOCUMENTS = [
    User,
    Salon,
    StaffMember,
    Service,
    TimeOff,
    Booking,
    Transaction,
    Advance,
    Expense,
    CashClosure,
    CashMovement,
    Payment,
    Review,
    PortfolioItem,
    RecurringCharge,
    Reel,
    Notification,
    VoidedTransaction,
    StaffPayout,
    Product,
    StockMovement,
    ProductSale,
    Promotion,
    StockWatch,
    BeautyProfile,
    SavedLook,
]
