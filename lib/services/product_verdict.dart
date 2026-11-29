import '../models/product.dart';
import 'needs_cert_rule.dart';

/// Display / storage outcome for a product scan.
enum ProductOutcome { nonFood, unknown, haram, suspicious, noCert, halal }

/// Shared rules for [Product.isHalal] and result-screen status.
abstract final class ProductVerdict {
  /// True only when there are no haram or suspicious ingredients and no cert gap.
  static bool isHalalFromFlags({
    required List<String> haramIngredients,
    required List<String> suspiciousIngredients,
    required bool requiresHalalCert,
    bool isUnknown = false,
    bool isHalalByCategory = false,
  }) {
    if (isHalalByCategory) return true;
    if (isUnknown) return false;
    if (haramIngredients.isNotEmpty) return false;
    if (suspiciousIngredients.isNotEmpty) return false;
    if (requiresHalalCert) return false;
    return true;
  }

  /// Maps `product_analysis.admin_verdict` values to an outcome.
  static ProductOutcome? adminOutcome(String? adminVerdict) {
    switch (adminVerdict) {
      case 'halal':
        return ProductOutcome.halal;
      case 'haram':
        return ProductOutcome.haram;
      case 'suspicious':
        return ProductOutcome.suspicious;
      case 'requires_cert':
        return ProductOutcome.noCert;
      case 'non_food':
        return ProductOutcome.nonFood;
      case 'unknown':
        return ProductOutcome.unknown;
      default:
        return null;
    }
  }

  static ProductOutcome outcome(Product product) {
    // An admin-reviewed verdict wins over everything the engine computed.
    final admin = adminOutcome(product.adminVerdict);
    if (admin != null) return admin;
    if (product.isNonFood) return ProductOutcome.nonFood;
    if (product.isUnknown) return ProductOutcome.unknown;
    // Haram/suspicious can also come from labels or additives, not just the
    // ingredient list — check all three sources before falling back to the
    // collapsed isHalal flag, so e.g. a suspicious-only additive (may be
    // animal-derived, not confirmed haram) shows as suspicious, not haram.
    if (product.haramIngredients.isNotEmpty ||
        product.haramLabels.isNotEmpty ||
        product.haramAdditives.isNotEmpty) {
      return ProductOutcome.haram;
    }
    // Cert-required beats merely-suspicious for confirmed animal products.
    // L-cysteine is the exception: if other doubtful items remain, keep the
    // suspicious headline (needs-cert cysteine plus e.g. E471).
    if (product.requiresHalalCert) {
      if (NeedsCertRule.foundOn(product) &&
          !NeedsCertRule.onlyNeedsCertFlags(product)) {
        return ProductOutcome.suspicious;
      }
      return ProductOutcome.noCert;
    }
    if (product.suspiciousIngredients.isNotEmpty ||
        product.suspiciousLabels.isNotEmpty ||
        product.suspiciousAdditives.isNotEmpty) {
      return ProductOutcome.suspicious;
    }
    if (product.isHalal) return ProductOutcome.halal;
    return ProductOutcome.haram;
  }

  /// E2E registry key suffix for [IntegrationTestKeys.resultStatus].
  static String e2eOutcomeKey(Product product) {
    switch (outcome(product)) {
      case ProductOutcome.nonFood:
        return 'nonfood';
      case ProductOutcome.unknown:
        return 'unknown';
      case ProductOutcome.haram:
        return 'haram';
      case ProductOutcome.suspicious:
        return 'suspicious';
      case ProductOutcome.noCert:
        return 'nocert';
      case ProductOutcome.halal:
        return 'halal';
    }
  }

  /// Persisted in [DatabaseService] `scans.verdict` for history list colors.
  static String storageKey(Product product) => e2eOutcomeKey(product);
}
