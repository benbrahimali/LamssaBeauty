from datetime import datetime

from beanie import PydanticObjectId
from pydantic import BaseModel, Field, model_validator

from app.models.enums import PromotionTarget


class PromotionCreate(BaseModel):
    """Une remise, dite en pourcentage **ou** en prix promis, sur une période.

    Les deux à la fois seraient ambigus : à 35 DT, « -20 % » et « 25 DT » ne
    donnent pas le même prix, et personne ne saurait lequel le client paie.
    """
    target: PromotionTarget
    target_id: PydanticObjectId
    discount_pct: float | None = Field(default=None, gt=0, le=90)
    promo_price: float | None = Field(default=None, ge=0, le=100000)
    starts_at: datetime
    ends_at: datetime

    #: Prévenir les clients déjà venus au salon, quand la remise commence.
    #: Décochable : un fond de rayon qu'on solde n'a pas à réveiller tout le
    #: fichier client.
    announce: bool = True

    @model_validator(mode="after")
    def _remise_claire(self):
        if (self.discount_pct is None) == (self.promo_price is None):
            raise ValueError(
                "Indiquez soit un pourcentage de remise, soit un prix promotionnel"
            )
        if self.ends_at <= self.starts_at:
            raise ValueError("La promotion doit finir après avoir commencé")
        return self


class PromotionUpdate(BaseModel):
    """Correction d'une promotion. La cible ne change pas : une remise prévue
    pour un produit ne se déplace pas sur un autre, on en crée une seconde."""
    discount_pct: float | None = Field(default=None, gt=0, le=90)
    promo_price: float | None = Field(default=None, ge=0, le=100000)
    starts_at: datetime | None = None
    ends_at: datetime | None = None
    active: bool | None = None

    #: Se coupe tant que l'annonce n'est pas partie ; une fois envoyée, la
    #: décocher ne rappellerait pas les notifications déjà reçues.
    announce: bool | None = None

    @model_validator(mode="after")
    def _au_moins_un_champ(self):
        if not self.model_dump(exclude_none=True):
            raise ValueError("Rien à modifier")
        if self.discount_pct is not None and self.promo_price is not None:
            raise ValueError(
                "Indiquez soit un pourcentage de remise, soit un prix promotionnel"
            )
        if (
            self.starts_at is not None
            and self.ends_at is not None
            and self.ends_at <= self.starts_at
        ):
            raise ValueError("La promotion doit finir après avoir commencé")
        return self
