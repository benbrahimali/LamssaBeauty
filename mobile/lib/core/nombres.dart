import 'package:flutter/services.dart';

/// Lecture des nombres saisis au clavier arabe.
///
/// Le clavier arabe d'Android propose ses propres chiffres. Les filtres de
/// saisie du projet n'acceptaient que `[0-9]` : un prix tapé en `١٤٠` était
/// rejeté caractère par caractère, sans un mot. Le champ restait vide, le
/// formulaire refusait d'enregistrer, et rien n'expliquait pourquoi.
///
/// Deux jeux de chiffres circulent, et les claviers tunisiens donnent l'un ou
/// l'autre selon la disposition choisie : les chiffres arabo-indiens
/// (`U+0660`) et leur variante étendue (`U+06F0`), dite persane.
const String _arabes = '٠١٢٣٤٥٦٧٨٩';
const String _persans = '۰۱۲۳۴۵۶۷۸۹';

/// Séparateur décimal arabe (`U+066B`) et séparateur de milliers (`U+066C`).
const String _virguleArabe = '٫';
const String _milliersArabe = '٬';

/// Les caractères qu'un champ de montant doit laisser passer.
///
/// On autorise les deux virgules et le point : `lireMontant` s'occupe de les
/// ramener à une forme que Dart sait lire.
final RegExp _montantAutorise = RegExp('[0-9$_arabes$_persans.,$_virguleArabe]');

/// Les caractères qu'un champ de quantité doit laisser passer.
final RegExp _entierAutorise = RegExp('[0-9$_arabes$_persans]');

/// Filtre pour un champ de montant — remplace `allow(RegExp(r'[0-9.,]'))`.
final TextInputFormatter montantFormatter =
    FilteringTextInputFormatter.allow(_montantAutorise);

/// Filtre pour un champ de quantité — remplace `digitsOnly`.
final TextInputFormatter entierFormatter =
    FilteringTextInputFormatter.allow(_entierAutorise);

/// Ramène une saisie à des chiffres occidentaux et un point décimal.
String normaliserChiffres(String saisie) {
  final tampon = StringBuffer();
  for (final unite in saisie.trim().split('')) {
    final iArabe = _arabes.indexOf(unite);
    final iPersan = _persans.indexOf(unite);
    if (iArabe >= 0) {
      tampon.write(iArabe);
    } else if (iPersan >= 0) {
      tampon.write(iPersan);
    } else if (unite == ',' || unite == _virguleArabe) {
      tampon.write('.');
    } else if (unite == _milliersArabe) {
      // Un séparateur de milliers ne porte aucune valeur : on le retire plutôt
      // que de le prendre pour une décimale.
      continue;
    } else {
      tampon.write(unite);
    }
  }
  return tampon.toString();
}

/// Un montant, ou `null` si la saisie n'en est pas un.
double? lireMontant(String saisie) => double.tryParse(normaliserChiffres(saisie));

/// Un entier, ou `null` si la saisie n'en est pas un.
int? lireEntier(String saisie) => int.tryParse(normaliserChiffres(saisie));
