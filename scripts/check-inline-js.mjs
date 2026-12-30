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
// regressions in the temporary phone/password flow without touching production.
function requireCondition(condition, description) {
  if (!condition) {
    console.error('Customer flow contract failed: ' + description);
    process.exitCode = 1;
  }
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

requireCondition(loginForm.includes('name="phone"') && loginForm.includes('name="password"'),
  'customer login must collect phone and password');
requireCondition(
  ['display_name','phone','governorate','district','city','location','address','gender','password','confirm_password']
    .every(name => registerForm.includes('name="' + name + '"')),
  'customer registration must retain all agreed profile fields and password confirmation'
);
requireCondition(!registerForm.includes('name="email"'),
  'customer registration must not request email');
requireCondition(
  !['customerOtpForm','customerLegacyOtpForm','customerLegacyUpgradeForm']
    .some(id => html.includes('id="' + id + '"')),
  'legacy OTP and email-upgrade forms must stay removed'
);
requireCondition(
  html.includes("customerAuthRequest('/auth/v1/token?grant_type=password',{phone,password:d.password})"),
  'customer login must use phone/password Auth'
);
requireCondition(
  html.includes("customerAuthRequest('/auth/v1/signup',{phone,password:d.password,data:metadata})"),
  'customer signup must send phone, password, and profile metadata'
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
requireCondition(html.includes("submitCustomerRecoveryRequest('password',this)"),
  'customer recovery must submit the password-help request type');
requireCondition(
  html.includes("loginForm.querySelector('input[name=\"password\"]').closest('label').classList.add('hidden')") &&
  html.includes("loginForm.querySelector('button[type=\"submit\"]').classList.add('hidden')"),
  'password recovery view must show the phone field without the password/login controls'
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


requireCondition(
  !html.includes('id="categoryPanel"') && !html.includes('id="categoryBackdrop"'),
  'the old side category drawer must be removed from the storefront'
);
requireCondition(
  html.includes('function showAllProducts(){allProductsMode=true') &&
  html.includes("if(sort)sort.value='default'") &&
  html.includes("if(allProductsMode)list.sort((a,b)=>Date.parse(b.created_at||'')-Date.parse(a.created_at||''))") &&
  html.includes('created_at:p.created_at'),
  'all-products view must show available products in newest-first order by default'
);
requireCondition(
  html.includes('featured.map(categoryTile)') &&
  html.includes('roots.filter(c=>c.show_on_home)'),
  'homepage category tiles must follow the administrator homepage selection'
);
requireCondition(
  html.includes('function showCategoryProducts(name,id)') &&
  html.includes('onclick="showCategoryProducts(this.dataset.name,this.dataset.id)">عرض الكل'),
  'homepage section View All must open the selected section product list'
);
requireCondition(
  html.includes('.grid{grid-template-columns:repeat(6,minmax(0,1fr))') &&
  html.includes('.grid{grid-template-columns:repeat(3,minmax(0,1fr));gap:9px}') &&
  html.includes('.category-browser{grid-template-columns:repeat(2,minmax(0,1fr));gap:11px}'),
  'product tiles must remain compact and category tiles larger on mobile'
);

if (count === 0) {
  console.error('No inline JavaScript blocks were found in index.html.');
  process.exitCode = 1;
} else if (process.exitCode !== 1) {
  console.log('JavaScript syntax check passed (' + count + ' inline script block).');
}
