import 'localization.dart';
import 'money.dart';

/// Polite debt-reminder message + Telegram share link (pure, testable).
/// Telegram cannot prefill a direct chat, so this uses the share sheet:
/// the user picks the customer and the text arrives ready to send.
String debtReminderText(String name, double balance) =>
    'Hello {name}, a friendly reminder about your balance of {amount}. '
            'Please let me know when you can pay. Thank you.'
        .trArgs({'name': name, 'amount': Money.text(balance.abs())});

Uri telegramShareUri(String text) => Uri.https('t.me', '/share/url', {
  'url': ' ',
  'text': text,
});
