import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import 'app.dart';
import 'core/record_sales_link.dart';
import 'core/sms/sms_access.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  smsAccess.initializeNotificationTapHandler();
  // Warm record-sales links are pushed over this channel; cold ones
  // wait on the launch intent until the repository is ready.
  recordSalesLinks.initialize();
  // Keep portrait and landscape available. The shell already adapts to wide
  // layouts, so forcing portrait unnecessarily excluded tablets and landscape
  // use on phones.
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(statusBarColor: Colors.transparent),
  );
  runApp(const VpnLedgerApp());
}
