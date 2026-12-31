"""Ce que LAMSSA sait rendre d'un look, et ce qu'elle ne sait pas (§2.4 — LOT 4).

Ce module ne génère rien. Il déclare les modes de rendu disponibles, et il
existe pour une seule raison : **le jour où un avatar 3D réel devient payable,
il se branche ici**, sans toucher ni à l'analyse, ni aux objectifs, ni aux
looks, ni au rapprochement au catalogue.

Pourquoi un module plutôt qu'un booléen dans la route
─────────────────────────────────────────────────────
L'app doit savoir ce que le serveur peut rendre, pas le deviner. Jusqu'ici elle
lisait deux booléens (`available`, `images_available`) et en déduisait le reste.
Ajouter un troisième mode aurait signifié un troisième booléen, puis un
quatrième — et des écrans qui promettent ce que le serveur ne fait pas.

Ici, chaque mode se déclare avec ce qu'il est vraiment : sa dimension (2D ou
3D), s'il consomme une photo personnelle, et s'il est disponible. L'app affiche
ce qui est disponible et rien d'autre.

État au 31 décembre 2026 — pourquoi la 3D n'est pas là
──────────────────────────────────────────────────────
Ce n'est pas un oubli, c'est une décision prise sur des faits vérifiés :

- **Ready Player Me** a fermé ses services publics le 31 janvier 2026. Ce n'est
  plus une option, quel que soit le budget.
- **Avaturn** n'a qu'une offre payante, de l'ordre de 800 $/mois pour 1 000
  avatars plus 0,15 $ l'unité. Avatar SDK / MetaPerson sont du même ordre.
- **Banuba** et **Perfect Corp** ne publient pas de tarif : c'est un devis, donc
  une négociation, donc des utilisateurs et du revenu à montrer d'abord.
- La recherche publique (MeGA, CVPR 2025 ; PhysHead, 2026) montre que les
  cheveux demandent des gaussiennes là où le visage demande un maillage, et que
  l'échange de coiffure garde des artefacts visibles.

Et surtout : **un selfie de face ne contient aucune information sur l'arrière du
crâne.** Aucun fournisseur ne change ça. Une « vue 3D » construite depuis une
seule photo invente une nuque. C'est pour cette raison que
`AVATAR_3D.available` est faux et que rien ne fait tourner une image 2D pour en
donner l'illusion — ce serait un mensonge, pas une fonctionnalité en attente.

Ce qu'il faudrait pour que ça change
────────────────────────────────────
1. Un fournisseur avec un tarif à l'usage, ou un devis tenable.
2. Un visualiseur 3D dans l'app (`model_viewer_plus` en WebView, ou `thermion`
   en natif) — aucun n'est installé, et aucun n'a de référence publique sur la
   qualité de rendu mobile.
3. Un stockage pour les maillages : `cloudinary_service.upload` accepte déjà
   `resource_type="raw"`, mais `public_id_from_url` ne sait extraire qu'un
   `/image/upload/…` et ne pourrait donc pas supprimer un GLB. À corriger avant,
   sinon on crée des fichiers qu'on ne sait pas effacer — ce qui contredirait le
   droit à l'effacement.
4. Le consentement : un avatar est une donnée biométrique plus durable qu'un
   rendu jeté après affichage. Il lui faudrait son propre accord, et sa propre
   suppression.
"""
from enum import Enum

from app.services import image_gen_service, style_dna_service


class RenderKind(str, Enum):
    """Les façons de montrer un look.

    Dans `render_service` et non dans `app.models.enums` : ce n'est pas une
    valeur du domaine qu'on écrit en base, c'est une capacité du serveur, qui
    change avec sa configuration et non avec les données.
    """

    #: Une illustration sur un visage générique. Aucune donnée personnelle.
    ILLUSTRATION = "illustration"

    #: Le look appliqué sur la photo de la personne. Image 2D retouchée.
    PHOTO_2D = "photo_2d"

    #: Un avatar en volume, qu'on fait tourner. Pas disponible — voir l'en-tête.
    AVATAR_3D = "avatar_3d"


#: Ce que chaque mode est, indépendamment de sa disponibilité. L'app a besoin
#: des deux : savoir qu'un mode existe ne dit pas s'il consomme une photo.
RENDER_FACTS: dict[RenderKind, dict] = {
    RenderKind.ILLUSTRATION: {
        "dimension": "2d",
        "uses_personal_photo": False,
        "label_ar": "تصويرة توضيحية",
    },
    RenderKind.PHOTO_2D: {
        "dimension": "2d",
        "uses_personal_photo": True,
        "label_ar": "على وجهك",
    },
    RenderKind.AVATAR_3D: {
        "dimension": "3d",
        "uses_personal_photo": True,
        "label_ar": "أفاتار ثلاثي الأبعاد",
    },
}


def is_available(kind: RenderKind) -> bool:
    """Un mode est disponible quand il peut réellement produire quelque chose.

    L'illustration et l'essayage dépendent tous deux de la clé du générateur
    d'images : sans elle, l'app ne doit pas proposer un bouton qui mène à un
    503.
    """
    if kind is RenderKind.AVATAR_3D:
        # Pas « pas encore configuré » : pas construit, et volontairement.
        return False
    return image_gen_service.is_configured()


def capabilities() -> list[dict]:
    """Ce que le serveur sait rendre, dit sans détour.

    Les modes indisponibles sont renvoyés aussi, et c'est délibéré : l'app peut
    expliquer pourquoi quelque chose manque au lieu de laisser un trou. Taire un
    mode et ne rien dire reviennent au même pour l'utilisateur — il ne comprend
    pas ce qu'il ne voit pas.
    """
    return [
        {
            "kind": kind.value,
            "available": is_available(kind),
            **RENDER_FACTS[kind],
        }
        for kind in RenderKind
    ]


def status() -> dict:
    """La réponse de `GET /style-dna/status`.

    `available` et `images_available` sont conservés tels quels : des versions
    de l'app déjà installées les lisent, et les retirer les casserait.
    """
    return {
        "available": style_dna_service.is_configured(),
        "images_available": image_gen_service.is_configured(),
        "renders": capabilities(),
    }
