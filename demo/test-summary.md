# Итог проверок

Дата: 2026-12-12 · Xcode 27.2 (27B52) · Swift 6.4.2 · симулятор iPhone 18 Pro, iOS 27.2

## Сборка

```
xcodebuild build -scheme "Focus Mail" -destination 'platform=iOS Simulator,name=iPhone 18 Pro' CODE_SIGNING_ALLOWED=NO
** BUILD SUCCEEDED **
```

Приложение установлено и запущено на iPhone 18 Pro (iOS 27.2) и iPhone 16 (iOS 18.2).
Онбординг и экран входа открываются, ресурсы загружаются (скриншоты в `screenshots/`).

## Автотесты

```
xcodebuild test -scheme "Focus Mail" -destination 'platform=iOS Simulator,name=iPhone 18 Pro' CODE_SIGNING_ALLOWED=NO

Executed 35 tests, with 0 failures (0 unexpected) in 0.105 (0.120) seconds
** TEST SUCCEEDED **
```

| Набор | Тестов | Результат | Что проверяет |
|---|---|---|---|
| `TriageTests` | 15 | ✅ 15/15 | Ключевое правило: раскладка переписок по корзинам, отсев рассылок, разбор ответа ИИ |
| `SignInAndServerTests` | 8 | ✅ 8/8 | Путь с ошибкой при входе, адреса серверов, подпись |
| `SecurityAndAITests` | 12 | ✅ 12/12 | Шифрование чатов, скрытие служебных тегов ИИ, работа без ИИ, очистка HTML |

<details>
<summary>Все 35 тестов</summary>

```
TriageTests
  ✔ testNewsletterIsDecidedWithoutAI
  ✔ testRussianUnsubscribeWordIsDetected
  ✔ testNormalEmailIsLeftForAI
  ✔ testSentEmailIsNeverAutoSorted
  ✔ testUnansweredQuestionNeedsDecision
  ✔ testAnsweredQuestionIsResolved
  ✔ testMyQuestionWithoutReplyIsWaiting
  ✔ testNewsletterGoesToHandledNotDashboard
  ✔ testThreadIsOneItem
  ✔ testEmailsOlderThanTwoWeeksAreIgnored
  ✔ testMarkDoneThenNewEmailReopens
  ✔ testTodayListHasAtMostFiveActions
  ✔ testParseAcceptsFencedJSONAndDeadline
  ✔ testParseDropsUnknownDutyAndOutOfRangeIDs
  ✔ testParseOfGarbageIsEmptyNotCrash
SignInAndServerTests
  ✔ testBareHostBecomesEWSEndpoint
  ✔ testFullURLKeepsItsPath
  ✔ testEmptyOrBrokenAddressIsRejected
  ✔ testMicrosoft365IsDetected
  ✔ testSignInWithBadAddressFailsWithReadableError
  ✔ testSignInToMicrosoft365IsRefusedBeforeSendingPassword
  ✔ testAIServerURLDefaultsToHTTPS
  ✔ testSignatureIsAddedOnceAndCanBeTurnedOff
SecurityAndAITests
  ✔ testBothSidesDeriveTheSameKeyAndCanRead
  ✔ testOutsiderCannotDecrypt
  ✔ testTamperedMessageIsRejected
  ✔ testBadPublicKeyIsRejected
  ✔ testEnvelopeSurvivesTheEmailBody
  ✔ testOnlyExactChatSubjectCounts
  ✔ testSafetyEmojisMatchOnBothPhones
  ✔ testRememberAndEmailTagsAreHiddenFromUser
  ✔ testHalfStreamedTagIsHidden
  ✔ testPlaceholderPriorityRules
  ✔ testHTMLToPlainTextDropsScriptsAndDecodesEntities
  ✔ testSnippetIsSingleLineAndShort
```
</details>

## Тесты ловят поломку (проверка на мутанте)

В копии проекта правило отсева рассылок `TriageStore.ruleDuty` заменено на `return nil`:

```
✘ testNewsletterGoesToHandledNotDashboard : XCTAssertNil failed: "later"
✘ testNewsletterIsDecidedWithoutAI        : XCTAssertEqual failed: ("nil") is not equal to ("Optional(AppModule.Duty.nothing)")
✘ testRussianUnsubscribeWordIsDetected    : XCTAssertEqual failed: ("nil") is not equal to ("Optional(AppModule.Duty.nothing)")
Executed 15 tests, with 4 failures (3 теста, у одного две проверки)
```

## Поиск секретов

```
grep -rniE "sk-[a-z0-9]{20}|password *= *\"[^\"]+\"" . --include='*.swift' --include='*.php'
(нет совпадений)
```

В `PrivateServer/Config.php` только заглушки: `change-me`, `sk-your-key-here`.

## Ручная приёмка

Чек-лист: [docs/acceptance.md](../docs/acceptance.md#ручная-приёмка).
Пункты M1, M2 и S1 проверены. Пункты с реальным ящиком Exchange автор отмечает перед защитой.
