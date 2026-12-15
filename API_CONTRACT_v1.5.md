# Golden Hour Gap Map — API Contract

**Version:** 1.5  
**Status:** Consolidated Draft  
**API Version:** v1  
**Backend:** FastAPI + Supabase PostgreSQL + Supabase Auth + Supabase Storage  
**Frontend:** React + TypeScript + Leaflet  
**Data Pipeline:** Python + Pandas + GeoPandas  
**Routing:** Self-hosted OSRM

---

## 1. Overview

The API supports:

- Data-pack distribution and offline access.
- Hospital exception updates.
- Nearby hospital lookup.
- Anonymous case-event collection.
- Mock pre-arrival alerts.
- Gap analysis and GeoJSON visualization.
- What-if scenario analysis.
- Destination-card PDF/CSV exports.
- Administrative data management.
- Clinical rule approval.
- Data-pack publishing and rollback.

FastAPI is the trusted backend. Supabase provides PostgreSQL, authentication and object storage. Heavy geographic processing and gap calculations happen in the Python pipeline. The frontend supports offline operation using cached packs and IndexedDB.

## 2. API Conventions

Base path: `/v1`

- JSON requests and responses use `application/json`.
- Timestamps use ISO-8601 UTC.
- Dates use `YYYY-MM-DD`.
- HTTPS is mandatory.
- CORS permits only approved frontend origins.
- Every response includes `X-Request-Id`.
- Error responses include the same `request_id`.
- Raw GPS coordinates and personal information must never be stored in case events or application logs.

## 3. Authentication and Authorization

Supabase Auth handles login. Clients send:

`Authorization: Bearer <supabase_access_token>`

FastAPI verifies the JWT and retrieves the user's role from `profiles`. Roles are never accepted from request bodies.

| Role | Permissions |
|---|---|
| Public | Public reads, nearby lookup and permitted event/alert submissions |
| Viewer | Public permissions and authenticated application access |
| Reviewer | View rule sets and approve draft rules |
| Admin | Manage operational data, draft rules, gap analysis, reports and data packs |

**Endpoint permission rules:**

- `/v1/gaps`, `/v1/whatif` and `/v1/cards`: Admin only.
- Rule creation/editing: Admin only.
- Rule approval: Reviewer only. Admin cannot approve.
- Administrative data endpoints: Admin only.
- Public endpoints: No login unless explicitly stated.

**Security requirements:**

1. Supabase service-role key stays on the backend.
2. Service-role access bypasses RLS, so FastAPI must enforce permissions explicitly.
3. New profiles default to `viewer`.
4. Clients cannot assign or modify their own roles.
5. `case_events`, `mock_alerts` and administrative audit records have no direct client write policies.
6. Database RLS and backend authorization must enforce the same access boundaries.

### Database access modes

| Operation | Database identity |
|---|---|
| Public read APIs | Restricted server-side access |
| Normal authenticated reads | Caller JWT where RLS is required |
| Admin data operations | Service role after FastAPI role verification |
| Event and mock-alert writes | Service role after validation and abuse checks |
| Rule approval | Reviewer's own JWT, never service role |

## 4. Public and Operational APIs

### 4.1 Data Pack APIs

**GET `/v1/packs/{corridor}/manifest`**

Purpose: Retrieve the currently published pack metadata.

Authentication: Public.

Response:

```json
{
  "pack_id": "corridor-x",
  "version": "2026.12.1",
  "sha256": "<64-character-hex>",
  "demo": true,
  "built_at": "2026-12-15T10:00:00Z",
  "published_at": "2026-12-15T11:00:00Z"
}
```

Returns `404` when no published pack exists.

**GET `/v1/packs/{corridor}/{version}`**

Purpose: Download a specific immutable pack.

Authentication: Public.

Pack structure:

```json
{
  "pack_id": "corridor-x",
  "version": "2026.12.1",
  "demo": true,
  "built_at": "2026-12-15T10:00:00Z",
  "rules": {},
  "speed": {},
  "hospitals": {},
  "points": []
}
```

Each demand point contains its geographic coordinates and candidate hospitals with travel times and distances.

Rules:

- Only published versions are downloadable.
- Withdrawn versions return `404`.
- Older published versions remain downloadable.
- Published packs are immutable.
- The manifest response is generated from the authoritative PostgreSQL `current_packs` and `pack_versions` records.
- Storage contains the pack JSON, not a second authoritative manifest.
- The API computes or retrieves the stored SHA-256 from version metadata.
- Clients verify the downloaded bytes against the manifest before replacing their cached pack.
- Rollbacks may point to an older version. Clients must compare version and checksum, not assume version numbers always increase.

Cache headers may use:

`Cache-Control: public, max-age=31536000, immutable`

### 4.2 Hospital Exception API

**GET `/v1/exceptions/{corridor}`**

Purpose: Retrieve currently active hospital capability exceptions.

Authentication: Public.

A hospital belongs to a corridor when it appears in `travel_times` for demand points belonging to that corridor. This relationship can be cached.

An exception is active when:

- `from_ts` is null or has passed.
- `until_ts` is null or is in the future.

Response:

```json
{
  "corridor": "corridor-x",
  "as_of": "2026-12-15T10:00:00Z",
  "exceptions": [
    {
      "hospital_id": "H001",
      "capability": "trauma",
      "from_ts": "2026-12-15T06:00:00Z",
      "until_ts": "2026-12-15T18:00:00Z",
      "note": "CT scanner under maintenance"
    }
  ]
}
```

`reported_by` is never returned publicly. Public notes must not contain patient or personal information; standardized operational descriptions are preferred.

### 4.3 Nearby Hospital API

**POST `/v1/nearby`**

Purpose: Find suitable hospitals when the user is outside a supported corridor.

Authentication: Public, rate limited.

Request:

```json
{
  "lat": 13.0827,
  "lon": 80.2707,
  "category": "trauma",
  "limit": 5
}
```

Validation:

- Latitude: -90 to 90.
- Longitude: -180 to 180.
- Category must exist in the active rule set.
- `limit` defaults to 5; maximum 20.

Category and capability mapping:

- `category` is the application's logical requirement.
- The active rule set defines `category_capabilities`, mapping each category to its required hospital capabilities.
- For example, `trauma` may map to `["trauma", "icu"]`.
- A hospital is eligible only when all required capabilities are available.
- An active exception for any required capability makes that hospital ineligible.
- The mapping must be consistent between nearby lookup and normal data-pack decision logic.

Response:

```json
{
  "cands": [
    ["H001", 1320, 18400]
  ],
  "hospitals": {
    "H001": {
      "name_en": "Example Hospital",
      "lat": 13.08,
      "lon": 80.27,
      "ownership": "gov"
    }
  },
  "data_date": "2026-12-15"
}
```

Each candidate is `[hospital_id, seconds, metres]`.

Operational requirements:

- Use self-hosted OSRM in production.
- Never log or store submitted coordinates.
- Log only request ID, status and timing.
- If OSRM is unavailable, return `503`; the client falls back to its cached pack.
- Apply capability-specific exceptions before returning eligible candidates.

### 4.4 Anonymous Case Events API

**POST `/v1/events`**

Purpose: Submit batches of anonymous case events, including events queued during offline use.

Authentication: Public, rate limited.

Request:

```json
{
  "events": [
    {
      "case_id": "3f2b8c1e-9d4a-4e7b-8a21-5c6d7e8f9a0b",
      "seq": 1,
      "ts": "2026-12-15T10:05:00Z",
      "type": "case_started",
      "payload": {
        "category": "trauma"
      }
    }
  ]
}
```

Allowed event types:

| Event type | Allowed payload |
|---|---|
| `case_started` | `category`, `demand_point_id`, `rule_version`, `pack_version` |
| `destination_shown` | `hospital_id`, `rank` (1–10), `pack_version` |
| `destination_selected` | `hospital_id`, `override` (boolean), `pack_version` |
| `case_closed` | `outcome` (`arrived` or `cancelled`), `elapsed_seconds` (0–86400) |

All fields are validated against strict schemas. Unknown event types and fields are rejected with `422`.

For category-specific assessment answers, the approved rule-set schema must define the exact allowed answer fields, types and values. Until those schemas are approved, arbitrary `answers` objects and free text are not accepted.

**Database mapping:**

The existing `case_events` table remains unchanged:

| API field | Database column |
|---|---|
| `case_id` | `case_id` |
| `seq` | `seq` |
| `ts` | `ts` |
| `type` | `type` |
| `payload` | `payload` |

Additional event information, including demand point, category, rule version and pack version, belongs inside `payload`. No extra event columns are required.

Rules:

- `case_id` is a random client-generated UUID.
- `seq` starts at 1 and increases per case. Gaps are allowed.
- `ts` must not be more than 5 minutes in the future.
- No arbitrary past-age limit is applied; legitimate offline events must synchronize.
- Maximum 100 events per batch.
- Maximum 1 KB per event payload.
- Maximum overall JSON request body: 256 KB.
- No raw GPS, names, phone numbers or personal identifiers.
- All writes go through FastAPI using the service role.

Duplicate handling:

- Same `(case_id, seq)` and identical content: ignore and count as duplicate.
- Same `(case_id, seq)` with different content: reject the entire batch with `409`.
- All batch validation and writes happen transactionally.
- Duplicate events within the same incoming batch follow the same rules.

Response:

```json
{
  "accepted": 3,
  "duplicates": 1
}
```

### 4.5 Mock Alert API

**POST `/v1/alerts/mock`**

Purpose: Store demonstration pre-arrival alerts. No real notification is sent.

Authentication: Public, rate limited.

Request:

```json
{
  "hospital_id": "H001",
  "case_id": "3f2b8c1e-9d4a-4e7b-8a21-5c6d7e8f9a0b",
  "eta_seconds": 900,
  "category": "trauma",
  "alert_type": "arrival_notice"
}
```

Allowed alert types:

- `arrival_notice`
- `capacity_warning`
- `demo_test`

Rules:

- `hospital_id` and `eta_seconds` are required.
- Hospital must exist.
- `eta_seconds` must be a non-negative integer within the configured maximum.
- Category must be a known category.
- No free-text notes or patient information.
- `Idempotency-Key` header is required.
- Repeated requests with the same key and identical content return the original result.
- Reuse of the same key with different content returns `409`.
- Apply per-IP quotas and additional abuse protection, such as CAPTCHA or authenticated demo access.

Response:

```json
{
  "id": 42,
  "status": "stored",
  "mock": true
}
```

### 4.6 Gap Analysis API

**GET `/v1/gaps?category={category}&period={period}&run_id={run_id}`**

Purpose: Retrieve geographical gap-analysis results for dashboard visualization.

Authentication: Admin only.

Parameters:

- `category`: Required.
- `period`: Required.
- `run_id`: Optional; defaults to the latest completed run.

Response: GeoJSON `FeatureCollection`.

```json
{
  "type": "FeatureCollection",
  "features": [
    {
      "type": "Feature",
      "geometry": {
        "type": "Point",
        "coordinates": [80.2707, 13.0827]
      },
      "properties": {
        "demand_point_id": "DP001",
        "corridor_id": "corridor-x",
        "km": 12.5,
        "direction": "outbound",
        "black_spot": null,
        "category": "trauma",
        "period": "night",
        "gap_min": 14.2,
        "emergency_id": "H001",
        "suitable_id": "H007",
        "run_id": "uuid"
      }
    }
  ]
}
```

Coordinates use `[longitude, latitude]`.

`gap_min` may be null but cannot be negative. Invalid categories or periods return `422`.

### 4.7 What-if Analysis API

**POST `/v1/whatif`**

Purpose: Evaluate hypothetical changes to hospital accessibility.

Authentication: Admin only.

Request:

```json
{
  "corridor": "corridor-x",
  "category": "trauma",
  "period": "night",
  "changes": [
    {
      "type": "add_hospital",
      "lat": 12.9,
      "lon": 80.1,
      "capability": "trauma"
    },
    {
      "type": "remove_hospital",
      "hospital_id": "H003"
    },
    {
      "type": "add_capability",
      "hospital_id": "H004",
      "capability": "trauma"
    }
  ]
}
```

Response:

```json
{
  "baseline": {
    "mean_gap_min": 12.4,
    "max_gap_min": 31.0,
    "points_over_threshold": 18
  },
  "scenario": {
    "mean_gap_min": 8.9,
    "max_gap_min": 22.5,
    "points_over_threshold": 9
  },
  "delta": {
    "mean_gap_min": -3.5,
    "max_gap_min": -8.5,
    "points_over_threshold": -9
  },
  "geojson": {
    "type": "FeatureCollection",
    "features": []
  }
}
```

What-if calculations never modify live hospital records or `gap_results`.

### 4.8 Destination Cards API

**GET `/v1/cards?format={format}&corridor={corridor}`**

Purpose: Generate destination-card exports.

Authentication: Admin only.

Supported formats:

| Format | Content type |
|---|---|
| `pdf` | `application/pdf` |
| `csv` | `text/csv; charset=utf-8` |

Returns a downloadable file with `Content-Disposition`.

Unsupported formats return `422`; unknown corridors return `404`.

The final PDF layout and CSV column order must be agreed by the team before implementation.

### 4.9 Health Check

**GET `/v1/health`**

Authentication: Public.

Response:

```json
{
  "status": "ok"
}
```

Returns `503` if required database connectivity is unavailable. Does not expose internal infrastructure details.

---

## 5. Administrative APIs

All endpoints require Admin authentication unless explicitly marked Reviewer.

| Method | Endpoint | Purpose |
|---|---|---|
| GET | `/v1/admin/hospitals` | List hospitals |
| POST | `/v1/admin/hospitals` | Create hospital |
| PATCH | `/v1/admin/hospitals/{id}` | Update hospital |
| DELETE | `/v1/admin/hospitals/{id}` | Delete unreferenced hospital |
| GET | `/v1/admin/exceptions` | List active and expired exceptions |
| POST | `/v1/admin/exceptions` | Create exception |
| PATCH | `/v1/admin/exceptions/{id}` | Edit or end exception early |
| DELETE | `/v1/admin/exceptions/{id}` | Remove incorrect exception |
| GET | `/v1/admin/outcomes` | List outcomes |
| POST | `/v1/admin/outcomes` | Record outcome |
| GET | `/v1/admin/reports` | List transfer reports |
| POST | `/v1/admin/reports` | Create transfer report |
| PATCH | `/v1/admin/reports/{district}/{month}` | Correct transfer report |
| GET | `/v1/admin/rules` | List rule versions |
| GET | `/v1/admin/rules/{version}` | Get rule details |
| POST | `/v1/admin/rules` | Create draft rule |
| PATCH | `/v1/admin/rules/{version}` | Edit draft rule |
| POST | `/v1/admin/rules/{version}/approve` | Approve rule (Reviewer only) |
| POST | `/v1/admin/packs/publish` | Publish data pack |
| POST | `/v1/admin/packs/rollback` | Roll back published pack |

List endpoints support pagination.

### 5.1 Administrative Payloads

**POST `/v1/admin/hospitals`**

```json
{
  "id": "H001",
  "name_en": "Example Government Hospital",
  "name_ta": null,
  "lat": 13.0,
  "lon": 80.2,
  "address": null,
  "ownership": "gov",
  "phone": null,
  "is_emergency": true,
  "coords_checked": false,
  "source_id": 1
}
```

Required: `id`, `name_en`, `lat`, `lon`. Ownership: `gov` or `private`.

**POST `/v1/admin/exceptions`**

```json
{
  "hospital_id": "H001",
  "capability": "trauma",
  "from_ts": "2026-12-15T06:00:00Z",
  "until_ts": "2026-12-15T18:00:00Z",
  "note": "CT scanner under maintenance"
}
```

Required: `hospital_id`, `capability`. `until_ts` may be null for an open-ended exception. If both timestamps exist, `until_ts` must be later than `from_ts`.

`reported_by` is derived from the authenticated user. `reported_at` is set by the server.

**POST `/v1/admin/outcomes`**

```json
{
  "hospital_id": "H001",
  "capability": "trauma",
  "accepted": false,
  "reason": "No ICU bed available",
  "occurred_on": "2026-12-14",
  "source_id": 1
}
```

**POST `/v1/admin/reports`**

```json
{
  "district": "Chengalpattu",
  "month": "2026-11-01",
  "transfers": 27,
  "source_id": 1
}
```

`month` must be the first day of the month. Transfers must be non-negative. Duplicate district/month combinations return `409`.

### 5.2 Rule Draft Management

**POST `/v1/admin/rules`**

Creates a new rule version with `status = draft`.

**PATCH `/v1/admin/rules/{version}`**

Updates only a draft rule's `body`.

Rules:

- Admins can create and edit draft versions.
- Admins cannot approve rules.
- Approved versions cannot be edited or deleted.
- A change to an approved rule requires a new version.
- The active rule schema must define category-to-capability mappings and category-specific answer schemas.

### 5.3 Rule Approval

**POST `/v1/admin/rules/{version}/approve`**

Authentication: Reviewer only.

No request body is required.

Response:

```json
{
  "version": "2026.12-r1",
  "status": "approved",
  "approved_by": "reviewer-user-uuid",
  "approved_on": "2026-12-15T10:30:00Z"
}
```

The backend must call the approval function using the Reviewer's own JWT, not the service-role key. This preserves `auth.uid()` and allows the database to verify the real Reviewer identity.

Database protection:

- Remove the existing Admin `ALL` policy on `rule_sets`.
- Admin SELECT: all rule sets.
- Admin INSERT: draft rows only, with null approval fields.
- Admin UPDATE: draft rows only; new row must also remain draft with null approval fields.
- Admin DELETE: draft rows only.
- Reviewer SELECT: all rule sets.
- Remove direct Reviewer UPDATE permissions.
- Approval is permitted only through `approve_rule_set(version)`.
- The function verifies `auth.uid()` and Reviewer role, checks draft status and sets approval metadata.
- The function uses `SECURITY DEFINER`, a fixed safe `search_path`, schema-qualified objects and restricted execution grants.
- Revoke execute from `PUBLIC` and untrusted roles.
- A database trigger prevents changes or deletion of approved rule sets, including through service-role connections.
- The trigger must protect `body`, `status`, `approved_by` and `approved_on` from unauthorized modification.

### 5.4 Data-Pack Publishing

**POST `/v1/admin/packs/publish`**

Request:

```json
{
  "corridor": "corridor-x",
  "version": "2026.12.1",
  "rules_version": "2026.12-r1",
  "demo": false
}
```

Rules:

- Build and validate the pack.
- Calculate SHA-256.
- Upload pack JSON to Supabase Storage.
- Verify the uploaded object.
- Insert immutable version metadata into `pack_versions`.
- Update `current_packs` in a PostgreSQL transaction.
- Production packs require approved rules.
- Existing versions cannot be overwritten.
- The current pointer changes only after successful upload and verification.

Storage and PostgreSQL cannot participate in one shared atomic transaction. Therefore:

1. Upload the immutable object.
2. Verify the object and checksum.
3. Commit version metadata and current pointer in a database transaction.
4. If the database transaction fails, leave the previous pointer unchanged.
5. Record failed uploads for cleanup.
6. A scheduled cleanup job deletes unreferenced objects older than a safe grace period, after confirming they are not referenced by `pack_versions`.

### 5.5 Data-Pack Rollback

**POST `/v1/admin/packs/rollback`**

Request:

```json
{
  "corridor": "corridor-x",
  "to_version": "2026.11.3",
  "withdraw_replaced": false
}
```

Rules:

- Target must exist and have `published` status.
- Reverify the target checksum.
- Production target rules must still be approved.
- Update only the current pointer.
- Optionally mark the replaced version as `withdrawn`.
- A withdrawn version cannot become current again.
- Rolling back to the already-current version returns `409`.

---

## 6. Database Schema and Required Changes

The existing schema contains 13 tables:

`sources`, `hospitals`, `designations`, `hospital_exceptions`, `hospital_outcomes`, `corridors`, `demand_points`, `travel_times`, `rule_sets`, `gap_results`, `case_events`, `transfer_reports`, `profiles`.

### 6.1 Existing Table Corrections

| Table | Required correction |
|---|---|
| `profiles` | Default role to `viewer`; prevent self-assignment of privileged roles |
| `gap_results` | Remove public SELECT policy |
| `rule_sets` | Replace Admin ALL and Reviewer UPDATE policies with restricted policies |
| `case_events` | Keep RLS enabled and no client policies |
| `hospital_exceptions` | Keep public reads limited to active exceptions |
| `hospitals` | Use restrictive deletion when historical records reference a hospital |
| `demand_points` | Preserve referenced points used by historical records |

Use restrictive foreign keys instead of soft deletion in this version. A hospital or demand point cannot be deleted while referenced by historical records, travel times, gap results, events or published data. Return `409` when deletion is blocked.

### 6.2 New Table: `mock_alerts`

| Column | Type | Rules |
|---|---|---|
| `id` | bigint | Primary key, identity |
| `hospital_id` | text | NOT NULL, FK hospitals |
| `case_id` | uuid | Nullable |
| `eta_seconds` | integer | NOT NULL, check >= 0 |
| `category` | text | Nullable |
| `alert_type` | text | NOT NULL, allowed alert types |
| `idempotency_key` | text | NOT NULL, unique |
| `request_hash` | text | NOT NULL |
| `created_at` | timestamptz | Default now() |

RLS enabled, no client policies. Writes only through FastAPI.

### 6.3 New Table: `pack_versions`

| Column | Type | Rules |
|---|---|---|
| `corridor_id` | text | FK corridors, composite primary key |
| `version` | text | Composite primary key |
| `sha256` | text | NOT NULL, 64 hex characters |
| `storage_path` | text | NOT NULL |
| `rules_version` | text | FK rule_sets |
| `demo` | boolean | NOT NULL |
| `status` | text | `published` or `withdrawn` |
| `built_at` | timestamptz | NOT NULL |
| `published_by` | uuid | FK auth.users |
| `published_at` | timestamptz | NOT NULL |

RLS enabled. Public access is through FastAPI endpoints only.

### 6.4 New Table: `current_packs`

| Column | Type | Rules |
|---|---|---|
| `corridor_id` | text | Primary key, FK corridors |
| `version` | text | NOT NULL, composite FK to pack_versions |
| `set_by` | uuid | FK auth.users |
| `set_at` | timestamptz | Default now() |

The pointer must reference a published version belonging to the same corridor. Use a database constraint or trigger to prevent pointing to withdrawn versions.

### 6.5 New Table: `audit_log`

| Column | Type | Rules |
|---|---|---|
| `id` | bigint | Primary key, identity |
| `actor_id` | uuid | Nullable, FK auth.users |
| `action` | text | NOT NULL |
| `entity_type` | text | NOT NULL |
| `entity_id` | text | NOT NULL |
| `request_id` | text | NOT NULL |
| `details` | jsonb | NOT NULL, sanitized |
| `created_at` | timestamptz | Default now() |

Record administrative changes, rule approvals, pack publishing and rollback. Do not store secrets, raw coordinates or patient information. Audit records are append-only and not directly accessible to clients.

### 6.6 Migration Requirements

- Verify existing rows before adding `NOT NULL` constraints.
- Backfill missing values only using valid, documented defaults.
- Verify identity/sequence behaviour for existing bigint IDs.
- Add required indexes and foreign keys.
- Enable RLS on new tables.
- Do not create broad public write policies.
- Test migrations against a copy of the current database before production.

---

## 7. Offline Support

- Cache the application shell and published data packs.
- Verify SHA-256 before activating a new pack.
- Keep the previous valid pack until the new pack is verified.
- Queue case events in IndexedDB.
- Synchronize events when connectivity returns.
- Use `(case_id, seq)` for idempotency.
- Do not discard valid offline events because they are older than 30 days.
- Reject timestamps more than 5 minutes in the future.
- Keep exceptions separate from immutable packs so operational updates can be refreshed independently.

## 8. Error Handling

Standard error response:

```json
{
  "error": {
    "code": "validation_failed",
    "message": "Invalid request",
    "details": [
      {
        "field": "until_ts",
        "issue": "must be after from_ts"
      }
    ]
  },
  "request_id": "uuid"
}
```

| Status | Meaning |
|---|---|
| 200 | Success |
| 201 | Created |
| 400 | Malformed request |
| 401 | Missing or invalid authentication |
| 403 | Insufficient permissions |
| 404 | Resource not found |
| 409 | Conflict |
| 413 | Request too large |
| 422 | Validation failure |
| 429 | Rate limit exceeded |
| 500 | Internal server error |
| 503 | Database or OSRM unavailable |

Never expose stack traces, SQL errors, internal credentials or secrets.

## 9. Pagination and Filtering

List endpoints accept:

- `limit`: default 50, maximum 200.
- `offset`: default 0.

Response:

```json
{
  "items": [],
  "total": 0,
  "limit": 50,
  "offset": 0
}
```

Supported filters:

- Hospitals: ownership, emergency status.
- Exceptions: hospital ID, capability, active status.
- Outcomes: hospital ID, date range.
- Reports: district, month range.
- Rules: version, status.

Sorting must use an explicit server-side field allowlist.

## 10. Rate Limits and Request Sizes

Proposed initial limits:

| Endpoint | Limit |
|---|---|
| `POST /v1/nearby` | 30 requests/minute/IP |
| `POST /v1/events` | 60 requests/minute/IP |
| `POST /v1/alerts/mock` | 20 requests/minute/IP |
| Public GET endpoints | 120 requests/minute/IP |
| Admin/Reviewer endpoints | 300 requests/minute/user |

- Limits are starting values and must be tuned using observed traffic.
- Return `429` with `Retry-After`.
- Maximum JSON body: 256 KB.
- Events: maximum 100 per batch and 1 KB per payload.
- Oversized requests return `413`.

## 11. Security and Privacy Requirements

- Never expose the service-role key to the frontend.
- Verify all JWTs and roles on the backend.
- Enforce RLS for direct client access.
- Keep case events and administrative writes backend-only.
- Strictly validate event and alert payloads.
- Never store raw GPS or patient-identifying data.
- Restrict CORS to approved frontend origins.
- Use HTTPS.
- Apply rate limits and abuse protection.
- Maintain append-only administrative audit logs.
- Protect approved rules against modification and deletion.
- Use restrictive foreign keys to preserve historical consistency.
- Store credentials in environment variables or a secure secret manager.

## 12. Implementation and Testing Checklist

1. Apply and verify database migrations.
2. Test profile creation and role restrictions.
3. Test Admin and Reviewer authorization separately.
4. Verify Admin cannot approve a rule through any write path.
5. Verify approved rules cannot be edited or deleted, including through service-role connections.
6. Test draft creation and editing.
7. Test nearby lookup with category-to-capability mapping.
8. Test active exceptions against each required capability.
9. Test offline event synchronization, future timestamps and duplicate conflicts.
10. Test mock-alert idempotency and abuse protection.
11. Test pack publishing, checksums, rollback and orphan cleanup.
12. Test GeoJSON gap responses and PDF/CSV exports.
13. Test RLS and service-role access boundaries.
14. Test offline fallback when the backend or OSRM is unavailable.

## 13. Proposed Items Requiring Team Approval

The following are proposed implementation details rather than confirmed architecture requirements:

1. Admin GET, PATCH and DELETE endpoints.
2. Additional draft-rule management endpoints.
3. `mock_alerts`, `pack_versions`, `current_packs` and `audit_log` tables.
4. Exact category-to-capability mappings.
5. Category-specific assessment answer schemas.
6. Mock-alert types and idempotency policy.
7. Rate limits and request-size limits.
8. Audit-log retention and case-event retention.
9. Destination-card PDF layout and CSV column order.
10. Exact what-if thresholds and scenario validation rules.

---

**Final Architecture**

React + TypeScript + Leaflet frontend → FastAPI trusted backend → Supabase PostgreSQL, Auth and Storage.

Python + GeoPandas handles geographic preprocessing and gap calculations. Self-hosted OSRM provides road-network routing. The frontend uses verified data packs and IndexedDB for offline operation.

**Source of truth:** This Version 1.5 document supersedes API Contract v1.2 and the intermediate v1.3/v1.4 drafts. Changes must be made to this document rather than maintained in competing contract files.

**Status:** Consolidated implementation draft. Final production approval requires team agreement on the proposed items and successful security, migration and integration testing.