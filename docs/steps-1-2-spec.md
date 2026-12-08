# سند, slice steps 1 and 2: the phrase table and the banner

Spec version 0.1, 8 December 2026. Spec work only, nothing built.

## 1. Normalisation, runs before any match

In this order, on a copy of the text. The raw text is kept for display and for the intent.

1. Unicode NFC.
2. Strip tashkeel (U+064B to U+0652, U+0670) and tatweel (U+0640).
3. Unify letters: أ إ آ ٱ become ا, ى becomes ي, ة becomes ه, ؤ becomes و, ئ becomes ي, ڤ becomes ف.
4. Arabic-Indic digits ٠ to ٩ become 0 to 9.
5. Latin letters lowercased, kept as tokens.
6. Any of . ، , ؟ ? ! : ؛ ; - _ / \ ( ) [ ] { } « » … becomes a space.
7. Collapse runs of whitespace to one space, then trim.

## 2. Matching rules

A row fires when the normalised text has an app token, an open-verb token, and no guard token.

- Clitics. A leading و or ف or ب on a verb token is stripped before the verb test (وافتح becomes افتح). A leading ال on an app token is stripped (الواتس becomes واتس).
- Whole words only. A token matches as a whole word after clitic stripping. No substring matching, so الواتسابي does not match.
- Filler, ignored anywhere: عايز عايزه عاوز ابص اشوف حاجه حاجة شويه بسرعه بسرعة لو سمحت من فضلك please كده دلوقتي.
- Guards, any one blocks every row: اقفل قفل اطفي اطفى سكر سكّر ابعت ابعث رساله رسالة كلم اتصل امسح احذف شيل رد reply.
- Two different app tokens in one sentence: no row fires, the text escalates exactly as today.
- A guard and a row both matching: the guard wins, escalate.
- A question mark after normalisation does not block a row, but a text that is only a question word (ايه فين امتى ليه) with no verb does not fire.

## 3. Verb tokens (open family)

افتح افتحلي افتحلى افتحهولي شغل شغلي هات هاتلي وريني فرجني ادخل ادخلني خش خدني open launch start

## 4. App rows

Every row has an enabled flag. In v1 only WhatsApp is enabled, the rest are present and off, so turning one on is a data edit and a respring.

| app | tokens | bundle id |
| --- | --- | --- |
| whatsapp | واتس واتساب واتس اب whatsapp | net.whatsapp.WhatsApp |
| facebook | فيسبوك فيس facebook | com.facebook.Facebook |
| instagram | انستا انستقرام انستجرام instagram | com.burbn.instagram |
| telegram | تليجرام تلجرام تليكرام telegram | ph.telegra.Telegraph |
| youtube | يوتيوب youtube | com.google.ios.youtube |
| twitter | تويتر twitter | com.atebits.Tweetie2 |
| safari | سفاري safari | com.apple.mobilesafari |
| settings | الاعدادات اعدادات الضبط ضبط settings | com.apple.Preferences |
| messages | الرسايل رسايل messages | com.apple.MobileSMS |
| camera | الكاميرا كاميرا camera | com.apple.camera |
| photos | الصور صور photos | to confirm |
| maps | الخرايط خرائط maps | com.apple.Maps |
| notes | الملاحظات ملاحظات notes | com.apple.mobilenotes |
| calculator | الحاسبه حاسبه calculator | com.apple.calculator |
| clock | الساعه ساعه clock | com.apple.mobiletimer |
| music | الموسيقى موسيقى music | com.apple.Music |

Two ids need confirming against the tweak's own table when the source arrives: photos and the exact twitter id. Single-letter aliases (x, فيس) are deliberately left out, they are too easy to hit by accident.

## 5. Result shape

- matched: { matched: true, bundle_id, app_alias, intent_text, normalised, rule }
- not matched: { matched: false, reason: one of no_app, no_verb, guard, two_apps }
- intent_text is the raw text after the last app token, trimmed. Empty when nothing follows. It is stored, shown in the field, and not parsed in v1.

## 6. What step 1 does with a match

1. Call launch_app with the row's bundle id.
2. On success, arm the banner with intent_text.
3. On failure, one line in the chat: مقدرتش أفتح <app>, and no banner.

## 7. Banner geometry

- Its own UIWindow, level just above app windows and below system alerts. Clear background. Only the card takes touches, never the full-screen window.
- Card: width is screen width minus 32, capped at 400, height fits content, corner radius 18, top edge 12 below the status bar, safe-area aware.
- Content: title فتحت الواتس at 15 pt semibold, then عايز حاجة تاني؟ at 15 pt regular, then two buttons 44 pt tall: عايز filled, لا شكرًا plain.
- Direction: right to left. Arabic shaping is the system's, no custom fonts.
- Accessibility: the card is one container, VoiceOver reads title, body, then both buttons, and the banner announces itself when it appears.

## 8. States and timings

armed, then shown, then one of yes, no, timeout, superseded, then dismissed.

- arm: on a successful launch of an app that is not the assistant.
- show: 1.2 s after the target app becomes active, not after the launch call returns. If the app never becomes active within 3 s, cancel silently. Enter animation 200 ms, 12 pt slide down and fade.
- auto dismiss: 8 s from fully shown. The timer pauses while a finger is down inside the card and resumes on lift.
- yes: 150 ms collapse, then the chat field opens with the keyboard up and intent_text prefilled, cursor at the end.
- no: 150 ms collapse, one line in the chat, تمام.
- timeout: 150 ms collapse, one line in the chat, لو احتجت حاجة أنا هنا.
- superseded: the app leaves the foreground, the device locks, Control Center or Notification Center opens, a call arrives, or SpringBoard restarts. 150 ms collapse, no chat line.
- Guards: one banner per launch, at least 30 s between banners, never on the home screen or the lock screen, never while the assistant chat is frontmost, never if the launch failed.
- A second launch while a banner is showing: the new banner replaces the old, the old resolves as superseded with no chat line.
- Haptics: light impact on show, nothing on dismiss.

## 9. Handoff to the floating button (step 4)

After any resolution the floating button appears while the launched app is frontmost and disappears when he leaves it or the chat is frontmost. It is a separate small window, and only the button takes touches.

## 10. Open items that need the real source tree

1. The bundle ids marked to confirm.
2. Whether the bar's launch goes through tmcommandd or straight to ios-mcp in process. If it goes through the daemon, step 1 must call LSApplicationWorkspace inside the tweak instead.
3. The chat field's API for prefilling and raising the keyboard.
