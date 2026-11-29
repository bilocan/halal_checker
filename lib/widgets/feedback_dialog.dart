import 'package:flutter/material.dart';

import '../localization/app_localizations.dart';
import '../services/feedback_service.dart';
import '../services/user_upload_service.dart';
import 'attachment_picker.dart';
import 'sign_in_sheet.dart';

Future<void> showFeedbackDialog({
  required BuildContext context,
  required String barcode,
  required FeedbackService feedbackService,
  required Future<void> Function() onSubmitted,
  String? productName,
}) async {
  final loc = AppLocalizations.of(context);
  final feedbackController = TextEditingController();
  final List<String> selectedFiles = [];
  var submitting = false;

  await showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setDialogState) => AlertDialog(
        title: Text(loc.provideFeedback),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                loc.feedbackDialogHint,
                style: const TextStyle(fontSize: 14),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: feedbackController,
                maxLines: 3,
                maxLength: 500,
                onChanged: (_) => setDialogState(() {}),
                decoration: InputDecoration(
                  hintText: loc.feedbackInputHint,
                  border: const OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      key: const Key('feedback_attach'),
                      onPressed: () async {
                        // Uploads go to a private bucket under the user's id.
                        if (!UserUploadService.isSignedIn) {
                          await showSignInRequiredSheet(ctx);
                          setDialogState(() {});
                          return;
                        }
                        final remaining =
                            FeedbackService.maxAttachments -
                            selectedFiles.length;
                        if (remaining <= 0) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(
                                loc.attachmentLimitReached(
                                  FeedbackService.maxAttachments,
                                ),
                              ),
                            ),
                          );
                          return;
                        }
                        final picked = await pickAttachments(
                          ctx,
                          remaining: remaining,
                          allowPdf: true,
                        );
                        if (picked.isEmpty) return;
                        setDialogState(() {
                          selectedFiles.addAll(picked.map((f) => f.path));
                        });
                      },
                      icon: const Icon(Icons.attach_file),
                      label: Text(
                        UserUploadService.isSignedIn
                            ? loc.attachFiles
                            : loc.feedbackAttachSignIn,
                      ),
                    ),
                  ),
                ],
              ),
              if (selectedFiles.isNotEmpty) ...[
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  children: selectedFiles
                      .map(
                        (file) => Chip(
                          label: Text(file.split(RegExp(r'[/\\]')).last),
                          onDeleted: () =>
                              setDialogState(() => selectedFiles.remove(file)),
                        ),
                      )
                      .toList(),
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(loc.cancel),
          ),
          ElevatedButton(
            key: const Key('feedback_submit'),
            onPressed: feedbackController.text.trim().isEmpty || submitting
                ? null
                : () async {
                    final navigator = Navigator.of(ctx);
                    final messenger = ScaffoldMessenger.of(context);
                    setDialogState(() => submitting = true);
                    try {
                      await feedbackService.addFeedback(
                        barcode,
                        feedbackController.text.trim(),
                        attachments: selectedFiles,
                        productName: productName,
                      );
                      navigator.pop();
                      messenger.showSnackBar(
                        SnackBar(content: Text(loc.thankYouFeedback)),
                      );
                      await onSubmitted();
                    } catch (e) {
                      debugPrint('feedback submit failed: $e');
                      setDialogState(() => submitting = false);
                      messenger.showSnackBar(
                        SnackBar(content: Text(loc.couldNotSubmitFeedback)),
                      );
                    }
                  },
            child: Text(loc.submit),
          ),
        ],
      ),
    ),
  );
  feedbackController.dispose();
}
