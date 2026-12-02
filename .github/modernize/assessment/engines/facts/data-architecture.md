# Data Architecture & Persistence Layer

> **Implementation status:** Supabase client integration and the initial schema migration are present in the repository. The migration still needs to be applied to the Supabase project, and the workbook data must be imported by an owner after setup.

The dashboard uses Supabase PostgreSQL with Supabase Auth and row-level security (RLS), accessed by the Vercel-hosted frontend through the Supabase client. The browser does not bundle inventory values; Supabase is the authoritative data store.

## Database Configuration

| Service/Module | DB Type | Profile | Driver | Connection | Migration Tool |
|---|---|---|---|---|---|
| Dashboard frontend | PostgreSQL | Production | Supabase JS client / PostgREST | Supabase project URL and publishable key in frontend configuration; RLS required | Versioned SQL migrations |
| Supabase data layer | PostgreSQL | Production | Supabase-managed | Supabase project URL; RLS required | Versioned SQL migrations |
| Authentication | Supabase Auth | Production | Supabase client | Supabase Auth session | Supabase-managed |

The Vercel frontend must never contain a Supabase service-role key. Public reads are disabled; all data access requires an authenticated user. RLS is the security boundary, not the UI.

## Data Ownership per Service

| Service | Tables Owned | ORM Framework | Caching | Notes |
|---|---|---|---|---|
| Vercel dashboard | None | None; Supabase JS client | None | Displays authenticated data and invokes the owner-only save RPC |
| Supabase PostgreSQL | `user_roles`, `week_slots`, `inventory_revisions` | None | None | Authoritative store; RLS protects every exposed table |
| Supabase Auth | `auth.users` | Supabase-managed | Supabase-managed | User creation should be invitation/admin controlled; users cannot assign themselves the owner role |

## Entity Model

The two existing sheets become dataset values (`main` and `archive`). Each scheduled slot identifies a dataset, ISO year, ISO week, and color. The main sheet's existing yearless rows are assigned ISO year 2026 for migration, as confirmed by the user. Blank future slots remain schedule rows; only completed data is written as an inventory revision.

`inventory_revisions` stores a complete snapshot of the entered values. Derived values (total stock, good stock, new netfoam, reuse, and ending balance) should be calculated consistently in a database view or application calculation, rather than independently stored and allowed to drift. An edit creates a new revision with a required reason. The earlier revision remains available.

<!-- mermaid-checked: every attribute is `<type> <name> [<key>] ["<description>"]` with at most one of PK/FK/UK, no \n in descriptions, no {} in descriptions, every relationship label is double-quoted -->
```mermaid
erDiagram
    UserAccount ||--o| UserRole : "has role"
    UserAccount ||--o{ WeekSlot : "creates schedule"
    UserAccount ||--o{ InventoryRevision : "records change"
    WeekSlot ||--o{ InventoryRevision : "has versions"
    UserAccount {
        uuid id PK
    }
    UserRole {
        uuid userId PK "also FK to UserAccount"
        string role
        timestamp createdAt
    }
    WeekSlot {
        uuid id PK
        string dataset
        int isoYear
        int isoWeek
        string color
        uuid createdBy FK
        timestamp createdAt
    }
    InventoryRevision {
        uuid id PK
        uuid slotId FK
        int revisionNo
        bigint openingStock
        bigint incomingAmount
        bigint rejectAmount
        bigint plannedTotal
        bigint plannedPg1
        bigint plannedPg2
        string changeReason
        uuid createdBy FK
        timestamp createdAt
    }
```

### Proposed constraints and behavior

- `week_slots` has a unique key on `(dataset, iso_year, iso_week, color)`. The color is part of the key because the source workbook can contain more than one color for a week.
- `iso_year` and `iso_week` are explicit for both datasets. A view derives the Monday-Sunday date range from the ISO week; dates are not separately editable.
- `inventory_revisions` is unique on `(slot_id, revision_no)` and stores all input values as a snapshot. Numeric values are non-negative; PG1 and PG2 are either both present or both null. When present, their sum must equal `planned_total`.
- Revision 1 is the initial save. Revision 2 onward requires a non-empty correction reason.
- Authenticated users can read. Only users with the server-controlled `owner` role can create schedule slots or revisions. No client role can update or delete existing revisions.
- The owner-only `save_inventory_revision` function finds or creates the slot and appends a revision atomically. Callers pass the revision they edited; stale edits are rejected instead of silently overwriting a newer correction.
- The UI should show the permanent-save warning before calling this function. That confirmation is a UX safeguard; RLS and append-only database permissions enforce the actual protection.
- A `current_inventory` view selects the latest revision per slot and must be created with invoker security so underlying RLS remains enforced.

## Key Repository Methods

The frontend currently calls Supabase directly through the client. Authorization is enforced again in PostgreSQL:

| Service | Repository | Notable Methods | Purpose |
|---|---|---|---|
| Dashboard frontend | Supabase client | `current_inventory.select()`, `save_inventory_revision(...)` | Load current snapshots and call the atomic RPC to append a revision |
| Dashboard frontend | Supabase client | `user_roles.select("role")` | Display the signed-in user's role; not an authorization substitute for RLS |

## Caching Strategy

No application cache is planned. Supabase/PostgreSQL is the source of truth; the browser may keep data in memory for rendering but should refresh after a save and must not treat `localStorage` as authoritative. Avoid caching authenticated inventory across users or sessions.

## Data Ownership Boundaries

This is a single shared Supabase PostgreSQL database owned by the inventory application. Vercel serves the static frontend; it does not own or proxy inventory data. Supabase Auth owns identity, while `user_roles` maps authenticated UUIDs to application roles. The browser uses only the publishable/anon key, and RLS restricts reads to authenticated users and writes to owners.

The role table must not be writable by regular clients. A secure `is_owner()` helper may read it using a fixed `search_path`; role assignment is performed by a trusted administrator through Supabase tooling. Disable public self-registration and use admin-issued invitations. Do not grant the frontend service-role credentials.

### Data Classification & Sensitivity

| Entity | Sensitive Fields | Classification (PII/PHI/PCI/None) | Controls in Place |
|---|---|---|---|
| `week_slots` | Inventory schedule and color | None | Authenticated read policy; owner-only insert |
| `inventory_revisions` | Inventory quantities, `created_by` UUID | None / internal business data | Authenticated read policy; owner-only append; no update/delete |
| `user_roles` | User UUID and role | PII-linked identifier | Authenticated user can read own role; trusted admin assigns roles |
| `auth.users` | Email and authentication data | PII | Supabase Auth controls; application does not copy passwords or expose service-role access |

## Migration and Open Decisions

Before creating production tables, export a JSON backup from every browser that has edits; browser-local changes are not automatically available to Supabase. Seed schedule slots from the existing workbook, map the main sheet's yearless rows to 2026, and preserve the archive sheet's explicit years. Import completed values as revision 1. Validate duplicate natural keys and resolve them before inserting.

This implementation assumes one owner/admin role and no hard-delete workflow. If another owner role or a separate data-entry role is needed, add it before applying the migration. The schema is in [the SQL migration](../../../../../supabase/migrations/20261202211500_inventory_schema.sql); it has not yet been applied to a Supabase project. Existing browser-local edits are not transferred automatically; import historical workbook data after deploying the schema and setting up the owner account.
