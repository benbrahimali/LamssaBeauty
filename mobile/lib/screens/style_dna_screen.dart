import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';

import '../core/api_exception.dart';
import '../data/repositories/style_dna_repository.dart';
import '../state/salons_controller.dart';
import '../theme/app_theme.dart';
import '../widgets/style_preview_sheet.dart';
import '../widgets/common_widgets.dart';

// ── Step enum ────────────────────────────────────────────────────
/// Le parcours. `presentation` n'apparaît qu'une fois : une fois le style
/// choisi il est gardé, et on enchaîne directement sur les objectifs.
enum _DnaStep {
  intro,
  presentation,
  goals,
  questions,
  upload,
  scanning,
  results,
  error,
}

/// Style DNA (§2.4 « Could », §8.5) — analyse d'un selfie par un modèle vision.
///
/// Le selfie part vers `POST /style-dna/analyze` ; c'est le backend qui détient
/// la clé du modèle et qui ne conserve pas l'image. L'écran n'invente jamais de
/// résultat : sans visage détecté ou sans réponse, il le dit.
class StyleDnaScreen extends StatefulWidget {
  final VoidCallback onBack;

  /// Ouvre le profil du coiffeur proposé pour une coupe — d'où part la
  /// réservation. Null quand l'écran est ouvert hors du shell principal.
  final void Function(String staffId)? onGoStaff;

  const StyleDnaScreen({super.key, required this.onBack, this.onGoStaff});

  @override
  State<StyleDnaScreen> createState() => _StyleDnaScreenState();
}

class _StyleDnaScreenState extends State<StyleDnaScreen>
    with TickerProviderStateMixin {
  _DnaStep _step = _DnaStep.intro;
  File? _selfie;
  StyleDnaResult? _result;
  String _error = '';

  /// Le style de présentation choisi par la personne. Null tant qu'elle n'a pas
  /// répondu — et dans ce cas on lui demande au lieu de deviner.
  BeautyProfile? _profile;
  String _presentation = '';
  final _customCtrl = TextEditingController();

  List<BeautyGoal> _catalogue = const [];
  final Set<String> _selectedGoals = {};

  List<BeautyQuestion> _questions = const [];
  final Map<String, List<String>> _answers = {};
  String? _occasion;
  final _hintCtrl = TextEditingController();

  bool _busy = false;

  /// La position était-elle connue au moment de l'analyse ?
  ///
  /// Sans elle, le serveur ne propose aucun salon — et « aucun salon » ne veut
  /// alors pas dire « aucun salon ne fait ça », mais « on ne sait pas où tu
  /// es ». Les deux messages ne disent pas la même chose.
  bool _hadPosition = false;

  /// Les looks gardés. Chargés à l'ouverture de l'écran : c'est ce qu'on veut
  /// revoir en premier quand on revient, avant de refaire une analyse.
  List<SavedLook> _looks = const [];

  // Animations
  late AnimationController _pulseCtrl;
  late AnimationController _scanCtrl;
  late AnimationController _revealCtrl;
  late Animation<double> _pulse;
  late Animation<double> _scanLine;
  late Animation<double> _reveal;
  double _scanProgress = 0;

  @override
  void initState() {
    super.initState();
    _pulseCtrl = AnimationController(vsync: this, duration: const Duration(milliseconds: 1600))
      ..repeat(reverse: true);
    _scanCtrl = AnimationController(vsync: this, duration: const Duration(milliseconds: 1200));
    _revealCtrl = AnimationController(vsync: this, duration: const Duration(milliseconds: 700));

    _pulse = Tween<double>(begin: 0.96, end: 1.04)
        .animate(CurvedAnimation(parent: _pulseCtrl, curve: Curves.easeInOut));
    _scanLine = Tween<double>(begin: 0.0, end: 1.0)
        .animate(CurvedAnimation(parent: _scanCtrl, curve: Curves.easeInOut));
    _reveal = CurvedAnimation(parent: _revealCtrl, curve: Curves.easeOut);
    unawaited(_loadLooks());
    unawaited(_loadImageAvailability());
  }

  Future<void> _loadLooks() async {
    try {
      final looks = await context.read<StyleDnaRepository>().looks();
      if (mounted) setState(() => _looks = looks);
    } on ApiException {
      // Les favoris sont un confort : leur absence ne doit pas empêcher une
      // analyse. On n'affiche pas d'erreur pour une section facultative.
    }
  }

  Future<void> _forgetLook(SavedLook look) async {
    setState(() => _looks = [..._looks]..removeWhere((l) => l.id == look.id));
    try {
      await context.read<StyleDnaRepository>().deleteLook(look.id);
    } on ApiException {
      // Le serveur a refusé : on remet le look, sinon l'écran mentirait sur ce
      // qui est réellement enregistré.
      if (mounted) await _loadLooks();
    }
  }

  @override
  void dispose() {
    _customCtrl.dispose();
    _hintCtrl.dispose();
    _pulseCtrl.dispose();
    _scanCtrl.dispose();
    _revealCtrl.dispose();
    super.dispose();
  }

  /// Entrée du parcours : on repart du profil déjà choisi, ou on le demande.
  ///
  /// L'ancien écran passait directement à la photo, et le genre était décidé
  /// trois niveaux plus bas, dans un paramètre par défaut.
  Future<void> _openFlow() async {
    setState(() => _busy = true);
    try {
      final repo = context.read<StyleDnaRepository>();
      final profil = await repo.profile();
      final catalogue = await repo.goals();
      if (!mounted) return;
      setState(() {
        _profile = profil;
        _presentation = profil?.presentation ?? '';
        _customCtrl.text = profil?.customLabel ?? '';
        _catalogue = catalogue;
        _busy = false;
        _step = profil == null ? _DnaStep.presentation : _DnaStep.goals;
      });
    } on ApiException catch (e) {
      if (mounted) _fail(e.message);
    }
  }

  Future<void> _savePresentation() async {
    if (_presentation.isEmpty) return;
    setState(() => _busy = true);
    try {
      final profil = await context.read<StyleDnaRepository>().setProfile(
            presentation: _presentation,
            customLabel: _customCtrl.text.trim(),
          );
      if (!mounted) return;
      setState(() {
        _profile = profil;
        _busy = false;
        _step = _DnaStep.goals;
      });
    } on ApiException catch (e) {
      if (mounted) _fail(e.message);
    }
  }

  /// Charge les questions des objectifs cochés.
  ///
  /// Le serveur ne renvoie que celles qui servent, sans doublon : une longueur
  /// de cheveux demandée par quatre objectifs n'est posée qu'une fois. Et si
  /// aucun objectif n'en appelle, on passe directement à la photo plutôt que
  /// d'afficher un écran vide.
  Future<void> _loadQuestions() async {
    setState(() => _busy = true);
    try {
      final questions = await context
          .read<StyleDnaRepository>()
          .questions(_selectedGoals.toList());
      if (!mounted) return;
      // Une réponse à une question qui n'est plus posée n'a plus de sens.
      _answers.removeWhere((cle, _) => !questions.any((q) => q.key == cle));
      setState(() {
        _questions = questions;
        _busy = false;
        _step = questions.isEmpty ? _DnaStep.upload : _DnaStep.questions;
      });
    } on ApiException catch (e) {
      if (mounted) _fail(e.message);
    }
  }

  void _toggleAnswer(BeautyQuestion question, String value) {
    setState(() {
      final actuelles = _answers[question.key] ?? const <String>[];
      if (!question.multi) {
        // Choix unique : recocher le même choix le décoche, sinon on remplace.
        _answers[question.key] = actuelles.contains(value) ? [] : [value];
      } else if (actuelles.contains(value)) {
        _answers[question.key] = [...actuelles]..remove(value);
      } else {
        _answers[question.key] = [...actuelles, value];
      }
      if (_answers[question.key]!.isEmpty) _answers.remove(question.key);
    });
  }

  Future<void> _pickImage(ImageSource source) async {
    try {
      final picker = ImagePicker();
      final picked = await picker.pickImage(
        source: source,
        maxWidth: 800,
        imageQuality: 85,
      );
      if (picked != null && mounted) {
        setState(() { _selfie = File(picked.path); _step = _DnaStep.scanning; });
        _startScan();
      }
    } catch (_) {
      if (mounted) _fail('ما نجمناش نفتحو الصورة. جرب مرة أخرى.');
    }
  }

  void _fail(String message) {
    _scanCtrl.stop();
    setState(() {
      _error = message;
      _step = _DnaStep.error;
      _scanProgress = 0;
    });
  }

  /// Envoie le selfie au backend et attend l'analyse réelle.
  ///
  /// La barre de progression avance pendant l'appel : elle plafonne à 90 % tant
  /// que la réponse n'est pas là, pour ne jamais afficher « terminé » avant de
  /// l'être. La durée de l'analyse n'est pas connue d'avance.
  /// La génération d'images est un second fournisseur, indépendant de
  /// l'analyse : sans sa clé, on n'affiche pas de bouton qui mènerait à un 503.
  bool _imagesAvailable = false;

  Future<void> _loadImageAvailability() async {
    final status = await context.read<StyleDnaRepository>().status();
    if (mounted) setState(() => _imagesAvailable = status.images);
  }

  Future<void> _startScan() async {
    final selfie = _selfie;
    if (selfie == null) return _fail('Aucune photo sélectionnée.');

    _scanCtrl.repeat();
    setState(() => _scanProgress = 0);

    final ticker = Stream.periodic(const Duration(milliseconds: 260)).listen((_) {
      if (!mounted) return;
      setState(() => _scanProgress = (_scanProgress + 0.06).clamp(0.0, 0.9));
    });

    try {
      // Position déjà accordée (écran Explorer) : on la réutilise pour que
      // chaque coupe conseillée pointe vers des coiffeurs joignables. On ne la
      // redemande pas ici — une popup de permission au milieu de l'analyse
      // ferait perdre le fil.
      final salons = context.read<SalonsController>();
      _hadPosition = salons.lat != null && salons.lng != null;
      final result = await context.read<StyleDnaRepository>().analyze(
            selfie,
            goals: _selectedGoals.toList(),
            occasion: _occasion,
            answers: _answers,
            hint: _hintCtrl.text,
            lat: salons.lat,
            lng: salons.lng,
          );
      if (!mounted) return;

      // `styles` ne contient que le réservable : une demande d'inspiration
      // vestimentaire le laisse vide alors que l'analyse a bien abouti.
      if (!result.faceDetected ||
          (result.recommendations.isEmpty && result.styles.isEmpty)) {
        _fail('ما لقيناش وجه واضح في الصورة. صوّر وجهك من قدّام في ضوء مليح.');
        return;
      }
      _scanCtrl.stop();
      setState(() {
        _scanProgress = 1;
        _result = result;
        _step = _DnaStep.results;
      });
      unawaited(_loadImageAvailability());
      _revealCtrl.forward();
    } on ApiException catch (e) {
      if (mounted) _fail(e.message);
    } finally {
      await ticker.cancel();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.bg,
      body: AnimatedSwitcher(
        duration: const Duration(milliseconds: 400),
        transitionBuilder: (child, anim) => FadeTransition(
          opacity: anim,
          child: SlideTransition(
            position: Tween<Offset>(begin: const Offset(0.04, 0), end: Offset.zero).animate(anim),
            child: child,
          ),
        ),
        child: _buildStep(),
      ),
    );
  }

  Widget _buildStep() {
    switch (_step) {
      case _DnaStep.intro:   return _buildIntro();
      case _DnaStep.presentation: return _buildPresentation();
      case _DnaStep.goals:   return _buildGoals();
      case _DnaStep.questions: return _buildQuestions();
      case _DnaStep.upload:  return _buildUpload();
      case _DnaStep.scanning: return _buildScanning();
      case _DnaStep.results:  return _buildResults();
      case _DnaStep.error:    return _buildError();
    }
  }

  // ── Échec — on le dit, on n'invente pas de résultat ─────────────
  Widget _buildError() {
    return Column(
      key: const ValueKey('error'),
      children: [
        _buildBackHeader('Style DNA 🧬'),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 32),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const Text('😕', style: TextStyle(fontSize: 48)),
                const SizedBox(height: 18),
                Text('التحليل ما نجحش',
                    style: GoogleFonts.playfairDisplay(
                      fontSize: 22, fontWeight: FontWeight.w700, color: AppColors.text,
                    )),
                const SizedBox(height: 10),
                Text(_error,
                    textAlign: TextAlign.center,
                    style: GoogleFonts.dmSans(
                      fontSize: 14, color: AppColors.sub, height: 1.6,
                    )),
                const SizedBox(height: 32),
                GoldButton(
                  text: 'جرب صورة أخرى',
                  onPressed: () => setState(() {
                    _step = _DnaStep.upload;
                    _selfie = null;
                    _error = '';
                    _scanProgress = 0;
                  }),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  // ── Étape — Style de présentation ──────────────────────────────
  /// La question est posée, jamais déduite (§9).
  ///
  /// Avant, personne ne la posait : `gender` valait `"male"` par défaut dans le
  /// dépôt, dans la route et dans le service d'images, et une cliente recevait
  /// l'illustration d'un homme. Le choix est volontaire et se rechange à tout
  /// moment depuis cet écran.
  Widget _buildPresentation() {
    final perso = _presentation == Presentation.custom;
    return Column(
      key: const ValueKey('presentation'),
      children: [
        _buildBackHeader('ستايلك'),
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(24, 8, 24, 32),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text('كيفاش تحب نوريوك؟',
                  textAlign: TextAlign.center,
                  style: GoogleFonts.playfairDisplay(
                    fontSize: 24, fontWeight: FontWeight.w700, color: AppColors.text,
                  )),
              const SizedBox(height: 10),
              Text(
                'نسألوك، ما نحزروش. تنجم تبدّلو وقتاش ما تحب.',
                textAlign: TextAlign.center,
                style: GoogleFonts.dmSans(fontSize: 13, color: AppColors.sub, height: 1.6),
              ),
              const SizedBox(height: 24),
              ...Presentation.all.map((value) => _buildChoiceCard(
                    emoji: Presentation.emojis[value] ?? '🧬',
                    label: Presentation.labelsAr[value] ?? value,
                    selected: _presentation == value,
                    onTap: () => setState(() => _presentation = value),
                  )),
              if (perso) ...[
                const SizedBox(height: 6),
                TextField(
                  controller: _customCtrl,
                  maxLength: 60,
                  style: GoogleFonts.dmSans(fontSize: 14, color: AppColors.text),
                  decoration: InputDecoration(
                    hintText: 'وصف ستايلك بكلماتك',
                    hintStyle: GoogleFonts.dmSans(fontSize: 13, color: AppColors.sub),
                    filled: true,
                    fillColor: AppColors.card,
                    counterText: '',
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: const BorderSide(color: AppColors.border),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: const BorderSide(color: AppColors.border),
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 24),
              GoldButton(
                text: _busy ? '...' : 'كمّل',
                enabled: _presentation.isNotEmpty && !_busy,
                onPressed: _presentation.isEmpty || _busy ? null : _savePresentation,
              ),
              const SizedBox(height: 12),
              Text('✅ ما نحفظو لا تصاور لا نتائج — كان هالاختيار',
                  textAlign: TextAlign.center,
                  style: GoogleFonts.dmSans(fontSize: 11, color: AppColors.sub)),
            ]),
          ),
        ),
      ],
    );
  }

  // ── Étape — Les objectifs ──────────────────────────────────────
  /// Ce que la personne veut essayer, et rien d'autre.
  ///
  /// Sans cette étape, toute demande ressortait en conseils de coupe : qui
  /// voulait un brushing de mariage recevait un dégradé.
  Widget _buildGoals() {
    return Column(
      key: const ValueKey('goals'),
      children: [
        _buildBackHeader('شنوّا تحب تجرّب؟'),
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(24, 8, 24, 32),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text('تنجم تختار أكثر من حاجة',
                  textAlign: TextAlign.center,
                  style: GoogleFonts.dmSans(fontSize: 13, color: AppColors.sub)),
              const SizedBox(height: 20),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: _catalogue
                    .map((goal) => _buildGoalChip(goal))
                    .toList(),
              ),
              const SizedBox(height: 28),
              GoldButton(
                text: _busy ? '...' : 'كمّل',
                enabled: _selectedGoals.isNotEmpty && !_busy,
                onPressed:
                    _selectedGoals.isEmpty || _busy ? null : _loadQuestions,
              ),
              const SizedBox(height: 14),
              if (_profile != null)
                Center(
                  child: TextButton.icon(
                    onPressed: () => setState(() => _step = _DnaStep.presentation),
                    icon: const Icon(Icons.edit_outlined, size: 14, color: AppColors.sub),
                    label: Text('ستايلك: ${_profile!.labelAr}',
                        style: GoogleFonts.dmSans(fontSize: 12, color: AppColors.sub)),
                  ),
                ),
            ]),
          ),
        ),
      ],
    );
  }

  Widget _buildGoalChip(BeautyGoal goal) {
    final selected = _selectedGoals.contains(goal.value);
    return GestureDetector(
      onTap: () => setState(() {
        selected ? _selectedGoals.remove(goal.value) : _selectedGoals.add(goal.value);
      }),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: selected ? AppColors.gold.withValues(alpha: 0.16) : AppColors.card,
          borderRadius: BorderRadius.circular(50),
          border: Border.all(
            color: selected ? AppColors.gold : AppColors.border,
            width: selected ? 1.5 : 1,
          ),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Text(goal.emoji, style: const TextStyle(fontSize: 15)),
          const SizedBox(width: 7),
          Text(goal.labelAr,
              style: GoogleFonts.dmSans(
                fontSize: 13,
                color: selected ? AppColors.gold : AppColors.text,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              )),
          // Dit tout de suite qu'il n'y a rien à réserver derrière, plutôt que
          // de le découvrir au bout du parcours.
          if (!goal.bookable) ...[
            const SizedBox(width: 6),
            Text('إلهام',
                style: GoogleFonts.dmSans(fontSize: 9, color: AppColors.sub)),
          ],
        ]),
      ),
    );
  }

  // ── Étape — Les questions utiles ───────────────────────────────
  /// Uniquement les questions qu'appellent les objectifs cochés.
  ///
  /// Un maquillage ne demande pas la longueur des cheveux, et une longueur
  /// demandée par quatre objectifs n'est posée qu'une fois.
  Widget _buildQuestions() {
    return Column(
      key: const ValueKey('questions'),
      children: [
        _buildBackHeader('شوية تفاصيل'),
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(24, 8, 24, 32),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              ..._questions.map(_buildQuestionBlock),
              _buildOccasionBlock(),
              const SizedBox(height: 18),
              Text('حاجة أخرى تحب تقولها؟',
                  style: GoogleFonts.dmSans(
                    fontSize: 14, fontWeight: FontWeight.w700, color: AppColors.text,
                  )),
              const SizedBox(height: 10),
              TextField(
                controller: _hintCtrl,
                maxLines: 3,
                maxLength: 280,
                style: GoogleFonts.dmSans(fontSize: 13, color: AppColors.text),
                decoration: InputDecoration(
                  hintText: 'مثال: نحب نخلي الجوانب قصار',
                  hintStyle: GoogleFonts.dmSans(fontSize: 13, color: AppColors.sub),
                  filled: true,
                  fillColor: AppColors.card,
                  counterText: '',
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: const BorderSide(color: AppColors.border),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: const BorderSide(color: AppColors.border),
                  ),
                ),
              ),
              const SizedBox(height: 20),
              // Aucune question n'est obligatoire : la photo seule suffit à
              // lancer l'analyse, les réponses ne font que l'affiner.
              GoldButton(text: 'نكمّلو للتصويرة 📸', onPressed: () {
                setState(() => _step = _DnaStep.upload);
              }),
            ]),
          ),
        ),
      ],
    );
  }

  Widget _buildQuestionBlock(BeautyQuestion question) {
    final choisies = _answers[question.key] ?? const <String>[];
    return Padding(
      padding: const EdgeInsets.only(bottom: 20),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(question.labelAr,
            style: GoogleFonts.dmSans(
              fontSize: 14, fontWeight: FontWeight.w700, color: AppColors.text,
            )),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: question.options
              .map((option) => _buildPill(
                    label: option.labelAr,
                    selected: choisies.contains(option.value),
                    onTap: () => _toggleAnswer(question, option.value),
                  ))
              .toList(),
        ),
      ]),
    );
  }

  /// L'occasion change tout le conseil : un brushing de tous les jours n'est
  /// pas un brushing de mariage. Facultative — rien n'est coché d'avance.
  Widget _buildOccasionBlock() {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('علاش؟ (اختياري)',
          style: GoogleFonts.dmSans(
            fontSize: 14, fontWeight: FontWeight.w700, color: AppColors.text,
          )),
      const SizedBox(height: 10),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: BeautyOccasion.all
            .map((value) => _buildPill(
                  label: BeautyOccasion.labelsAr[value] ?? value,
                  selected: _occasion == value,
                  onTap: () => setState(
                    () => _occasion = _occasion == value ? null : value,
                  ),
                ))
            .toList(),
      ),
    ]);
  }

  Widget _buildPill({
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
        decoration: BoxDecoration(
          color: selected ? AppColors.gold.withValues(alpha: 0.16) : AppColors.card,
          borderRadius: BorderRadius.circular(50),
          border: Border.all(color: selected ? AppColors.gold : AppColors.border),
        ),
        child: Text(label,
            style: GoogleFonts.dmSans(
              fontSize: 13,
              color: selected ? AppColors.gold : AppColors.text,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w400,
            )),
      ),
    );
  }

  Widget _buildChoiceCard({
    required String emoji,
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
          decoration: BoxDecoration(
            color: selected ? AppColors.gold.withValues(alpha: 0.1) : AppColors.card,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: selected ? AppColors.gold : AppColors.border,
              width: selected ? 1.5 : 1,
            ),
          ),
          child: Row(children: [
            Text(emoji, style: const TextStyle(fontSize: 22)),
            const SizedBox(width: 14),
            Expanded(
              child: Text(label,
                  style: GoogleFonts.dmSans(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: AppColors.text,
                  )),
            ),
            Icon(
              selected ? Icons.radio_button_checked : Icons.radio_button_unchecked,
              size: 20,
              color: selected ? AppColors.gold : AppColors.border,
            ),
          ]),
        ),
      ),
    );
  }

  // ── Step 1 — Intro ─────────────────────────────────────────────
  Widget _buildIntro() {
    return Column(
      key: const ValueKey('intro'),
      children: [
        _buildBackHeader('Style DNA 🧬'),
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 32),
            child: Column(children: [
              const SizedBox(height: 20),
              // Hero DNA visual
              _buildDnaHero(),
              const SizedBox(height: 32),
              Text('شوف ستايلك المناسب', style: GoogleFonts.playfairDisplay(
                fontSize: 26, fontWeight: FontWeight.w700, color: AppColors.text,
                height: 1.3,
              ), textAlign: TextAlign.center),
              const SizedBox(height: 12),
              Text(
                'حط سيلفي والذكاء الاصطناعي يحلل شكل وجهك ويقترحلك أحسن الستايلات اللي تناسبك.',
                style: GoogleFonts.dmSans(fontSize: 14, color: AppColors.sub, height: 1.6),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 36),
              if (_looks.isNotEmpty) ...[
                _buildSavedLooks(),
                const SizedBox(height: 28),
              ],
              // Feature list
              ..._introFeatures.map(_buildFeatureRow),
              const SizedBox(height: 36),
              GoldButton(
                text: _busy ? '...' : 'ابدأ الآن 🧬',
                onPressed: _busy ? null : _openFlow,
              ),
              const SizedBox(height: 14),
              Text('✅ خاصوصيتك محمية — الصورة ما تتحفظش',
                style: GoogleFonts.dmSans(fontSize: 11, color: AppColors.sub)),
            ]),
          ),
        ),
      ],
    );
  }

  /// Les looks mis de côté.
  ///
  /// Ce sont des mots et une illustration au visage générique — jamais un
  /// visage : ni le selfie ni le rendu de l'essayage ne sont conservés.
  Widget _buildSavedLooks() {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const SectionHeader(title: '🔖 الوكات المحفوظة'),
      const SizedBox(height: 12),
      ..._looks.map((look) => Container(
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppColors.card,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: AppColors.border),
            ),
            child: Row(children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      look.label,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.dmSans(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: AppColors.text,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      look.items.map((i) => i.emoji).join(' '),
                      style: const TextStyle(fontSize: 12),
                    ),
                  ],
                ),
              ),
              // Rejouer un look gardé sans refaire d'analyse : l'essayage
              // n'est proposé que si une photo est encore en main, parce
              // qu'aucune n'est conservée.
              IconButton(
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
                onPressed: () => _openLook(look.items, chercherSalons: true),
                icon: const Icon(Icons.visibility_outlined,
                    size: 18, color: AppColors.gold),
              ),
              IconButton(
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
                onPressed: () => _forgetLook(look),
                icon: const Icon(Icons.delete_outline_rounded,
                    size: 18, color: AppColors.sub),
              ),
            ]),
          )),
    ]);
  }

  static const _introFeatures = [
    _Feature('🔍', 'تحليل شكل الوجه', 'AI يكشف شكل وجهك: بيضاوي، مربع، مدور...'),
    _Feature('✂️', 'ستايلات مخصصة', '5+ اقتراحات تناسب وجهك مباشرة'),
    _Feature('👨‍🎨', 'حجامين متخصصين', 'تواصل مع الحجام الأمثل لستايلك'),
  ];

  Widget _buildFeatureRow(_Feature f) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.border),
      ),
      child: Row(children: [
        Container(
          width: 44, height: 44,
          decoration: BoxDecoration(
            color: AppColors.gold.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(12),
          ),
          alignment: Alignment.center,
          child: Text(f.emoji, style: const TextStyle(fontSize: 22)),
        ),
        const SizedBox(width: 14),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(f.title, style: GoogleFonts.dmSans(
            fontSize: 14, fontWeight: FontWeight.w700, color: AppColors.text,
          )),
          Text(f.desc, style: GoogleFonts.dmSans(fontSize: 12, color: AppColors.sub)),
        ])),
      ]),
    );
  }

  Widget _buildDnaHero() {
    return AnimatedBuilder(
      animation: _pulse,
      builder: (_, __) => Transform.scale(
        scale: _pulse.value,
        child: Stack(alignment: Alignment.center, children: [
          // Outer pulse ring
          Container(
            width: 200, height: 200,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: RadialGradient(colors: [
                AppColors.gold.withValues(alpha: 0.06),
                Colors.transparent,
              ]),
              border: Border.all(color: AppColors.gold.withValues(alpha: 0.1), width: 1),
            ),
          ),
          Container(
            width: 150, height: 150,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: RadialGradient(colors: [
                AppColors.gold.withValues(alpha: 0.1),
                Colors.transparent,
              ]),
              border: Border.all(color: AppColors.gold.withValues(alpha: 0.2), width: 1),
            ),
          ),
          // Core circle
          Container(
            width: 100, height: 100,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: LinearGradient(
                colors: [AppColors.gold.withValues(alpha: 0.3), AppColors.gold.withValues(alpha: 0.08)],
                begin: Alignment.topLeft, end: Alignment.bottomRight,
              ),
              border: Border.all(color: AppColors.gold.withValues(alpha: 0.5), width: 1.5),
            ),
            alignment: Alignment.center,
            child: const Text('🧬', style: TextStyle(fontSize: 44)),
          ),
        ]),
      ),
    );
  }

  // ── Step 2 — Upload ────────────────────────────────────────────
  Widget _buildUpload() {
    return Column(
      key: const ValueKey('upload'),
      children: [
        _buildBackHeader('اختار صورتك'),
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(24, 20, 24, 32),
            child: Column(children: [
              // Face placeholder
              _buildFacePlaceholder(),
              const SizedBox(height: 28),
              Text('اختار طريقة التحميل', style: GoogleFonts.playfairDisplay(
                fontSize: 20, fontWeight: FontWeight.w700, color: AppColors.text,
              )),
              const SizedBox(height: 8),
              Text('حط وجهك في المنتصف وتأكد الإضاءة كاملة',
                style: GoogleFonts.dmSans(fontSize: 13, color: AppColors.sub)),
              const SizedBox(height: 28),
              // Camera button
              _buildUploadOption(
                icon: Icons.camera_alt_rounded,
                label: 'التقاط سيلفي 📸',
                desc: 'استعمل الكاميرا الأمامية مباشرة',
                color: AppColors.gold,
                onTap: () => _pickImage(ImageSource.camera),
              ),
              const SizedBox(height: 12),
              // Gallery button
              _buildUploadOption(
                icon: Icons.photo_library_rounded,
                label: 'من المعرض 🖼️',
                desc: 'اختار صورة موجودة في هاتفك',
                color: AppColors.teal,
                onTap: () => _pickImage(ImageSource.gallery),
              ),
              const SizedBox(height: 28),
              // Tips
              _buildPhotoTips(),
            ]),
          ),
        ),
      ],
    );
  }

  Widget _buildFacePlaceholder() {
    return Center(
      child: Container(
        width: 200, height: 240,
        decoration: BoxDecoration(
          color: AppColors.card,
          borderRadius: BorderRadius.circular(120),
          border: Border.all(color: AppColors.gold.withValues(alpha: 0.3), width: 2),
        ),
        clipBehavior: Clip.hardEdge,
        child: Stack(alignment: Alignment.center, children: [
          // Face outline guide
          CustomPaint(painter: _FaceGuidePainter(), size: const Size(200, 240)),
          Column(mainAxisAlignment: MainAxisAlignment.center, children: [
            Icon(Icons.face_retouching_natural_rounded,
                size: 64, color: AppColors.gold.withValues(alpha: 0.3)),
            const SizedBox(height: 8),
            Text('وجهك هنا', style: GoogleFonts.dmSans(
              fontSize: 13, color: AppColors.sub.withValues(alpha: 0.6),
            )),
          ]),
        ]),
      ),
    );
  }

  Widget _buildUploadOption({
    required IconData icon,
    required String label,
    required String desc,
    required Color color,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.06),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: color.withValues(alpha: 0.25), width: 1.5),
        ),
        child: Row(children: [
          Container(
            width: 52, height: 52,
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.15),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Icon(icon, color: color, size: 26),
          ),
          const SizedBox(width: 16),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(label, style: GoogleFonts.dmSans(
              fontSize: 15, fontWeight: FontWeight.w700, color: AppColors.text,
            )),
            const SizedBox(height: 3),
            Text(desc, style: GoogleFonts.dmSans(fontSize: 12, color: AppColors.sub)),
          ])),
          Icon(Icons.arrow_forward_ios_rounded, size: 16, color: color),
        ]),
      ),
    );
  }

  Widget _buildPhotoTips() {
    final tips = ['إضاءة كاملة أمام وجهك 💡', 'شكل وجهك يكون واضح 👤', 'بعد 40-60 سم من الشاشة 📏'];
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('💡 نصائح للصورة المثالية', style: GoogleFonts.dmSans(
          fontSize: 13, fontWeight: FontWeight.w700, color: AppColors.gold,
        )),
        const SizedBox(height: 10),
        ...tips.map((t) => Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Row(children: [
            Container(width: 5, height: 5,
              decoration: const BoxDecoration(color: AppColors.gold, shape: BoxShape.circle)),
            const SizedBox(width: 8),
            // Sur un écran de 360 dp le dernier conseil dépassait la rangée :
            // il doit pouvoir passer à la ligne plutôt que déborder.
            Expanded(
              child: Text(t,
                  style: GoogleFonts.dmSans(fontSize: 12, color: AppColors.sub)),
            ),
          ]),
        )),
      ]),
    );
  }

  // ── Step 3 — Scanning ──────────────────────────────────────────
  Widget _buildScanning() {
    return Column(
      key: const ValueKey('scanning'),
      children: [
        SizedBox(height: MediaQuery.of(context).padding.top + 20),
        Expanded(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              // Scanning animation
              _buildScanAnimation(),
              const SizedBox(height: 40),
              Text('يحلل وجهك...', style: GoogleFonts.playfairDisplay(
                fontSize: 22, fontWeight: FontWeight.w700, color: AppColors.text,
              )),
              const SizedBox(height: 10),
              Text(_scanStepLabel(), style: GoogleFonts.dmSans(
                fontSize: 13, color: AppColors.gold,
              )),
              const SizedBox(height: 28),
              // Progress bar
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 40),
                child: Column(children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(10),
                    child: LinearProgressIndicator(
                      value: _scanProgress,
                      backgroundColor: AppColors.card,
                      valueColor: const AlwaysStoppedAnimation<Color>(AppColors.gold),
                      minHeight: 6,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text('${(_scanProgress * 100).toInt()}%', style: GoogleFonts.dmSans(
                    fontSize: 12, color: AppColors.sub,
                  )),
                ]),
              ),
              const SizedBox(height: 36),
              // Analysis steps
              _buildAnalysisSteps(),
            ],
          ),
        ),
      ],
    );
  }

  String _scanStepLabel() {
    if (_scanProgress < 0.3) return 'كشف معالم الوجه...';
    if (_scanProgress < 0.6) return 'تحليل شكل الوجه...';
    if (_scanProgress < 0.85) return 'مقارنة مع قاعدة البيانات...';
    return 'تجهيز الاقتراحات...';
  }

  Widget _buildScanAnimation() {
    return SizedBox(
      width: 220, height: 260,
      child: Stack(alignment: Alignment.center, children: [
        // Face oval
        Container(
          width: 190, height: 240,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(95),
            border: Border.all(color: AppColors.gold.withValues(alpha: 0.4), width: 2),
          ),
          clipBehavior: Clip.hardEdge,
          child: _selfie != null
              ? Image.file(_selfie!, fit: BoxFit.cover)
              : Container(
                  color: AppColors.card,
                  child: Icon(Icons.face_retouching_natural_rounded,
                      size: 80, color: AppColors.gold.withValues(alpha: 0.3)),
                ),
        ),
        // Scanning line overlay
        AnimatedBuilder(
          animation: _scanLine,
          builder: (_, __) => Positioned(
            top: _scanLine.value * 220,
            left: 15, right: 15,
            child: Container(
              height: 2,
              decoration: BoxDecoration(
                gradient: LinearGradient(colors: [
                  Colors.transparent,
                  AppColors.gold.withValues(alpha: 0.9),
                  AppColors.gold,
                  AppColors.gold.withValues(alpha: 0.9),
                  Colors.transparent,
                ]),
                boxShadow: [BoxShadow(color: AppColors.gold.withValues(alpha: 0.6), blurRadius: 8)],
              ),
            ),
          ),
        ),
        // Corner brackets
        ..._scanCorners(),
      ]),
    );
  }

  List<Widget> _scanCorners() {
    const size = 20.0;
    const w = 3.0;
    const color = AppColors.gold;
    return [
      Positioned(top: 10, left: 15,
          child: _corner(size, w, color, topLeft: true)),
      Positioned(top: 10, right: 15,
          child: _corner(size, w, color, topRight: true)),
      Positioned(bottom: 10, left: 15,
          child: _corner(size, w, color, bottomLeft: true)),
      Positioned(bottom: 10, right: 15,
          child: _corner(size, w, color, bottomRight: true)),
    ];
  }

  Widget _corner(double size, double w, Color color, {
    bool topLeft = false, bool topRight = false,
    bool bottomLeft = false, bool bottomRight = false,
  }) {
    return CustomPaint(
      size: Size(size, size),
      painter: _CornerPainter(
        color: color, strokeWidth: w,
        topLeft: topLeft, topRight: topRight,
        bottomLeft: bottomLeft, bottomRight: bottomRight,
      ),
    );
  }

  Widget _buildAnalysisSteps() {
    final steps = [
      ('معالم الوجه', _scanProgress >= 0.3),
      ('شكل الوجه', _scanProgress >= 0.6),
      ('الستايلات المقترحة', _scanProgress >= 0.85),
    ];
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 40),
      child: Column(
        children: steps.map((s) => Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Row(children: [
            AnimatedContainer(
              duration: const Duration(milliseconds: 300),
              width: 20, height: 20,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: s.$2 ? AppColors.gold : AppColors.card,
                border: Border.all(color: s.$2 ? AppColors.gold : AppColors.border),
              ),
              child: s.$2
                  ? const Icon(Icons.check_rounded, size: 12, color: Colors.black)
                  : null,
            ),
            const SizedBox(width: 10),
            Text(s.$1, style: GoogleFonts.dmSans(
              fontSize: 13,
              color: s.$2 ? AppColors.text : AppColors.sub,
              fontWeight: s.$2 ? FontWeight.w600 : FontWeight.w400,
            )),
          ]),
        )).toList(),
      ),
    );
  }

  // ── Step 4 — Results ───────────────────────────────────────────
  Widget _buildResults() {
    final result = _result!;
    return Column(
      key: const ValueKey('results'),
      children: [
        _buildBackHeader('نتائجك 🎯'),
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.only(bottom: 32),
            child: FadeTransition(
              opacity: _reveal,
              child: Column(children: [
                _buildResultHero(result),
                if (_imagesAvailable && _selfie != null)
                  _buildFullLookButton(result),
                // Une section par objectif demandé. Le repli sur la liste à
                // plat couvre l'analyse libre, sans objectif coché : le serveur
                // renvoie alors ce qu'il a observé, sans découpage.
                if (result.recommendations.isNotEmpty)
                  ...result.recommendations.map((r) => _buildGoalSection(result, r))
                else ...[
                  _buildStyleSuggestions(result),
                  if (result.avoidAr.isNotEmpty) _buildAvoid(result),
                ],
                _buildRetryButton(),
              ]),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildResultHero(StyleDnaResult result) {
    return Container(
      margin: const EdgeInsets.fromLTRB(20, 16, 20, 0),
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        gradient: LinearGradient(colors: [
          AppColors.gold.withValues(alpha: 0.15),
          AppColors.gold.withValues(alpha: 0.04),
        ], begin: Alignment.topLeft, end: Alignment.bottomRight),
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: AppColors.gold.withValues(alpha: 0.35)),
      ),
      child: Row(children: [
        // Selfie preview or emoji
        Container(
          width: 80, height: 96,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: AppColors.gold.withValues(alpha: 0.4), width: 1.5),
          ),
          clipBehavior: Clip.hardEdge,
          child: _selfie != null
              ? Image.file(_selfie!, fit: BoxFit.cover)
              : Container(
                  color: AppColors.card,
                  alignment: Alignment.center,
                  child: const Text('🧬', style: TextStyle(fontSize: 36)),
                ),
        ),
        const SizedBox(width: 18),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: AppColors.gold.withValues(alpha: 0.2),
              borderRadius: BorderRadius.circular(50),
            ),
            child: Text(
              '✦ تحليل AI · ثقة ${result.confidencePct}%',
              style: GoogleFonts.dmSans(
                fontSize: 10,
                color: AppColors.gold,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.5,
              ),
            ),
          ),
          const SizedBox(height: 10),
          Text(
            result.shapeLabelAr.isNotEmpty ? result.shapeLabelAr : result.faceShape,
            style: GoogleFonts.playfairDisplay(
              fontSize: 22, fontWeight: FontWeight.w700, color: AppColors.text,
            ),
          ),
          const SizedBox(height: 6),
          Text(result.analysisAr, style: GoogleFonts.dmSans(
            fontSize: 12, color: AppColors.sub, height: 1.5,
          )),
          // Ce que le modèle a vu, et uniquement ça : longueur, texture,
          // couleur, barbe. Ce sont les éléments nécessaires à la prestation —
          // on ne conseille pas un chignon sur des cheveux ras. Rien sur le
          // genre, l'âge ou l'origine n'a de champ où apparaître.
          if (result.observation.chipsAr.isNotEmpty) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: result.observation.chipsAr
                  .map((texte) => Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                          color: AppColors.card.withValues(alpha: 0.7),
                          borderRadius: BorderRadius.circular(50),
                          border: Border.all(color: AppColors.border),
                        ),
                        child: Text(texte,
                            style: GoogleFonts.dmSans(
                                fontSize: 10, color: AppColors.sub)),
                      ))
                  .toList(),
            ),
          ],
        ])),
      ]),
    );
  }

  /// Palette et emoji ne viennent pas du modèle : ce sont des choix visuels,
  /// dérivés du rang de la suggestion pour rester stables d'un rendu à l'autre.
  static const _accents = [
    AppColors.gold, AppColors.pink, AppColors.teal, AppColors.gold2, AppColors.green,
  ];
  static const _emojis = ['✂️', '💈', '🔥', '✨', '🪒'];

  /// Essayer tout le look d'un coup, puis décocher ce qu'on veut.
  ///
  /// N'apparaît qu'avec au moins deux transformations essayables : avec une
  /// seule, le bouton de la carte fait déjà exactement ça.
  Widget _buildFullLookButton(StyleDnaResult result) {
    final look = _fullLook(result);
    if (look.length < 2) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
      child: SizedBox(
        width: double.infinity,
        child: ElevatedButton.icon(
          style: ElevatedButton.styleFrom(
            backgroundColor: AppColors.gold,
            foregroundColor: Colors.black,
            minimumSize: const Size.fromHeight(50),
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16)),
          ),
          onPressed: () => _openLook(look),
          icon: const Icon(Icons.auto_awesome_rounded, size: 18),
          label: Text('جرّب الوك كامل (${look.length})',
              style: GoogleFonts.dmSans(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: Colors.black)),
        ),
      ),
    );
  }

  /// La réponse à un objectif, avec ses propres propositions.
  ///
  /// Chaque objectif a sa section : fusionner un brushing et une coloration
  /// dans une même liste rendrait les conseils illisibles, et c'est exactement
  /// ce que faisait l'écran précédent.
  Widget _buildGoalSection(StyleDnaResult result, GoalRecommendation reco) {
    final titre = reco.titleAr.isNotEmpty ? reco.titleAr : reco.goal;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 24, 20, 0),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Text(reco.emoji, style: const TextStyle(fontSize: 16)),
          const SizedBox(width: 8),
          Flexible(
            child: Text(titre,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: GoogleFonts.playfairDisplay(
                  fontSize: 18, fontWeight: FontWeight.w700, color: AppColors.text,
                )),
          ),
          // Dit franchement qu'il n'y a rien à réserver, au lieu de laisser
          // croire qu'un salon vend des vêtements.
          if (!reco.bookable) ...[
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: AppColors.card2,
                borderRadius: BorderRadius.circular(50),
                border: Border.all(color: AppColors.border),
              ),
              child: Text('إلهام فقط — ما تتحجزش',
                  style: GoogleFonts.dmSans(fontSize: 9, color: AppColors.sub)),
            ),
          ],
        ]),
        if (reco.adviceAr.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text(reco.adviceAr,
              style: GoogleFonts.dmSans(
                fontSize: 13, color: AppColors.sub, height: 1.6,
              )),
        ],
        const SizedBox(height: 14),
        ...List.generate(reco.items.length, (i) {
          final item = reco.items[i];
          return _StyleCard(
            style: item,
            matches: reco.bookable ? result.matchesFor(item) : const [],
            accent: _accents[i % _accents.length],
            emoji: reco.emoji,
            onBook: reco.bookable ? widget.onGoStaff : null,
            onPreview: _imagesAvailable
                ? () => _openPreview(item, goal: reco.goal)
                : null,
          );
        }),
        if (reco.bookable && reco.items.isNotEmpty)
          _buildNoOfferNote(result, reco),
        if (reco.avoidAr.isNotEmpty) _buildAvoidList(reco.avoidAr),
      ]),
    );
  }

  /// Dit pourquoi aucun salon n'est proposé, au lieu de laisser un vide.
  ///
  /// Deux raisons très différentes : on ne sait pas où est la personne, ou
  /// aucun salon du coin ne fait cette prestation. Les confondre laisserait
  /// croire que la fonctionnalité est cassée dans un cas, et que le service
  /// n'existe pas dans l'autre.
  Widget _buildNoOfferNote(StyleDnaResult result, GoalRecommendation reco) {
    final trouve = reco.items.any((i) => result.matchesFor(i).isNotEmpty);
    if (trouve) return const SizedBox.shrink();

    final texte = _hadPosition
        ? 'ما لقيناش صالون قريب يعمل هالخدمة'
        : 'شارك موقعك باش نلقاولك صالون قريب يعملها';
    return Padding(
      padding: const EdgeInsets.only(top: 4, bottom: 4),
      child: Row(children: [
        Icon(
          _hadPosition
              ? Icons.storefront_outlined
              : Icons.location_off_outlined,
          size: 14,
          color: AppColors.sub,
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(texte,
              style: GoogleFonts.dmSans(fontSize: 11, color: AppColors.sub)),
        ),
      ]),
    );
  }

  /// Ouvre une proposition seule.
  ///
  /// `goal` dit quoi modifier à l'essayage : sans lui, la consigne retombait
  /// sur « modifie uniquement la coiffure » et un maquillage était impossible à
  /// rendre. Une analyse libre, sans objectif coché, ne propose que des
  /// coiffures — d'où le repli.
  void _openPreview(StyleSuggestion item, {String goal = 'haircut'}) {
    _openLook([LookItem.ofSuggestion(goal, item)]);
  }

  /// Ouvre un look.
  ///
  /// `chercherSalons` n'est vrai que pour un look rouvert depuis les favoris :
  /// dans les résultats d'analyse, chaque carte affiche déjà ses offres, et les
  /// répéter dans la feuille serait du doublon.
  void _openLook(List<LookItem> items, {bool chercherSalons = false}) {
    if (items.isEmpty) return;
    final salons = context.read<SalonsController>();
    StylePreviewSheet.show(
      context,
      items: items,
      presentationLabel: _profile?.labelAr ?? '',
      occasion: _occasion ?? '',
      selfie: _selfie,
      lat: chercherSalons ? salons.lat : null,
      lng: chercherSalons ? salons.lng : null,
      onBook: widget.onGoStaff,
    );
  }

  /// Le look complet : la meilleure proposition de chaque objectif essayable.
  ///
  /// C'est là que les bascules par transformation prennent leur sens — on part
  /// de l'ensemble cohérent, puis on retire ce qu'on ne veut pas voir.
  List<LookItem> _fullLook(StyleDnaResult result) => [
        for (final reco in result.recommendations)
          if (reco.items.isNotEmpty)
            LookItem.ofSuggestion(reco.goal, reco.items.first),
      ].where((i) => i.isTryonable).toList();

  Widget _buildStyleSuggestions(StyleDnaResult result) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 24, 20, 0),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const SectionHeader(title: '✂️ الستايلات المقترحة'),
        const SizedBox(height: 14),
        ...List.generate(result.styles.length, (i) => _StyleCard(
          style: result.styles[i],
          matches: result.matchesFor(result.styles[i]),
          accent: _accents[i % _accents.length],
          emoji: _emojis[i % _emojis.length],
          onBook: widget.onGoStaff,
          onPreview: _imagesAvailable ? () => _openPreview(result.styles[i]) : null,
        )),
      ]),
    );
  }

  Widget _buildAvoid(StyleDnaResult result) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 24, 20, 0),
        child: _buildAvoidList(result.avoidAr),
      );

  Widget _buildAvoidList(List<String> items) {
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: AppColors.red.withValues(alpha: 0.06),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: AppColors.red.withValues(alpha: 0.2)),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('⚠️ تجنب', style: GoogleFonts.dmSans(
            fontSize: 13, fontWeight: FontWeight.w700, color: AppColors.red,
          )),
          const SizedBox(height: 8),
          ...items.map((item) => Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Text('• $item', style: GoogleFonts.dmSans(
              fontSize: 12, color: AppColors.sub, height: 1.5,
            )),
          )),
        ]),
      ),
    );
  }

  Widget _buildRetryButton() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 24, 20, 0),
      child: GestureDetector(
        onTap: () {
          _revealCtrl.reset();
          setState(() {
            _step = _DnaStep.upload;
            _selfie = null;
            _result = null;
            _scanProgress = 0;
          });
        },
        child: Container(
          height: 52,
          decoration: BoxDecoration(
            color: AppColors.card,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: AppColors.border),
          ),
          alignment: Alignment.center,
          child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            const Icon(Icons.refresh_rounded, size: 18, color: AppColors.sub),
            const SizedBox(width: 8),
            Text('جرب صورة أخرى', style: GoogleFonts.dmSans(
              fontSize: 14, color: AppColors.sub, fontWeight: FontWeight.w500,
            )),
          ]),
        ),
      ),
    );
  }

  /// Le retour suit le parcours, pas une règle globale.
  ///
  /// Revenir de la photo doit ramener au questionnaire — sauf quand les
  /// objectifs choisis n'en appelaient aucun, auquel cas cet écran n'a jamais
  /// été affiché et y renvoyer serait un cul-de-sac.
  _DnaStep _previousStep() {
    switch (_step) {
      case _DnaStep.intro:
        return _DnaStep.intro;
      case _DnaStep.presentation:
        return _DnaStep.intro;
      case _DnaStep.goals:
        return _DnaStep.intro;
      case _DnaStep.questions:
        return _DnaStep.goals;
      case _DnaStep.upload:
        return _questions.isEmpty ? _DnaStep.goals : _DnaStep.questions;
      case _DnaStep.scanning:
      case _DnaStep.results:
      case _DnaStep.error:
        return _DnaStep.upload;
    }
  }

  Widget _buildBackHeader(String title) {
    return Container(
      padding: EdgeInsets.fromLTRB(16, MediaQuery.of(context).padding.top + 14, 16, 16),
      child: Row(children: [
        GestureDetector(
          onTap: _step == _DnaStep.intro
              ? widget.onBack
              : () => setState(() {
                    _step = _previousStep();
                    _scanProgress = 0;
                  }),
          child: Container(
            width: 40, height: 40,
            decoration: BoxDecoration(
              color: AppColors.card, shape: BoxShape.circle,
              border: Border.all(color: AppColors.border),
            ),
            child: const Icon(Icons.arrow_back_ios_new_rounded, size: 16, color: AppColors.sub),
          ),
        ),
        const SizedBox(width: 14),
        // `Expanded` plutôt qu'un `Text` libre suivi d'un `Spacer` : un titre
        // long (« شنوّا تحب تجرّب؟ ») débordait la rangée de 6 px sur un écran
        // de 360 dp, et un débordement finit par corrompre l'arbre.
        Expanded(
          child: Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: GoogleFonts.playfairDisplay(
              fontSize: 20, fontWeight: FontWeight.w700, color: AppColors.text,
            ),
          ),
        ),
        const SizedBox(width: 8),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: AppColors.gold.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(50),
            border: Border.all(color: AppColors.gold.withValues(alpha: 0.3)),
          ),
          child: Row(children: [
            const Text('🧬', style: TextStyle(fontSize: 11)),
            const SizedBox(width: 4),
            Text('AI', style: GoogleFonts.dmSans(
              fontSize: 10, color: AppColors.gold, fontWeight: FontWeight.w700,
            )),
          ]),
        ),
      ]),
    );
  }
}

// ── Sub-widgets ───────────────────────────────────────────────────
class _StyleCard extends StatelessWidget {
  final StyleSuggestion style;
  final Color accent;
  final String emoji;

  /// Les coiffeurs qui savent réellement faire cette coupe, autour du client.
  final List<StyleMatch> matches;
  final void Function(String staffId)? onBook;

  /// Null quand le serveur n'a pas de clé de génération d'images.
  final VoidCallback? onPreview;

  const _StyleCard({
    required this.style,
    required this.accent,
    required this.emoji,
    this.matches = const [],
    this.onBook,
    this.onPreview,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.card,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: style.recommended ? AppColors.gold.withValues(alpha: 0.4) : AppColors.border,
          width: style.recommended ? 1.5 : 1,
        ),
      ),
      child: Column(children: [
        Row(children: [
        Container(
          width: 60, height: 68,
          decoration: BoxDecoration(
            color: accent.withValues(alpha: 0.15),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: accent.withValues(alpha: 0.3)),
          ),
          alignment: Alignment.center,
          child: Text(emoji, style: const TextStyle(fontSize: 30)),
        ),
        const SizedBox(width: 14),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Flexible(
              child: Text(
                style.nameAr.isNotEmpty ? style.nameAr : style.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: GoogleFonts.dmSans(
                  fontSize: 15, fontWeight: FontWeight.w700, color: AppColors.text,
                ),
              ),
            ),
            if (style.recommended) ...[
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: AppColors.gold,
                  borderRadius: BorderRadius.circular(50),
                ),
                child: Text('الأمثل', style: GoogleFonts.dmSans(
                  fontSize: 9, fontWeight: FontWeight.w700, color: Colors.black,
                )),
              ),
            ],
          ]),
          const SizedBox(height: 4),
          Text(style.descriptionAr, style: GoogleFonts.dmSans(
            fontSize: 12, color: AppColors.sub, height: 1.4,
          )),
          const SizedBox(height: 8),
          Wrap(spacing: 6, runSpacing: 6, children: [
            ...style.tags.take(3).map((t) => Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: accent.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(50),
              ),
              child: Text(t, style: GoogleFonts.dmSans(fontSize: 10, color: accent)),
            )),
          ]),
        ])),
        Column(children: [
          _MatchBar(score: style.matchScore),
          const SizedBox(height: 4),
          Text('${style.matchScore}%', style: GoogleFonts.dmSans(
            fontSize: 11, color: AppColors.gold, fontWeight: FontWeight.w700,
          )),
        ]),
        ]),
        if (onPreview != null) ...[
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                foregroundColor: accent,
                side: BorderSide(color: accent.withValues(alpha: 0.4)),
                minimumSize: const Size.fromHeight(40),
                shape:
                    RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              ),
              onPressed: onPreview,
              icon: const Icon(Icons.image_rounded, size: 16),
              label: Text('شوف القصّة',
                  style: GoogleFonts.dmSans(
                      fontSize: 12, fontWeight: FontWeight.w600, color: accent)),
            ),
          ),
        ],
        // Sans ce bloc, l'analyse resterait un conseil que le client devrait
        // lui-même traduire en salon, coiffeur et prix.
        if (matches.isNotEmpty) ...[
          const SizedBox(height: 14),
          const Divider(color: AppColors.border, height: 1),
          const SizedBox(height: 12),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: Text('وين تلقاها', style: GoogleFonts.dmSans(
              fontSize: 12, color: AppColors.sub, fontWeight: FontWeight.w600,
            )),
          ),
          const SizedBox(height: 8),
          ...matches.map((m) => _MatchRow(match: m, onTap: onBook)),
        ],
      ]),
    );
  }
}

/// Une offre réservable : coiffeur, salon, prix, distance.
class _MatchRow extends StatelessWidget {
  const _MatchRow({required this.match, this.onTap});

  final StyleMatch match;
  final void Function(String staffId)? onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap == null ? null : () => onTap!(match.staffId),
      behavior: HitTestBehavior.opaque,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 7),
        child: Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(
                match.staffName.isEmpty ? match.salonName : match.staffName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: GoogleFonts.dmSans(
                  fontSize: 13, fontWeight: FontWeight.w600, color: AppColors.text,
                ),
              ),
              Text(
                [
                  match.label,
                  match.salonName,
                  if (match.distanceKm != null) '${match.distanceKm} كم',
                ].where((e) => e.isNotEmpty).join(' · '),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: GoogleFonts.dmSans(fontSize: 11, color: AppColors.sub),
              ),
            ]),
          ),
          const SizedBox(width: 10),
          Text('${match.price.toStringAsFixed(0)} DT', style: GoogleFonts.dmSans(
            fontSize: 13, fontWeight: FontWeight.w700, color: AppColors.gold,
          )),
          const Icon(Icons.chevron_right_rounded, size: 18, color: AppColors.sub),
        ]),
      ),
    );
  }
}

class _MatchBar extends StatelessWidget {
  final int score;
  const _MatchBar({required this.score});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 36, height: 68,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: FractionallySizedBox(
                heightFactor: score / 100,
                alignment: Alignment.bottomCenter,
                child: Container(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      colors: [AppColors.gold, AppColors.gold.withValues(alpha: 0.4)],
                      begin: Alignment.topCenter, end: Alignment.bottomCenter,
                    ),
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ── Data models ───────────────────────────────────────────────────
class _Feature {
  final String emoji, title, desc;
  const _Feature(this.emoji, this.title, this.desc);
}


// ── Custom Painters ───────────────────────────────────────────────
class _FaceGuidePainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = AppColors.gold.withValues(alpha: 0.2)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;
    final rect = Rect.fromCenter(
      center: Offset(size.width / 2, size.height / 2),
      width: size.width * 0.65,
      height: size.height * 0.8,
    );
    canvas.drawOval(rect, paint);
  }
  @override
  bool shouldRepaint(_) => false;
}

class _CornerPainter extends CustomPainter {
  final Color color;
  final double strokeWidth;
  final bool topLeft, topRight, bottomLeft, bottomRight;

  const _CornerPainter({
    required this.color, required this.strokeWidth,
    this.topLeft = false, this.topRight = false,
    this.bottomLeft = false, this.bottomRight = false,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round;
    final s = size.width;
    if (topLeft) {
      canvas.drawLine(Offset(0, s), const Offset(0, 0), paint);
      canvas.drawLine(const Offset(0, 0), Offset(s, 0), paint);
    }
    if (topRight) {
      canvas.drawLine(Offset(s, s), Offset(s, 0), paint);
      canvas.drawLine(Offset(s, 0), const Offset(0, 0), paint);
    }
    if (bottomLeft) {
      canvas.drawLine(const Offset(0, 0), Offset(0, s), paint);
      canvas.drawLine(Offset(0, s), Offset(s, s), paint);
    }
    if (bottomRight) {
      canvas.drawLine(Offset(s, 0), Offset(s, s), paint);
      canvas.drawLine(Offset(s, s), Offset(0, s), paint);
    }
  }

  @override
  bool shouldRepaint(_CornerPainter old) => old.color != color;
}
