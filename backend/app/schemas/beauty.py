from datetime import datetime

from pydantic import BaseModel, Field

from app.models.enums import PresentationStyle


class BeautyProfileIn(BaseModel):
    """Le style de présentation choisi par la personne (§2.4).

    `presentation` est obligatoire : c'est tout l'objet de ce profil. Sans
    valeur explicite, on retomberait sur un défaut, et le défaut était le bug.
    """
    presentation: PresentationStyle

    #: Rempli uniquement avec « شخصي ». Borné à 60 car il part dans la consigne
    #: envoyée au générateur d'images.
    custom_label: str = Field(default="", max_length=60)


class BeautyProfileOut(BaseModel):
    presentation: PresentationStyle
    custom_label: str = ""

    #: Date du consentement à l'essayage sur sa propre photo. `null` tant qu'il
    #: n'a pas été donné — l'app doit alors redemander.
    tryon_consent_at: datetime | None = None
    updated_at: datetime | None = None


class OptionOut(BaseModel):
    value: str
    label_ar: str


class GoalOut(BaseModel):
    value: str
    label_ar: str

    #: false pour « tenue » : aucun salon ne vend de vêtements. L'app affiche
    #: alors « إلهام فقط » et ne propose aucune réservation.
    bookable: bool


class QuestionOut(BaseModel):
    key: str
    label_ar: str
    multi: bool
    options: list[OptionOut]
