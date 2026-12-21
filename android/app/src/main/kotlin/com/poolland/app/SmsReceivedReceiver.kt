package com.poolland.app

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.BitmapFactory
import android.graphics.drawable.Icon
import android.os.Build
import android.provider.Telephony
import java.util.Locale

/**
 * Opt-in, on-device filter for new SMS messages. The manifest disables this
 * receiver until the user enables alerts. It never edits the SMS inbox or writes
 * a transaction; a notification tap opens Poolland's review flow. A preference
 * check remains as a second guard if the component is invoked unexpectedly.
 */
class SmsReceivedReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != Telephony.Sms.Intents.SMS_RECEIVED_ACTION) return
        if (!SmsArrivalPreferences.isEnabled(context)) return
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M &&
            context.checkSelfPermission(Manifest.permission.RECEIVE_SMS) !=
            PackageManager.PERMISSION_GRANTED
        ) {
            return
        }
        if (Build.VERSION.SDK_INT >= 33 &&
            context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) !=
            PackageManager.PERMISSION_GRANTED
        ) {
            return
        }

        val segments = try {
            Telephony.Sms.Intents.getMessagesFromIntent(intent)
        } catch (_: Exception) {
            return
        }
        if (segments.isNullOrEmpty()) return

        val address = segments.firstOrNull()?.originatingAddress.orEmpty()
        // Untrimmed, exactly as the SMS provider stores it, so the review
        // key matches the same message read later by an inbox sync.
        val body = segments.joinToString(separator = "") {
            it.messageBody.orEmpty()
        }
        if (body.isBlank()) return

        val preferences = SmsArrivalPreferences.preferences(context)
        if (!SmsCandidateDetector.isTransactionCandidate(
                address = address,
                body = body,
                senderHints = preferences.getStringSet(
                    SmsArrivalPreferences.KEY_SENDER_HINTS,
                    emptySet(),
                ).orEmpty(),
                bodyHints = preferences.getStringSet(
                    SmsArrivalPreferences.KEY_BODY_HINTS,
                    emptySet(),
                ).orEmpty(),
            )
        ) {
            return
        }

        if (!SmsArrivalPreferences.isEnabled(context)) return
        // The device receive time, like the provider's `date` column that an
        // inbox sync reads (the PDU timestamp is the SMSC's clock and can be
        // minutes off, which gave the same SMS two different review keys).
        val receivedAt = System.currentTimeMillis()
        SmsArrivalNotifications.show(context, address, body, receivedAt)
    }
}

/** Device-local opt-in and the currently enabled sender/body matching hints. */
internal object SmsArrivalPreferences {
    private const val PREFERENCES = "poolland_sms_arrival"
    private const val KEY_ENABLED = "enabled"
    const val KEY_SENDER_HINTS = "sender_hints"
    const val KEY_BODY_HINTS = "body_hints"

    fun preferences(context: Context) =
        context.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE)

    fun isEnabled(context: Context): Boolean =
        preferences(context).getBoolean(KEY_ENABLED, false)

    fun setEnabled(context: Context, enabled: Boolean) {
        val component = ComponentName(context, SmsReceivedReceiver::class.java)
        preferences(context).edit().putBoolean(KEY_ENABLED, enabled).apply()
        context.packageManager.setComponentEnabledSetting(
            component,
            if (enabled) {
                PackageManager.COMPONENT_ENABLED_STATE_ENABLED
            } else {
                PackageManager.COMPONENT_ENABLED_STATE_DEFAULT
            },
            PackageManager.DONT_KILL_APP,
        )
    }

    /**
     * Re-assert the receiver component from the stored opt-in. The
     * manifest disables the component, and its runtime enabled state
     * can be reset outside the app (package update, OEM battery
     * management) while the preference stays on — the switch then
     * shows enabled but no SMS ever reaches the receiver. Called on
     * every app start so the two can never drift apart silently.
     */
    fun reassert(context: Context) {
        if (!isEnabled(context)) return
        val component = ComponentName(context, SmsReceivedReceiver::class.java)
        if (context.packageManager.getComponentEnabledSetting(component) !=
            PackageManager.COMPONENT_ENABLED_STATE_ENABLED
        ) {
            context.packageManager.setComponentEnabledSetting(
                component,
                PackageManager.COMPONENT_ENABLED_STATE_ENABLED,
                PackageManager.DONT_KILL_APP,
            )
        }
    }

    fun updateRules(
        context: Context,
        senderHints: List<String>,
        bodyHints: List<String>,
    ) {
        preferences(context).edit()
            .putStringSet(KEY_SENDER_HINTS, senderHints.toSet())
            .putStringSet(KEY_BODY_HINTS, bodyHints.toSet())
            .apply()
    }
}

/** A conservative native pre-filter; the full parser still runs in Flutter. */
internal object SmsCandidateDetector {
    // Mirrors SmsParser: phrases that always mark a non-transaction notice,
    // the shape of a real one-time code, and footer words that only
    // discard a message without transaction evidence of its own.
    private val hardIgnoredPhrases = listOf(
        "مسدود گردید",
        "مسدود شد",
        "حساب شما مسدود",
        "کارت شما مسدود",
        "احراز هویت",
        "وارد همراه بانک",
        "وارد اینترنت بانک",
        "کسر خواهد گردید",
        "کسر خواهد شد",
    )

    private val softIgnoredPhrases = listOf(
        "رمز",
        "otp",
        "one-time",
        "فعال سازی",
        "فعال‌سازی",
        "غیرفعال",
        "خبرنامه",
        "قرعه",
        "کلمه عبور",
        "کد تایید",
        "کد تأیید",
        "کد ورود",
        "کد فعالسازی",
        "ورود به",
    )

    private val otpShapePattern = Regex(
        "(?:رمز(?:\\s*(?:پویا|یکبار|یک\\s*بار|دوم|عبور|اینترنتی|ورود))?" +
            "|کد\\s*(?:تایید|تأیید|ورود|فعالسازی|فعال\\s*سازی|یکبار|یک\\s*بار|امنیتی|احراز)" +
            "|کلمه عبور|otp|one-time|verification code|password)" +
            "[^0-9\\n]{0,24}[0-9]{4,8}(?![0-9,٬،/:.\\-])",
        RegexOption.IGNORE_CASE,
    )

    /** Hard notice or OTP shape: never a transaction. */
    private fun isHardIgnored(cleaned: String): Boolean =
        hardIgnoredPhrases.any { cleaned.contains(normalize(it)) } ||
            otpShapePattern.containsMatchIn(toLatinDigits(cleaned))

    private fun hasSoftIgnored(cleaned: String): Boolean {
        val lower = cleaned.lowercase(Locale.ROOT)
        return softIgnoredPhrases.any { lower.contains(normalize(it)) }
    }

    /** A primary direction word (not bare انتقال/شارژ/کسر) is present. */
    private fun hasPrimaryDirectionWord(body: String): Boolean =
        withdrawWordPatterns.any { it.containsMatchIn(body) } ||
            depositWordPatterns.any { it.containsMatchIn(body) } ||
            incomingPattern.containsMatchIn(body)

    // Iranian personal mobile numbers (09…, +989…). A bank recognised only
    // from words in the body of such a message is the fake-deposit SMS.
    private val personalNumberPattern = Regex("""^(?:\+98|0098|98|0)?9[0-9]{9}$""")

    fun looksLikePersonalNumber(address: String): Boolean {
        val compact = toLatinDigits(address).filterNot {
            it.isWhitespace() || it == '-' || it == '(' || it == ')'
        }
        return personalNumberPattern.matches(compact)
    }

    private val senderTokenSplit = Regex("""[^A-Z0-9\u0600-\u06FF]+""")
    private val leadingLetter = Regex("""^[A-Z\u0600-\u06FF]""")

    // Mobile-operator sender ids: their package notices are never bank
    // transactions. Mirrors SmsParser.isTelecomPackageNotice.
    private val telecomSenderTokens = setOf(
        "HAMRAH", "HAMRAHAVAL", "MCI", "IRANCELL", "MTN", "RIGHTEL",
        "همراه", "ایرانسل", "رایتل",
    )

    /**
     * Whether this is a telecom operator notice — a known operator sender,
     * or an internet-package notice (volume/expiry/free tariff) stating no
     * currency amount. A genuine bank SMS about buying a package states
     * its amount in ریال/تومان and is kept.
     */
    fun isTelecomPackageNotice(address: String, body: String): Boolean {
        val normalizedBody = normalize(body)
        val tokens = normalize(address).uppercase(Locale.ROOT)
            .split(senderTokenSplit).filter { it.isNotEmpty() }
        if (tokens.any { it in telecomSenderTokens } ||
            tokens.joinToString("") in telecomSenderTokens
        ) {
            return true
        }
        val packageNotice = normalizedBody.contains("بسته اینترنت") ||
            normalizedBody.contains("حجم بسته") ||
            normalizedBody.contains("مهلت زمانی بسته")
        if (!packageNotice) return false
        val packageContext = normalizedBody.contains("گیگابایت") ||
            normalizedBody.contains("تعرفه آزاد") ||
            normalizedBody.contains("تمدید خودکار") ||
            normalizedBody.contains("فعالسازی بسته") ||
            normalizedBody.contains("فعال سازی بسته")
        if (!packageContext) return false
        val lower = normalizedBody.lowercase(Locale.ROOT)
        val statesCurrency = lower.contains("ریال") ||
            lower.contains("تومان") ||
            lower.contains("rial") ||
            lower.contains("toman")
        return !statesCurrency
    }

    /** Digits without country/trunk prefix: +989…, 09… and 9… compare equal. */
    private fun nationalDigits(value: String): String {
        var digits = toLatinDigits(value).filter { it.isDigit() }
        if (digits.startsWith("0098")) digits = digits.substring(4)
        digits = when {
            digits.length == 12 && digits.startsWith("98") -> digits.substring(2)
            digits.length == 11 && digits.startsWith("0") -> digits.substring(1)
            else -> digits
        }
        return digits
    }

    /** Same rules as SmsParser.senderMatchesHint. */
    private fun senderMatchesHint(address: String, hint: String): Boolean {
        if (hint.isEmpty() || address.isEmpty()) return false
        if (address == hint) return true
        if (hint.all { it.isDigit() || it == '+' }) {
            // A full phone-shaped sender (e.g. Blu's mobile-shaped number)
            // must match exactly in any +98 / 0 / bare form, never as a
            // substring of a longer, different number.
            if (hint.filter { it.isDigit() }.length >= 10) {
                return nationalDigits(address) == nationalDigits(hint)
            }
            return hint.length >= 4 && address.contains(hint)
        }
        if (hint.length < 3) return false
        val words = address.split(senderTokenSplit).filter { it.isNotEmpty() }
        if (words.contains(hint)) return true
        if (address.startsWith(hint)) {
            val rest = address.substring(hint.length)
            if (rest.isEmpty() || rest.startsWith("BANK") ||
                !leadingLetter.containsMatchIn(rest)
            ) {
                return true
            }
        }
        val compactAddress = address.replace(senderTokenSplit, "")
        val compactHint = hint.replace(senderTokenSplit, "")
        return compactHint.length >= 6 && compactAddress.contains(compactHint)
    }

    private val directionWords = listOf(
        "برداشت",
        "خرید",
        "خريد",
        "پرداخت",
        "کاهش موجودی",
        "حواله",
        "حوله",
        "اقساط",
        "قسط",
        "اصلاحیه",
        "از حساب شما پرید",
        "از حساب شما کم شد",
        "بدهکار",
        "کارمزد",
        "کسر",
        "withdraw",
        "purchase",
        "debit",
        "واریز",
        "واريز",
        "وصول",
        "افزایش موجودی",
        "افزايش موجودي",
        "دریافت وجه",
        "دريافت وجه",
        "سود سپرده",
        "انتقال ورودی",
        "انتقال به حساب شما",
        "به حساب شما نشست",
        "به حسابتان نشست",
        "بستانکار",
        "deposit",
        "credited",
        "انتقال",
        "شارژ",
    )

    // One number token, as in SmsParser: separators only join digit groups
    // when a digit follows, and a space only joins a following group of
    // exactly three digits, so a date/time after the amount is never glued on.
    private const val NUM = """[0-9](?:[0-9]|[,٬،](?=[0-9])|[ ](?=[0-9]{3}(?![0-9])))*"""
    private val numberPattern = Regex(NUM)
    private val explicitAmountPattern = Regex(
        """(?:مبلغ|مبلغ کل|amount)[^0-9]{0,10}(""" + NUM + """)""",
        RegexOption.IGNORE_CASE,
    )
    private val verbAmountPattern = Regex(
        """(?:برداشت|خرید|پرداخت|حواله|بدهکار|واریز|وصول|بستانکار|دریافت\s+وجه|withdraw|purchase|debit|deposit|credited)[^0-9]{0,32}(""" + NUM + """)""",
        RegexOption.IGNORE_CASE,
    )
    private val amountUnitPattern = Regex(
        """^\s*(?:ریال|ريال|تومان|rial|toman|دلار|dollar|usd|یورو|euro)""",
        RegexOption.IGNORE_CASE,
    )
    // A balance/reference label that labels the number right after it
    // (same line, nothing numeric in between).
    private val labelBeforePattern = Regex(
        """(?:مانده|موجودی|balance|پیگیری|مرجع|سریال|شناسه|قرارداد|contract|reference|sequence)[^0-9\n]{0,24}$""",
        RegexOption.IGNORE_CASE,
    )
    // Refunds / reversals and money arriving at the user's own card/account.
    private val incomingPattern = Regex(
        """برگشت\s*(?:از\s*)?(?:خرید|وجه|تراکنش|پرداخت|برداشت)|استرداد|عودت|reversal|refund|به\s*(?:کارت|حساب)\s*(?:شما|تان)|به\s*حسابتان|به\s*کارتتان|انتقال\s*ورودی|حواله\s*ورودی""",
        RegexOption.IGNORE_CASE,
    )
    private val accountContextPattern = Regex(
        """(?:حساب|account)(?:\s*(?:شماره|number|no\.?))?\s*[:：-]?\s*$""",
        RegexOption.IGNORE_CASE,
    )
    private val cardContextPattern = Regex(
        """(?:کارت|card)\s*[:：-]?\s*$""",
        RegexOption.IGNORE_CASE,
    )

    /**
     * Whether an inbox row belongs to an active bank rule (sender hint, or a
     * body hint from a non-personal sender). Used to filter inbox sync so
     * promo/OTP traffic cannot push bank SMS out of the read window.
     */
    fun matchesBankRule(
        address: String,
        body: String,
        senderHints: Set<String>,
        bodyHints: Set<String>,
    ): Boolean {
        if (isTelecomPackageNotice(address, body)) return false
        val normalizedAddress = normalize(address).uppercase(Locale.ROOT)
        if (senderHints.any {
                senderMatchesHint(normalizedAddress, normalize(it).uppercase(Locale.ROOT))
            }
        ) {
            return true
        }
        // Body-only matches from personal numbers still reach Dart, which
        // shows them with a "not from a bank sender" warning.
        val normalizedBody = normalize(body)
        return bodyHints.any { hint ->
            val h = normalize(hint)
            h.isNotEmpty() && normalizedBody.contains(h)
        }
    }

    fun isTransactionCandidate(
        address: String,
        body: String,
        senderHints: Set<String>,
        bodyHints: Set<String>,
    ): Boolean {
        // Telecom package notices never notify, whatever the hints say.
        if (isTelecomPackageNotice(address, body)) return false
        val normalizedAddress = normalize(address).uppercase(Locale.ROOT)
        val normalizedBody = normalize(body)
        val amountBody = toLatinDigits(normalizedBody)
        if (normalizedBody.isBlank()) return false

        val senderMatched = senderHints.any { rawHint ->
            senderMatchesHint(
                normalizedAddress,
                normalize(rawHint).uppercase(Locale.ROOT),
            )
        }
        val bodyMatched = bodyHints.any { rawHint ->
            val hint = normalize(rawHint)
            hint.isNotEmpty() && normalizedBody.contains(hint)
        }
        if (!senderMatched && !bodyMatched) return false
        // A bank named only in the text of an SMS from a personal mobile
        // number is not announced as a bank transaction (fake-deposit SMS).
        if (!senderMatched && looksLikePersonalNumber(address)) return false
        val cleanedForIgnore = normalizedBody.replace("کارمزد", "")
        if (isHardIgnored(cleanedForIgnore)) return false
        if (hasSoftIgnored(cleanedForIgnore) &&
            !hasPrimaryDirectionWord(amountBody)
        ) {
            return false
        }
        val signedCandidate = hasSignedAmount(amountBody)
        if (!signedCandidate &&
            directionWords.none { normalizedBody.contains(normalize(it)) }
        ) {
            return false
        }
        if (signedCandidate) return true

        // Match the same ordered amount paths as SmsParser: an amount label,
        // a currency unit, an amount after a transaction verb, then one
        // unambiguous significant number outside card/balance/reference fields.
        for (explicitAmount in explicitAmountPattern.findAll(amountBody)) {
            val group = explicitAmount.groups[1] ?: continue
            if (amountValue(group.value) > 0 &&
                !isExcludedRange(amountBody, group.range.first, group.range.last + 1)
            ) {
                return true
            }
        }

        for (match in numberPattern.findAll(amountBody)) {
            val start = match.range.first
            val end = match.range.last + 1
            if (isExcludedRange(amountBody, start, end)) continue
            val tail = amountBody.substring(
                end,
                (end + 16).coerceAtMost(amountBody.length),
            )
            if (amountUnitPattern.containsMatchIn(tail) &&
                amountValue(match.value) > 0
            ) {
                return true
            }
        }

        for (verbAmount in verbAmountPattern.findAll(amountBody)) {
            if (amountValue(verbAmount.groupValues[1]) > 0 &&
                !isExcludedRange(
                    amountBody,
                    verbAmount.groups[1]!!.range.first,
                    verbAmount.groups[1]!!.range.last + 1,
                )
            ) {
                return true
            }
        }

        val significantNumbers = numberPattern.findAll(amountBody)
            .filterNot { match ->
                isExcludedRange(
                    amountBody,
                    match.range.first,
                    match.range.last + 1,
                )
            }
            .map { match -> amountValue(match.value) }
            .filter { it >= 1000.0 }
            .toList()
        return significantNumbers.size == 1
    }

    // --- Notification summary (private title only) -------------------------
    // Conservative direction + amount for a short Persian title such as
    // «واریز ۵۰۰٬۰۰۰ تومان». Returns null whenever direction, amount, or unit
    // is uncertain, so the caller falls back to a generic title and never
    // guesses. In particular a bare number without an explicit ریال/تومان
    // unit is never labelled تومان (no bank default unit is known natively),
    // and fee/balance/reference numbers stay excluded via isExcludedRange
    // plus a local کارمزد (fee) head check.

    data class TransactionSummary(
        val isDeposit: Boolean,
        /** Grouped Persian digits in تومان, e.g. «۵۰۰٬۰۰۰». */
        val amountTomanText: String,
    )

    private data class AmountCandidate(
        val value: Long,
        /** "rial", "toman", "foreign", or null when no unit follows. */
        val unit: String?,
        val start: Int,
        val end: Int,
    ) {
        /** Amount in tenths of a تومان, for exact cross-unit comparison. */
        fun tomanTenths(): Long = if (unit == "rial") value else value * 10
    }

    private data class VerbCandidate(
        val candidate: AmountCandidate,
        /** Null when the verb phrase contains both directions. */
        val isDeposit: Boolean?,
    )

    private data class SignedCandidate(
        val candidate: AmountCandidate,
        val isDeposit: Boolean,
    )

    // Primary direction words, mirroring SmsParser's deposit/withdraw lists
    // (normalized forms; normalize() already maps ي/ك to ی/ک). Weaker hints
    // such as bare انتقال/شارژ/اصلاحیه are deliberately not direction proof
    // here: without a sign they stay uncertain and the title stays generic.
    private val withdrawWords = listOf(
        "برداشت",
        "خرید",
        "پرداخت",
        "کاهش موجودی",
        "حواله",
        "حوله",
        "اقساط",
        "قسط",
        "از حساب شما پرید",
        "از حساب شما کم شد",
        "بدهکار",
        "کسر گردید",
        "کسر شد",
        "withdraw",
        "purchase",
        "debit",
    )
    private val depositWords = listOf(
        "واریز",
        "وصول",
        "افزایش موجودی",
        "دریافت وجه",
        "سود سپرده",
        "انتقال ورودی",
        "انتقال به حساب شما",
        "به حساب شما نشست",
        "به حسابتان نشست",
        "بستانکار",
        "deposit",
        "credited",
    )
    private val withdrawVerbWords = listOf(
        "برداشت", "خرید", "پرداخت", "حواله", "بدهکار",
        "withdraw", "purchase", "debit",
    )
    private val depositVerbWords = listOf(
        "واریز", "وصول", "بستانکار", "دریافت وجه", "deposit", "credited",
    )

    private fun wordPattern(word: String): Regex = Regex(
        word.split(" ").joinToString("\\s+") { Regex.escape(it) },
        RegexOption.IGNORE_CASE,
    )

    private val withdrawWordPatterns = withdrawWords.map(::wordPattern)
    private val depositWordPatterns = depositWords.map(::wordPattern)
    private val withdrawVerbPatterns = withdrawVerbWords.map(::wordPattern)
    private val depositVerbPatterns = depositVerbWords.map(::wordPattern)

    // Unit immediately after the amount (an optional sign may sit between,
    // e.g. «4,000,000+ ریال»). Anchored: a unit further away does not count.
    private val unitAfterPattern = Regex(
        """^\s*[+\-−➕➖]?\s*(ریال|تومان|rials?|tomans?|دلار|dollars?|usd|یورو|euros?|eur)""",
        RegexOption.IGNORE_CASE,
    )

    fun transactionSummary(body: String): TransactionSummary? {
        val normalizedBody = normalize(body)
        if (normalizedBody.isBlank()) return null
        val cleanedForIgnore = normalizedBody.replace("کارمزد", "")
        if (isHardIgnored(cleanedForIgnore)) return null
        val amountBody = toLatinDigits(normalizedBody)
        if (hasSoftIgnored(cleanedForIgnore) && !hasPrimaryDirectionWord(amountBody)) {
            return null
        }

        val explicitCandidates = explicitAmountPattern.findAll(amountBody)
            .mapNotNull { match ->
                match.groups[1]?.let { group ->
                    candidateAt(amountBody, group.range.first, group.range.last + 1)
                }
            }
            .toList()
        val verbCandidates = verbAmountPattern.findAll(amountBody)
            .mapNotNull { match ->
                val group = match.groups[1] ?: return@mapNotNull null
                val candidate = candidateAt(
                    amountBody,
                    group.range.first,
                    group.range.last + 1,
                ) ?: return@mapNotNull null
                val verbPhrase = amountBody.substring(match.range.first, group.range.first)
                val hasDeposit = depositVerbPatterns.any {
                    it.containsMatchIn(verbPhrase)
                }
                val hasWithdraw = withdrawVerbPatterns.any {
                    it.containsMatchIn(verbPhrase)
                }
                VerbCandidate(
                    candidate = candidate,
                    isDeposit = when {
                        hasDeposit && !hasWithdraw -> true
                        hasWithdraw && !hasDeposit -> false
                        else -> null
                    },
                )
            }
            .toList()
        if (verbCandidates.any { it.isDeposit == null }) return null
        val signedCandidates = findSignedAmounts(amountBody)
        val unitCandidates = numberPattern.findAll(amountBody)
            .mapNotNull { match ->
                candidateAt(amountBody, match.range.first, match.range.last + 1)
            }
            .filter { it.unit == "rial" || it.unit == "toman" }
            .toList()

        // Amount: a labelled (مبلغ / verb-adjacent / signed) amount wins, but
        // every labelled amount must agree on the raw value and unit, and no
        // other unexplained ریال/تومان amount may disagree with it. Without a
        // labelled amount, exactly one distinct unit amount may exist.
        val labelled = explicitCandidates +
            verbCandidates.map { it.candidate } +
            signedCandidates.map { it.candidate }
        val chosen: AmountCandidate = if (labelled.isNotEmpty()) {
            if (labelled.map { it.value }.distinct().size > 1) return null
            if (labelled.any { it.unit == "foreign" }) return null
            if (labelled.mapNotNull { it.unit }.distinct().size > 1) return null
            // No explicit unit anywhere: never assume تومان vs ریال.
            labelled.firstOrNull { it.unit != null } ?: return null
        } else {
            if (unitCandidates.isEmpty()) return null
            if (unitCandidates.map { it.tomanTenths() }.distinct().size > 1) {
                return null
            }
            unitCandidates.first()
        }
        if (unitCandidates.any { it.tomanTenths() != chosen.tomanTenths() }) {
            return null
        }
        if (chosen.tomanTenths() < 10) return null // under one تومان

        // Direction: word, verb, and sign evidence must all agree.
        val directions = mutableSetOf<Boolean>()
        wordDirection(amountBody)?.let { directions.add(it) }
        verbCandidates.forEach { directions.add(it.isDeposit!!) }
        signedCandidates.forEach { directions.add(it.isDeposit) }
        if (directions.size != 1) return null

        return TransactionSummary(
            isDeposit = directions.single(),
            amountTomanText = formatToman(chosen),
        )
    }

    /** Earliest primary direction word wins, as in SmsParser.detectDirection. */
    private fun wordDirection(body: String): Boolean? {
        // Refunds and money arriving at the user's own card/account first.
        if (incomingPattern.containsMatchIn(body)) return true
        val earliestWithdraw = withdrawWordPatterns
            .mapNotNull { it.find(body)?.range?.first }
            .minOrNull()
        val earliestDeposit = depositWordPatterns
            .mapNotNull { it.find(body)?.range?.first }
            .minOrNull()
        return when {
            earliestDeposit != null && earliestWithdraw != null ->
                earliestDeposit <= earliestWithdraw
            earliestWithdraw != null -> false
            earliestDeposit != null -> true
            // Bare کسر (deducted) with no primary word is a withdrawal;
            // انتقال/شارژ/اصلاحیه alone stay uncertain.
            body.contains("کسر") -> false
            else -> null
        }
    }

    private fun candidateAt(body: String, start: Int, endExclusive: Int): AmountCandidate? {
        var end = endExclusive
        while (end > start && body[end - 1] == ' ') end--
        if (end <= start) return null
        if (isExcludedRange(body, start, end)) return null
        val head = body.substring((start - 32).coerceAtLeast(0), start)
        val feeIndex = head.lastIndexOf("کارمزد")
        if (feeIndex >= 0) {
            // Fee amount, not the transaction — unless the fee amount was
            // already stated with its unit before this number, e.g.
            // «مبلغ کارمزد: 5,000 ریال واریز 500,000 تومان».
            val between = head.substring(feeIndex + "کارمزد".length)
            val feeAlreadyStated = between.any(Char::isDigit) &&
                (between.contains("ریال") || between.contains("تومان") ||
                    between.contains("rial", ignoreCase = true) ||
                    between.contains("toman", ignoreCase = true))
            if (!feeAlreadyStated) return null
        }
        val digits = body.substring(start, end).filter(Char::isDigit)
        if (digits.isEmpty() || digits.length > 15) return null
        val value = digits.toLongOrNull() ?: return null
        if (value <= 0) return null
        val tail = body.substring(end, (end + 24).coerceAtMost(body.length))
        val unit = unitAfterPattern.find(tail)?.groupValues?.get(1)
            ?.lowercase(Locale.ROOT)
            ?.let { raw ->
                when (raw) {
                    "ریال", "rial", "rials" -> "rial"
                    "تومان", "toman", "tomans" -> "toman"
                    else -> "foreign"
                }
            }
        return AmountCandidate(value = value, unit = unit, start = start, end = end)
    }

    /** Signed amounts, mirroring hasSignedAmount but keeping value/direction. */
    private fun findSignedAmounts(body: String): List<SignedCandidate> {
        val result = mutableListOf<SignedCandidate>()
        for (match in numberPattern.findAll(body)) {
            val start = match.range.first
            val candidate = candidateAt(body, start, match.range.last + 1)
                ?: continue
            if (candidate.value < 1000) continue
            val end = candidate.end

            var signIdx = end
            while (signIdx < body.length && body[signIdx] == ' ') signIdx++
            if (signIdx < body.length) {
                val ch = body[signIdx]
                if (ch == '+' || ch == '-' || ch == '−' || ch == '➕' || ch == '➖') {
                    val followedByDigit =
                        body.getOrNull(signIdx + 1)?.isDigit() == true
                    if (!followedByDigit) {
                        result.add(
                            SignedCandidate(candidate, ch == '+' || ch == '➕'),
                        )
                        continue
                    }
                }
            }

            var leadIdx = start - 1
            while (leadIdx >= 0 && body[leadIdx] == ' ') leadIdx--
            if (leadIdx >= 0) {
                val ch = body[leadIdx]
                if (isSignChar(ch) && isValidLeadingSign(body, leadIdx)) {
                    result.add(
                        SignedCandidate(candidate, ch == '+' || ch == '➕'),
                    )
                }
            }
        }
        return result
    }

    /** ریال converts to تومان (÷10, exact tenth kept); Persian digits/grouping. */
    private fun formatToman(candidate: AmountCandidate): String {
        val whole = if (candidate.unit == "rial") {
            candidate.value / 10
        } else {
            candidate.value
        }
        val tenth = if (candidate.unit == "rial") {
            (candidate.value % 10).toInt()
        } else {
            0
        }
        val grouped = whole.toString().reversed()
            .chunked(3)
            .joinToString("٬")
            .reversed()
        val persian = grouped.map { character ->
            if (character.isDigit()) '۰' + (character - '0') else character
        }.joinToString("")
        return if (tenth > 0) persian + "٫" + ('۰' + tenth) else persian
    }

    private fun hasSignedAmount(body: String): Boolean {
        for (match in numberPattern.findAll(body)) {
            var end = match.range.last + 1
            while (end > match.range.first && body[end - 1] == ' ') {
                end--
            }
            val start = match.range.first
            if (isExcludedRange(body, start, end)) continue
            if (amountValue(body.substring(start, end)) < 1000.0) continue

            var signIdx = end
            while (signIdx < body.length && body[signIdx] == ' ') signIdx++
            if (signIdx < body.length) {
                val ch = body[signIdx]
                if (ch == '+' || ch == '-' || ch == '−' || ch == '➕' || ch == '➖') {
                    val followedByDigit = body.getOrNull(signIdx + 1)?.isDigit() == true
                    if (!followedByDigit) return true
                }
            }

            var leadIdx = start - 1
            while (leadIdx >= 0 && body[leadIdx] == ' ') leadIdx--
            if (leadIdx >= 0 && isSignChar(body[leadIdx]) &&
                isValidLeadingSign(body, leadIdx)
            ) {
                return true
            }
        }
        return false
    }

    private fun isSignChar(ch: Char): Boolean =
        ch == '+' || ch == '-' || ch == '−' || ch == '➕' || ch == '➖'

    /**
     * A leading sign counts only at the start of a line or after a label
     * (`:` or a word) — never after a digit or a card-mask `*`, so the dashes
     * of «6037-99**-****-1234» are not read as «-1234». Mirrors SmsParser.
     */
    private fun isValidLeadingSign(body: String, signIdx: Int): Boolean {
        var prevIdx = signIdx - 1
        while (prevIdx >= 0 && body[prevIdx] == ' ') prevIdx--
        if (prevIdx < 0) return true
        val prev = body[prevIdx]
        if (prev == '\n' || prev == ':' || prev == '：') return true
        return !prev.isDigit() && prev != '*' && !isSignChar(prev) &&
            prev != '/' && prev != '.' && prev != '_'
    }

    /** Part of a card mask chained by digits/dashes to a `*`. */
    private fun nearCardMask(body: String, start: Int, end: Int): Boolean {
        fun chain(c: Char) = c.isDigit() || c == '-' || c == '*'
        var i = start - 1
        var steps = 0
        while (i >= 0 && steps < 24) {
            val c = body[i]
            if (c == '*') return true
            if (c == ' ' && i > 0 && body[i - 1] == '*') return true
            if (!chain(c)) break
            i--
            steps++
        }
        i = end
        steps = 0
        while (i < body.length && steps < 24) {
            val c = body[i]
            if (c == '*') return true
            if (c == ' ' && i + 1 < body.length && body[i + 1] == '*') return true
            if (!chain(c)) break
            i++
            steps++
        }
        return false
    }

    private fun amountValue(raw: String): Double =
        raw.filter(Char::isDigit).toDoubleOrNull() ?: 0.0

    private fun isExcludedRange(body: String, start: Int, end: Int): Boolean {
        if (start > 0 && body[start - 1] == '*') return true
        if (end < body.length && body[end] == '*') return true
        if (nearCardMask(body, start, end)) return true

        val after = body.getOrNull(end)
        val before = body.getOrNull(start - 1)
        if ((after == '/' || after == '-' || after == '.' || after == ':') &&
            body.getOrNull(end + 1)?.isDigit() == true
        ) {
            return true
        }
        if (before == '/' || before == '_' || after == '_') return true
        if ((before == '-' || before == '.' || before == ':') &&
            start >= 2 &&
            body.getOrNull(start - 2)?.isDigit() == true
        ) {
            return true
        }

        val headStart = (start - 40).coerceAtLeast(0)
        val head = body.substring(headStart, start)
        if (accountContextPattern.containsMatchIn(head) ||
            cardContextPattern.containsMatchIn(head)
        ) {
            return true
        }

        // Balance/reference numbers — only when the label belongs to this
        // number (same line, nothing numeric in between), as in SmsParser.
        return labelBeforePattern.containsMatchIn(head)
    }

    private fun normalize(value: String): String = buildString(value.length) {
        for ((index, character) in value.withIndex()) {
            // Arabic comma / decimal separator between digits, as SmsParser.
            if ((character == '\u060C' || character == '\u066B') &&
                value.getOrNull(index - 1)?.let { isAnyDigit(it) } == true &&
                value.getOrNull(index + 1)?.let { isAnyDigit(it) } == true
            ) {
                append(if (character == '\u060C') ',' else '.')
                continue
            }
            val normalized = when (character.code) {
                'ي'.code -> 'ی'
                'ك'.code -> 'ک'
                'ۀ'.code, 'ة'.code -> 'ه'
                0x200c -> ' '
                0x0640, 0x200f, 0xfeff -> continue
                else -> character
            }
            append(normalized)
        }
    }

    private fun isAnyDigit(c: Char): Boolean =
        c in '0'..'9' || c in '\u06F0'..'\u06F9' || c in '\u0660'..'\u0669'

    private fun toLatinDigits(value: String): String = buildString(value.length) {
        for (character in value) {
            val digit = when (character.code) {
                '۰'.code, '٠'.code -> '0'
                '۱'.code, '١'.code -> '1'
                '۲'.code, '٢'.code -> '2'
                '۳'.code, '٣'.code -> '3'
                '۴'.code, '٤'.code -> '4'
                '۵'.code, '٥'.code -> '5'
                '۶'.code, '٦'.code -> '6'
                '۷'.code, '٧'.code -> '7'
                '۸'.code, '٨'.code -> '8'
                '۹'.code, '٩'.code -> '9'
                else -> character
            }
            append(digit)
        }
    }
}

/**
 * App-private store for SMS awaiting a notification tap, keyed by a random
 * token. Only the receiver writes it; MainActivity accepts an
 * ACTION_OPEN_REVIEW intent only when its token is found here.
 */
internal object SmsArrivalPayloads {
    private const val PREFERENCES = "poolland_sms_arrival_payloads"
    private const val KEY_REQUEST_CODE = "request_code"
    private const val KEY_PREFIX = "p:"
    private const val MAX_PENDING = 50

    data class Payload(val address: String, val body: String, val date: Long)

    private fun preferences(context: Context) =
        context.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE)

    fun store(context: Context, address: String, body: String, date: Long): String {
        val token = java.util.UUID.randomUUID().toString()
        val json = org.json.JSONObject()
            .put("address", address)
            .put("body", body)
            .put("date", date)
            .put("stored", System.currentTimeMillis())
        val prefs = preferences(context)
        val editor = prefs.edit().putString(KEY_PREFIX + token, json.toString())
        // Keep the store bounded: drop the oldest pending payloads.
        val pending = prefs.all.keys.filter { it.startsWith(KEY_PREFIX) }
        if (pending.size >= MAX_PENDING) {
            pending
                .sortedBy { key ->
                    try {
                        org.json.JSONObject(prefs.getString(key, "{}") ?: "{}")
                            .optLong("stored", 0L)
                    } catch (_: Exception) {
                        0L
                    }
                }
                .take(pending.size - MAX_PENDING + 1)
                .forEach { editor.remove(it) }
        }
        editor.apply()
        return token
    }

    fun load(context: Context, token: String?): Payload? {
        if (token.isNullOrBlank()) return null
        val raw = preferences(context).getString(KEY_PREFIX + token, null) ?: return null
        return try {
            val json = org.json.JSONObject(raw)
            val body = json.optString("body", "")
            val date = json.optLong("date", 0L)
            if (body.isBlank() || date <= 0L) {
                null
            } else {
                Payload(json.optString("address", ""), body, date)
            }
        } catch (_: Exception) {
            null
        }
    }

    fun remove(context: Context, token: String?) {
        if (token.isNullOrBlank()) return
        preferences(context).edit().remove(KEY_PREFIX + token).apply()
    }

    fun nextRequestCode(context: Context): Int {
        val prefs = preferences(context)
        val next = (prefs.getInt(KEY_REQUEST_CODE, 0) + 1).let {
            if (it == Int.MAX_VALUE || it <= 0) 1 else it
        }
        prefs.edit().putInt(KEY_REQUEST_CODE, next).apply()
        return next
    }
}

/** Builds a privacy-preserving notification with an explicit Poolland target. */
internal object SmsArrivalNotifications {
    private const val CHANNEL_ID = "bank_sms_arrival"
    private const val BRAND_COLOR = 0xFF0D9488.toInt()

    fun show(context: Context, address: String, body: String, receivedAt: Long) {
        if (!SmsArrivalPreferences.isEnabled(context)) return
        val notificationManager =
            context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= 24 && !notificationManager.areNotificationsEnabled()) {
            return
        }
        ensureChannel(context, notificationManager)

        // The SMS itself stays in app-private storage; the intent carries
        // only a random one-time token. MainActivity is exported (it is the
        // launcher), so any app can send it this action — but without a
        // token we issued, the intent is ignored and nothing is queued.
        val token = SmsArrivalPayloads.store(context, address, body, receivedAt)
        val reviewIntent = Intent(context, MainActivity::class.java).apply {
            action = SmsArrivalContract.ACTION_OPEN_REVIEW
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or
                Intent.FLAG_ACTIVITY_CLEAR_TOP or
                Intent.FLAG_ACTIVITY_SINGLE_TOP
            putExtra(SmsArrivalContract.EXTRA_TOKEN, token)
        }
        val notificationTag = "sms:$token"
        // A fresh request code per notification (a persisted counter, not a
        // hash that can collide), so one notification can never replace
        // another's PendingIntent.
        val requestCode = SmsArrivalPayloads.nextRequestCode(context)
        val immutableFlag = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            PendingIntent.FLAG_IMMUTABLE
        } else {
            0
        }
        val pendingIntent = PendingIntent.getActivity(
            context,
            requestCode,
            reviewIntent,
            immutableFlag,
        )

        // Short Persian regardless of system locale: the default resources
        // are Persian and values-fa is identical. The amount/direction title
        // is private-only; the public (lock-screen) version stays generic
        // with no amount. Uncertain extraction also stays generic.
        val genericTitle = context.getString(R.string.sms_arrival_title)
        val message = context.getString(R.string.sms_arrival_body)
        val summary = SmsCandidateDetector.transactionSummary(body)
        val privateTitle = when {
            summary == null -> genericTitle
            summary.isDeposit -> context.getString(
                R.string.sms_arrival_deposit_title,
                summary.amountTomanText,
            )
            else -> context.getString(
                R.string.sms_arrival_withdraw_title,
                summary.amountTomanText,
            )
        }
        val publicVersion = newBuilder(context)
            .setSmallIcon(R.drawable.ic_sms_notification)
            .setContentTitle(genericTitle)
            .setContentText(message)
            .setCategory(Notification.CATEGORY_MESSAGE)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .build()
        val notification = newBuilder(context)
            .setSmallIcon(R.drawable.ic_sms_notification)
            .setContentTitle(privateTitle)
            .setContentText(message)
            .setContentIntent(pendingIntent)
            .setAutoCancel(true)
            .setOnlyAlertOnce(true)
            .setShowWhen(false)
            .setCategory(Notification.CATEGORY_MESSAGE)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setPublicVersion(publicVersion)
            .build()

        notificationManager.notify(notificationTag, 0, notification)
    }

    private fun newBuilder(context: Context): Notification.Builder {
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(context, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(context)
                .setPriority(Notification.PRIORITY_DEFAULT)
                .setDefaults(Notification.DEFAULT_ALL)
        }
        builder.setColor(BRAND_COLOR)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            builder.setLargeIcon(Icon.createWithResource(context, R.mipmap.ic_launcher))
        } else {
            BitmapFactory.decodeResource(context.resources, R.mipmap.ic_launcher)?.let {
                builder.setLargeIcon(it)
            }
        }
        return builder
    }

    private fun ensureChannel(context: Context, manager: NotificationManager) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val channel = NotificationChannel(
            CHANNEL_ID,
            context.getString(R.string.sms_arrival_channel_name),
            NotificationManager.IMPORTANCE_DEFAULT,
        ).apply {
            description = context.getString(R.string.sms_arrival_channel_description)
        }
        manager.createNotificationChannel(channel)
    }
}
