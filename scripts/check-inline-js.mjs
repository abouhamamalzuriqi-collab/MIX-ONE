import { readFileSync } from 'node:fs';
import { Script } from 'node:vm';

const html = readFileSync(new URL('../index.html', import.meta.url), 'utf8');
const scriptPattern = /<script\b([^>]*)>([\s\S]*?)<\/script>/gi;
let count = 0;
let match;

while ((match = scriptPattern.exec(html)) !== null) {
  const attributes = match[1].trim();
  if (/\bsrc\s*=/.test(attributes)) continue;

  count += 1;
  try {
    new Script(match[2], { filename: 'index.html:inline-script-' + count });
  } catch (error) {
    console.error('JavaScript syntax error in inline script #' + count + ':');
    console.error(error.message);
    process.exitCode = 1;
  }
}

// Static customer-auth and checkout contract checks. These catch accidental
// regressions in the customer username/password flow without touching production.
function requireCondition(condition, description) {
  if (!condition) {
    console.error('Customer flow contract failed: ' + description);
    process.exitCode = 1;
  }
}

// Classifieds production build: validate its own contracts instead of the legacy storefront.
if (html.includes('name="mixone-platform" content="classifieds"')) {
  const firebaseConfig = JSON.parse(readFileSync(new URL('../firebase.json', import.meta.url), 'utf8'));
  const hostingHeaders = firebaseConfig.hosting?.headers?.flatMap(rule => rule.headers || []) || [];
  const headerValue = name => hostingHeaders.find(header => header.key.toLowerCase() === name.toLowerCase())?.value || '';
  requireCondition(headerValue('X-Content-Type-Options') === 'nosniff', 'hosting must prevent MIME type sniffing');
  requireCondition(headerValue('X-Frame-Options') === 'DENY', 'hosting must prevent framing and basic clickjacking');
  requireCondition(headerValue('Referrer-Policy') === 'strict-origin-when-cross-origin', 'hosting must limit cross-origin referrer leakage');
  requireCondition(headerValue('Permissions-Policy') === 'camera=(), microphone=(), geolocation=()', 'unused sensitive browser capabilities must be disabled');
  const databaseWorkflow = readFileSync(new URL('../.github/workflows/supabase-db-tests.yml', import.meta.url), 'utf8');
  requireCondition(/cancel-in-progress:\s*false/.test(databaseWorkflow), 'new pushes must not cancel an in-progress database verification run');
  requireCondition(html.includes('policyVersion') && html.includes('policyAcceptedAt'), 'current privacy/terms consent version and timestamp must be enforced');
  requireCondition(html.includes('function requireDemoLogin') && html.includes('function requireSellerRole'), 'login and seller capability gates must exist');
  requireCondition(html.includes('function inspectDemoAdText') && html.includes('normalizeModerationText'), 'listing title and description must pass the prohibited-content text gate');
  requireCondition(html.includes('function isDemoAdTextAllowed(ad)') && html.includes('filter(isDemoAdTextAllowed)'), 'unsafe demo listings must be excluded from every catalogue render, including seed and locally stored ads');
  const moderationStart = html.indexOf('function normalizeModerationText(value){');
  const moderationEnd = html.indexOf('function validateDemoAdFields(', moderationStart);
  const moderationSource = moderationStart >= 0 && moderationEnd > moderationStart
    ? html.slice(moderationStart, moderationEnd)
    : '';
  requireCondition(!!moderationSource && moderationSource.includes('function inspectDemoAdText'), 'moderation normalizer and text gate source must be extractable for tests');
  let moderationContext = null;
  if (moderationSource) {
    moderationContext = {};
    new Script(moderationSource + '\nthis.inspectDemoAdText = inspectDemoAdText; this.normalizeModerationText = normalizeModerationText;',
      { filename: 'classified-ad-moderation.js' }).runInNewContext(moderationContext);
    const inspect = moderationContext.inspectDemoAdText;
    let blocked = false;
    try { inspect('مُخَدِّرات', ''); } catch { blocked = true; }
    requireCondition(blocked, 'Arabic diacritics must not bypass the prohibited-goods text gate');
    blocked = false;
    try { inspect('م خ د ر ا ت', ''); } catch { blocked = true; }
    requireCondition(blocked, 'spaces inserted between Arabic letters must not bypass the prohibited-goods text gate');
    blocked = false;
    try { inspect('مخ\u200Bدرات للبيع', ''); } catch { blocked = true; }
    requireCondition(blocked, 'zero-width and directional formatting characters must not bypass the prohibited-goods text gate');
    blocked = false;
    try { inspect('إعلان شرموطة', ''); } catch { blocked = true; }
    requireCondition(blocked, 'explicit obscene insults must be rejected');
    for (const [title,description,label] of [
      ['بيع سجائر','منتج متاح',''],
      ['مشروب','كحولي للبيع',''],
      ['بيع فيب','جهاز إلكتروني',''],
      ['حيوان محمي للبيع','تفاصيل التواصل',''],
      ['آثار مسروقة','قطعة أثرية',''],
      ['اختراق حسابات','خدمة رقمية',''],
      ['بيع بيانات مسروقة','قائمة حسابات',''],
      ['ابتزاز إلكتروني','خدمة','']
    ]) {
      let rejected = false;
      try { inspect(title, description, label); } catch { rejected = true; }
      requireCondition(rejected, 'high-confidence prohibited category must be rejected: ' + title);
    }
    for (const [title,description] of [
      ['كحولية',''],
      ['كحولي',''],
      ['م ش ر و ب ا ت ك ح و ل ي ه',''],
      ['مشروبات كحولية',''],
    ]) {
      let rejected = false;
      try { inspect(title, description); } catch { rejected = true; }
      requireCondition(rejected, 'normalized Arabic alcohol variants must be rejected: ' + title);
    }
    blocked = false;
    try { inspect('معلومات عامة', 'تاريخ الكحوليات النباتية واستخداماتها'); } catch { blocked = true; }
    requireCondition(!blocked, 'safe longer words must not be rejected by partial prohibited-word matches');
    blocked = false;
    try { inspect('منتج معروض', 'وصف عادي', 'مخدرات'); } catch { blocked = true; }
    requireCondition(blocked, 'prohibited category or seller-provided label text must be rejected');
    blocked = false;
    try { inspect('منتج منزلي', 'وصف عادي', 'أثاث ومنزل'); } catch { blocked = true; }
    requireCondition(!blocked, 'safe category labels must pass moderation');
    blocked = false;
    try { inspect('أثاث غرفة نوم', 'سرير ومخدة بحالة ممتازة'); } catch { blocked = true; }
    requireCondition(!blocked, 'ordinary home and bedding listings must remain publishable');
    blocked = false;
    try { inspect('مخدة نوم مريحة', 'مخدة منزلية بحالة جيدة'); } catch { blocked = true; }
    requireCondition(!blocked, 'innocent words that resemble a prohibited term must not be blocked by substring matching');
    blocked = false;
    try { inspect('هاتف ذكي مستعمل', 'بحالة جيدة ويعمل بصورة ممتازة'); } catch { blocked = true; }
    requireCondition(!blocked, 'ordinary product titles and descriptions must pass the text gate');
    requireCondition(moderationContext.normalizeModerationText('أإآىة') === 'ااايه', 'Arabic letter variants must normalize consistently');
    requireCondition(moderationContext.normalizeModerationText('مخ\u200Bدرات') === 'مخدرات', 'zero-width formatting characters must be removed before moderation');
    requireCondition(moderationContext.normalizeModerationText('١٢٣ ۱۲۳') === '123 123', 'Arabic-Indic and Persian digits must normalize consistently');
  }
  requireCondition((html.match(/inspectDemoAdText\(title,description,\[f\.get\("category"\),location,seller\]\.map\(value=>String\(value\|\|""\)\)\.join\(" "\)\)/g) || []).length >= 2, 'new listings and edits must screen title, description, category, governorate/district, and seller name');
  requireCondition(/seller=typeof a\.seller==="string"\?a\.seller:"";inspectDemoAdText/.test(html), 'editing an existing listing must define its saved seller name before moderation');
  const districtFieldCount = (html.match(/name="district"/g) || []).length;
  requireCondition(districtFieldCount === 2, 'both add and edit listing forms must expose the optional district field');
  requireCondition(
    /form\.elements\.district\.value=locationParts\.slice\(1\)\.join\(" - "\)/.test(html) &&
    /district=String\(f\.get\("district"\)\|\|""\)\.trim\(\),location=district\?governorate\+" - "\+district:governorate/.test(html),
    'editing a listing must restore and save its district without losing the governorate'
  );
  requireCondition(
    /String\(a\.city\|\|""\)\.startsWith\(city\+" - "\)/.test(html),
    'filtering by governorate must include listings saved with a district'
  );
  const visibilityStart = html.indexOf('function isDemoAdTextAllowed(ad){');
  const visibilityEnd = html.indexOf('function getAds(){', visibilityStart);
  const visibilitySource = visibilityStart >= 0 && visibilityEnd > visibilityStart
    ? html.slice(visibilityStart, visibilityEnd)
    : '';
  requireCondition(!!visibilitySource, 'catalogue visibility gate source must be available for behavioral tests');
  if (visibilitySource && moderationContext.inspectDemoAdText) {
    new Script(visibilitySource + '\nthis.isDemoAdTextAllowed = isDemoAdTextAllowed;',
      { filename: 'classified-ad-visibility.js' }).runInNewContext(moderationContext);
    requireCondition(
      moderationContext.isDemoAdTextAllowed({title:'مخدرات للبيع',description:'',category:'عام'}) === false,
      'prohibited demo listing content must be hidden from catalogue results'
    );
    requireCondition(
      moderationContext.isDemoAdTextAllowed({title:'أثاث غرفة نوم',description:'سرير بحالة جيدة',category:'أثاث'}) === true,
      'safe demo listings must remain visible in catalogue results'
    );
    requireCondition(
      moderationContext.isDemoAdTextAllowed({title:'هاتف مستعمل',description:'بحالة جيدة',category:'إلكترونيات',seller:'مخدرات للبيع'}) === false,
      'prohibited seller-name text must hide a listing from catalogue results'
    );
    requireCondition(
      moderationContext.isDemoAdTextAllowed({title:'هاتف مستعمل',description:'بحالة جيدة',category:'إلكترونيات',city:'بيع سلاح'}) === false,
      'prohibited city or location text must hide a listing from catalogue results'
    );
  }

  const photoHelperMatch = html.match(/function safePhotoUrl\(value\)\{[^\n]*\}/);
  requireCondition(!!photoHelperMatch, 'photo URL allowlist helper must exist');
  if (photoHelperMatch) {
    const photoContext = {};
    new Script(photoHelperMatch[0] + '\nthis.safePhotoUrl = safePhotoUrl;', { filename: 'classified-photo-allowlist.js' }).runInNewContext(photoContext);
    const safePhoto = photoContext.safePhotoUrl;
    const validJpeg = 'data:image/jpeg;base64,' + 'A'.repeat(40);
    requireCondition(safePhoto(validJpeg) === validJpeg, 'supported base64 JPEG data URLs must remain accepted');
    requireCondition(safePhoto('https://example.com/image.jpg') === '', 'remote image URLs must not enter the demo image renderer');
    requireCondition(safePhoto('data:image/svg+xml;base64,PHN2Zz4=') === '', 'SVG data URLs must be rejected');
    requireCondition(safePhoto('data:text/html;base64,PHNjcmlwdD4=') === '', 'HTML data URLs must be rejected');
    requireCondition(safePhoto('data:image/jpeg;base64,not base64!') === '', 'malformed base64 image payloads must be rejected');
    requireCondition(safePhoto('data:image/jpeg;base64,====') === '', 'invalid base64 padding must be rejected');
    requireCondition(safePhoto('data:image/jpeg;base64,' + 'A'.repeat(1200004)) === '', 'oversized stored image payloads must be rejected');
  }
  requireCondition(html.includes('فحص الصور الآلي غير متاح في هذه النسخة التجريبية') && html.includes('سيعاد فحص كل صورة على الخادم'), 'the prototype must disclose that server-side image moderation is not yet available');
  const photoProcessorStart = html.indexOf('async function compressPhoto(file){');
  const photoProcessorEnd = html.indexOf('\ndocument.getElementById("addForm")', photoProcessorStart);
  const photoProcessor = photoProcessorStart >= 0 && photoProcessorEnd > photoProcessorStart ? html.slice(photoProcessorStart, photoProcessorEnd) : '';
  requireCondition(!!photoProcessor, 'listing photo processor must be available for safety checks');
  requireCondition(photoProcessor.includes('file.size>8*1024*1024'), 'listing photo uploads must enforce the 8 MB input limit');
  requireCondition(photoProcessor.includes('img.width*img.height>40000000'), 'decoded listing photos must enforce a 40 megapixel ceiling');
  requireCondition(photoProcessor.includes('allowed=["image/jpeg","image/png","image/webp"]'), 'listing photo uploads must allow only supported raster image MIME types');
  requireCondition((html.match(/accept="\.jpg,\.jpeg,\.png,\.webp,image\/jpeg,image\/png,image\/webp"/g) || []).length === 2, 'both add and edit photo pickers must advertise only the supported image formats');
  requireCondition(html.includes('function startContact') && html.includes('function openAdd'), 'buyer contact and seller listing flows must exist');
  requireCondition(html.includes('إبلاغ عن الإعلان') && html.includes('function shareAd'), 'report and share listing actions must exist');
  requireCondition(html.includes('localStorage') && !/supabase\\.co|createClient|SUPABASE_URL/i.test(html), 'demo data must remain local and must not connect to the production store database');
  if (process.exitCode !== 1) console.log('Classifieds JavaScript and contract checks passed (' + count + ' inline script block).');
  process.exit(process.exitCode || 0);
}

function formSource(id) {
  const start = html.indexOf('<form id="' + id + '"');
  if (start < 0) return '';
  const end = html.indexOf('</form>', start);
  return end < 0 ? '' : html.slice(start, end + '</form>'.length);
}

// Exercise the actual phone normalizer extracted from the application script.
const phoneNormalizerMatch = html.match(/function toE164Phone\(value\)\{[\s\S]*?\n\}/);
requireCondition(!!phoneNormalizerMatch, 'customer phone normalizer must exist');
if (phoneNormalizerMatch) {
  const phoneContext = {};
  new Script(phoneNormalizerMatch[0] + '\nthis.normalizePhone = toE164Phone;', { filename: 'customer-phone-normalizer.js' }).runInNewContext(phoneContext);
  const normalize = phoneContext.normalizePhone;
  requireCondition(normalize('777123456') === '+967777123456', '9-digit Yemen mobile number must normalize');
  requireCondition(normalize('0777123456') === '+967777123456', 'local leading-zero Yemen mobile number must normalize');
  requireCondition(normalize('967777123456') === '+967777123456', '967-prefixed Yemen mobile number must normalize');
  requireCondition(normalize('00967777123456') === '+967777123456', '00967-prefixed Yemen mobile number must normalize');
  requireCondition(normalize('+967 777 123 456') === '+967777123456', 'formatted Yemen mobile number must normalize');
  requireCondition(normalize('123456789') === '', 'invalid non-mobile phone must be rejected');
  requireCondition(normalize('77712345') === '', 'short phone number must be rejected');
  requireCondition(normalize('') === '', 'empty phone number must be rejected');
}

const loginForm = formSource('customerLoginForm');
const registerForm = formSource('customerRegisterForm');

requireCondition(loginForm.includes('name="username"') && loginForm.includes('name="password"'),
  'customer login must collect customer name and password');
requireCondition(
  ['username','phone','location','password','confirm_password']
    .every(name => registerForm.includes('name="' + name + '"')),
  'customer registration must collect customer name, contact phone, one location field, password, and confirmation'
);
requireCondition(!registerForm.includes('name="email"'),
  'customer registration must not request email');
requireCondition(
  !['customerOtpForm','customerLegacyOtpForm','customerLegacyUpgradeForm']
    .some(id => html.includes('id="' + id + '"')),
  'legacy OTP and email-upgrade forms must stay removed'
);
requireCondition(
  html.includes("customerUsernameAuth('login',{username:d.username,password:d.password})"),
  'customer login must use the username/password Edge Function'
);
requireCondition(
  html.includes("customerUsernameAuth('register',{username:d.username,phone,location:d.location,password:d.password})"),
  'customer signup must send customer name, contact phone, location, and password to the Edge Function'
);
const finishAuthStart = html.indexOf('async function finishCustomerPasswordAuth(data){');
const finishAuthEnd = html.indexOf("\ndocument.getElementById('customerLoginForm').addEventListener", finishAuthStart);
const finishAuthSource = finishAuthStart >= 0 && finishAuthEnd > finishAuthStart
  ? html.slice(finishAuthStart, finishAuthEnd)
  : '';
requireCondition(
  finishAuthSource.includes('try{') &&
  finishAuthSource.includes('customerSession=null;customerProfile=null;saveCustomerSession();') &&
  finishAuthSource.includes("'/auth/v1/logout'") &&
  finishAuthSource.includes('throw err;'),
  'failed customer profile initialization must clear and revoke the incomplete auth session'
);
const refreshStart = html.indexOf('async function refreshCustomerSessionIfNeeded(force=false){');
const refreshEnd = html.indexOf('\nfunction customerGoogleLogin()', refreshStart);
const refreshSource = refreshStart >= 0 && refreshEnd > refreshStart
  ? html.slice(refreshStart, refreshEnd)
  : '';
requireCondition(
  refreshSource.includes('response.status===400||response.status===401') &&
  refreshSource.includes('customerSession=null;customerProfile=null;saveCustomerSession();') &&
  refreshSource.includes('throw new Error(data.msg||data.message'),
  'rejected customer refresh tokens must clear the stale local session without masking transient server errors'
);
requireCondition(html.includes('d.password!==d.confirm_password'),
  'customer signup must compare password confirmation');

// Storefront category-home regression checks. These ensure the new catalogue
// stays independent of the not-yet-deployed category-image database columns.
requireCondition(
  html.includes('id="catalogHome"') && html.includes('id="categoryLanding"'),
  'storefront must render the category home and category landing containers'
);
requireCondition(
  !html.includes('id="categoryPanel"') && !html.includes('id="categoryBackdrop"'),
  'the old side category drawer must not return to the storefront'
);
requireCondition(
  html.includes('function renderCategoryLanding()') && html.includes('categoryChildren(null)'),
  'home must render active root categories from the existing categories schema'
);
requireCondition(
  html.includes('function showCategoryProducts(name,id)') && html.includes('onclick="showCategoryProducts(this.dataset.name,this.dataset.id)"'),
  'each category rail must open all products from that category and its descendants'
);
requireCondition(
  html.includes('function categoryVisualKey(category)') && html.includes('/assets/category-visuals.svg#'),
  'category tiles must use the bundled branded category illustrations'
);
requireCondition(
  html.includes('created_at:p.created_at') && html.includes('الأحدث أولاً'),
  'product data must retain creation timestamps and default to newest-first ordering'
);
const categoryVisuals = readFileSync(new URL('../assets/category-visuals.svg', import.meta.url), 'utf8');
requireCondition(
  ['electronics','appliances','kitchen','bedding','beauty','automotive','fashion','kids','seasonal']
    .every(id => categoryVisuals.includes('id="' + id + '"')),
  'the category illustration sprite must include every main storefront category visual'
);
requireCondition(html.includes("submitCustomerRecoveryRequest('password',this)"),
  'customer recovery must submit the password-help request type');
const recoveryStart = html.indexOf('function showCustomerRecovery(){');
const recoveryEnd = html.indexOf('\nasync function submitCustomerRecoveryRequest', recoveryStart);
const recoverySource = recoveryStart >= 0 && recoveryEnd > recoveryStart
  ? html.slice(recoveryStart, recoveryEnd)
  : '';
requireCondition(
  recoverySource.includes("document.getElementById('customerLoginForm').classList.add('hidden')") &&
  recoverySource.includes("document.getElementById('customerRegisterForm').classList.add('hidden')") &&
  recoverySource.includes("document.getElementById('customerRecoveryView').classList.remove('hidden')") &&
  recoverySource.includes("document.getElementById('customerRecoveryPhone').focus()"),
  'password recovery view must hide login/register forms and focus the phone field'
);
requireCondition(html.includes("r.request_type==='password'?(verified?"),
  'password recovery must use the phone-only admin disclosure path');
requireCondition(
  html.includes("customerRequest('/rest/v1/rpc/mixone_create_order'") &&
  html.includes('JSON.stringify({payload})'),
  'checkout must create orders through the server-side RPC'
);
requireCondition(
  html.includes("if(!customerSession?.access_token||!customerProfile)"),
  'checkout must require an authenticated customer session'
);
requireCondition(
  html.includes('function prefillCheckoutFromCustomerProfile()') &&
  html.includes('name:customerProfile.display_name') &&
  html.includes('phone:customerProfile.phone') &&
  html.includes('governorate:customerProfile.governorate') &&
  html.includes('district:customerProfile.district') &&
  html.includes('address:customerProfile.address') &&
  html.includes('prefillCheckoutFromCustomerProfile();'),
  'checkout must prefill saved customer contact and delivery details'
);

if (count === 0) {
  console.error('No inline JavaScript blocks were found in index.html.');
  process.exitCode = 1;
} else if (process.exitCode !== 1) {
  console.log('JavaScript syntax check passed (' + count + ' inline script block).');
}
