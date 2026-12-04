-- ============================================
-- ORGANIZATION CRUD HARDENING (Phase 94)
-- ============================================
-- departments / department_members were introduced in 002_chat_enterprise.sql.
-- This migration makes the CRUD surface (019) self-sufficient for databases
-- created before 002 ran, adds sibling-ordering indexes and keeps updated_at
-- fresh on all three organization tables.

CREATE TABLE IF NOT EXISTS organizations (
    id                  UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    logo_url            VARCHAR(1024) NOT NULL DEFAULT '',
    name                VARCHAR(255) NOT NULL DEFAULT '',
    homepage            VARCHAR(1024) NOT NULL DEFAULT '',
    introduction        TEXT NOT NULL DEFAULT '',
    create_time         TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at          TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS departments (
    department_id       VARCHAR(128) PRIMARY KEY,
    name                VARCHAR(255) NOT NULL DEFAULT '',
    face_url            VARCHAR(1024) NOT NULL DEFAULT '',
    parent_department_id VARCHAR(128) NOT NULL DEFAULT '',
    order_val           INTEGER NOT NULL DEFAULT 0,
    create_time         TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at          TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS department_members (
    id                  UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    user_id             VARCHAR(64) NOT NULL,
    department_id       VARCHAR(128) NOT NULL REFERENCES departments(department_id) ON DELETE CASCADE,
    position            VARCHAR(255) NOT NULL DEFAULT '',
    station             VARCHAR(255) NOT NULL DEFAULT '',
    order_val           INTEGER NOT NULL DEFAULT 0,
    entry_time          TIMESTAMPTZ,
    termination_time    TIMESTAMPTZ,
    create_time         TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at          TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    UNIQUE(user_id, department_id)
);

CREATE INDEX IF NOT EXISTS idx_departments_parent ON departments(parent_department_id);
CREATE INDEX IF NOT EXISTS idx_departments_parent_order ON departments(parent_department_id, order_val);
CREATE INDEX IF NOT EXISTS idx_dept_members_dept ON department_members(department_id);
CREATE INDEX IF NOT EXISTS idx_dept_members_user ON department_members(user_id);
CREATE INDEX IF NOT EXISTS idx_dept_members_user_order ON department_members(user_id, order_val);

-- Reuse the trigger function created by 009_incremental_sync.sql.
DROP TRIGGER IF EXISTS update_organizations_updated_at ON organizations;
CREATE TRIGGER update_organizations_updated_at
    BEFORE UPDATE ON organizations
    FOR EACH ROW EXECUTE FUNCTION update_updated_at_column();

DROP TRIGGER IF EXISTS update_departments_updated_at ON departments;
CREATE TRIGGER update_departments_updated_at
    BEFORE UPDATE ON departments
    FOR EACH ROW EXECUTE FUNCTION update_updated_at_column();

DROP TRIGGER IF EXISTS update_department_members_updated_at ON department_members;
CREATE TRIGGER update_department_members_updated_at
    BEFORE UPDATE ON department_members
    FOR EACH ROW EXECUTE FUNCTION update_updated_at_column();

-- Always keep exactly one organization row to update.
INSERT INTO organizations (name, introduction)
SELECT 'Default Organization', 'Default organization'
WHERE NOT EXISTS (SELECT 1 FROM organizations);

INSERT INTO departments (department_id, name, parent_department_id, order_val)
VALUES ('dept_root', 'Root', '', 0)
ON CONFLICT DO NOTHING;
