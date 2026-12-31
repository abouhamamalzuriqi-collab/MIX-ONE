import test from "node:test";
import assert from "node:assert/strict";
import { evaluateListingModeration, normalizeModerationText } from "./moderation.mjs";

const cleanListing = {
  title: "هاتف ذكي مستعمل",
  description: "بحالة جيدة ويعمل بصورة ممتازة",
  category: "إلكترونيات",
  subcategory: "هواتف",
  tags: ["مستعمل", "نظيف"],
  city: "الحديدة",
  sellerName: "متجر التقنية",
  images: [{ verdict: "approved" }],
  imageProviderConfigured: true,
};

test("clean text and fully approved images can pass the decision contract", () => {
  assert.deepEqual(evaluateListingModeration(cleanListing), {
    status: "approved",
    reason_code: "all_checks_passed",
  });
});

test("Arabic diacritics and letter variants do not bypass exact blocked terms", () => {
  const result = evaluateListingModeration({
    ...cleanListing,
    title: "مُخَدِّرات",
  });
  assert.equal(result.status, "rejected");
  assert.equal(result.reason_code, "prohibited_text");
  assert.equal(result.field, "title");
});


test("blocked Arabic terms split by spaces or punctuation are still detected", () => {
  for (const title of ["م خ د ر ا ت", "م-خ-د-ر-ا-ت", "س.ل.ا.ح"]) {
    const result = evaluateListingModeration({ ...cleanListing, title });
    assert.equal(result.status, "rejected", title);
    assert.equal(result.reason_code, "prohibited_text");
  }
});

test("spaced blocked letters are detected inside longer sentences", () => {
  for (const title of [
    "متوفر للبيع م خ د ر ا ت بسعر مناسب",
    "هذا إعلان يتضمن س.ل.ا.ح ممنوع",
  ]) {
    const result = evaluateListingModeration({ ...cleanListing, title });
    assert.equal(result.status, "rejected", title);
    assert.equal(result.reason_code, "prohibited_text");
  }
});

test("all supplied listing text fields are inspected", () => {
  for (const field of ["description", "category", "subcategory", "city", "sellerName"]) {
    const result = evaluateListingModeration({ ...cleanListing, [field]: "بيع سلاح" });
    assert.equal(result.status, "rejected", field);
  }
  assert.equal(
    evaluateListingModeration({ ...cleanListing, tags: ["منتج", "مخدرات"] }).status,
    "rejected",
  );
});

test("missing images or missing image moderation configuration never approve", () => {
  assert.equal(
    evaluateListingModeration({ ...cleanListing, images: [] }).status,
    "review_required",
  );
  assert.equal(
    evaluateListingModeration({ ...cleanListing, imageProviderConfigured: false }).status,
    "review_required",
  );
});

test("one pending or missing image verdict keeps the whole listing private", () => {
  const result = evaluateListingModeration({
    ...cleanListing,
    images: [{ verdict: "approved" }, { verdict: "pending" }],
  });
  assert.deepEqual(result, {
    status: "review_required",
    reason_code: "image_verdict_incomplete",
  });
});

test("one rejected image rejects the listing", () => {
  const result = evaluateListingModeration({
    ...cleanListing,
    images: [{ verdict: "approved" }, { verdict: "rejected" }],
  });
  assert.deepEqual(result, {
    status: "rejected",
    reason_code: "image_rejected",
  });
});

test("normalization removes Arabic marks, tatweel, zero-width characters and digit variants", () => {
  assert.equal(normalizeModerationText("مُخَـدِّرات"), "مخدرات");
  assert.equal(normalizeModerationText("مخ\u200Bدرات"), "مخدرات");
  assert.equal(normalizeModerationText("١٢٣ ۱۲۳"), "123 123");
});

test("ordinary longer words are not rejected by substring matching", () => {
  assert.equal(
    evaluateListingModeration({
      ...cleanListing,
      description: "معلومات عامة عن تاريخ الاستخدامات النباتية",
    }).status,
    "approved",
  );
});


test("price, currency, condition and unit text fields are inspected", () => {
  for (const field of ["price", "currency", "condition", "unit"]) {
    const result = evaluateListingModeration({ ...cleanListing, [field]: "مخدرات" });
    assert.equal(result.status, "rejected", field);
    assert.equal(result.field, field);
  }
});

test("ordinary numeric price and common currency labels remain acceptable", () => {
  const result = evaluateListingModeration({
    ...cleanListing,
    price: "25000",
    currency: "ريال يمني",
    condition: "مستعمل بحالة جيدة",
    unit: "للقطعة",
  });
  assert.equal(result.status, "approved");
});


test("brand, model, delivery and payment text fields are inspected", () => {
  for (const field of ["brand", "model", "location", "deliveryTerms", "paymentTerms"]) {
    const result = evaluateListingModeration({ ...cleanListing, [field]: "مخدرات" });
    assert.equal(result.status, "rejected", field);
    assert.equal(result.field, field.replace(/[A-Z]/g, letter => "_" + letter.toLowerCase()));
  }
});

test("custom seller-entered text values are inspected, including arrays", () => {
  const result = evaluateListingModeration({
    ...cleanListing,
    customFields: { color: "أسود", notes: ["مناسب", "مخدرات"] },
  });
  assert.equal(result.status, "rejected");
  assert.equal(result.field, "custom_fields.notes");
});

 
test("custom field labels are inspected as seller-entered text", () => {
  const result = evaluateListingModeration({
    ...cleanListing,
    customFields: { "مخدرات": "غير متوفر" },
  });
  assert.equal(result.status, "rejected");
  assert.equal(result.field, "custom_field_names");
});

test("nested custom field values and nested labels are inspected", () => {
  const result = evaluateListingModeration({
    ...cleanListing,
    customFields: {
      specifications: {
        notes: "مخدرات",
      },
    },
  });
  assert.equal(result.status, "rejected");
  assert.equal(result.field, "custom_fields.specifications.notes");
});

test("excessively nested custom fields require review instead of approval", () => {
  let nested = "نص عادي";
  for (let index = 0; index < 10; index += 1) nested = { nested };
  const result = evaluateListingModeration({
    ...cleanListing,
    customFields: { details: nested },
  });
  assert.deepEqual(result, {
    status: "review_required",
    reason_code: "custom_fields_too_complex",
  });
});
