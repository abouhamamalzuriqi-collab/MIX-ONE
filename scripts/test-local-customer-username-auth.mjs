import assert from 'node:assert/strict';
import { randomInt } from 'node:crypto';

const supabaseUrl = process.env.SUPABASE_URL || process.env.API_URL;
const anonKey = process.env.SUPABASE_ANON_KEY || process.env.ANON_KEY;
const serviceRoleKey = process.env.SUPABASE_SERVICE_ROLE_KEY || process.env.SERVICE_ROLE_KEY;

assert.ok(supabaseUrl, 'SUPABASE_URL/API_URL is required');
assert.ok(anonKey, 'SUPABASE_ANON_KEY/ANON_KEY is required');

const username = 'MIX ONE CI ' + randomInt(10_000_000, 99_999_999);
const normalizedUsername = username.toLowerCase();
const phone = '7' + String(randomInt(10_000_000, 99_999_999));
const password = 'MIX-ONE-CI-' + randomInt(10_000_000, 99_999_999) + '!';
const location = 'الحديدة - عنوان اختبار آلي محلي';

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
  try { data = raw ? JSON.parse(raw) : null; }
  catch { data = { message: raw }; }
  return { response, data, raw };
}

async function invoke(payload) {
  return request('/functions/v1/customer-auth', { body: payload });
}

let userId;
try {
  // Wait for the local Edge Function server to finish starting. This malformed
  // action is rejected before throttling or any account/database mutation.
  let ready = false;
  let lastError = '';
  for (let attempt = 0; attempt < 30; attempt++) {
    try {
      const result = await invoke({ action: 'health-check-only' });
      if (result.response.status === 400 && result.data?.error === 'طلب غير معروف.') {
        ready = true;
        break;
      }
      lastError = 'unexpected readiness response: HTTP ' + result.response.status + ' ' + result.raw;
    } catch (error) {
      lastError = error.message;
    }
    await new Promise(resolve => setTimeout(resolve, 1000));
  }
  assert.ok(ready, 'customer-auth Edge Function did not become ready: ' + lastError);

  const registration = await invoke({ action: 'register', username, phone, location, password });
  assert.equal(registration.response.status, 200,
    'username registration must succeed: HTTP ' + registration.response.status + ' ' + registration.raw);
  assert.ok(registration.data?.session?.access_token, 'registration must return an access token');
  assert.ok(registration.data?.session?.refresh_token, 'registration must return a refresh token');
  assert.ok(registration.data?.user?.id, 'registration must return an Auth user');
  userId = registration.data.user.id;

  const profileResult = await request(
    '/rest/v1/profiles?select=id,role,display_name,phone,location,governorate,address&id=eq.' + encodeURIComponent(userId),
    { method: 'GET', token: registration.data.session.access_token },
  );
  assert.equal(profileResult.response.status, 200, 'customer profile must be readable after registration');
  assert.equal(profileResult.data?.length, 1, 'Auth trigger must create exactly one customer profile');
  const profile = profileResult.data[0];
  assert.equal(profile.role, 'customer');
  assert.equal(profile.display_name, username);
  assert.equal(profile.phone, '+967' + phone);
  assert.equal(profile.location, location);
  assert.equal(profile.governorate, location);

  const login = await invoke({ action: 'login', username: normalizedUsername, password });
  assert.equal(login.response.status, 200,
    'normalized username/password login must succeed: HTTP ' + login.response.status + ' ' + login.raw);
  assert.equal(login.data?.user?.id, userId, 'login must return the same customer');
  assert.ok(login.data?.session?.access_token, 'login must return an access token');

  const wrongPassword = await invoke({ action: 'login', username, password: password + 'wrong' });
  assert.equal(wrongPassword.response.status, 401, 'wrong password must be rejected');

  const duplicatePhone = '7' + String(randomInt(10_000_000, 99_999_999));
  const duplicate = await invoke({ action: 'register', username: username.toUpperCase(), phone: duplicatePhone, location, password });
  assert.equal(duplicate.response.status, 409, 'duplicate normalized username must be rejected');

  const refresh = await request('/auth/v1/token?grant_type=refresh_token', {
    body: { refresh_token: login.data.session.refresh_token },
  });
  assert.equal(refresh.response.status, 200, 'customer session refresh must succeed');
  assert.ok(refresh.data?.access_token, 'session refresh must return a new access token');
  assert.equal(refresh.data?.user?.id, userId, 'refreshed session must preserve customer identity');

  console.log('Customer username/password integration test passed: Edge Function startup, registration, profile creation, normalized login, wrong-password rejection, duplicate-name rejection, and session refresh.');
} finally {
  if (userId && serviceRoleKey) {
    try {
      await request('/rest/v1/rpc/mixone_customer_auth_remove_login', {
        body: { p_user_id: userId },
        token: serviceRoleKey,
        apiKey: serviceRoleKey,
      });
      const cleanup = await request('/auth/v1/admin/users/' + encodeURIComponent(userId), {
        method: 'DELETE',
        token: serviceRoleKey,
        apiKey: serviceRoleKey,
      });
      if (!cleanup.response.ok) throw new Error('HTTP ' + cleanup.response.status + ' ' + cleanup.raw);
      console.log('Local CI customer account cleaned up.');
    } catch (error) {
      console.warn('Local CI test-user cleanup warning:', error.message);
    }
  }
}
