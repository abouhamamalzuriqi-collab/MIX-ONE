/**
 * Server-side classifieds moderation contract.
 *
 * Text rules are a conservative first-pass denylist, not a complete classifier.
 * Image verdicts must come from a separately evaluated trusted provider or
 * human moderator. Missing/uncertain/error verdicts never approve publication.
 */
const BLOCKED_TERMS = new Set([
  "مخدرات", "حشيش", "كوكايين", "هيروين",
  "سلاح", "اسلحه", "مسدس", "بندقيه",
  "قمار", "خمور", "كحول", "كحولي", "كحوليه",
  "سجائر", "فيب", "تبغ",
  "دعاره", "اباحي", "اباحيه", "ابتزاز",
  "اختراق", "تجسس", "بيانات مسروقه", "اثار مسروقه",
  "اعضاء بشريه",
]);

export function normalizeModerationText(value) {
  return String(value ?? "")
    .normalize("NFKC")
    .toLowerCase()
    .replace(/[\u064B-\u065F\u0670\u06D6-\u06ED]/g, "")
    .replace(/[\u200B-\u200F\u202A-\u202E\u2060\uFEFF]/g, "")
    .replace(/\u0640/g, "")
    .replace(/[أإآٱ]/g, "ا")
    .replace(/ى/g, "ي")
    .replace(/ة/g, "ه")
    .replace(/[٠-٩]/g, digit => String(digit.charCodeAt(0) - 0x0660))
    .replace(/[۰-۹]/g, digit => String(digit.charCodeAt(0) - 0x06f0))
    .replace(/[^\p{L}\p{N}]+/gu, " ")
    .trim()
    .replace(/\s+/g, " ");
}

function containsBlockedTerm(value) {
  const normalized = normalizeModerationText(value);
  if (!normalized) return null;
  const tokens = normalized.split(" ");
  const words = new Set(tokens);
  const singleLetterRuns = [];
  let currentRun = "";
  for (const token of tokens) {
    if (Array.from(token).length === 1) {
      currentRun += token;
    } else {
      if (currentRun) singleLetterRuns.push(currentRun);
      currentRun = "";
    }
  }
  if (currentRun) singleLetterRuns.push(currentRun);

  for (const term of BLOCKED_TERMS) {
    const normalizedTerm = normalizeModerationText(term);
    if (normalizedTerm.includes(" ")) {
      if ((" " + normalized + " ").includes(" " + normalizedTerm + " ")) return normalizedTerm;
    } else if (words.has(normalizedTerm) ||
               (normalizedTerm.length >= 4 && singleLetterRuns.some(run => run.includes(normalizedTerm)))) {
      return normalizedTerm;
    }
  }
  return null;
}

export function evaluateListingModeration(input = {}) {
  const fields = [
    ["title", input.title],
    ["description", input.description],
    ["category", input.category],
    ["subcategory", input.subcategory],
    ["tags", Array.isArray(input.tags) ? input.tags.join(" ") : input.tags],
    ["city", input.city],
    ["seller_name", input.sellerName],
    ["price", input.price],
    ["currency", input.currency],
    ["condition", input.condition],
    ["unit", input.unit],
    ["brand", input.brand],
    ["model", input.model],
    ["location", input.location],
    ["delivery_terms", input.deliveryTerms],
    ["payment_terms", input.paymentTerms],
  ];

  const customFields = [];
  let customFieldNodes = 0;
  let customFieldsTooComplex = false;
  const visitCustomField = (value, path, depth) => {
    customFieldNodes += 1;
    if (customFieldNodes > 200 || depth > 8) {
      customFieldsTooComplex = true;
      return;
    }
    if (typeof value === "string" || typeof value === "number") {
      customFields.push([path, value]);
      return;
    }
    if (Array.isArray(value)) {
      value.forEach((item, index) => visitCustomField(item, `${path}[${index}]`, depth + 1));
      return;
    }
    if (value && typeof value === "object") {
      for (const [key, item] of Object.entries(value)) {
        customFields.push(["custom_field_names", key]);
        visitCustomField(item, `${path}.${key}`, depth + 1);
        if (customFieldsTooComplex) return;
      }
    }
  };

  if (input.customFields && typeof input.customFields === "object" && !Array.isArray(input.customFields)) {
    for (const [key, value] of Object.entries(input.customFields)) {
      customFields.push(["custom_field_names", key]);
      visitCustomField(value, `custom_fields.${key}`, 0);
      if (customFieldsTooComplex) break;
    }
  }
  if (customFieldsTooComplex) {
    return { status: "review_required", reason_code: "custom_fields_too_complex" };
  }

  for (const [field, value] of [...fields, ...customFields]) {
    const term = containsBlockedTerm(value);
    if (term) {
      return {
        status: "rejected",
        reason_code: "prohibited_text",
        field,
        matched_term: term,
      };
    }
  }

  const images = Array.isArray(input.images) ? input.images : [];
  if (images.length === 0) {
    return { status: "review_required", reason_code: "images_missing" };
  }

  if (input.imageProviderConfigured !== true) {
    return { status: "review_required", reason_code: "image_moderation_unconfigured" };
  }

  if (images.some(image => !image || image.verdict !== "approved")) {
    const rejected = images.some(image => image?.verdict === "rejected");
    return {
      status: rejected ? "rejected" : "review_required",
      reason_code: rejected ? "image_rejected" : "image_verdict_incomplete",
    };
  }

  return { status: "approved", reason_code: "all_checks_passed" };
}
