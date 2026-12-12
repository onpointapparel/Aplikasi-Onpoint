#!/usr/bin/env bash
set -euo pipefail

: "${API_URL:?API_URL is required}"
: "${ANON_KEY:?ANON_KEY is required}"
: "${SERVICE_ROLE_KEY:?SERVICE_ROLE_KEY is required}"

BASE_URL="${API_URL%/}"
PASSWORD="Local-CI-Only-ChangeMe-2026!"

create_user() {
  local email="$1"
  local response http_code body
  response="$(curl --silent --show-error --write-out '\n%{http_code}' \
    -H "apikey: $SERVICE_ROLE_KEY" \
    -H "Authorization: Bearer $SERVICE_ROLE_KEY" \
    -H "Content-Type: application/json" \
    "$BASE_URL/auth/v1/admin/users" \
    -d "{\"email\":\"$email\",\"password\":\"$PASSWORD\",\"email_confirm\":true}")"
  http_code="${response##*$'\n'}"
  body="${response%$'\n'*}"
  if [[ "$http_code" != "200" && "$http_code" != "201" ]]; then
    echo "Auth user creation failed for $email (HTTP $http_code): $body" >&2
    return 1
  fi
  printf '%s\n' "$body"
}

sign_in() {
  local email="$1"
  local response http_code body
  response="$(curl --silent --show-error --write-out '\n%{http_code}' \
    -H "apikey: $ANON_KEY" \
    -H "Content-Type: application/json" \
    "$BASE_URL/auth/v1/token?grant_type=password" \
    -d "{\"email\":\"$email\",\"password\":\"$PASSWORD\"}")"
  http_code="${response##*$'\n'}"
  body="${response%$'\n'*}"
  if [[ "$http_code" != "200" ]]; then
    echo "Auth sign-in failed for $email (HTTP $http_code): $body" >&2
    return 1
  fi
  jq -er '.access_token' <<<"$body"
}

OWNER_JSON="$(create_user owner.project-order@example.test)"
CS_JSON="$(create_user cs.project-order@example.test)"
PROD_JSON="$(create_user produksi.project-order@example.test)"
OWNER_ID="$(jq -r '.id' <<<"$OWNER_JSON")"
CS_ID="$(jq -r '.id' <<<"$CS_JSON")"
PROD_ID="$(jq -r '.id' <<<"$PROD_JSON")"

for id in "$OWNER_ID" "$CS_ID" "$PROD_ID"; do
  [[ "$id" =~ ^[0-9a-fA-F-]{36}$ ]] || { echo "Auth user creation returned invalid UUID"; exit 1; }
done

psql "postgresql://postgres:postgres@127.0.0.1:54322/postgres" -v ON_ERROR_STOP=1 \
  -v owner_id="$OWNER_ID" -v cs_id="$CS_ID" -v prod_id="$PROD_ID" <<'SQL'
insert into public.users(auth_user_id,role,active)
values (:'owner_id','owner',true), (:'cs_id','cs',true), (:'prod_id','produksi',true);
SQL

OWNER_TOKEN="$(sign_in owner.project-order@example.test)"
CS_TOKEN="$(sign_in cs.project-order@example.test)"
PROD_TOKEN="$(sign_in produksi.project-order@example.test)"
echo "PASS: Auth users created and password sign-in succeeded for all three roles"

# CS can read the limited employee selector. Preserve the response body for diagnostics.
CS_READ_RESPONSE="$(curl --silent --show-error --write-out '\n%{http_code}' \
  -H "apikey: $ANON_KEY" -H "Authorization: Bearer $CS_TOKEN" \
  "$BASE_URL/rest/v1/v_project_sewing_active_employees?select=employee_id,name")"
CS_READ_CODE="${CS_READ_RESPONSE##*$'\n'}"
CS_READ="${CS_READ_RESPONSE%$'\n'*}"
if [[ "$CS_READ_CODE" != "200" ]]; then
  echo "CS employee selector read failed (HTTP $CS_READ_CODE): $CS_READ" >&2
  exit 1
fi
CS_READ_COUNT="$(jq 'length' <<<"$CS_READ")"
if [[ "$CS_READ_COUNT" -ne 2 ]]; then echo "CS employee selector expected 2 active employees, got $CS_READ_COUNT: $CS_READ" >&2; exit 1; fi
echo "PASS: CS can read the restricted active employee selector"

# CS must not be able to write the Owner-only sewing rate catalog.
CS_WRITE_CODE="$(curl --silent --output /dev/null --write-out '%{http_code}' \
  -X POST -H "apikey: $ANON_KEY" -H "Authorization: Bearer $CS_TOKEN" \
  -H "Content-Type: application/json" -H "Prefer: return=minimal" \
  "$BASE_URL/rest/v1/sewing_rate_catalog" \
  -d '{"rate_id":"API-CS-BLOCK","product_category":"Jersey","component_type":"Atasan","component_name":"Blocked","rate_per_piece":1}')"
[[ "$CS_WRITE_CODE" == "401" || "$CS_WRITE_CODE" == "403" ]] || {
  echo "CS tariff write should be denied, got HTTP $CS_WRITE_CODE"; exit 1;
}
echo "PASS: CS cannot write the Owner-only tariff catalog"

# Produksi submits two partial completion batches; each creates one payroll source.
COMPLETED_AT="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
for completion in API-DONE-1 API-DONE-2; do
  COMPLETION_PAYLOAD="$(jq -n --arg completion_id "$completion" --arg assignment_id "ASG-API" --arg completed_at "$COMPLETED_AT" '{completion_id:$completion_id,assignment_id:$assignment_id,completed_qty:1,completed_at:$completed_at}')"
  COMPLETION_RESPONSE="$(curl --silent --show-error --write-out '\n%{http_code}' \
    -X POST -H "apikey: $ANON_KEY" -H "Authorization: Bearer $PROD_TOKEN" \
    -H "Content-Type: application/json" -H "Prefer: return=minimal" \
    "$BASE_URL/rest/v1/project_order_sewing_completions" \
    -d "$COMPLETION_PAYLOAD")"
  COMPLETION_CODE="${COMPLETION_RESPONSE##*$'\n'}"
  COMPLETION_BODY="${COMPLETION_RESPONSE%$'\n'*}"
  if [[ "$COMPLETION_CODE" != "201" && "$COMPLETION_CODE" != "200" ]]; then
    echo "Produksi completion insert failed for $completion (HTTP $COMPLETION_CODE): $COMPLETION_BODY" >&2
    exit 1
  fi
done

# Replaying the same completion ID must be rejected.
DUPLICATE_CODE="$(curl --silent --output /dev/null --write-out '%{http_code}' \
  -X POST -H "apikey: $ANON_KEY" -H "Authorization: Bearer $PROD_TOKEN" \
  -H "Content-Type: application/json" -H "Prefer: return=minimal" \
  "$BASE_URL/rest/v1/project_order_sewing_completions" \
  -d "{\"completion_id\":\"API-DONE-1\",\"assignment_id\":\"ASG-API\",\"completed_qty\":1,\"completed_at\":\"$COMPLETED_AT\"}")"
[[ "$DUPLICATE_CODE" == "409" || "$DUPLICATE_CODE" == "400" ]] || {
  echo "Duplicate completion should be rejected, got HTTP $DUPLICATE_CODE"; exit 1;
}
echo "PASS: duplicate completion ID is rejected"

# Produksi must not be able to modify an existing payroll source.
# Capture the response instead of curl --fail so PostgREST diagnostics are visible.
PROD_PAYROLL_RESPONSE="$(curl --silent --show-error --write-out '\\n%{http_code}' \
  -X PATCH -H "apikey: $ANON_KEY" -H "Authorization: Bearer $PROD_TOKEN" \
  -H "Content-Type: application/json" -H "Prefer: return=representation" \
  "$BASE_URL/rest/v1/project_order_payroll_sources?payroll_source_id=eq.PPS%3AAPI-DONE-1" \
  -d '{"amount":1}')"
PROD_PAYROLL_CODE="${PROD_PAYROLL_RESPONSE##*$'\\n'}"
PROD_PAYROLL_BODY="${PROD_PAYROLL_RESPONSE%$'\\n'*}"
if [[ "$PROD_PAYROLL_CODE" != "200" && "$PROD_PAYROLL_CODE" != "204" ]]; then
  echo "Produksi payroll-source update returned HTTP $PROD_PAYROLL_CODE: $PROD_PAYROLL_BODY" >&2
  exit 1
fi
PROD_PAYROLL_COUNT="$(jq 'length' <<<"${PROD_PAYROLL_BODY:-[]}")"
[[ "$PROD_PAYROLL_COUNT" -eq 0 ]] || {
  echo "Produksi must not be able to modify payroll source rows; response: $PROD_PAYROLL_BODY" >&2; exit 1;
}

# CS must not see payroll amounts; Owner sees both immutable 5,000-rate snapshots.
CS_PAYROLL="$(curl --fail --silent --show-error \
  -H "apikey: $ANON_KEY" -H "Authorization: Bearer $CS_TOKEN" \
  "$BASE_URL/rest/v1/project_order_payroll_sources?select=completion_id,amount")"
CS_PAYROLL_COUNT="$(jq 'length' <<<"$CS_PAYROLL")"
if [[ "$CS_PAYROLL_COUNT" -ne 0 ]]; then echo "CS must not see payroll amounts; got $CS_PAYROLL" >&2; exit 1; fi
echo "PASS: CS cannot read Owner-only payroll source rows"

OWNER_SOURCE="$(curl --fail --silent --show-error \
  -H "apikey: $ANON_KEY" -H "Authorization: Bearer $OWNER_TOKEN" \
  "$BASE_URL/rest/v1/project_order_payroll_sources?select=completion_id,qty,rate_per_piece,amount&completion_id=in.(API-DONE-1,API-DONE-2)")"
OWNER_SOURCE_COUNT="$(jq 'length' <<<"$OWNER_SOURCE")"
OWNER_SOURCE_QTY="$(jq '[.[].qty] | add' <<<"$OWNER_SOURCE")"
OWNER_SOURCE_AMOUNT="$(jq '[.[].amount] | add' <<<"$OWNER_SOURCE")"
if [[ "$OWNER_SOURCE_COUNT" -ne 2 || "$OWNER_SOURCE_QTY" != "2" || "$OWNER_SOURCE_AMOUNT" != "10000" ]]; then
  echo "Owner payroll source mismatch: rows=$OWNER_SOURCE_COUNT qty=$OWNER_SOURCE_QTY amount=$OWNER_SOURCE_AMOUNT body=$OWNER_SOURCE" >&2; exit 1;
fi
echo "PASS: Owner sees two completion batches totaling 2 pcs and Rp10,000"

echo "PASS: Auth sign-in, CS read/write/payroll RLS, Produksi partial completion batches, and Owner payroll-source totals"
