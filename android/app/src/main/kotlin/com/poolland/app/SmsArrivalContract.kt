package com.poolland.app

/** Constants shared by the SMS broadcast receiver and the Flutter activity. */
internal object SmsArrivalContract {
    const val ACTION_OPEN_REVIEW = "com.poolland.app.action.REVIEW_INCOMING_SMS"
    /**
     * Random one-time token for an SMS held in app-private storage
     * (SmsArrivalPayloads). The SMS text itself never travels in the intent,
     * so another app cannot forge a review payload through the exported
     * launcher activity.
     */
    const val EXTRA_TOKEN = "poolland.sms.token"

    const val METHOD_NOTIFICATION_TAPPED = "smsNotificationTapped"
    const val METHOD_TAKE_PENDING = "takePendingSmsNotification"
    const val METHOD_ACK_PENDING = "ackSmsNotification"
}
