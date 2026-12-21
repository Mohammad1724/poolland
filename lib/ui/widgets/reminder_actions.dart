import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/telegram_reminder.dart';
import '../../data/models.dart';
import 'widgets.dart';

/// Open Telegram's share sheet with the reminder prefilled; if Telegram
/// cannot be opened, copy the text instead so it is never lost.
Future<void> sendTelegramReminder(
  BuildContext context,
  Customer customer,
  double balance,
) async {
  final text = debtReminderText(customer.name, balance);
  var opened = false;
  try {
    opened = await launchUrl(
      telegramShareUri(text),
      mode: LaunchMode.externalApplication,
    );
  } catch (_) {
    opened = false;
  }
  if (!opened) {
    await Clipboard.setData(ClipboardData(text: text));
    if (context.mounted) showSnack(context, 'Reminder text copied');
  }
}
