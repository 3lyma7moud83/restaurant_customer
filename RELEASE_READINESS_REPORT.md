# Customer Release Readiness Report

**PASS — PRODUCTION RELEASE READY — DEPLOYMENT NOT PERFORMED**

Evidence directory: D:\delivery\security_audit\customer-release-20261212T172350749Z

## Environment and repair

The primary wrapper reported waiting for the Flutter startup lock. Both the direct cached snapshot and the wrapper subsequently returned Flutter 3.47.2 / Dart 3.13.2 (exit 0). Serial execution restored reliable startup without clearing the cache, changing SDK versions, or terminating user processes. The historical lock owner was not captured. Absolute wrapper paths avoided the repository flutter.js lookup reported by doctor.
The alternate SDK had an unborn Git branch and lacked the Flutter tool snapshot. All validation used the primary SDK.
Offline resolution initially exited 69 because flutter_lints was absent. The first test command using stale package metadata failed to compile due to missing cached dependencies. Online pub get with --enforce-lockfile restored the exact dependencies. A subsequent offline locked resolution exited 0.
Flutter doctor -v exited 0 and found Chrome. It also reported unaccepted Android licenses and an incomplete Visual Studio installation. The release target validated here is Web.

## Changes and Windows atomic replacement

The concurrency test associates exit waiters with successfully spawned isolates and closes ports even when the exit wait fails. It preserves the temp directory if termination cannot be confirmed. Assertions and production queue storage were preserved.
The Windows reproduction count is 20/20 successful consecutive repeats. Logs record each execution. Historical teardown errno 32 is distinct from the generic MoveFileExW replacement error, whose historical native code was never captured.

## Execution results

The Windows Chrome runner returned HTTP 404 for its CanvasKit requests despite the pinned assets being present. The local Chrome debugging session supplied the two unmodified SDK files and reloaded the test frame, after which all three IndexedDB tests passed. See chrome-local-resource-diagnostics.log and chrome-local-canvaskit.mjs. An isolated copy of the matching Flutter tool source also passed 3/3 after changing the CanvasKit HTTP handler to use the URI path directly. The Windows filesystem conversion had replaced URL slashes before the handler checked its prefix. The installed SDK was preserved.

Flutter commands used C:/src/flutter-sdk/bin/flutter.bat. Commands in validate.ps1 include --no-version-check. Full output is stored as named logs in the audit directory.

| Check | Arguments | Exit | Elapsed ms |
|---|---|---:|---:|
| serial-version | --version | 0 | 2185 |
| doctor | doctor -v | 0 | 65268 |
| offline | pub get --offline --enforce-lockfile | 69 | 2560 |
| isolated | test test/error_queue_store_concurrency_test.dart --no-pub --reporter expanded | 1 | 59565 |
| online-locked |  | 0 |  |
| offline-verification | pub get --offline --enforce-lockfile | 0 | 9927 |
| isolated-repaired | test test/error_queue_store_concurrency_test.dart --no-pub --reporter expanded | 0 | 21921 |
| repeat-01 | test test/error_queue_store_concurrency_test.dart --no-pub --reporter expanded | 0 | 16899 |
| repeat-02 | test test/error_queue_store_concurrency_test.dart --no-pub --reporter expanded | 0 | 16009 |
| version-outside-project |  | 0 |  |
| repeat-03 | test test/error_queue_store_concurrency_test.dart --no-pub --reporter expanded | 0 | 16179 |
| repeat-04 | test test/error_queue_store_concurrency_test.dart --no-pub --reporter expanded | 0 | 16848 |
| repeat-05 | test test/error_queue_store_concurrency_test.dart --no-pub --reporter expanded | 0 | 15590 |
| repeat-06 | test test/error_queue_store_concurrency_test.dart --no-pub --reporter expanded | 0 | 15363 |
| repeat-07 | test test/error_queue_store_concurrency_test.dart --no-pub --reporter expanded | 0 | 14956 |
| repeat-08 | test test/error_queue_store_concurrency_test.dart --no-pub --reporter expanded | 0 | 15765 |
| repeat-09 | test test/error_queue_store_concurrency_test.dart --no-pub --reporter expanded | 0 | 14924 |
| repeat-10 | test test/error_queue_store_concurrency_test.dart --no-pub --reporter expanded | 0 | 15651 |
| repeat-11 | test test/error_queue_store_concurrency_test.dart --no-pub --reporter expanded | 0 | 14809 |
| repeat-12 | test test/error_queue_store_concurrency_test.dart --no-pub --reporter expanded | 0 | 15060 |
| repeat-13 | test test/error_queue_store_concurrency_test.dart --no-pub --reporter expanded | 0 | 14362 |
| repeat-14 | test test/error_queue_store_concurrency_test.dart --no-pub --reporter expanded | 0 | 15170 |
| repeat-15 | test test/error_queue_store_concurrency_test.dart --no-pub --reporter expanded | 0 | 14939 |
| repeat-16 | test test/error_queue_store_concurrency_test.dart --no-pub --reporter expanded | 0 | 15981 |
| repeat-17 | test test/error_queue_store_concurrency_test.dart --no-pub --reporter expanded | 0 | 15425 |
| repeat-18 | test test/error_queue_store_concurrency_test.dart --no-pub --reporter expanded | 0 | 15322 |
| repeat-19 | test test/error_queue_store_concurrency_test.dart --no-pub --reporter expanded | 0 | 15304 |
| repeat-20 | test test/error_queue_store_concurrency_test.dart --no-pub --reporter expanded | 0 | 16234 |
| queue | test --no-pub --reporter expanded test/atomic_error_queue_domain_test.dart test/atomic_error_queue_test.dart test/error_queue_multi_writer_test.dart test/error_queue_reliability_test.dart test/error_queue_store_concurrency_test.dart test/error_queue_store_web_test.dart test/error_log_redaction_test.dart test/system_error_reporting_test.dart test/notification_token_redaction_test.dart | 0 | 37957 |
| queue-chrome | test --no-pub --platform chrome --reporter expanded test/error_queue_store_web_test.dart | 0 | 218574 |
| full | test --no-pub --reporter expanded | 0 | 77056 |
| queue-chrome | isolated Flutter tool source test --no-pub --platform chrome --reporter expanded test/error_queue_store_web_test.dart | 0 | 101621 |
| analyze | analyze --no-pub | 0 | 58678 |
| web-build | build web --release --pwa-strategy=none --no-pub --output=D:\delivery\security_audit\customer-release-20261212T172350749Z/web-release | 0 | 157468 |
| web-artifact | powershell -File web-artifact-audit.ps1 | 0 | 2848 |

**isolated-repaired**

~~~text
00:04 +2: separate isolates retain every committed transaction
00:06 +3: acknowledgment racing an insertion preserves the new record
00:06 +4: failed transaction does not replace previously committed state
00:06 +5: All tests passed!
~~~

**queue**

~~~text
00:21 +57 ~3: D:/delivery/restaurant_customer/test/atomic_error_queue_test.dart: stale acknowledgment cannot erase an id reused after history expires
00:21 +58 ~3: D:/delivery/restaurant_customer/test/atomic_error_queue_test.dart: stale acknowledgment cannot erase an id reused after history expires
00:21 +59 ~3: D:/delivery/restaurant_customer/test/atomic_error_queue_test.dart: stale acknowledgment cannot erase an id reused after history expires
00:27 +60 ~3: All tests passed!
~~~

**queue-chrome**

~~~text
00:00 +0: IndexedDB serializes concurrent independent writers
00:00 +1: IndexedDB acknowledgment cannot remove a concurrent insertion
00:00 +2: IndexedDB callback failure preserves the committed state
00:00 +3: All tests passed!
~~~

**full**

~~~text
01:07 +283 ~3: D:/delivery/restaurant_customer/test/visual_theme_components_test.dart: actual CustomerApp theme persists through pages without data reload
01:07 +284 ~3: D:/delivery/restaurant_customer/test/visual_theme_components_test.dart: route intents have distinct bounded durations
01:07 +285 ~3: D:/delivery/restaurant_customer/test/visual_theme_components_test.dart: (tearDownAll)
01:07 +285 ~3: All tests passed!
~~~

**analyze**

~~~text
Analyzing restaurant_customer...                                
No issues found! (ran in 54.6s)
~~~

**web-build**

~~~text
Font asset "CupertinoIcons.ttf" was tree-shaken, reducing it from 257628 to 2780 bytes (98.9% reduction). Tree-shaking can be disabled by providing the --no-tree-shake-icons flag when building your app.
Font asset "MaterialIcons-Regular.otf" was tree-shaken, reducing it from 1645184 to 22624 bytes (98.6% reduction). Tree-shaking can be disabled by providing the --no-tree-shake-icons flag when building your app.
Compiling lib\main.dart for the Web...                            ١٥٥٫٤s
√ Built ..\security_audit\customer-release-20261212T172350749Z\web-release
~~~

## Stage results

- A PASS - resumed saved inventory and baseline hashes.
- B PASS - primary Flutter, Dart, doctor and offline locked dependencies.
- C PASS - isolate lifecycle reviewed and cleanup failure paths corrected.
- D PASS - isolated test and 20/20 consecutive runs.
- E PASS - Windows Queue and Chrome IndexedDB.
- F PASS - both historical Windows errors did not recur in the isolated run, 20 repeats, queue suite or full suite. No production queue change.
- G PASS - full suite, analyze and static checks.
- H PASS - release build and artifact audit.
- I PASS - compare original index, working files, inventories and whitespace checks.

## Static checks and Git safety

The Dart formatting check returned 0. The splash suite passed 15/15 and service-worker JavaScript syntax validation returned 0.
Git audit passed: True. Index matched: True. Untracked inventory matched: True. Unstaged/staged diff checks: 0/0.
Initial and final status, diff summaries, inventories, and hashes are in the audit directory. Task changes are the concurrency test and this report. Generated Web artifacts are under the audit directory.

## Release scope

No database changes, deployments, live FCM, Production writes, uploads, or device installs were performed. Physical and Production E2E were outside local release validation.

## Outstanding checks

Required checks without a passing result: none. Consecutive repeats: 20/20.
