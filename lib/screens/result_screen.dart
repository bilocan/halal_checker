import 'dart:io';

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:share_plus/share_plus.dart';

import '../app_colors.dart';
import '../config.dart';
import '../constants/ingredient_guides.dart';
import '../localization/app_localizations.dart';
import '../models/product.dart';
import '../models/product_analysis.dart';
import '../services/auth_service.dart';
import '../utils/image_crop_helper.dart';
import '../services/feedback_service.dart';
import '../services/product_image_service.dart';
import '../services/product_verdict.dart';
import '../widgets/community_contribute_prompt.dart';
import '../widgets/feedback_dialog.dart';
import '../widgets/report_sheets.dart';
import '../widgets/sign_in_sheet.dart';
import 'admin_panel_screen.dart';
import 'deep_analysis_screen.dart';
import 'discussion_screen.dart';
import 'missing_product_photo_contribution_screen.dart';
import 'result/debug/local_db_debug_dialog.dart';
import 'result/result_controller.dart';
import 'result/widgets/result_bottom_nav.dart';
import 'result/widgets/result_community_section.dart';
import 'result/widgets/result_flagged_ingredient_lists.dart';
import 'result/widgets/result_footer_actions.dart';
import 'result/widgets/result_hero_card.dart';
import 'result/widgets/result_ingredients_section.dart';
import 'result/widgets/result_not_found_body.dart';
import 'result/widgets/result_note_card.dart';
import 'result/widgets/result_related_guides.dart';
import 'result/widgets/result_product_images.dart';
import 'result/widgets/result_food_safety_card.dart';
import 'result/widgets/result_transparency_card.dart';

class ResultScreen extends StatefulWidget {
  final Product? product;
  final String barcode;
  final List<String>? adminReportedIngredients;
  final String? adminReportExplanation;

  const ResultScreen({
    super.key,
    required this.product,
    required this.barcode,
    this.adminReportedIngredients,
    this.adminReportExplanation,
  });

  @override
  State<ResultScreen> createState() => _ResultScreenState();
}

class _ResultScreenState extends State<ResultScreen> {
  late final ResultController _controller;
  final FeedbackService _feedbackService = FeedbackService();
  ProductImageType? _uploadingImageType;
  bool _showTranslated = false;
  bool _noteExpanded = false;
  bool _detailsExpanded = false;
  final _noteController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _controller = ResultController(
      barcode: widget.barcode,
      product: widget.product,
    );
    final p = widget.product;
    if (p != null) {
      _detailsExpanded =
          p.haramIngredients.isNotEmpty ||
          p.suspiciousIngredients.isNotEmpty ||
          p.haramLabels.isNotEmpty ||
          p.suspiciousLabels.isNotEmpty;
    }
    _controller.loadAll().then((_) {
      if (!mounted) return;
      _noteController.text = _controller.note;
      if (_controller.feedbackLoadFailed) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(AppLocalizations.of(context).couldNotLoadFeedback),
          ),
        );
      }
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    _noteController.dispose();
    super.dispose();
  }

  void _copyToClipboard(String text, String label) {
    Clipboard.setData(ClipboardData(text: text));
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(AppLocalizations.of(context).labelCopied(label)),
        duration: const Duration(seconds: 1),
      ),
    );
  }

  void _shareProduct(Rect? sharePositionOrigin) {
    final locale = Localizations.localeOf(context).languageCode;
    final url = 'https://halalscan.at/$locale/products/${widget.barcode}';
    final name = widget.product?.name;
    final text = name != null && name.isNotEmpty ? '$name\n$url' : url;
    Share.share(text, subject: name, sharePositionOrigin: sharePositionOrigin);
  }

  Future<void> _saveNote() async {
    await _controller.saveNote(_noteController.text);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(AppLocalizations.of(context).noteSaved),
        duration: const Duration(seconds: 1),
      ),
    );
  }

  Future<void> _toggleFlag() async {
    await _controller.toggleFlag(_noteController.text);
  }

  Future<void> _requestAiIngredients() async {
    if (AuthService.currentUser == null) {
      await showSignInRequiredSheet(context);
      return;
    }
    final submitted = await _controller.requestAiIngredients();
    if (!mounted) return;
    final loc = AppLocalizations.of(context);
    if (submitted == null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(loc.aiRequestSubmitFailed)));
      return;
    }
    final refreshed = _controller.aiRefreshedProduct;
    if (refreshed != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(loc.adminAiRefetching(widget.barcode)),
          duration: const Duration(seconds: 3),
        ),
      );
      Navigator.pushReplacement(
        context,
        MaterialPageRoute(
          builder: (_) =>
              ResultScreen(product: refreshed, barcode: widget.barcode),
        ),
      );
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          submitted ? loc.aiRequestSubmitted : loc.aiRequestAlreadyPending,
        ),
        duration: const Duration(seconds: 3),
      ),
    );
  }

  Future<void> _refreshProductData() async {
    final refreshed = await _controller.refreshProduct();
    if (!mounted) return;
    if (refreshed != null) {
      Navigator.pushReplacement(
        context,
        MaterialPageRoute(
          builder: (_) =>
              ResultScreen(product: refreshed, barcode: widget.barcode),
        ),
      );
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(AppLocalizations.of(context).couldNotRefreshProduct),
        ),
      );
    }
  }

  Future<void> _requestAnalysis() async {
    if (!_controller.deepAnalysisEnabled) return;
    if (AuthService.currentUser == null) {
      await showSignInRequiredSheet(context);
      return;
    }
    final loc = AppLocalizations.of(context);
    final result = await _controller.requestDeepAnalysis();
    if (!mounted) return;
    if (result != null &&
        result.status != AnalysisStatus.pending &&
        result.status != AnalysisStatus.aiAnalyzing) {
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => DeepAnalysisScreen(
            productName: widget.product?.name ?? widget.barcode,
            barcode: widget.barcode,
            analysis: result,
          ),
        ),
      );
    } else if (result != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(loc.analysisQueued),
          duration: const Duration(seconds: 4),
        ),
      );
    } else {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(loc.analysisFailed)));
    }
  }

  void _openDeepAnalysis() {
    if (!_controller.deepAnalysisEnabled) return;
    final analysis = _controller.analysis;
    if (analysis == null) return;
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => DeepAnalysisScreen(
          productName: widget.product?.name ?? widget.barcode,
          barcode: widget.barcode,
          analysis: analysis,
        ),
      ),
    );
  }

  Future<void> _openMissingProductPhotoFlow() async {
    if (!AppConfig.hasSupabase) return;
    if (AuthService.currentUser == null) {
      await showSignInRequiredSheet(context);
      if (!mounted) return;
      await AuthService.ensureInitialized();
      if (AuthService.currentUser == null) return;
    }
    if (!mounted) return;
    final ok = await Navigator.push<bool>(
      context,
      MaterialPageRoute<bool>(
        builder: (_) =>
            MissingProductPhotoContributionScreen(barcode: widget.barcode),
      ),
    );
    if (!mounted || ok != true) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(AppLocalizations.of(context).missingProductThankYou),
      ),
    );
  }

  Future<void> _uploadProductImage(ProductImageType type) async {
    if (AuthService.currentUser == null) {
      await showSignInRequiredSheet(context);
      return;
    }
    final loc = AppLocalizations.of(context);
    if (_controller.hasPendingPhotoForType(type.name)) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(loc.photoAlreadyPending)));
      return;
    }
    final source = await showModalBottomSheet<ImageSource>(
      context: context,
      builder: (_) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.camera_alt),
              title: Text(loc.takePhotoOfIngredients),
              onTap: () => Navigator.pop(context, ImageSource.camera),
            ),
            ListTile(
              leading: const Icon(Icons.photo_library),
              title: Text(loc.extractFromExistingImage),
              onTap: () => Navigator.pop(context, ImageSource.gallery),
            ),
          ],
        ),
      ),
    );
    if (source == null || !mounted) return;

    XFile? photo;
    try {
      photo = await ImagePicker().pickImage(source: source, imageQuality: 85);
    } catch (e) {
      debugPrint('ImagePicker error ($source): $e');
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(loc.cameraError)));
      return;
    }
    if (photo == null || !mounted) return;

    photo = await maybeCropImage(context, photo);
    if (!mounted) return;
    final photoFile = File(photo.path);

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(loc.uploadProductPhoto),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              loc.photoSubmitReviewHint,
              style: TextStyle(color: Colors.grey.shade700, fontSize: 13),
            ),
            const SizedBox(height: 12),
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: Image.file(photoFile, fit: BoxFit.contain),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(loc.cancel),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(loc.submit),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _uploadingImageType = type);
    final success = await ProductImageService.uploadImage(
      barcode: widget.barcode,
      imageFile: photoFile,
      type: type,
      productName: widget.product?.name,
    );
    if (!mounted) return;
    setState(() => _uploadingImageType = null);
    if (success) {
      await _controller.loadPhotoSubmissionStatus();
      if (ProductImageService.lastUploadAutoApproved) {
        final refreshed = await _controller.refreshProduct();
        if (!mounted) return;
        if (refreshed != null) {
          Navigator.pushReplacement(
            context,
            MaterialPageRoute(
              builder: (_) =>
                  ResultScreen(product: refreshed, barcode: widget.barcode),
            ),
          );
          return;
        }
      }
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          success
              ? (ProductImageService.lastUploadAutoApproved
                    ? loc.photoUploadedLive
                    : loc.photoUploadedReviewNote)
              : loc.photoUploadFailed,
        ),
      ),
    );
  }

  Future<void> _openDiscussion() async {
    if (AuthService.currentUser == null) {
      await showSignInRequiredSheet(context);
      return;
    }
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => DiscussionScreen(
          barcode: widget.barcode,
          productName: widget.product?.name ?? widget.barcode,
        ),
      ),
    );
    await _controller.loadDiscussions();
  }

  Widget _buildBottomNav(AppLocalizations loc) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (_, _) => ResultBottomNav(
        loc: loc,
        isAdmin: _controller.isAdmin,
        onHome: () => Navigator.pop(context),
        onAdmin: () => Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => const AdminPanelScreen()),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final loc = AppLocalizations.of(context);
    final product = widget.product;
    final barcode = widget.barcode;
    final languageCode = Localizations.localeOf(context).languageCode;

    if (product == null) {
      return Scaffold(
        appBar: AppBar(
          title: Text(loc.resultTitle),
          backgroundColor: kGreen,
          foregroundColor: Colors.white,
        ),
        body: Column(
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 12, 20, 0),
              child: CommunityContributePrompt(),
            ),
            Expanded(
              child: ResultNotFoundBody(
                barcode: barcode,
                loc: loc,
                onCopyBarcode: () =>
                    _copyToClipboard(barcode, loc.barcodeLabel),
                onScanAgain: () => Navigator.pop(context, 'scan_another'),
                onSubmitPackPhotos: AppConfig.hasSupabase
                    ? _openMissingProductPhotoFlow
                    : null,
              ),
            ),
          ],
        ),
        bottomNavigationBar: _buildBottomNav(loc),
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: Text(loc.resultTitle),
        backgroundColor: kGreen,
        foregroundColor: Colors.white,
        actions: [
          if (kDebugMode)
            IconButton(
              icon: const Icon(Icons.bug_report_outlined),
              onPressed: () => showLocalDbDebugDialog(
                context: context,
                barcode: barcode,
                productService: _controller.productService,
              ),
              tooltip: loc.localDbDebugTooltip,
            ),
          ListenableBuilder(
            listenable: _controller,
            builder: (_, _) => IconButton(
              icon: Icon(
                _controller.isFlagged ? Icons.bookmark : Icons.bookmark_border,
              ),
              onPressed: _toggleFlag,
              tooltip: loc.checkLater,
            ),
          ),
          ListenableBuilder(
            listenable: _controller,
            builder: (_, _) {
              if (_controller.isRefreshing) {
                return const Padding(
                  padding: EdgeInsets.all(14),
                  child: SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(
                      color: Colors.white,
                      strokeWidth: 2,
                    ),
                  ),
                );
              }
              return IconButton(
                icon: const Icon(Icons.refresh),
                onPressed: _refreshProductData,
                tooltip: loc.refreshTooltip,
              );
            },
          ),
        ],
      ),
      body: ListenableBuilder(
        listenable: _controller,
        builder: (context, _) {
          return SingleChildScrollView(
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  const SizedBox(height: 20),
                  // Tier 1 — always visible
                  ResultHeroCard(
                    product: product,
                    barcode: barcode,
                    loc: loc,
                    onCopyBarcode: () =>
                        _copyToClipboard(barcode, loc.barcodeLabel),
                  ),
                  const SizedBox(height: 16),
                  ResultProductImages(
                    product: product,
                    loc: loc,
                    uploadingImageType: _uploadingImageType,
                    pendingForType: (type) =>
                        _controller.pendingPhotoForType(type.name),
                    onUpload: _uploadProductImage,
                  ),
                  const SizedBox(height: 16),
                  // Tier 2 — one tap to expand
                  _buildTier2(product, loc, languageCode),
                  if (IngredientGuides.slugsForProduct(product).isNotEmpty) ...[
                    const SizedBox(height: 16),
                    ResultRelatedGuides(
                      product: product,
                      languageCode: languageCode,
                      loc: loc,
                    ),
                  ],
                  const SizedBox(height: 16),
                  // Tier 3 — full details in bottom sheet
                  _buildSeeFullDetailsButton(
                    context,
                    product,
                    loc,
                    languageCode,
                  ),
                  const SizedBox(height: 16),
                  ResultCommunitySection(
                    loc: loc,
                    showDeepAnalysis: _controller.deepAnalysisEnabled,
                    analysis: _controller.analysis,
                    isRequestingAnalysis: _controller.isRequestingAnalysis,
                    discussionCount: _controller.discussions.length,
                    onRequestAnalysis: _requestAnalysis,
                    onOpenAnalysis: _openDeepAnalysis,
                    onOpenDiscussion: _openDiscussion,
                  ),
                  const SizedBox(height: 12),
                  const CommunityContributePrompt(),
                  const SizedBox(height: 16),
                  ResultNoteCard(
                    loc: loc,
                    note: _controller.note,
                    isFlagged: _controller.isFlagged,
                    isExpanded: _noteExpanded,
                    noteController: _noteController,
                    onToggleExpanded: () =>
                        setState(() => _noteExpanded = !_noteExpanded),
                    onToggleFlag: _toggleFlag,
                    onSave: _saveNote,
                  ),
                  const SizedBox(height: 24),
                  ResultFooterActions(
                    loc: loc,
                    onScanAnother: () => Navigator.pop(context, 'scan_another'),
                    onFeedback: () => _onFeedbackTap(context, product),
                    onReport: () => _showReportDialog(context, product),
                    onShare: _shareProduct,
                  ),
                  const SizedBox(height: 24),
                ],
              ),
            ),
          );
        },
      ),
      bottomNavigationBar: _buildBottomNav(loc),
    );
  }

  Widget _buildTier2(
    Product product,
    AppLocalizations loc,
    String languageCode,
  ) {
    final hasFlagged =
        product.haramIngredients.isNotEmpty ||
        product.suspiciousIngredients.isNotEmpty ||
        product.haramLabels.isNotEmpty ||
        product.suspiciousLabels.isNotEmpty;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InkWell(
          onTap: () => setState(() => _detailsExpanded = !_detailsExpanded),
          borderRadius: BorderRadius.circular(8),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              children: [
                Text(
                  loc.findings,
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                    color: Colors.grey.shade900,
                  ),
                ),
                const Spacer(),
                Icon(
                  _detailsExpanded ? Icons.expand_less : Icons.expand_more,
                  color: Colors.grey.shade600,
                ),
              ],
            ),
          ),
        ),
        AnimatedSize(
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeInOut,
          child: _detailsExpanded
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const SizedBox(height: 8),
                    ResultFlaggedIngredientLists(
                      product: product,
                      showTranslated: _showTranslated,
                      languageCode: languageCode,
                      loc: loc,
                    ),
                    if (!hasFlagged) ...[
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Icon(
                            Icons.check_circle_outline,
                            color: Colors.green.shade600,
                            size: 16,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            loc.transparentNoMatches,
                            style: TextStyle(
                              color: Colors.green.shade700,
                              fontSize: 13,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                )
              : const SizedBox.shrink(),
        ),
      ],
    );
  }

  Widget _buildSeeFullDetailsButton(
    BuildContext context,
    Product product,
    AppLocalizations loc,
    String languageCode,
  ) {
    return SizedBox(
      width: double.infinity,
      child: FilledButton.icon(
        onPressed: () =>
            _showFullDetailsSheet(context, product, loc, languageCode),
        icon: const Icon(Icons.article_outlined, size: 16),
        label: Text(loc.seeFullDetails),
        style: FilledButton.styleFrom(
          backgroundColor: kGreenSurface,
          foregroundColor: kGreen,
          padding: const EdgeInsets.symmetric(vertical: 12),
        ),
      ),
    );
  }

  void _showFullDetailsSheet(
    BuildContext context,
    Product product,
    AppLocalizations loc,
    String languageCode,
  ) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (_) => DraggableScrollableSheet(
        initialChildSize: 0.8,
        minChildSize: 0.5,
        maxChildSize: 0.95,
        expand: false,
        builder: (_, scrollController) => StatefulBuilder(
          builder: (sheetContext, setSheetState) => SingleChildScrollView(
            controller: scrollController,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(
                    child: Container(
                      width: 40,
                      height: 4,
                      margin: const EdgeInsets.only(bottom: 16),
                      decoration: BoxDecoration(
                        color: Colors.grey.shade300,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                  Text(
                    loc.fullDetailsTitle,
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 20),
                  ResultFlaggedIngredientLists(
                    product: product,
                    showTranslated: _showTranslated,
                    languageCode: languageCode,
                    loc: loc,
                  ),
                  const SizedBox(height: 16),
                  ResultRelatedGuides(
                    product: product,
                    languageCode: languageCode,
                    loc: loc,
                  ),
                  const SizedBox(height: 16),
                  ResultFoodSafetyCard(
                    allergensTags: product.allergensTags,
                    tracesTags: product.tracesTags,
                    additivesTags: product.additivesTags,
                    haramIngredients: product.haramIngredients,
                    suspiciousIngredients: product.suspiciousIngredients,
                    haramAdditives: product.haramAdditives,
                    suspiciousAdditives: product.suspiciousAdditives,
                    product: product,
                    languageCode: languageCode,
                    loc: loc,
                    initiallyExpanded: true,
                  ),
                  const SizedBox(height: 16),
                  ResultIngredientsSection(
                    product: product,
                    loc: loc,
                    showTranslated: _showTranslated,
                    languageCode: languageCode,
                    onToggleTranslation: () {
                      setState(() => _showTranslated = !_showTranslated);
                      setSheetState(() {});
                    },
                    onCopyIngredients: () => _copyToClipboard(
                      product.ingredients.join(', '),
                      loc.ingredients,
                    ),
                    onReportIngredient: () =>
                        _showIngredientReportSheet(context, product),
                    adminReportedIngredients: widget.adminReportedIngredients,
                    adminReportExplanation: widget.adminReportExplanation,
                    aiRequestStatus: _controller.aiRequestStatus,
                    isFetchingAiIngredients:
                        _controller.isFetchingAiIngredients,
                    onRequestAiIngredients: _requestAiIngredients,
                    onRefreshProduct: _refreshProductData,
                    initialShowAll: true,
                    showFlaggedSection: false,
                  ),
                  const SizedBox(height: 16),
                  ResultTransparencyCard(product: product, loc: loc),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _onFeedbackTap(BuildContext context, Product product) {
    if (AppConfig.hasSupabase && AuthService.currentUser == null) {
      showSignInRequiredSheet(context);
      return;
    }
    showFeedbackDialog(
      context: context,
      barcode: widget.barcode,
      productName: product.name,
      feedbackService: _feedbackService,
      onSubmitted: _controller.loadFeedbacks,
    );
  }

  void _showIngredientReportSheet(BuildContext context, Product product) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => IngredientReportSheet(
        barcode: widget.barcode,
        productName: product.name,
        ingredients: product.ingredients,
      ),
    );
  }

  void _showReportDialog(
    BuildContext context,
    Product product, {
    String initialNote = '',
  }) {
    final String currentResult = switch (ProductVerdict.outcome(product)) {
      ProductOutcome.nonFood => 'non_food',
      ProductOutcome.unknown => 'unknown',
      ProductOutcome.halal => 'halal',
      ProductOutcome.suspicious => 'suspicious',
      ProductOutcome.noCert => 'requires_cert',
      ProductOutcome.haram => 'haram',
    };

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => ReportSheet(
        barcode: widget.barcode,
        productName: product.name,
        currentResult: currentResult,
        initialNote: initialNote,
      ),
    );
  }
}
