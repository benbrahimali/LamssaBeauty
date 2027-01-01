import 'package:flutter_test/flutter_test.dart';
import 'package:lamssa/core/nombres.dart';

/// Le clavier arabe propose ses propres chiffres. Les rejeter en silence
/// laissait un champ obligatoire vide sans un mot d'explication.
void main() {
  group('normaliserChiffres', () {
    test('les chiffres occidentaux passent tels quels', () {
      expect(normaliserChiffres('140'), '140');
    });

    test('les chiffres arabo-indiens deviennent occidentaux', () {
      expect(normaliserChiffres('١٤٠'), '140');
    });

    test('la variante persane aussi', () {
      expect(normaliserChiffres('۱۴۰'), '140');
    });

    test('un mélange des deux est lu quand même', () {
      expect(normaliserChiffres('1٤۰'), '140');
    });

    test('la virgule devient un point', () {
      expect(normaliserChiffres('12,5'), '12.5');
    });

    test('la virgule décimale arabe aussi', () {
      expect(normaliserChiffres('١٢٫٥'), '12.5');
    });

    test('le séparateur de milliers arabe disparaît', () {
      expect(normaliserChiffres('١٬٤٠٠'), '1400');
    });

    test('les espaces autour sont ignorés', () {
      expect(normaliserChiffres('  ٤٠  '), '40');
    });
  });

  group('lireMontant', () {
    test('un prix en chiffres arabes est lu', () {
      expect(lireMontant('١٤٠'), 140.0);
    });

    test('un prix décimal à la virgule est lu', () {
      expect(lireMontant('12,500'), 12.5);
    });

    test('un prix décimal arabe est lu', () {
      expect(lireMontant('١٢٫٥'), 12.5);
    });

    test('une saisie vide ne vaut pas zéro', () {
      expect(lireMontant(''), isNull);
    });

    test('du texte ne passe pas pour un montant', () {
      expect(lireMontant('غالي'), isNull);
    });

    test('deux séparateurs ne font pas un nombre', () {
      expect(lireMontant('1,2,3'), isNull);
    });
  });

  group('lireEntier', () {
    test('une quantité en chiffres arabes est lue', () {
      expect(lireEntier('٥٠'), 50);
    });

    test('un décimal n\'est pas un entier', () {
      expect(lireEntier('5,5'), isNull);
    });

    test('une saisie vide ne vaut pas zéro', () {
      expect(lireEntier(''), isNull);
    });
  });
}
