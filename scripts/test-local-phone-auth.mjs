import assert from 'node:assert/strict';
import { randomInt } from 'node:crypto';

const supabaseUrl = process.env.SUPABASE_URL || process.env.API_URL;
const anonKey = process.env.SUPABASE_ANON_KEY || process.env.ANON_KEY;
const serviceRoleKey = process.env.SUPABASE_SERVICE_ROLE_KEY || process.env.SERVICE_ROLE_KEY;

assert.ok(supabaseUrl, 'SUPABASE_URL/API_URL is required');
assert.ok(anonKey, 'SUPABASE_ANON_KEY/ANON_KEY is required');

const phone = '+9677' + randomInt(10_000_000, 99_999_999);
const password = 'MIX-ONE-CI-' + randomInt(10_000_000, 99_999_999) + '!';
const metadata = {
  display_name: 'MIX ONE CI Customer',
  phone,
  governorate: 'الحديدة',
  district: 'الحالي',
  city: 'الحديدة',
  location: 'حي الاختبار',
  address: 'عنوان اختبار آلي محلي',
  gender: 'male',
};

async function request(path, { method = 'POST', body, token = anonKey, apiKey = anonKey } = {}) {
  const response = await fetch(new URL(path, supabaseUrl), {
    method,
    headers: {
      apikey: apiKey,
      Authorization: 'Bearer ' + token,
      'Content-Type': 'application/json',
    },
    ...(body === undefined ? {} : { body: JSON.stringify(body) }),
  });
  const raw = await response.text();
  let data;
  try {
    data = raw ? JSON.parse(raw) : null;
  } catch {
    data = { message: raw };
  }
  if (!response.ok) {
    throw new Error(path + ' returned HTTP ' + response.status + ': ' +
      (data?.msg || data?.message || data?.error_description || raw));
  }
  return data;
}

let userId;
try {
  const signup = await request('/auth/v1/signup', {
    body: { phone, password, data: metadata },
  });
  userId = signup?.user?.id;
  assert.ok(userId, 'phone signup must return a user ID');
  assert.ok(signup?.access_token, 'temporary phone signup must return a session without OTP confirmation');
  assert.equal(signup.user.phone, phone.replace(/^\+/, ''), 'Auth must store the normalized phone digits');

  const login = await request('/auth/v1/token?grant_type=password', {
    body: { phone, password },
  });
  assert.ok(login?.access_token, 'phone/password login must return an access token');
  assert.equal(login?.user?.id, userId, 'login must authenticate the newly created account');

  const profileRows = await request(
    '/rest/v1/profiles?select=id,role,display_name,phone,governorate,district,city,location,address,gender&id=eq.' +
      encodeURIComponent(userId),
    { method: 'GET', token: login.access_token },
  );
  assert.equal(profileRows.length, 1, 'Auth signup trigger must create exactly one customer profile');
  const profile = profileRows[0];
  assert.equal(profile.role, 'customer');
  for (const field of ['display_name', 'phone', 'governorate', 'district', 'city', 'location', 'address', 'gender']) {
    const expectedValue = field === 'phone' ? metadata.phone.replace(/^\+/, '') : metadata[field];
    assert.equal(profile[field], expectedValue, 'customer profile field must be saved: ' + field);
  }

  console.log('Local phone/password Auth integration test passed: signup, automatic session, login, and customer profile creation.');
} finally {
  if (userId && serviceRoleKey) {
    try {
      await request('/auth/v1/admin/users/' + encodeURIComponent(userId), {
        method: 'DELETE',
        token: serviceRoleKey,
        apiKey: serviceRoleKey,
      });
    } catch (error) {
      console.warn('Local Auth test-user cleanup warning:', error.message);
    }
  }
}
