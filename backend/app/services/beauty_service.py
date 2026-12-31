"""AI Beauty & Style — ce que la personne veut, et ce qu'il faut lui demander (§2.4).

Ce module ne parle à aucune API. C'est volontaire, et c'est la décision
structurante du lot : **les questions sont un catalogue déclaratif, pas une
conversation générée**.

Trois raisons :

1. *Coût.* Faire choisir les questions par un modèle, c'est un appel facturé
   avant même que la personne ait envoyé sa photo. Le questionnaire est connu
   d'avance : un brushing demande la longueur des cheveux, une coloration
   demande la base actuelle. Rien là-dedans n'exige un modèle.
2. *Testabilité.* « L'IA pose uniquement les questions nécessaires » est une
   exigence vérifiable seulement si les questions sont déterministes. Avec un
   modèle, le test serait un sondage.
3. *Latence.* L'écran doit afficher ses questions immédiatement après le choix
   des objectifs, pas après deux secondes d'attente réseau.

Le modèle intervient à l'étape d'après : il reçoit les réponses dans son
briefing (`brief`) et produit le conseil. Il ne décide pas du formulaire.

Tout est en fonctions pures, sans base de données : les tests appellent
directement.
"""
from app.models.enums import Occasion, PresentationStyle, StyleGoal

# ─────────────────────────────────────────────────────────────────────────────
# Les objectifs
# ─────────────────────────────────────────────────────────────────────────────

#: Famille d'un objectif. Sert à choisir le *métier* que le modèle doit
#: endosser : conseiller une coloration et conseiller un maquillage de mariée
#: ne mobilisent pas la même expertise, et l'ancien prompt était barbier pour
#: tout le monde.
GOAL_GROUP: dict[StyleGoal, str] = {
    StyleGoal.HAIRCUT: "hair",
    StyleGoal.BEARD: "beard",
    StyleGoal.BRUSHING: "hair",
    StyleGoal.HAIRSTYLE: "hair",
    StyleGoal.HAIR_COLOR: "color",
    StyleGoal.HIGHLIGHTS: "color",
    StyleGoal.MAKEUP: "makeup",
    StyleGoal.BEAUTY: "beauty",
    StyleGoal.FASHION: "fashion",
}

GOAL_LABEL_AR: dict[StyleGoal, str] = {
    StyleGoal.HAIRCUT: "قصّة شعر",
    StyleGoal.BEARD: "تهذيب اللحية",
    StyleGoal.BRUSHING: "بروشينڨ",
    StyleGoal.HAIRSTYLE: "تسريحة",
    StyleGoal.HAIR_COLOR: "صباغة الشعر",
    StyleGoal.HIGHLIGHTS: "مياش / باليَاج",
    StyleGoal.MAKEUP: "مكياج",
    StyleGoal.BEAUTY: "عناية و جمال",
    StyleGoal.FASHION: "إلهام لبسة",
}

#: Ce que le modèle doit produire pour chaque objectif, en une ligne. Évite un
#: prompt qui liste des cas particuliers : la consigne se construit à partir
#: des seuls objectifs demandés.
GOAL_BRIEF_AR: dict[StyleGoal, str] = {
    StyleGoal.HAIRCUT: "قصّات شعر تمشي مع شكل الوجه و مع طول الشعر الحالي",
    StyleGoal.BEARD: "شكل لحية يوازن الفكّ و الذقن",
    StyleGoal.BRUSHING: "نوع بروشينڨ و الشكل اللي يعطيه، مش قصّة",
    StyleGoal.HAIRSTYLE: "تسريحات تتعمل بالطول الحالي، بلا ما تقصّ",
    StyleGoal.HAIR_COLOR: "صباغة تمشي مع لون البشرة و مع اللون الحالي للشعر",
    StyleGoal.HIGHLIGHTS: "تقنية مياش و وين تتحطّ بالضبط",
    StyleGoal.MAKEUP: "مكياج: الأساس، العين، الشفايف، على حسب المناسبة",
    StyleGoal.BEAUTY: "عناية بالحواجب و البشرة",
    StyleGoal.FASHION: "إلهام لبسة و ألوان تمشي معاك",
}

#: Objectifs rattachables à une prestation réelle. `FASHION` n'y est pas : aucun
#: salon de LAMSSA ne vend une tenue. Le présenter comme réservable
#: fabriquerait une prestation qui n'existe pas — l'app l'affiche en
#: « إلهام فقط » et ne propose aucun salon.
BOOKABLE_GOALS: frozenset[StyleGoal] = frozenset(
    g for g in StyleGoal if g is not StyleGoal.FASHION
)


def is_bookable(goal: StyleGoal) -> bool:
    return goal in BOOKABLE_GOALS


def goals_groups(goals: list[StyleGoal]) -> list[str]:
    """Familles distinctes couvertes, dans l'ordre d'apparition."""
    vus: list[str] = []
    for goal in goals:
        groupe = GOAL_GROUP[goal]
        if groupe not in vus:
            vus.append(groupe)
    return vus


# ─────────────────────────────────────────────────────────────────────────────
# Les questions
# ─────────────────────────────────────────────────────────────────────────────
class Option:
    """Un choix proposé. `value` part dans le briefing, `label_ar` s'affiche."""

    __slots__ = ("value", "label_ar")

    def __init__(self, value: str, label_ar: str) -> None:
        self.value = value
        self.label_ar = label_ar

    def as_dict(self) -> dict:
        return {"value": self.value, "label_ar": self.label_ar}


class Question:
    __slots__ = ("key", "label_ar", "options", "multi")

    def __init__(
        self,
        key: str,
        label_ar: str,
        options: list[Option],
        *,
        multi: bool = False,
    ) -> None:
        self.key = key
        self.label_ar = label_ar
        self.options = options
        self.multi = multi

    def as_dict(self) -> dict:
        return {
            "key": self.key,
            "label_ar": self.label_ar,
            "multi": self.multi,
            "options": [o.as_dict() for o in self.options],
        }

    def accepts(self, value: str) -> bool:
        return any(o.value == value for o in self.options)


def _q(key, label_ar, pairs, *, multi=False) -> Question:
    return Question(
        key, label_ar, [Option(v, l) for v, l in pairs], multi=multi
    )


# Questions partagées : plusieurs objectifs ont besoin de la même information.
# Les définir une fois garantit qu'une personne qui demande une coupe *et* une
# coloration ne donne pas deux fois la longueur de ses cheveux.
_LONGUEUR = _q(
    "hair_length",
    "شعرك كيفاش توا؟",
    [
        ("very_short", "قصير برشا"),
        ("short", "قصير"),
        ("medium", "متوسط"),
        ("long", "طويل"),
    ],
)
_TEXTURE = _q(
    "hair_texture",
    "نوعية الشعر؟",
    [
        ("straight", "أملس"),
        ("wavy", "مموّج"),
        ("curly", "مجعّد"),
        ("coily", "كرزي"),
    ],
)
_ENTRETIEN = _q(
    "maintenance",
    "قدّاش تحب تعطي وقت للشعر كل نهار؟",
    [
        ("low", "أقل ما يمكن"),
        ("medium", "شوية"),
        ("high", "ما عنديش مشكل"),
    ],
)
_CHANGEMENT = _q(
    "change_level",
    "تحب تبدّل برشا ولا شوية؟",
    [
        ("subtle", "تغيير خفيف"),
        ("noticeable", "تغيير يبان"),
        ("bold", "تبديل كامل"),
    ],
)

#: Catalogue déclaratif. L'ordre à l'intérieur d'un objectif est l'ordre
#: d'affichage : du plus général au plus précis.
QUESTIONS: dict[StyleGoal, list[Question]] = {
    StyleGoal.HAIRCUT: [_LONGUEUR, _TEXTURE, _ENTRETIEN, _CHANGEMENT],
    StyleGoal.BEARD: [
        _q(
            "beard_state",
            "لحيتك كيفاش توا؟",
            [
                ("none", "ما عنديش"),
                ("stubble", "خفيفة"),
                ("medium", "متوسطة"),
                ("full", "كاملة"),
            ],
        ),
        _CHANGEMENT,
    ],
    StyleGoal.BRUSHING: [
        _LONGUEUR,
        _TEXTURE,
        _q(
            "brushing_finish",
            "تحب النتيجة كيفاش؟",
            [
                ("sleek", "أملس و لامع"),
                ("volume", "فيه حجم"),
                ("waves", "موجات ناعمة"),
                ("curls", "بوكلات"),
            ],
        ),
    ],
    StyleGoal.HAIRSTYLE: [
        _LONGUEUR,
        _TEXTURE,
        _q(
            "updo_type",
            "أنهي نوع تسريحة؟",
            [
                ("updo", "شينيون مرفوع"),
                ("half", "نصف مرفوعة"),
                ("braid", "ضفاير"),
                ("loose", "محلولة مرتّبة"),
            ],
            multi=True,
        ),
    ],
    StyleGoal.HAIR_COLOR: [
        _q(
            "current_color",
            "لون شعرك الحالي؟",
            [
                ("natural_dark", "طبيعي غامق"),
                ("natural_light", "طبيعي فاتح"),
                ("dyed", "مصبوغ"),
                ("greying", "فيه شعر أبيض"),
            ],
        ),
        _q(
            "color_wish",
            "تحب تمشي لوين؟",
            [
                ("lighter", "أفتح"),
                ("darker", "أغمق"),
                ("warm", "ألوان دافية"),
                ("cool", "ألوان باردة"),
                ("cover_grey", "نغطّي الأبيض"),
            ],
        ),
        _CHANGEMENT,
    ],
    StyleGoal.HIGHLIGHTS: [
        _q(
            "current_color",
            "لون شعرك الحالي؟",
            [
                ("natural_dark", "طبيعي غامق"),
                ("natural_light", "طبيعي فاتح"),
                ("dyed", "مصبوغ"),
                ("greying", "فيه شعر أبيض"),
            ],
        ),
        _q(
            "highlight_style",
            "أنهي تقنية تعجبك؟",
            [
                ("balayage", "باليَاج"),
                ("fine", "مياش رفيعة"),
                ("ombre", "أومبري"),
                ("face_frame", "حوالي الوجه"),
            ],
        ),
    ],
    StyleGoal.MAKEUP: [
        _q(
            "makeup_intensity",
            "تحبّه كيفاش؟",
            [
                ("natural", "طبيعي"),
                ("soft", "ناعم"),
                ("glam", "قوي"),
                ("bridal", "مكياج عروس"),
            ],
        ),
        _q(
            "makeup_focus",
            "علاش تحب نركّزو؟",
            [
                ("eyes", "العينين"),
                ("lips", "الشفايف"),
                ("skin", "البشرة"),
                ("contour", "الكونتور"),
            ],
            multi=True,
        ),
    ],
    StyleGoal.BEAUTY: [
        _q(
            "beauty_focus",
            "شنوّا يهمّك؟",
            [
                ("brows", "الحواجب"),
                ("skin", "عناية بالبشرة"),
                ("lashes", "الرموش"),
                ("nails", "الأظافر"),
            ],
            multi=True,
        ),
    ],
    StyleGoal.FASHION: [
        _q(
            "fashion_vibe",
            "أنهي ستيل يشبهلك؟",
            [
                ("classic", "كلاسيك"),
                ("modern", "عصري"),
                ("traditional", "تونسي تقليدي"),
                ("casual", "كاجوال"),
            ],
        ),
        _q(
            "palette",
            "تحب ألوان كيفاش؟",
            [
                ("neutral", "محايدة"),
                ("warm", "دافية"),
                ("cool", "باردة"),
                ("bright", "فاقعة"),
            ],
        ),
    ],
}


def questions_for(goals: list[StyleGoal]) -> list[Question]:
    """Les questions utiles à ces objectifs, sans doublon.

    Dédoublonnage par clé : `hair_length` est demandée par la coupe, le
    brushing, la tresse et la coloration. Quelqu'un qui coche les quatre doit
    la donner une fois. L'ordre suit celui des objectifs, puis celui du
    catalogue — stable, donc testable.
    """
    vues: set[str] = set()
    sortie: list[Question] = []
    for goal in goals:
        for question in QUESTIONS.get(goal, []):
            if question.key in vues:
                continue
            vues.add(question.key)
            sortie.append(question)
    return sortie


def clean_answers(answers: dict, goals: list[StyleGoal]) -> dict[str, list[str]]:
    """Ne garde que ce qui est attendu, et uniquement des valeurs connues.

    Les réponses arrivent du réseau et finissent dans une consigne envoyée à un
    modèle. Laisser passer une clé ou une valeur arbitraire, c'est accepter
    qu'on écrive dans le prompt depuis l'extérieur. On n'accepte donc que les
    valeurs déclarées dans le catalogue — tout le reste est jeté en silence.

    Une question à choix unique garde la première valeur valide, pas la
    dernière : l'app n'en envoie qu'une, et si elle en envoie plusieurs on ne
    devine pas laquelle compte.
    """
    attendues = {q.key: q for q in questions_for(goals)}
    propre: dict[str, list[str]] = {}

    for key, brut in (answers or {}).items():
        question = attendues.get(key)
        if question is None:
            continue
        valeurs = brut if isinstance(brut, list) else [brut]
        gardees = [
            v for v in valeurs if isinstance(v, str) and question.accepts(v)
        ]
        if not gardees:
            continue
        propre[key] = gardees if question.multi else gardees[:1]

    return propre


# ─────────────────────────────────────────────────────────────────────────────
# Le briefing envoyé au modèle
# ─────────────────────────────────────────────────────────────────────────────
PRESENTATION_SUBJECT: dict[PresentationStyle, str] = {
    PresentationStyle.FEMININE: "une femme tunisienne",
    PresentationStyle.MASCULINE: "un homme tunisien",
    PresentationStyle.MIXED: "une personne tunisienne, présentation androgyne",
    PresentationStyle.CUSTOM: "une personne tunisienne",
}

PRESENTATION_LABEL_AR: dict[PresentationStyle, str] = {
    PresentationStyle.FEMININE: "نسائي",
    PresentationStyle.MASCULINE: "رجالي",
    PresentationStyle.MIXED: "مشترك",
    PresentationStyle.CUSTOM: "شخصي",
}

#: Les mots de la personne partent dans un prompt : on les borne, et on coupe
#: les retours à la ligne qui serviraient à simuler une nouvelle consigne.
CUSTOM_LABEL_MAX = 60
HINT_MAX = 280


def _one_line(texte: str, limite: int) -> str:
    return " ".join(str(texte or "").split())[:limite].strip()


def presentation_subject(
    presentation: PresentationStyle, custom_label: str = ""
) -> str:
    """Comment désigner le sujet dans une consigne de génération d'image.

    Aucun repli sur « homme » : chaque style a son entrée, et la personne a
    forcément choisi avant d'arriver ici. C'est précisément le défaut que ce lot
    corrige — `GENDER_SUBJECT.get(gender, male)` servait une illustration
    d'homme à une cliente dont le genre n'avait jamais été demandé.
    """
    base = PRESENTATION_SUBJECT[presentation]
    if presentation is PresentationStyle.CUSTOM:
        mots = _one_line(custom_label, CUSTOM_LABEL_MAX)
        if mots:
            return f"{base} ({mots})"
    return base


OCCASION_LABEL_AR: dict[Occasion, str] = {
    Occasion.DAILY: "كل نهار",
    Occasion.WEDDING: "عرس",
    Occasion.ENGAGEMENT: "خطوبة",
    Occasion.EVENING: "سهرة",
    Occasion.INTERVIEW: "مقابلة خدمة",
}


def brief(
    *,
    goals: list[StyleGoal],
    presentation: PresentationStyle,
    custom_label: str = "",
    occasion: Occasion | None = None,
    answers: dict | None = None,
    hint: str = "",
) -> str:
    """La consigne utilisateur jointe au selfie.

    Construite à partir des seuls objectifs demandés : un brushing ne reçoit pas
    la consigne « propose des coupes ». C'est ce qui empêche le modèle de tout
    ramener à une coupe de cheveux.
    """
    propres = clean_answers(answers or {}, goals)
    lignes: list[str] = []

    lignes.append(
        "Style de présentation choisi par la personne : "
        f"{presentation_subject(presentation, custom_label)}. "
        "Cette information est donnée, ne la déduis pas du visage."
    )

    if goals:
        demandes = "\n".join(
            f"- {GOAL_LABEL_AR[g]} ({g.value}) : {GOAL_BRIEF_AR[g]}" for g in goals
        )
        lignes.append(
            "La personne veut des conseils pour ces objectifs, et pour "
            f"eux uniquement :\n{demandes}"
        )
        lignes.append(
            "Donne une recommandation distincte par objectif. Ne remplace aucun "
            "objectif par une coupe de cheveux."
        )
        if StyleGoal.FASHION in goals:
            lignes.append(
                "Pour l'objectif « tenue », reste sur l'inspiration : aucun "
                "salon ne vend de vêtements, ne propose donc pas de prestation."
            )
    else:
        lignes.append(
            "La personne n'a pas précisé d'objectif : commence par les "
            "observations visibles, puis propose ce qui lui irait."
        )

    if occasion is not None:
        lignes.append(f"Occasion : {OCCASION_LABEL_AR[occasion]} ({occasion.value}).")

    if propres:
        attendues = {q.key: q for q in questions_for(goals)}
        details = []
        for key, valeurs in propres.items():
            question = attendues[key]
            libelles = [
                o.label_ar
                for o in question.options
                if o.value in valeurs
            ]
            details.append(f"- {question.label_ar} {' / '.join(libelles)}")
        lignes.append("Ce qu'elle a répondu :\n" + "\n".join(details))

    mots = _one_line(hint, HINT_MAX)
    if mots:
        lignes.append(f"Dans ses mots : « {mots} »")

    return "\n\n".join(lignes)


# ─────────────────────────────────────────────────────────────────────────────
# L'essayage sur sa propre photo (§2.4 — LOT 2)
# ─────────────────────────────────────────────────────────────────────────────
#: Ce que chaque objectif modifie réellement sur une photo de visage.
#:
#: Tout n'est pas essayable, et le dire franchement vaut mieux que produire une
#: image fausse : une tenue n'est pas sur la photo, des ongles non plus. Les
#: proposer à l'essayage reviendrait à inventer un résultat.
TRYON_CHANGE_AR: dict[StyleGoal, str] = {
    StyleGoal.HAIRCUT: "la coupe de cheveux",
    StyleGoal.BEARD: "la barbe",
    StyleGoal.BRUSHING: "la mise en forme des cheveux (brushing)",
    StyleGoal.HAIRSTYLE: "la coiffure (attache, tresse, chignon)",
    StyleGoal.HAIR_COLOR: "la couleur des cheveux",
    StyleGoal.HIGHLIGHTS: "les mèches dans les cheveux",
    StyleGoal.MAKEUP: "le maquillage",
}

TRYONABLE_GOALS: frozenset[StyleGoal] = frozenset(TRYON_CHANGE_AR)


def is_tryonable(goal: StyleGoal) -> bool:
    """Vrai si l'objectif se voit sur une photo de visage.

    Faux pour une tenue et pour les soins : une veste n'est pas dans le cadre,
    et un soin de la peau ne se simule pas honnêtement. L'app ne doit pas
    offrir un bouton « essaie-la » qui produirait une image inventée.
    """
    return goal in TRYONABLE_GOALS


class LookItem:
    """Une transformation d'un look : un objectif, et quoi faire dessus."""

    __slots__ = ("goal", "style", "details")

    def __init__(self, goal: StyleGoal, style: str, details: str = "") -> None:
        self.goal = goal
        self.style = style
        self.details = details


#: Chaque fragment part dans une consigne : on borne, et on écrase les retours à
#: la ligne qui serviraient à faire passer une fausse instruction.
STYLE_MAX = 80
DETAILS_MAX = 160

#: Au-delà, la consigne demande trop de choses à la fois et le modèle en
#: abandonne une partie en silence — mieux vaut un refus lisible.
LOOK_MAX_ITEMS = 4


def tryon_instruction(items: list[LookItem]) -> str:
    """La consigne d'essayage, construite à partir des transformations cochées.

    L'ancienne version était figée sur « modifie uniquement la coiffure » : un
    maquillage ou une coloration demandés passaient par cette phrase et ne
    pouvaient donc pas être rendus. La liste de ce qu'on change est maintenant
    explicite, et tout ce qui n'y est pas doit rester identique — c'est ce qui
    préserve l'identité visuelle de la personne (§9).
    """
    if not items:
        raise ValueError("Aucune transformation à appliquer")

    quoi = []
    consignes = []
    for item in items:
        quoi.append(TRYON_CHANGE_AR[item.goal])
        ligne = f"- {TRYON_CHANGE_AR[item.goal]} : {_one_line(item.style, STYLE_MAX)}"
        precision = _one_line(item.details, DETAILS_MAX)
        if precision:
            ligne += f" ({precision})"
        consignes.append(ligne)

    return (
        "Modifie sur cette photo uniquement "
        + ", ".join(quoi)
        + ".\n"
        + "\n".join(consignes)
        + "\n\nTout le reste doit rester strictement identique : le visage, les "
        "traits, la peau, l'expression, la morphologie, l'âge et l'arrière-plan. "
        "Ne change rien qui ne soit pas listé ci-dessus. Rendu photoréaliste, "
        "même cadrage et même éclairage que la photo d'origine."
    )


# ─────────────────────────────────────────────────────────────────────────────
# Du conseil à la prestation réelle (§2.4 — LOT 3)
# ─────────────────────────────────────────────────────────────────────────────
#: Comment un salon tunisien nomme **le métier** de chaque objectif, dans son
#: catalogue.
#:
#: C'est le chaînon qui manquait. Le rapprochement ne regardait que les mots de
#: la coupe conseillée : « Skin fade » trouvait le service « Skin fade », mais un
#: maquillage appelé « Nude » ne trouvait rien — aucun catalogue ne contient le
#: mot « nude », alors que « Maquillage soirée » est juste là. On cherche donc
#: d'abord la prestation (un brushing est un brushing), et les mots du style ne
#: servent plus qu'à classer.
#:
#: Le français et l'arabe y figurent tous les deux : les salons saisissent dans
#: l'un, dans l'autre, ou dans les deux.
GOAL_VOCABULARY: dict[StyleGoal, set[str]] = {
    StyleGoal.HAIRCUT: {
        "coupe", "coup", "cut", "haircut", "fade", "degrade", "dégradé",
        "taper", "crop", "coiffure", "homme", "femme", "enfant",
        "قص", "قصة", "حلاقة", "فايد", "تدريج",
    },
    StyleGoal.BEARD: {
        "barbe", "beard", "rasage", "moustache",
        "لحية", "ذقن", "حلاقة",
    },
    StyleGoal.BRUSHING: {
        "brushing", "brush", "lissage", "sechage", "séchage", "blowout",
        "تجفيف", "بروشينغ", "بروشينج", "تمليس",
    },
    StyleGoal.HAIRSTYLE: {
        "chignon", "coiffure", "tresse", "attache", "updo", "styling",
        "شينيون", "تسريحة", "ضفيرة", "ضفاير",
    },
    StyleGoal.HAIR_COLOR: {
        "coloration", "couleur", "color", "teinture", "nuance",
        "صباغة", "لون", "كولور",
    },
    StyleGoal.HIGHLIGHTS: {
        "meches", "mèches", "balayage", "ombre", "highlights", "ombré",
        "مياش", "باليا", "باليااج", "خصل",
    },
    StyleGoal.MAKEUP: {
        "maquillage", "makeup", "mariee", "mariée", "soiree", "soirée",
        "مكياج", "ميكاب", "عروسة", "عروس",
    },
    StyleGoal.BEAUTY: {
        "soin", "soins", "sourcils", "epilation", "épilation", "manucure",
        "pedicure", "pédicure", "ongles", "cils", "facial", "beaute", "beauté",
        "علاج", "عناية", "حواجب", "مانيكير", "أظافر", "رموش",
    },
}


def goal_vocabulary(goal: StyleGoal) -> set[str]:
    """Les mots qui nomment la prestation de cet objectif.

    Vide pour « tenue » : il n'existe pas de prestation de salon qui vende des
    vêtements, et lui inventer un vocabulaire reviendrait à chercher un salon
    qui n'existe pas.
    """
    return GOAL_VOCABULARY.get(goal, set())
