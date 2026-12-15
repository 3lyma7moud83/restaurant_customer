# Customer Release — Final Handoff

**NOT READY FOR RELEASE.** بُني المرشح المحلي ونجح تشغيله الجزئي على محاكي معزول؛ ما زال اختبار الهاتف وFCM الحقيقي وأمان التوقيع وقناة النشر غير مثبتة.

- APK: `D:\delivery\restaurant_customer\build\customer_release_candidate_versionfix_20261124\customer-release-2.0.1-1-versionfix.apk`
- SHA-256: `d7e81e0983f27082a2d1ccf733249a0990f6f946f539a643941242bcbada0ba4`
- الحزمة `com.deliverymat3mk.customer`؛ versionName `2.0.1`؛ versionCode `1`؛ توقيع V2 صالح ومطابق لشهادة النسخة المثبتة على الهاتف.
- **PASS:** Android/Web build وFlutter Analyze؛ 4/4 اختبارات الإصدار بعد إصلاح fixture، و23 اختبارًا مرتبطًا نجح في الجولة الأولى؛ فحص أسرار محدود، وSmoke جزئي على محاكي Android 13 بلا شبكة مع إثبات عرض `v2.0.1`.
- **BLOCKED:** التثبيت على الهاتف لأن Android قد يحذف code cache تلقائيًا عند الترقية بينما يمنع الطلب حذف Cache؛ FCM الحقيقي وحساب الاختبار والوظائف المتصلة؛ توافق versionCode مع قناة النشر غير المعروفة.
- **FAIL / BLOCKED:** صلاحيات NTFS الواسعة لملفات التوقيع؛ [الإجراء الإداري المقيد والأدلة](build/physical_fcm_production_audit/signing_security_evidence_20261124.md). ظهر ANR لـSystemUI على المحاكي وتعافى؛ لم يظهر crash أو ANR لـCustomer في الفحص.
- Web: `D:\delivery\restaurant_customer\build\physical_fcm_production_audit\web-release-versionfix-20261124`؛ بصمات APK وWeb في مجلد المرشح. لم يُنفذ SQL أو Deploy أو تغيير Production أو استبدال تطبيق الهاتف.

التفاصيل: `D:\delivery\restaurant_customer\build\physical_fcm_production_audit\REPORT.md`.
