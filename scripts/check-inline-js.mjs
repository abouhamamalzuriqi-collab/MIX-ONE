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
function requireMatch(pattern, description) {
  if (!pattern.test(html)) {
    console.error('Customer flow contract failed: ' + description);
    process.exitCode = 1;
  }
}

function requireAbsent(pattern, description) {
  if (pattern.test(html)) {
    console.error('Customer flow contract failed: ' + description);
    process.exitCode = 1;
  }
}

requireMatch(/<form id="customerLoginForm"[\\s\\S]*?name="phone"[\\s\\S]*?name="password"[\\s\\S]*?<\\/form>/, 'customer login must collect phone and password');
requireMatch(/<form id="customerRegisterForm"[\\s\\S]*?name="display_name"[\\s\\S]*?name="phone"[\\s\\S]*?name="governorate"[\\s\\S]*?name="district"[\\s\\S]*?name="city"[\\s\\S]*?name="location"[\\s\\S]*?name="address"[\\s\\S]*?name="gender"[\\s\\S]*?name="password"[\\s\\S]*?name="confirm_password"[\\s\\S]*?<\\/form>/, 'customer registration must retain all agreed profile fields and password confirmation');
requireAbsent(/<form id="customer(?:Otp|LegacyOtp|LegacyUpgrade)[^"]*"/, 'legacy OTP and email-upgrade forms must stay removed');
requireAbsent(/<form id="customerRegisterForm"[\\s\\S]*?name="email"/, 'customer registration must not request email');
requireMatch(/customerAuthRequest\\('\\/auth\\/v1\\/token\\?grant_type=password',\\s*\\{\\s*phone,\\s*password:d\\.password\\s*\\}\\)/, 'customer login must use phone/password Auth');
requireMatch(/customerAuthRequest\\('\\/auth\\/v1\\/signup',\\s*\\{phone,password:d\\.password,data:metadata\\}\\)/, 'customer signup must send phone, password, and profile metadata');
requireMatch(/d\\.password!==d\\.confirm_password/, 'customer signup must compare password confirmation');
requireMatch(/submitCustomerRecoveryRequest\\('password',this\\)/, 'customer recovery must submit the password-help request type');
requireMatch(/r\\.request_type==='password'\\?\\(verified\\?/, 'password recovery must use the phone-only admin disclosure path');
requireMatch(/customerRequest\\('\\/rest\\/v1\\/rpc\\/mixone_create_order',\\s*\\{method:'POST',body:JSON\\.stringify\\(\\{payload\\}\\)\\}\\)/, 'checkout must create orders through the server-side RPC');
requireMatch(/if\\(!customerSession\\?\\.access_token\\|\\|!customerProfile\\)/, 'checkout must require an authenticated customer session');

if (count === 0) {
  console.error('No inline JavaScript blocks were found in index.html.');
  process.exitCode = 1;
} else if (process.exitCode !== 1) {
  console.log('JavaScript syntax check passed (' + count + ' inline script block).');
}
