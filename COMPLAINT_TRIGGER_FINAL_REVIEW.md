# مراجعة Trigger إشعارات شكاوى العملاء — 2026-10-30

## النطاق والنتيجة

Migration المراجعة: [`supabase/migrations/20261030093440_fix_complaints_manager_notification_fields.sql`](supabase/migrations/20261030093440_fix_complaints_manager_notification_fields.sql). **لم تُطبّق على Production**. تم فحص catalog الحي باستعلامات قراءة فقط؛ حُفظت تعريفات الدوال والـ triggers وسياسات RLS ذات الصلة في [`supabase/tests/fixtures/live_complaint_schema_20261030.json`](supabase/tests/fixtures/live_complaint_schema_20261030.json). الاختبار يستخدم PGlite داخل الذاكرة ومعرّفات مصطنعة فقط، ولا يتصل بـ Supabase.

| البند | الحالة | الدليل |
| --- | --- | --- |
| مراجعة Trigger | PASS محليًا | إعادة إنتاج SQLSTATE `42703` بالدالة الحية القديمة، ثم نجاح إدراج الشكوى بعد Migration |
| مراجعة `create_manager_notification` | PASS | التوقيع الفعلي `uuid,text,text,text,jsonb`، وترتيب الاستدعاء صحيح؛ `SECURITY DEFINER` و`search_path=''` محفوظان |
| مراجعة RLS | PASS محليًا | اختبار سياسات الإنتاج المنسوخة: إدراج/قراءة العميل لنفسه، منع غيره والمجهول، ومنع إدراج إشعار المدير مباشرة |
| معالجة `order_id` | PASS محليًا | غياب العمود، UUID صحيحة، نص فارغ أو غير صالح؛ الأخيرتان تصبحان `NULL` دون إسقاط الشكوى |
| حفظ الشكوى محليًا | PASS | إدراج وحفظ سجل واحد في `complaints` بعد الإصلاح |
| إرسال الإشعار المعزول | PASS | إشعار واحد لكل واحد من مديري المطعم الصحيحين، ولا إشعار لمدير مطعم آخر |
| توافق `restaurant_complaints` | PASS محليًا | إدراج مع UUID، تحديث الحالة، عدم إصدار إشعار عند تحديث غير مؤثر أو حالة لم تتغير |
| اختبارات PostgreSQL | PASS | `npm run test:complaint-trigger`، 17 حالة في PGlite، وتنفيذ Migration مرتين |
| حماية Production | PASS | استعلامات catalog قراءة فقط؛ لا إدراج/تحديث/حذف ولا تشغيل Migration أو Trigger على Production |
| Production E2E / FCM | BLOCKED | لا توجد بيئة QA معزولة؛ تشغيل شكوى على الإنتاج قد يصدر إشعارات فعلية |

## السبب الجذري وتعريف الدالة قبل وبعد

`public.complaints` يحتوي `id uuid`, `user_id uuid`, `customer_name text`, `customer_phone text`, `restaurant_id uuid`, `complaint_title text`, `complaint_message text`, `status text`، **ولا يحتوي** `title`, `message`, `order_id`. بالمقابل `public.restaurant_complaints` يحتوي `id uuid`, `restaurant_id uuid`, `order_id uuid`, `title text`, `message text`, `status text`. الدالة نفسها مرتبطة بالجدولين. الدالة الحية قبل الإصلاح موجودة حرفيًا في fixture، وكانت تقرأ `NEW.title`, `NEW.message`, `NEW.order_id` مباشرة؛ أول إدراج في `complaints` يفشل بـ `42703` ويتراجع إدراج الشكوى. حتى تغيير `title/message` وحدهما لا يكفي لأن `order_id` غير موجود كذلك.

تعريف الدالة قبل الإصلاح: `public.notify_manager_customer_complaint() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''`. مقاطع القراءة المعطوبة:

```sql
new.title is not distinct from old.title
new.message is not distinct from old.message
btrim(new.message)
jsonb_build_object('order_id', new.order_id)
```

تعريفها بعد الإصلاح في Migration يحافظ على التوقيع والمالك والصلاحيات و`SECURITY DEFINER` و`search_path=''`، ويستخدم:

```sql
v_new jsonb := to_jsonb(new);
-- OLD يُقرأ في فرع UPDATE فقط.
v_old := to_jsonb(old);
coalesce(v_new->>'title', v_new->>'complaint_title')
coalesce(v_new->>'message', v_new->>'complaint_message')
v_order_id_text := nullif(btrim(v_new->>'order_id'), '');
if v_order_id_text is not null
   and pg_catalog.pg_input_is_valid(v_order_id_text, 'uuid') then
  v_order_id := v_order_id_text::uuid;
end if;
```

تظل أنواع الإشعار `customer_complaint` و`customer_complaint_updated`، والمفاتيح `complaint_id`, `order_id`, `restaurant_id`, `screen`، ونصوص العنوان/الجسم، واختيار المستلمين كما كانت. يتم `SELECT DISTINCT m.user_id` من `public.managers` المرتبطين بـ `NEW.restaurant_id` وبملف مدير نشط في `public.profiles`. المقارنة على UPDATE ترجع بلا إشعار عندما لا تتغير الحالة أو العنوان أو النص. لا توجد إضافات Schema أو Grants أو تعديلات RLS أو triggers في Migration.

## Triggers والتبعيات والصلاحيات

- `complaints`: `trg_complaints_manager_customer_complaint` بعد INSERT، و`trg_admin_notify_complaint_insert_v2` بعد INSERT، و`complaints_set_updated_at` قبل UPDATE. لا يوجد manager trigger على UPDATE لهذا الجدول.
- `restaurant_complaints`: `trg_restaurant_complaints_notify_manager` بعد INSERT، و`trg_restaurant_complaints_notify_manager_update` بعد UPDATE للأعمدة `status,title,message`، إضافة إلى admin notification/history/updated_at triggers. لم تتغير أي binding.
- `manager_notifications`: الإدراج يشغل `trg_manager_notifications_enqueue_fcm` لاحقًا في الإنتاج. الاختبار المعزول يتحقق من صف الإشعار فقط؛ لا يشغل FCM أو Queue.
- `public.create_manager_notification(uuid,text,text,text,jsonb DEFAULT '{}') RETURNS uuid`: يتحقق من وجود المدير ثم يدرج الإشعار. لم تُعدّل هذه الدالة. تستخدمها أيضًا دوال إشعارات الاشتراك والنظام والطلبات والموظفين والدفع ورسائل الدعم؛ لم تُعدل هذه المسارات. لا يوجد caller SQL مباشر للدالة trigger سوى bindings المذكورة.
- الدالتان `notify_manager_customer_complaint()` و`create_manager_notification(...)` مملوكتان لـ `postgres`؛ ACL الحي لكل منهما `postgres=X/postgres`, `service_role=X/postgres` فقط. اختبار التنفيذ مرتين أكد بقاء منع `authenticated` وإتاحة `service_role`. لا تضيف Migration صلاحية EXECUTE.
- RLS مفعل على `complaints`, `restaurant_complaints`, `manager_notifications`. سياسات `complaints` الحية تقيد INSERT/SELECT للعميل بـ `user_id=auth.uid()` وتسمح للإدارة وفق `is_admin_user()`؛ سياسات `manager_notifications` تسمح SELECT/UPDATE/DELETE للمدير النشط لنفسه فقط، ولا تسمح INSERT مباشرًا. نسخ الاختبار تعابير السياسات الحية حرفيًا. سياسات `restaurant_complaints` لم تتغير، ولم تُحاكَ كلها؛ اختبار توافقها خاص بسلوك الدالة/trigger.

تاريخ التنفيذ المرتبط: `restaurant_manager/supabase/migrations/20260910114241_restore_manager_notifications.sql` أنشأ مسار الإشعارات؛ `20260926201500_harden_manager_fcm_dispatch.sql` و`20260930160640_manager_notifications_messages_staff_audit_fix.sql` و`20261008183424_harden_manager_notification_recipients.sql` عدلت الدالة أو المستلمين؛ `restaurant_customer/supabase/migrations/20260919120000_notification_audit_repair.sql` يعرف دالة إنشاء إشعار المدير. التعريفات الحية الملتقطة، لا ملفات التاريخ، هي مرجع الاختبار.

## الاختبار المعزول وحدوده

تشغيل: `cd supabase/tests && npm ci && npm run test:complaint-trigger`. اختُبرت نسخة الدالة الحية قبل التعديل، ثم ملف Migration نفسه مرتين. الحالات الـ17 تشمل: خطأ `NEW.title` الأصلي؛ INSERT عميل بـ `complaint_title/complaint_message` دون `order_id`؛ مستلمَين صحيحَين بلا تكرار أو تسرب لمطعم آخر؛ RLS للعميل/المجهول؛ عزل قراءة المدير ومنع INSERT أو استدعاء الدالة المميزة؛ INSERT/UPDATE/no-op لـ `restaurant_complaints`؛ قيم `order_id` الصحيحة والفارغة والفاسدة في جدول اصطناعي ذي عمود نصي. جدول الإنتاج `restaurant_complaints.order_id` من نوع UUID، لذا لا يمكن أن يخزن نصًا فاسدًا؛ الجدول الاصطناعي يختبر دفاع الدالة فقط. تم تمثيل admin notification downstream محليًا دون إرسال إشعار، ولم يُختبر FCM/Queue/Retry الفعلي أو جميع سياسات `restaurant_complaints` أو تشغيل الإنتاج.

## الأثر والمخاطر وخطوات التطبيق مستقبلًا

لا يمس التغيير الطلبات أو الدفع أو إشعارات الكاشير أو منطق FCM/Queue/Retry أو دوال إشعارات المدير الأخرى. لكنه يغيّر دالة مشتركة بين جدولي الشكاوى؛ لذلك يبقى اختبار staging ثم E2E مصرح به مطلوبًا قبل إثبات السلوك في Production. استعلام قراءة فقط في 2026-10-30 أكد أن Production يستخدم PostgreSQL `17.6` وأن `pg_catalog.pg_input_is_valid(text,text)` موجودة.

بعد موافقة صريحة ومستقلة على التطبيق: راجع SQL ونسخة تعريف الدالة/ACL الحالية مجددًا لاحتمال الانجراف، شغّل الاختبار على staging مع Schema مماثل، طبّق Migration عبر مسار نشر معتمد، ثم استخدم شكوى QA واحدة معزولة ومصرح بها للتحقق من حفظ الصف وإشعار المدير وFCM/Queue. لا تنفذ تجربة على Production دون عزل إشعاراتها. إن لزم التراجع، استعد تعريف الدالة السابق فقط بعد تقييم أثر عودة خطأ `complaints`؛ تجنب حذف سجلات أو triggers.
