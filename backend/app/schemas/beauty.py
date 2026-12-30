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


class LookItemIn(BaseModel):
    """Une transformation d'un look. `goal` est validé contre l'énumération par
    la route : un objectif inventé ne doit pas entrer en base."""
    goal: str = Field(max_length=40)
    name: str = Field(max_length=80)
    name_ar: str = Field(default="", max_length=80)
    description_ar: str = Field(default="", max_length=240)


class SavedLookIn(BaseModel):
    """Ce qu'on garde d'un look : ses mots, pas un visage.

    Aucun champ d'image personnelle ici, et c'est volontaire — garder le rendu
    de l'essayage obligerait à conserver le visage du client (§9).
    """
    items: list[LookItemIn] = Field(min_length=1, max_length=4)
    preview_url: str = Field(default="", max_length=300)
    occasion: str = Field(default="", max_length=40)


class SavedLookOut(BaseModel):
    id: str
    items: list[LookItemIn]
    preview_url: str = ""
    presentation: PresentationStyle | None = None
    occasion: str = ""
    created_at: datetime
