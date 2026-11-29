import 'package:flutter_test/flutter_test.dart';

import 'package:halal_checker/models/product.dart';
import 'package:halal_checker/services/product_verdict.dart';

void main() {
  Product base({
    bool isHalal = false,
    bool isUnknown = false,
    bool isNonFood = false,
    List<String> haram = const [],
    List<String> suspicious = const [],
    List<String> haramLabels = const [],
    List<String> suspiciousLabels = const [],
    List<String> haramAdditives = const [],
    List<String> suspiciousAdditives = const [],
    bool requiresHalalCert = false,
  }) => Product(
    barcode: '1',
    name: 'Test',
    ingredients: const ['a'],
    isHalal: isHalal,
    isUnknown: isUnknown,
    isNonFood: isNonFood,
    haramIngredients: haram,
    suspiciousIngredients: suspicious,
    ingredientWarnings: const {},
    labels: const [],
    haramLabels: haramLabels,
    suspiciousLabels: suspiciousLabels,
    haramAdditives: haramAdditives,
    suspiciousAdditives: suspiciousAdditives,
    requiresHalalCert: requiresHalalCert,
  );

  group('ProductVerdict.isHalalFromFlags', () {
    test('returns true for halal-by-category override', () {
      expect(
        ProductVerdict.isHalalFromFlags(
          haramIngredients: const ['pork'],
          suspiciousIngredients: const ['e471'],
          requiresHalalCert: true,
          isUnknown: true,
          isHalalByCategory: true,
        ),
        isTrue,
      );
    });

    test('returns false when unknown', () {
      expect(
        ProductVerdict.isHalalFromFlags(
          haramIngredients: const [],
          suspiciousIngredients: const [],
          requiresHalalCert: false,
          isUnknown: true,
        ),
        isFalse,
      );
    });

    test('returns false when haram present', () {
      expect(
        ProductVerdict.isHalalFromFlags(
          haramIngredients: const ['pork'],
          suspiciousIngredients: const [],
          requiresHalalCert: false,
        ),
        isFalse,
      );
    });

    test('returns false when suspicious present', () {
      expect(
        ProductVerdict.isHalalFromFlags(
          haramIngredients: const [],
          suspiciousIngredients: const ['e471'],
          requiresHalalCert: false,
        ),
        isFalse,
      );
    });

    test('returns false when halal cert required', () {
      expect(
        ProductVerdict.isHalalFromFlags(
          haramIngredients: const [],
          suspiciousIngredients: const [],
          requiresHalalCert: true,
        ),
        isFalse,
      );
    });

    test('returns true when no blockers', () {
      expect(
        ProductVerdict.isHalalFromFlags(
          haramIngredients: const [],
          suspiciousIngredients: const [],
          requiresHalalCert: false,
        ),
        isTrue,
      );
    });
  });

  group('ProductVerdict.outcome', () {
    test('nonFood beats other flags', () {
      expect(
        ProductVerdict.outcome(
          base(isNonFood: true, haram: const ['pork'], isHalal: true),
        ),
        ProductOutcome.nonFood,
      );
    });

    test('unknown when product is unknown', () {
      expect(
        ProductVerdict.outcome(base(isUnknown: true)),
        ProductOutcome.unknown,
      );
    });

    test('haram when haram ingredients present', () {
      expect(
        ProductVerdict.outcome(base(haram: const ['pork'])),
        ProductOutcome.haram,
      );
    });

    test('suspicious when only doubtful ingredients', () {
      expect(
        ProductVerdict.outcome(base(suspicious: const ['e471'])),
        ProductOutcome.suspicious,
      );
    });

    test('haram beats suspicious', () {
      expect(
        ProductVerdict.outcome(
          base(haram: const ['pork'], suspicious: const ['e471']),
        ),
        ProductOutcome.haram,
      );
    });

    test(
      'suspicious when only a suspicious additive is flagged (e.g. e471)',
      () {
        expect(
          ProductVerdict.outcome(
            base(isHalal: false, suspiciousAdditives: const ['e471']),
          ),
          ProductOutcome.suspicious,
        );
      },
    );

    test('suspicious when only a suspicious label is flagged', () {
      expect(
        ProductVerdict.outcome(
          base(isHalal: false, suspiciousLabels: const ['en:may-contain-pork']),
        ),
        ProductOutcome.suspicious,
      );
    });

    test('haram when only a haram additive is flagged (e.g. e120 carmine)', () {
      expect(
        ProductVerdict.outcome(
          base(isHalal: false, haramAdditives: const ['e120']),
        ),
        ProductOutcome.haram,
      );
    });

    test('haram when only a haram label is flagged', () {
      expect(
        ProductVerdict.outcome(
          base(isHalal: false, haramLabels: const ['en:pork']),
        ),
        ProductOutcome.haram,
      );
    });

    test('haram additive beats suspicious ingredient', () {
      expect(
        ProductVerdict.outcome(
          base(
            isHalal: false,
            suspicious: const ['e471'],
            haramAdditives: const ['e120'],
          ),
        ),
        ProductOutcome.haram,
      );
    });

    test('noCert when cert required and no blockers', () {
      expect(
        ProductVerdict.outcome(base(requiresHalalCert: true)),
        ProductOutcome.noCert,
      );
    });

    test(
      'noCert when L-cysteine is the only suspicious flag and cert required',
      () {
        expect(
          ProductVerdict.outcome(
            base(requiresHalalCert: true, suspicious: const ['L-Cystein']),
          ),
          ProductOutcome.noCert,
        );
      },
    );

    test(
      'suspicious beats noCert when L-cysteine sits with other doubtful ingredients',
      () {
        expect(
          ProductVerdict.outcome(
            base(
              requiresHalalCert: true,
              suspicious: const ['e471', 'L-Cystein'],
            ),
          ),
          ProductOutcome.suspicious,
        );
      },
    );

    test(
      'suspicious beats noCert when L-cysteine sits with a suspicious label',
      () {
        expect(
          ProductVerdict.outcome(
            base(
              requiresHalalCert: true,
              suspicious: const ['L-Cystein'],
              suspiciousLabels: const ['en:may-contain-pork'],
            ),
          ),
          ProductOutcome.suspicious,
        );
      },
    );

    test('noCert beats suspicious ingredient', () {
      expect(
        ProductVerdict.outcome(
          base(requiresHalalCert: true, suspicious: const ['e471']),
        ),
        ProductOutcome.noCert,
      );
    });

    test('noCert beats suspicious label', () {
      expect(
        ProductVerdict.outcome(
          base(
            requiresHalalCert: true,
            suspiciousLabels: const ['en:may-contain-pork'],
          ),
        ),
        ProductOutcome.noCert,
      );
    });

    test('noCert beats suspicious additive', () {
      expect(
        ProductVerdict.outcome(
          base(requiresHalalCert: true, suspiciousAdditives: const ['e471']),
        ),
        ProductOutcome.noCert,
      );
    });

    test('halal when isHalal and no blockers', () {
      expect(ProductVerdict.outcome(base(isHalal: true)), ProductOutcome.halal);
    });

    test('falls back to haram when not halal and no other signals', () {
      expect(ProductVerdict.outcome(base()), ProductOutcome.haram);
    });
  });

  group('ProductVerdict keys', () {
    test('e2eOutcomeKey and storageKey match every outcome', () {
      final cases = <Product, String>{
        base(isNonFood: true): 'nonfood',
        base(isUnknown: true): 'unknown',
        base(haram: const ['pork']): 'haram',
        base(suspicious: const ['e471']): 'suspicious',
        base(requiresHalalCert: true): 'nocert',
        base(isHalal: true): 'halal',
        base(): 'haram',
      };

      for (final entry in cases.entries) {
        expect(ProductVerdict.e2eOutcomeKey(entry.key), entry.value);
        expect(ProductVerdict.storageKey(entry.key), entry.value);
      }
    });
  });

  group('ProductVerdict.outcome — admin verdict override', () {
    test('admin halal wins over haram ingredients', () {
      final p = base(haram: const ['gelatin']).copyWith(adminVerdict: 'halal');
      expect(ProductVerdict.outcome(p), ProductOutcome.halal);
    });

    test('admin haram wins over halal flags', () {
      final p = base(isHalal: true).copyWith(adminVerdict: 'haram');
      expect(ProductVerdict.outcome(p), ProductOutcome.haram);
    });

    test('admin suspicious / requires_cert apply without lists', () {
      expect(
        ProductVerdict.outcome(
          base(isHalal: true).copyWith(adminVerdict: 'suspicious'),
        ),
        ProductOutcome.suspicious,
      );
      expect(
        ProductVerdict.outcome(
          base(isHalal: true).copyWith(adminVerdict: 'requires_cert'),
        ),
        ProductOutcome.noCert,
      );
    });

    test('admin non_food / unknown map to their outcomes', () {
      expect(
        ProductVerdict.outcome(base().copyWith(adminVerdict: 'non_food')),
        ProductOutcome.nonFood,
      );
      expect(
        ProductVerdict.outcome(
          base(isHalal: true).copyWith(adminVerdict: 'unknown'),
        ),
        ProductOutcome.unknown,
      );
    });

    test('unrecognised admin value falls back to computed verdict', () {
      final p = base(haram: const ['pork']).copyWith(adminVerdict: 'bogus');
      expect(ProductVerdict.outcome(p), ProductOutcome.haram);
    });

    test('adminVerdict survives JSON round-trip (local cache)', () {
      final p = base().copyWith(
        adminVerdict: 'halal',
        adminVerdictAt: DateTime.utc(2026, 11, 29),
      );
      final restored = Product.fromJson(p.toJson());
      expect(restored.adminVerdict, 'halal');
      expect(restored.adminVerdictAt, DateTime.utc(2026, 11, 29));
      expect(ProductVerdict.outcome(restored), ProductOutcome.halal);
    });
  });
}
