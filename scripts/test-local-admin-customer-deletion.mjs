import assert from 'node:assert/strict';
import { randomInt, randomUUID } from 'node:crypto';

const supabaseUrl = process.env.SUPABASE_URL || process.env.API_URL;
const anonKey = process.env.SUPABASE_ANON_KEY || process.env.ANON_KEY;
const serviceRoleKey = process.env.SUPABASE_SERVICE_ROLE_KEY || process.env.SERVICE_ROLE_KEY;
assert.ok(supabaseUrl && anonKey && serviceRoleKey, 'Supabase URL, anon key, and service role key are required');

const suffix = randomInt(10_000_000, 99_999_999);
const customerName = 'MIX ONE DELETE CI ' + suffix;
const customerPhone = '7' + String(randomInt(10_000_000, 99_999_999));
const customerPassword = 'MIX-ONE-CI-' + randomInt(10_000_000, 99_999_999) + '!';
const adminEmail = 'mixone-admin-delete-' + randomUUID() + '@example.invalid';
const adminPassword = 'MIX-ONE-ADMIN-CI-' + randomInt(10_000_000, 99_999_999) + '!';

async function request(path, { method = 'POST', body, token = anonKey, apiKey = anonKey } = {}) {
  const response = await fetch(new URL(path, supabaseUrl), {
    method,
    headers: { apikey: apiKey, Authorization: 'Bearer ' + token, 'Content-Type': 'application/json', Prefer: 'return=representation' },
    ...(body === undefined ? {} : { body: JSON.stringify(body) }),
  });
  const raw = await response.text();
  let data;
  try { data = raw ? JSON.parse(raw) : null; } catch { data = { message: raw }; }
  return { response, data, raw };
}

let adminId;
let customerId;
try {
  const adminCreate = await request('/auth/v1/admin/users', {
    body: { email: adminEmail, password: adminPassword, email_confirm: true },
    token: serviceRoleKey, apiKey: serviceRoleKey,
  });
  assert.equal(adminCreate.response.status, 200, 'temporary admin user creation failed: ' + adminCreate.raw);
  adminId = (adminCreate.data.user ?? adminCreate.data)?.id;
  assert.ok(adminId, 'temporary admin Auth ID is missing');

  const promote = await request('/rest/v1/profiles?id=eq.' + encodeURIComponent(adminId), {
    method: 'PATCH', body: { role: 'admin' }, token: serviceRoleKey, apiKey: serviceRoleKey,
  });
  assert.equal(promote.response.status, 200, 'temporary admin profile promotion failed: ' + promote.raw);
  assert.equal(promote.data?.[0]?.role, 'admin', 'temporary admin role was not set');

  const adminLogin = await request('/auth/v1/token?grant_type=password', {
    body: { email: adminEmail, password: adminPassword },
  });
  assert.equal(adminLogin.response.status, 200, 'temporary admin login failed: ' + adminLogin.raw);
  const adminToken = adminLogin.data.access_token;

  const registration = await request('/functions/v1/customer-auth', {
    body: { action: 'register', username: customerName, phone: customerPhone, location: 'الحديدة - اختبار حذف محلي', password: customerPassword },
  });
  assert.equal(registration.response.status, 200, 'test customer registration failed: ' + registration.raw);
  customerId = registration.data.user?.id;
  assert.ok(customerId, 'test customer Auth ID is missing');

  const nonAdminAttempt = await request('/functions/v1/admin-delete-customer', {
    body: { customer_id: customerId }, token: registration.data.session.access_token,
  });
  assert.equal(nonAdminAttempt.response.status, 403, 'a customer must not be allowed to delete accounts');

  const adminSelfAttempt = await request('/functions/v1/admin-delete-customer', {
    body: { customer_id: adminId }, token: adminToken,
  });
  assert.equal(adminSelfAttempt.response.status, 404, 'admin endpoint must reject non-customer targets');

  const deletion = await request('/functions/v1/admin-delete-customer', {
    body: { customer_id: customerId }, token: adminToken,
  });
  assert.equal(deletion.response.status, 200, 'admin customer deletion failed: ' + deletion.raw);
  assert.equal(deletion.data?.deleted, true, 'deletion response must confirm success');

  const deletedLogin = await request('/functions/v1/customer-auth', {
    body: { action: 'login', username: customerName, password: customerPassword },
  });
  assert.equal(deletedLogin.response.status, 401, 'deleted customer must no longer be able to sign in');
  customerId = undefined;
  console.log('Admin customer deletion integration test passed: non-admin denied, admin target restriction enforced, customer deleted, and deleted login rejected.');
} finally {
  for (const id of [customerId, adminId].filter(Boolean)) {
    const cleanup = await request('/auth/v1/admin/users/' + encodeURIComponent(id), {
      method: 'DELETE', token: serviceRoleKey, apiKey: serviceRoleKey,
    });
    if (!cleanup.response.ok && cleanup.response.status !== 404) {
      console.warn('Temporary CI user cleanup warning:', cleanup.response.status, cleanup.raw);
    }
  }
}
