from pydantic import BaseModel, Field, model_validator

from app.models.enums import PaymentMethod, StockReason


class ProductCreate(BaseModel):
    name: str = Field(min_length=2, max_length=80)
    name_ar: str = Field(default="", max_length=80)
    description: str = Field(default="", max_length=500)
    price: float = Field(gt=0, le=100000)
    category: str = Field(default="", max_length=40)

    #: Stock de départ. Il crée un mouvement d'entrée, pour que même le premier
    #: chiffre ait une trace.
    stock: int = Field(default=0, ge=0, le=100000)
    low_stock_threshold: int = Field(default=0, ge=0, le=10000)


class ProductUpdate(BaseModel):
    """Correction d'une fiche produit.

    Le stock n'y figure pas : il ne change que par un mouvement, sinon un
    écart de rayon n'aurait aucune explication. Voir `StockAdjust`.
    """
    name: str | None = Field(default=None, min_length=2, max_length=80)
    name_ar: str | None = Field(default=None, max_length=80)
    description: str | None = Field(default=None, max_length=500)
    price: float | None = Field(default=None, gt=0, le=100000)
    category: str | None = Field(default=None, max_length=40)
    low_stock_threshold: int | None = Field(default=None, ge=0, le=10000)
    active: bool | None = None

    @model_validator(mode="after")
    def _au_moins_un_champ(self):
        if not self.model_dump(exclude_none=True):
            raise ValueError("Rien à modifier")
        return self


class SaleCreate(BaseModel):
    """Vente au comptoir. Le prix vient du produit, jamais du client : un
    montant envoyé par l'app pourrait être n'importe lequel."""
    quantity: int = Field(default=1, ge=1, le=1000)
    method: PaymentMethod = PaymentMethod.CASH


class StockAdjust(BaseModel):
    """Entrée ou sortie de stock : `delta` positif ou négatif, jamais nul."""
    delta: int = Field(ge=-100000, le=100000)
    reason: StockReason
    note: str = Field(default="", max_length=200)

    @model_validator(mode="after")
    def _mouvement_non_nul(self):
        if self.delta == 0:
            raise ValueError("Un mouvement de stock ne peut pas être nul")
        return self
