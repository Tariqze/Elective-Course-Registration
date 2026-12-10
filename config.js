// إعداد الاتصال بقاعدة البيانات (Supabase) — Database connection settings
//
// اتركه فارغًا لتشغيل التطبيق محليًا في المتصفح فقط (للتجربة، لا تُشارك البيانات بين الأجهزة).
// Leave empty to run local-only demo mode (data stays in each browser, not shared).
//
// املأ القيمتين من: Supabase → Project Settings → API
//   supabaseUrl : Project URL        مثل https://abcdxyz.supabase.co
//   supabaseKey : anon / publishable key (المفتاح العام)  — لا تضع service_role أبدًا!
// المفتاح العام آمن للنشر: الجداول مغلقة والوصول عبر دوال تتحقق من الدخول (انظر supabase/schema.sql).
window.APP_CONFIG = {
  supabaseUrl: 'https://ddcpzksamupuruxxghwr.supabase.co',
  supabaseKey: 'sb_publishable_nos6P_cyXL7nrNEfSS9xfw_gjpPauJG'
};
