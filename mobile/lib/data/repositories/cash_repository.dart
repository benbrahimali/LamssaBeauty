import 'dart:io';

import '../../core/api_client.dart';
import '../models.dart';
import 'portfolio_repository.dart';

/// Caisse, tséb9a et clôture (§3.4).
class CashRepository {
  CashRepository(this._api);

  final ApiClient _api;

  // ── Gérant ─────────────────────────────────────────────────────────────
  Future<DayCash> today(String salonId) async {
    final data =
        await _api.get('/cash/today', query: {'salon_id': salonId}) as Map<String, dynamic>;
    return DayCash.fromJson(data);
  }

  Future<DayCash> day(String salonId, String isoDate) async {
    final data = await _api.get('/cash/day',
        query: {'salon_id': salonId, 'date': isoDate}) as Map<String, dynamic>;
    return DayCash.fromJson(data);
  }

  Future<MonthlyReport> monthly(String salonId, int year, int month) async {
    final data = await _api.get('/cash/monthly', query: {
      'salon_id': salonId,
      'year': year,
      'month': month,
    }) as Map<String, dynamic>;
    return MonthlyReport(
      period: data['period']?.toString() ?? '',
      total: (data['total'] as num?)?.toDouble() ?? 0,
      salonTotal: (data['salon_total'] as num?)?.toDouble() ?? 0,
      staffTotal: (data['staff_total'] as num?)?.toDouble() ?? 0,
      expensesTotal: (data['expenses_total'] as num?)?.toDouble() ?? 0,
      result: (data['result'] as num?)?.toDouble() ?? 0,
    );
  }

  Future<void> addExpense({
    required String salonId,
    required String label,
    required double amount,
    String category = 'autre',
    String paidFrom = 'cash',
  }) =>
      _api.post('/cash/expenses', query: {'salon_id': salonId}, body: {
        'label': label,
        'amount': amount,
        'category': category,
        'paid_from': paidFrom,
      });

  /// Compte de résultat du salon (§3.4).
  ///
  /// Sans période, le mois en cours : c'est la maille sur laquelle un loyer et
  /// des salaires ont un sens.
  Future<Pnl> pnl(String salonId, {DateTime? start, DateTime? end}) async {
    final data = await _api.get('/cash/pnl', query: {
      'salon_id': salonId,
      if (start != null) 'start': _isoDay(start),
      if (end != null) 'end': _isoDay(end),
    }) as Map<String, dynamic>;
    return Pnl.fromJson(data);
  }

  /// Pilotage : le résultat, plus les repères qui lui donnent un sens.
  Future<Pilot> pilot(String salonId, {DateTime? start, DateTime? end}) async {
    final data = await _api.get('/cash/pilot', query: {
      'salon_id': salonId,
      if (start != null) 'start': _isoDay(start),
      if (end != null) 'end': _isoDay(end),
    }) as Map<String, dynamic>;
    return Pilot.fromJson(data);
  }

  /// Ce que le rayon et les promotions ont pesé sur la période (§3.9, §3.10).
  ///
  /// Même période que le compte de résultat : les deux se lisent côte à côte,
  /// et deux périodes différentes rendraient les chiffres incomparables.
  Future<CatalogStats> catalogStats(
    String salonId, {
    DateTime? start,
    DateTime? end,
  }) async {
    final data = await _api.get('/cash/catalog', query: {
      'salon_id': salonId,
      if (start != null) 'start': _isoDay(start),
      if (end != null) 'end': _isoDay(end),
    }) as Map<String, dynamic>;
    return CatalogStats.fromJson(data);
  }

  /// Charges fixes du salon, avec leur équivalent mensuel.
  Future<({List<RecurringCharge> charges, double monthlyEquivalent})> charges(
    String salonId, {
    bool includeInactive = false,
  }) async {
    final data = await _api.get('/cash/charges', query: {
      'salon_id': salonId,
      if (includeInactive) 'include_inactive': true,
    }) as Map<String, dynamic>;
    return (
      charges: ((data['charges'] as List?) ?? const [])
          .map((e) => RecurringCharge.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList(),
      monthlyEquivalent: (data['monthly_equivalent'] as num?)?.toDouble() ?? 0,
    );
  }

  Future<RecurringCharge> addCharge(
    String salonId, {
    required String label,
    required double amount,
    required String period,
    String category = 'autre',
  }) async {
    final data = await _api.post('/cash/charges',
        query: {'salon_id': salonId},
        body: {
          'label': label,
          'amount': amount,
          'period': period,
          'category': category,
        }) as Map<String, dynamic>;
    return RecurringCharge.fromJson(data);
  }

  /// Désactive plutôt que supprimer : les mois déjà analysés gardent leurs
  /// comptes justes.
  Future<RecurringCharge> setChargeActive(String chargeId, bool active) async {
    final data = await _api.patch('/cash/charges/$chargeId',
        body: {'active': active}) as Map<String, dynamic>;
    return RecurringCharge.fromJson(data);
  }

  /// À réserver aux saisies erronées — une charge réelle se désactive.
  Future<void> deleteCharge(String chargeId) =>
      _api.delete('/cash/charges/$chargeId');

  /// Paie de la semaine, par coiffeur (§3.4).
  ///
  /// Le montant qui compte est `balance` : ce qui reste à remettre en main
  /// propre une fois les tséb9as déduites, pas le brut gagné.
  Future<Payroll> payroll(String salonId, {DateTime? weekOf}) async {
    final data = await _api.get('/cash/payroll', query: {
      'salon_id': salonId,
      if (weekOf != null) 'week_of': _isoDay(weekOf),
    }) as Map<String, dynamic>;
    return Payroll.fromJson(data);
  }

  /// Verse à un coiffeur ce qui lui reste dû sur la semaine. Le montant est
  /// calculé par le serveur : l'app ne l'envoie pas.
  Future<void> payStaff({
    required String salonId,
    required String staffId,
    DateTime? weekOf,
    String paidFrom = 'cash',
  }) =>
      _api.post('/cash/payroll/pay', body: {
        'salon_id': salonId,
        'staff_id': staffId,
        if (weekOf != null) 'week_of': _isoDay(weekOf),
        'paid_from': paidFrom,
      });

  Future<void> cancelPayout(String payoutId) =>
      _api.delete('/cash/payroll/payouts/$payoutId');

  /// Le mois du coiffeur : gagné, avances, et déjà reçu.
  Future<MonthBalance> myBalance({int? year, int? month}) async {
    final data = await _api.get('/cash/me/balance', query: {
      if (year != null) 'year': year,
      if (month != null) 'month': month,
    }) as Map<String, dynamic>;
    return MonthBalance.fromJson(data);
  }

  /// La même semaine, vue par le coiffeur : ce qu'il touchera.
  Future<PayrollLine> myPayroll({DateTime? weekOf}) async {
    final data = await _api.get('/cash/me/payroll', query: {
      if (weekOf != null) 'week_of': _isoDay(weekOf),
    }) as Map<String, dynamic>;
    return PayrollLine.fromJson(data);
  }

  static String _isoDay(DateTime d) => '${d.year}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';

  /// Dépenses du salon, les plus récentes d'abord (§3.4).
  ///
  /// Sans cette liste, une dépense saisie de travers restait invisible : le
  /// gérant ne voyait que son effet sur le total de la journée.
  Future<List<Expense>> expenses(String salonId) async {
    final data = await _api.get('/cash/expenses', query: {'salon_id': salonId})
        as List;
    return data
        .map((e) => Expense.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  Future<void> removeExpense(String expenseId) =>
      _api.delete('/cash/expenses/$expenseId');

  /// Corrige une dépense : seuls les champs fournis changent. Refusé par le
  /// serveur sur une journée clôturée.
  Future<Expense> updateExpense(
    String expenseId, {
    String? label,
    double? amount,
    String? category,
    String? paidFrom,
  }) async {
    final data = await _api.patch('/cash/expenses/$expenseId', body: {
      if (label != null) 'label': label,
      if (amount != null) 'amount': amount,
      if (category != null) 'category': category,
      if (paidFrom != null) 'paid_from': paidFrom,
    }) as Map<String, dynamic>;
    return Expense.fromJson(data);
  }

  /// Joint la photo du ticket, en remplaçant la précédente.
  Future<Expense> uploadReceipt(String expenseId, File image) async {
    final data = await _api.postMultipart(
      '/cash/expenses/$expenseId/receipt',
      field: 'file',
      bytes: await image.readAsBytes(),
      filename: image.path.split(RegExp(r'[/\\]')).last,
      contentType: PortfolioRepository.contentTypeOf(image.path),
      timeout: const Duration(seconds: 60),
    ) as Map<String, dynamic>;
    return Expense.fromJson(data);
  }

  Future<void> removeReceipt(String expenseId) =>
      _api.delete('/cash/expenses/$expenseId/receipt');

  /// Clôture la journée : verrouille les transactions et génère le rapport.
  ///
  /// [countedCash] reste facultatif — un gérant qui n'a pas compté son tiroir
  /// doit pouvoir fermer sa journée sans qu'on lui invente un écart de zéro.
  Future<ClosureResult> closeDay(
    String salonId, {
    String? isoDate,
    double? countedCash,
    double withdrawal = 0,
    String varianceReason = '',
  }) async {
    final data = await _api.post('/cash/closures', body: {
      'salon_id': salonId,
      if (isoDate != null) 'day': isoDate,
      if (countedCash != null) 'counted_cash': countedCash,
      if (withdrawal > 0) 'withdrawal': withdrawal,
      if (varianceReason.isNotEmpty) 'variance_reason': varianceReason,
    }) as Map<String, dynamic>;

    return ClosureResult(
      id: data['id']?.toString() ?? '',
      day: data['day']?.toString() ?? '',
      total: (data['total'] as num?)?.toDouble() ?? 0,
      salonTotal: (data['salon_total'] as num?)?.toDouble() ?? 0,
      staffTotal: (data['staff_total'] as num?)?.toDouble() ?? 0,
      advancesDeducted: (data['advances_deducted'] as num?)?.toDouble() ?? 0,
      netSalon: (data['net_salon'] as num?)?.toDouble() ?? 0,
      countedCash: (data['counted_cash'] as num?)?.toDouble(),
      cashVariance: (data['cash_variance'] as num?)?.toDouble() ?? 0,
      closingFloat: (data['closing_float'] as num?)?.toDouble() ?? 0,
    );
  }

  // -- Trésorerie ---------------------------------------------------------
  /// État du tiroir : ce qu'il devrait contenir, ligne par ligne.
  Future<Treasury> treasury(String salonId, {String? isoDate}) async {
    final data = await _api.get('/cash/treasury', query: {
      'salon_id': salonId,
      if (isoDate != null) 'day': isoDate,
    }) as Map<String, dynamic>;
    return Treasury.fromJson(data);
  }

  /// Fond de caisse, apport ou prélèvement — [type] donne le sens.
  Future<void> addMovement({
    required String salonId,
    required String type,
    required double amount,
    String label = '',
    String? isoDate,
  }) =>
      _api.post('/cash/movements', body: {
        'salon_id': salonId,
        'type': type,
        'amount': amount,
        if (label.isNotEmpty) 'label': label,
        if (isoDate != null) 'day': isoDate,
      });

  Future<void> removeMovement(String movementId) =>
      _api.delete('/cash/movements/$movementId');

  Future<List<ClosureResult>> closures(String salonId, {int limit = 14}) async {
    final data = await _api
        .get('/cash/closures', query: {'salon_id': salonId, 'limit': limit}) as List;
    return data
        .map((e) => ClosureResult.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  // ── Coiffeur ───────────────────────────────────────────────────────────
  Future<MyCash> mine({String? isoDate}) async {
    final data = await _api.get('/cash/me', query: {
      if (isoDate != null) 'date': isoDate,
    }) as Map<String, dynamic>;
    return MyCash.fromJson(data);
  }

  // ── Tséb9a ─────────────────────────────────────────────────────────────
  Future<List<Advance>> salonAdvances(String salonId, {String? status}) async {
    final data = await _api.get('/advances', query: {
      'salon_id': salonId,
      if (status != null) 'status': status,
    }) as List;
    return data
        .map((e) => Advance.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  Future<List<Advance>> myAdvances() async {
    final data = await _api.get('/advances/me') as Map<String, dynamic>;
    return ((data['advances'] as List?) ?? const [])
        .map((e) => Advance.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  Future<Advance> requestAdvance({
    required String salonId,
    required double amount,
    String reason = '',
  }) async {
    final data = await _api.post('/advances',
            body: {'salon_id': salonId, 'amount': amount, 'reason': reason})
        as Map<String, dynamic>;
    return Advance.fromJson(data);
  }

  Future<Advance> decideAdvance(String advanceId, bool approve,
      {String reason = ''}) async {
    final data = await _api.patch('/advances/$advanceId',
        body: {'approve': approve, 'reason': reason}) as Map<String, dynamic>;
    return Advance.fromJson(data);
  }
}

class MonthlyReport {
  final String period;
  final double total;
  final double salonTotal;
  final double staffTotal;
  final double expensesTotal;
  final double result;

  const MonthlyReport({
    this.period = '',
    this.total = 0,
    this.salonTotal = 0,
    this.staffTotal = 0,
    this.expensesTotal = 0,
    this.result = 0,
  });
}

class ClosureResult {
  final String id;
  final String day;
  final double total;
  final double salonTotal;
  final double staffTotal;
  final double advancesDeducted;
  final double netSalon;

  /// Null quand personne n'a compté le tiroir : on ne prétend pas à un écart nul.
  final double? countedCash;
  final double cashVariance;
  final double closingFloat;

  const ClosureResult({
    required this.id,
    this.day = '',
    this.total = 0,
    this.salonTotal = 0,
    this.staffTotal = 0,
    this.advancesDeducted = 0,
    this.netSalon = 0,
    this.countedCash,
    this.cashVariance = 0,
    this.closingFloat = 0,
  });

  factory ClosureResult.fromJson(Map<String, dynamic> json) => ClosureResult(
        id: json['id']?.toString() ?? '',
        day: json['day']?.toString() ?? '',
        total: (json['total'] as num?)?.toDouble() ?? 0,
        salonTotal: (json['salon_total'] as num?)?.toDouble() ?? 0,
        staffTotal: (json['staff_total'] as num?)?.toDouble() ?? 0,
        advancesDeducted: (json['advances_deducted'] as num?)?.toDouble() ?? 0,
        netSalon: (json['net_salon'] as num?)?.toDouble() ?? 0,
        countedCash: (json['counted_cash'] as num?)?.toDouble(),
        cashVariance: (json['cash_variance'] as num?)?.toDouble() ?? 0,
        closingFloat: (json['closing_float'] as num?)?.toDouble() ?? 0,
      );
}


/// Un mouvement d'espèces sans prestation : fond, apport ou prélèvement.
class CashMovement {
  const CashMovement({
    required this.id,
    required this.type,
    required this.amount,
    this.label = '',
  });

  final String id;
  final String type;
  final double amount;
  final String label;

  /// Vrai quand le mouvement remplit le tiroir plutôt qu'il ne le vide.
  bool get isIncoming => type != 'withdrawal';

  factory CashMovement.fromJson(Map<String, dynamic> json) => CashMovement(
        id: json['id']?.toString() ?? '',
        type: json['type']?.toString() ?? 'deposit',
        amount: (json['amount'] as num?)?.toDouble() ?? 0,
        label: json['label']?.toString() ?? '',
      );
}


/// État du tiroir un jour donné (§3.4).
///
/// Espèces et banque sont tenues séparément : une carte bancaire ne remplit
/// jamais le tiroir, et les confondre est la première cause d'écart
/// inexpliqué au moment de compter.
class Treasury {
  const Treasury({
    this.day = '',
    this.openingFloat = 0,
    this.carriedFloat = 0,
    this.openingDeclared = false,
    this.openingGap = 0,
    this.openingMovementId,
    this.cashIn = 0,
    this.deposits = 0,
    this.cashExpenses = 0,
    this.cashAdvances = 0,
    this.withdrawals = 0,
    this.expectedCash = 0,
    this.cardTotal = 0,
    this.onlineTotal = 0,
    this.bankExpenses = 0,
    this.bankTotal = 0,
    this.movements = const [],
    this.closed = false,
    this.countedCash,
    this.cashVariance = 0,
    this.varianceReason = '',
    this.closingFloat = 0,
  });

  final String day;
  final double openingFloat;

  /// Ce que la veille a laissé dans le tiroir — le montant proposé.
  final double carriedFloat;

  /// Le gérant a déclaré lui-même le fond de caisse du jour.
  final bool openingDeclared;

  /// Fond déclaré moins fond reporté : négatif s'il manque de l'argent.
  final double openingGap;

  /// Mouvement à supprimer pour revenir au montant de la veille.
  final String? openingMovementId;

  final double cashIn;
  final double deposits;
  final double cashExpenses;
  final double cashAdvances;
  final double withdrawals;
  final double expectedCash;
  final double cardTotal;
  final double onlineTotal;
  final double bankExpenses;
  final double bankTotal;
  final List<CashMovement> movements;
  final bool closed;
  final double? countedCash;
  final double cashVariance;
  final String varianceReason;
  final double closingFloat;

  /// Un écart n'existe que si quelqu'un a compté.
  bool get hasVariance => countedCash != null && cashVariance.abs() >= 0.01;

  factory Treasury.fromJson(Map<String, dynamic> json) => Treasury(
        day: json['day']?.toString() ?? '',
        openingFloat: (json['opening_float'] as num?)?.toDouble() ?? 0,
        carriedFloat: (json['carried_float'] as num?)?.toDouble() ?? 0,
        openingDeclared: json['opening_declared'] == true,
        openingGap: (json['opening_gap'] as num?)?.toDouble() ?? 0,
        openingMovementId: json['opening_movement_id']?.toString(),
        cashIn: (json['cash_in'] as num?)?.toDouble() ?? 0,
        deposits: (json['deposits'] as num?)?.toDouble() ?? 0,
        cashExpenses: (json['cash_expenses'] as num?)?.toDouble() ?? 0,
        cashAdvances: (json['cash_advances'] as num?)?.toDouble() ?? 0,
        withdrawals: (json['withdrawals'] as num?)?.toDouble() ?? 0,
        expectedCash: (json['expected_cash'] as num?)?.toDouble() ?? 0,
        cardTotal: (json['card_total'] as num?)?.toDouble() ?? 0,
        onlineTotal: (json['online_total'] as num?)?.toDouble() ?? 0,
        bankExpenses: (json['bank_expenses'] as num?)?.toDouble() ?? 0,
        bankTotal: (json['bank_total'] as num?)?.toDouble() ?? 0,
        movements: ((json['movements'] as List?) ?? [])
            .map((e) => CashMovement.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList(),
        closed: json['closed'] == true,
        countedCash: (json['counted_cash'] as num?)?.toDouble(),
        cashVariance: (json['cash_variance'] as num?)?.toDouble() ?? 0,
        varianceReason: json['variance_reason']?.toString() ?? '',
        closingFloat: (json['closing_float'] as num?)?.toDouble() ?? 0,
      );
}


/// Une dépense du salon : loyer, produits, électricité…
class Expense {
  const Expense({
    required this.id,
    required this.label,
    required this.amount,
    this.category = 'autre',
    this.spentAt,
    this.paidFrom = 'cash',
    this.receiptUrl,
  });

  final String id;
  final String label;
  final double amount;
  final String category;
  final DateTime? spentAt;

  /// `cash` (sorti du tiroir) ou `bank` (par virement).
  final String paidFrom;

  /// Photo du ticket, null s'il n'y en a pas.
  final String? receiptUrl;

  bool get fromDrawer => paidFrom != 'bank';
  bool get hasReceipt => (receiptUrl ?? '').trim().isNotEmpty;

  factory Expense.fromJson(Map<String, dynamic> json) {
    final ticket = json['receipt_url']?.toString().trim() ?? '';
    return Expense(
      id: (json['id'] ?? json['_id'])?.toString() ?? '',
      label: json['label']?.toString() ?? '',
      amount: (json['amount'] as num?)?.toDouble() ?? 0,
      category: json['category']?.toString() ?? 'autre',
      spentAt: DateTime.tryParse(json['spent_at']?.toString() ?? '')?.toLocal(),
      paidFrom: json['paid_from']?.toString() ?? 'cash',
      receiptUrl: ticket.isEmpty ? null : ticket,
    );
  }
}


/// Ce que le gérant doit à son équipe pour la semaine.
class Payroll {
  const Payroll({
    required this.weekStart,
    required this.weekEnd,
    this.staff = const [],
    this.totalEarned = 0,
    this.totalAdvances = 0,
    this.totalToPay = 0,
    this.totalPaid = 0,
    this.totalRemaining = 0,
  });

  final String weekStart;
  final String weekEnd;
  final List<PayrollLine> staff;
  final double totalEarned;
  final double totalAdvances;
  final double totalToPay;

  /// Déjà remis aux coiffeurs cette semaine.
  final double totalPaid;

  /// Ce qu'il reste réellement à sortir.
  final double totalRemaining;

  /// Les lignes sans activité ni avance encombrent la fiche d'un salon qui a
  /// beaucoup de chaises : on ne montre que ceux qui ont quelque chose.
  List<PayrollLine> get active =>
      staff.where((l) => l.services > 0 || l.advances > 0).toList();

  factory Payroll.fromJson(Map<String, dynamic> json) => Payroll(
        weekStart: json['week_start']?.toString() ?? '',
        weekEnd: json['week_end']?.toString() ?? '',
        staff: ((json['staff'] as List?) ?? const [])
            .map((e) => PayrollLine.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList(),
        totalEarned: (json['total_earned'] as num?)?.toDouble() ?? 0,
        totalAdvances: (json['total_advances'] as num?)?.toDouble() ?? 0,
        totalToPay: (json['total_to_pay'] as num?)?.toDouble() ?? 0,
        totalPaid: (json['total_paid'] as num?)?.toDouble() ?? 0,
        // Un serveur antérieur aux versements ne l'envoie pas : tout reste dû.
        totalRemaining: (json['total_remaining'] as num?)?.toDouble() ??
            (json['total_to_pay'] as num?)?.toDouble() ??
            0,
      );
}

/// Un versement de paie enregistré.
class PayrollPayout {
  const PayrollPayout({
    required this.id,
    required this.amount,
    this.paidFrom = 'cash',
    this.day = '',
  });

  final String id;
  final double amount;
  final String paidFrom;
  final String day;

  /// Sorti du tiroir plutôt que par virement.
  bool get fromDrawer => paidFrom == 'cash';

  factory PayrollPayout.fromJson(Map<String, dynamic> json) => PayrollPayout(
        id: json['id']?.toString() ?? '',
        amount: (json['amount'] as num?)?.toDouble() ?? 0,
        paidFrom: json['paid_from']?.toString() ?? 'cash',
        day: json['day']?.toString() ?? '',
      );
}

/// La ligne de paie d'un coiffeur.
class PayrollLine {
  const PayrollLine({
    required this.staffId,
    this.name = '',
    this.services = 0,
    this.gross = 0,
    this.earned = 0,
    this.tips = 0,
    this.advances = 0,
    this.balance = 0,
    this.weekStart = '',
    this.weekEnd = '',
    this.paid = 0,
    double? remaining,
    this.payouts = const [],
  }) : remaining = remaining ?? balance;

  final String staffId;
  final String name;
  final int services;
  final double gross;
  final double earned;
  final double tips;
  final double advances;

  /// Peut être négatif : l'employé a pris plus d'avance qu'il n'a gagné.
  /// Le masquer laisserait croire que le compte est soldé.
  final double balance;

  final String weekStart;
  final String weekEnd;

  /// Déjà versé pour cette semaine.
  final double paid;

  /// Ce qui reste à remettre. Sans versement, c'est le solde.
  final double remaining;

  final List<PayrollPayout> payouts;

  bool get owesSalon => balance < 0;

  /// Il reste de l'argent à lui remettre.
  bool get canPay => remaining >= 0.01;

  /// Tout ce qu'il a gagné cette semaine lui a été remis.
  bool get fullyPaid => paid > 0 && remaining < 0.01;

  factory PayrollLine.fromJson(Map<String, dynamic> json) => PayrollLine(
        staffId: json['staff_id']?.toString() ?? '',
        name: json['name']?.toString() ?? '',
        services: (json['services'] as num?)?.toInt() ?? 0,
        gross: (json['gross'] as num?)?.toDouble() ?? 0,
        earned: (json['earned'] as num?)?.toDouble() ?? 0,
        tips: (json['tips'] as num?)?.toDouble() ?? 0,
        advances: (json['advances'] as num?)?.toDouble() ?? 0,
        balance: (json['balance'] as num?)?.toDouble() ?? 0,
        weekStart: json['week_start']?.toString() ?? '',
        weekEnd: json['week_end']?.toString() ?? '',
        paid: (json['paid'] as num?)?.toDouble() ?? 0,
        remaining: (json['remaining'] as num?)?.toDouble(),
        payouts: ((json['payouts'] as List?) ?? const [])
            .map((e) => PayrollPayout.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList(),
      );
}


/// Une charge fixe du salon : loyer, salaire, abonnement, taxe.
class RecurringCharge {
  const RecurringCharge({
    required this.id,
    required this.label,
    required this.amount,
    this.category = 'autre',
    this.period = 'monthly',
    this.active = true,
  });

  final String id;
  final String label;
  final double amount;
  final String category;
  final String period;
  final bool active;

  String get periodLabel => switch (period) {
        'weekly' => 'كل جمعة',
        'yearly' => 'كل عام',
        _ => 'كل شهر',
      };

  factory RecurringCharge.fromJson(Map<String, dynamic> json) => RecurringCharge(
        id: (json['id'] ?? json['_id'])?.toString() ?? '',
        label: json['label']?.toString() ?? '',
        amount: (json['amount'] as num?)?.toDouble() ?? 0,
        category: json['category']?.toString() ?? 'autre',
        period: json['period']?.toString() ?? 'monthly',
        active: json['active'] != false,
      );
}

/// Compte de résultat : ce qu'il reste au salon une fois tout payé.
class Pnl {
  const Pnl({
    this.days = 0,
    this.revenue = 0,
    this.staffShare = 0,
    this.grossMargin = 0,
    this.expenses = 0,
    this.recurringCharges = 0,
    this.result = 0,
    this.marginPct = 0,
    this.tipsCollected = 0,
    this.byCategory = const {},
    this.transactionCount = 0,
  });

  final double days;
  final double revenue;
  final double staffShare;
  final double grossMargin;
  final double expenses;
  final double recurringCharges;

  /// Peut être négatif : c'est tout l'intérêt de le calculer.
  final double result;
  final double marginPct;

  /// Encaissés pour l'équipe, jamais comptés en revenu du salon.
  final double tipsCollected;
  final Map<String, double> byCategory;
  final int transactionCount;

  bool get isLoss => result < 0;

  factory Pnl.fromJson(Map<String, dynamic> json) => Pnl(
        days: (json['days'] as num?)?.toDouble() ?? 0,
        revenue: (json['revenue'] as num?)?.toDouble() ?? 0,
        staffShare: (json['staff_share'] as num?)?.toDouble() ?? 0,
        grossMargin: (json['gross_margin'] as num?)?.toDouble() ?? 0,
        expenses: (json['expenses'] as num?)?.toDouble() ?? 0,
        recurringCharges: (json['recurring_charges'] as num?)?.toDouble() ?? 0,
        result: (json['result'] as num?)?.toDouble() ?? 0,
        marginPct: (json['margin_pct'] as num?)?.toDouble() ?? 0,
        tipsCollected: (json['tips_collected'] as num?)?.toDouble() ?? 0,
        byCategory: ((json['by_category'] as Map?) ?? const {}).map(
          (k, v) => MapEntry(k.toString(), (v as num?)?.toDouble() ?? 0),
        ),
        transactionCount: (json['transaction_count'] as num?)?.toInt() ?? 0,
      );
}


/// Le compte de résultat replacé dans son contexte : seuil et objectif.
///
/// Un résultat seul ne dit pas s'il est bon — il faut savoir à partir de
/// combien le salon gagne de l'argent, et si le rythme suffira.
class Pilot {
  const Pilot({
    required this.pnl,
    this.breakEven,
    this.breakEvenReached = false,
    this.missingToBreakEven,
    this.staffRatio = 0,
    this.target,
    this.targetProgressPct,
    this.projectedRevenue,
    this.daysElapsed = 0,
    this.daysTotal = 0,
    this.onTrack,
    this.tipStaffPct = 100,
    this.defaultSplitPct = 50,
  });

  final Pnl pnl;

  /// Chiffre d'affaires à partir duquel le salon couvre ses charges.
  /// Null quand il n'y a pas de charges, ou quand tout part à l'équipe :
  /// aucun volume ne couvrirait alors quoi que ce soit.
  final double? breakEven;
  final bool breakEvenReached;
  final double? missingToBreakEven;

  /// Part reversée à l'équipe, en pourcentage — c'est elle qui fixe le seuil.
  final double staffRatio;

  /// Null si le gérant n'a pas fixé d'objectif : on n'en invente pas.
  final double? target;
  final double? targetProgressPct;

  /// Null sous un jour de recul : une matinée n'annonce pas un mois.
  final double? projectedRevenue;
  final double daysElapsed;
  final double daysTotal;

  /// Le rythme suffit-il, à cette date, pour tenir l'objectif ?
  final bool? onTrack;

  /// Règles de rémunération en vigueur : elles déterminent le seuil, donc
  /// l'écran qui montre le seuil est aussi celui où on les règle.
  final double tipStaffPct;
  final double defaultSplitPct;

  factory Pilot.fromJson(Map<String, dynamic> json) => Pilot(
        pnl: Pnl.fromJson(json),
        breakEven: (json['break_even'] as num?)?.toDouble(),
        breakEvenReached: json['break_even_reached'] == true,
        missingToBreakEven: (json['missing_to_break_even'] as num?)?.toDouble(),
        staffRatio: (json['staff_ratio'] as num?)?.toDouble() ?? 0,
        target: (json['target'] as num?)?.toDouble(),
        targetProgressPct: (json['target_progress_pct'] as num?)?.toDouble(),
        projectedRevenue: (json['projected_revenue'] as num?)?.toDouble(),
        daysElapsed: (json['days_elapsed'] as num?)?.toDouble() ?? 0,
        daysTotal: (json['days_total'] as num?)?.toDouble() ?? 0,
        onTrack: json['on_track'] as bool?,
        tipStaffPct: (json['tip_staff_pct'] as num?)?.toDouble() ?? 100,
        defaultSplitPct: (json['default_split_pct'] as num?)?.toDouble() ?? 50,
      );
}


/// Le mois d'un coiffeur (§3.4) : ce qu'il a gagné, ses avances, ce qu'il a
/// déjà reçu.
class MonthBalance {
  const MonthBalance({
    this.period = '',
    this.services = 0,
    this.earned = 0,
    this.tips = 0,
    this.advances = 0,
    this.balance = 0,
    this.paid = 0,
  });

  final String period;
  final int services;
  final double earned;
  final double tips;
  final double advances;

  /// Gagné + pourboires − avances.
  final double balance;

  /// Remis ce mois-ci par le gérant.
  final double paid;

  double get earnedWithTips => earned + tips;

  factory MonthBalance.fromJson(Map<String, dynamic> json) => MonthBalance(
        period: json['period']?.toString() ?? '',
        services: (json['services'] as num?)?.toInt() ?? 0,
        earned: (json['earned'] as num?)?.toDouble() ?? 0,
        tips: (json['tips'] as num?)?.toDouble() ?? 0,
        advances: (json['advances'] as num?)?.toDouble() ?? 0,
        balance: (json['balance'] as num?)?.toDouble() ?? 0,
        paid: (json['paid'] as num?)?.toDouble() ?? 0,
      );
}


/// Un produit dans le classement des ventes (§3.9).
class ProductSalesRow {
  const ProductSalesRow({
    required this.productId,
    required this.name,
    this.units = 0,
    this.revenue = 0,
    this.discount = 0,
    this.sales = 0,
  });

  final String productId;
  final String name;

  /// Pièces vendues, toutes ventes confondues.
  final int units;
  final double revenue;

  /// Remise concédée, lue sur les ventes et jamais recalculée.
  final double discount;

  /// Passages en caisse, qui ne se confondent pas avec les pièces : trois
  /// shampoings en une fois, c'est une vente et trois pièces.
  final int sales;

  factory ProductSalesRow.fromJson(Map<String, dynamic> json) => ProductSalesRow(
        productId: json['product_id']?.toString() ?? '',
        name: json['name']?.toString() ?? '',
        units: (json['units'] as num?)?.toInt() ?? 0,
        revenue: (json['revenue'] as num?)?.toDouble() ?? 0,
        discount: (json['discount'] as num?)?.toDouble() ?? 0,
        sales: (json['sales'] as num?)?.toInt() ?? 0,
      );
}

/// Le bilan d'une promotion : ce qu'elle a vendu, ce qu'elle a coûté (§3.10).
class PromotionResult {
  const PromotionResult({
    required this.id,
    required this.name,
    this.isProduct = true,
    this.live = false,
    this.units = 0,
    this.revenue = 0,
    this.discount = 0,
    this.startsAt,
    this.endsAt,
  });

  final String id;
  final String name;
  final bool isProduct;

  /// Elle court encore : son bilan n'est pas définitif.
  final bool live;

  /// Pièces vendues, ou rendez-vous honorés pour une prestation.
  final int units;
  final double revenue;
  final double discount;
  final DateTime? startsAt;
  final DateTime? endsAt;

  /// Une remise qui n'a rien vendu est précisément ce qu'il ne faut pas
  /// reconduire : elle doit se repérer d'un coup d'œil.
  bool get sterile => units == 0;

  factory PromotionResult.fromJson(Map<String, dynamic> json) => PromotionResult(
        id: json['id']?.toString() ?? '',
        name: json['name']?.toString() ?? '',
        isProduct: json['target']?.toString() != 'service',
        live: json['live'] == true,
        units: (json['units'] as num?)?.toInt() ?? 0,
        revenue: (json['revenue'] as num?)?.toDouble() ?? 0,
        discount: (json['discount'] as num?)?.toDouble() ?? 0,
        startsAt: DateTime.tryParse(json['starts_at']?.toString() ?? '')?.toLocal(),
        endsAt: DateTime.tryParse(json['ends_at']?.toString() ?? '')?.toLocal(),
      );
}

/// Rayon et promotions sur une période, pour l'écran « الميزانية » (§3.4).
class CatalogStats {
  const CatalogStats({
    this.productRevenue = 0,
    this.productUnits = 0,
    this.productSales = 0,
    this.productDiscount = 0,
    this.productsSold = 0,
    this.top = const [],
    this.serviceRevenue = 0,
    this.serviceDiscount = 0,
    this.bookings = 0,
    this.discountedBookings = 0,
    this.promotions = const [],
  });

  final double productRevenue;
  final int productUnits;
  final int productSales;
  final double productDiscount;

  /// Produits différents vendus. Le classement est tronqué, pas ce chiffre :
  /// « mes trois produits » et « mes trois meilleurs sur quarante » ne se
  /// lisent pas pareil.
  final int productsSold;
  final List<ProductSalesRow> top;

  final double serviceRevenue;
  final double serviceDiscount;
  final int bookings;
  final int discountedBookings;

  final List<PromotionResult> promotions;

  /// Tout ce que les remises ont concédé sur la période.
  double get totalDiscount =>
      double.parse((productDiscount + serviceDiscount).toStringAsFixed(2));

  bool get hasProducts => top.isNotEmpty;
  bool get hasPromotions => promotions.isNotEmpty;

  /// Rien à montrer : ni rayon, ni remise. La section disparaît plutôt que
  /// d'afficher une colonne de zéros.
  bool get isEmpty => !hasProducts && !hasPromotions;

  factory CatalogStats.fromJson(Map<String, dynamic> json) {
    final produits = Map<String, dynamic>.from(
        (json['products'] as Map?) ?? const <String, dynamic>{});
    final services = Map<String, dynamic>.from(
        (json['services'] as Map?) ?? const <String, dynamic>{});
    return CatalogStats(
      productRevenue: (produits['revenue'] as num?)?.toDouble() ?? 0,
      productUnits: (produits['units'] as num?)?.toInt() ?? 0,
      productSales: (produits['sales'] as num?)?.toInt() ?? 0,
      productDiscount: (produits['discount'] as num?)?.toDouble() ?? 0,
      productsSold: (produits['products_sold'] as num?)?.toInt() ?? 0,
      top: ((produits['top'] as List?) ?? const [])
          .map((e) => ProductSalesRow.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList(),
      serviceRevenue: (services['revenue'] as num?)?.toDouble() ?? 0,
      serviceDiscount: (services['discount'] as num?)?.toDouble() ?? 0,
      bookings: (services['bookings'] as num?)?.toInt() ?? 0,
      discountedBookings: (services['discounted_bookings'] as num?)?.toInt() ?? 0,
      promotions: ((json['promotions'] as List?) ?? const [])
          .map((e) => PromotionResult.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList(),
    );
  }
}
