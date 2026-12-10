# تسجيل المقررات الاختيارية · Elective Course Registration

تطبيق ويب (ملف HTML واحد + قاعدة بيانات Supabase) لتسجيل الطلاب في المقررات الاختيارية للسنتين الثالثة والسادسة، بواجهة عربية/إنجليزية.

- المدير: يضيف المقررات (الشطر، المقاعد، المفاضلة) والطلاب (يدويًا أو من Excel/CSV)، ويفتح التسجيل، ثم يضغط «تشغيل الفرز» ويصدّر Excel بالمفروزين.
- الطالب: يدخل برقمه الجامعي، ويرتّب رغباته من الأفضل إلى الأقل، ويرى نتيجته فقط بعد أن ينشرها المدير.
- الفرز: قبول مؤجَّل (Deferred Acceptance)، كل شطر وكل مقرر على حدة، ولا يبدأ إلا بأمرك.

> **للنموذج التجريبي فقط.** عند الانتقال للنظام الفعلي يلزم: الدخول الموحد (SSO/نفاذ)، سياسات الخصوصية، نسخ احتياطي منتظم، وسجل تدقيق غير قابل للتعديل.

## الإعداد (مرة واحدة، حوالي 10 دقائق)

### 1) إنشاء مشروع Supabase
1. ادخل إلى <https://supabase.com> وأنشئ حسابًا (يمكنك الدخول بحساب GitHub).
2. **New project** ← اختر اسمًا (مثل `elective-registration`) وكلمة مرور لقاعدة البيانات (احفظها) والمنطقة الأقرب لك ← **Create**. انتظر دقيقة حتى يجهز.

### 2) إنشاء الجداول والدوال
1. من القائمة اليسرى افتح **SQL Editor** ← **New query**.
2. افتح الملف [`supabase/schema.sql`](supabase/schema.sql) وانسخ كل محتواه والصقه، ثم اضغط **Run**. يجب أن تظهر «Success».

### 3) تعيين كلمة مرور المدير (خطوة مهمة)
في استعلام جديد نفّذ هذا السطر بعد تغيير الكلمة إلى كلمة قوية خاصة بك (8 أحرف على الأقل):

```sql
select app_set_admin_password('ضع-هنا-كلمة-مرور-قوية-خاصة-بك');
```

اسم المستخدم للمدير هو `admin`. الكلمة تُحفظ مجزّأة (bcrypt) ولا تظهر في أي ملف.

### 4) ربط التطبيق بالقاعدة
1. في Supabase: **Project Settings** ← **API** (أو **API Keys**).
2. انسخ **Project URL**، وانسخ المفتاح العام **anon / publishable key**.
   لا تنسخ أبدًا مفتاح `service_role` أو `secret`.
3. على GitHub افتح الملف `config.js` ← أيقونة القلم ← ضع القيمتين ← **Commit changes**:

```js
window.APP_CONFIG = {
  supabaseUrl: 'https://xxxxxxxx.supabase.co',
  supabaseKey: 'eyJ… أو sb_publishable_…'
};
```

المفتاح العام آمن للنشر: الجداول مغلقة بالكامل أمام المتصفح، وكل عملية تمر عبر دوال تتحقق من الدخول.

### 5) النشر على Netlify
اربط هذا المستودع في Netlify (Add new site ← Import an existing project ← GitHub). اترك Build command فارغًا وPublish directory على `.`. كل تعديل في GitHub ينشر تلقائيًا.

## الاستخدام
1. ادخل باسم `admin` وكلمة المرور التي عيّنتها.
2. **المقررات**: أضف مقررات كل سنة. **الطلاب**: أضفهم أو استوردهم. إن وُجد في الملف عمود «رقم الجوال» صار كلمة المرور الأولية للطالب (وإلا تُولَّد كلمة عشوائية)، ويمكنك تصدير بيانات الدخول من «تصدير بيانات الدخول». اجعل عمود الجوال «نص» في Excel كي لا يُحذف الصفر الأول.
3. من «لوحة المتابعة» فعّل **فتح التسجيل للطلاب**.
4. بعد انتهاء المدة أغلق التسجيل ← «الفرز والنتائج» ← **تشغيل الفرز** ← راجع النتائج ← **تصدير Excel**.
5. فعّل **إظهار النتائج للطلاب** حين تريد إعلانها.

يمكنك تجربة كل شيء ببيانات وهمية من «الإعدادات ← تحميل بيانات تجريبية» (كلمة مرور الطلاب `1234`) ثم تحذفها بـ«حذف كل البيانات». لا تُدخل بيانات طلاب حقيقية قبل تغيير كلمة مرور المدير وفهم قيود النموذج التجريبي.

## الأمان في هذا النموذج
- لا يستطيع المتصفح قراءة الجداول مباشرة (RLS مفعّل بلا سياسات)، فقط دوال `app_*` المحددة.
- يرى الطالب بياناته وبيانات مقررات سنته ونتيجته فقط (بعد النشر)، ولا يرى أي طالب آخر.
- تُفحص صلاحية الطالب (مصرّح/غير مصرّح)، وإغلاق التسجيل، وقواعد الترتيب في الخادم لا في المتصفح، ووقت التقديم من ساعة الخادم.
- كلمات المرور مجزّأة بـ bcrypt، وبعد 5 محاولات خاطئة يُقفل الحساب 30 ثانية.
- **قيد معروف:** كلمات المرور الأولية للطلاب تُحفظ نصًّا واضحًا ليتمكن المدير من تصديرها وتوزيعها، وتُمسح حين يغيّر الطالب كلمته.

## وضع التجربة المحلي
إن تركت `config.js` فارغًا يعمل التطبيق بلا قاعدة بيانات: تُحفظ البيانات في متصفح الجهاز فقط ولا تُشارك بين الأجهزة، وتُنشأ كلمة مرور المدير من زر «إعداد حساب المدير». مناسب للعرض فقط.

---

# English summary

Single-file bilingual (Arabic/English) web app for registering students in elective courses (years 3 and 6), backed by Supabase.

**Setup:** create a Supabase project → run [`supabase/schema.sql`](supabase/schema.sql) in the SQL Editor → run `select app_set_admin_password('<your strong password>');` once → put the Project URL and the **anon/publishable** key (never the service_role key) into [`config.js`](config.js) → deploy the repo on Netlify (no build command, publish directory `.`).

**Security model:** tables are fully closed to the browser (RLS on, no policies); all access goes through `app_*` RPC functions that validate a server-side session token. Students only ever receive their own record, their year's courses and their own result (after publishing); eligibility, open/closed state and ranking rules are enforced server-side; bcrypt hashes; 30-second lockout after 5 failures.

**Prototype only:** for production add SSO, privacy policies, backups and an immutable audit log. Initial student passwords are stored in clear text so the admin can export them; they are wiped when the student changes the password.

Leaving `config.js` empty runs a local-only demo mode (data stays in the browser).
