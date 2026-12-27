-- Unified notes + tasks schema. Preserves existing notes rows.

CREATE EXTENSION IF NOT EXISTS pg_trgm;

CREATE TABLE IF NOT EXISTS schema_migrations (
  name TEXT PRIMARY KEY,
  applied_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- Extend the existing notes table (created by the initial backend).
ALTER TABLE notes ADD COLUMN IF NOT EXISTS user_id TEXT NOT NULL DEFAULT 'local';
ALTER TABLE notes ADD COLUMN IF NOT EXISTS title TEXT;
ALTER TABLE notes ADD COLUMN IF NOT EXISTS is_task BOOLEAN NOT NULL DEFAULT false;
ALTER TABLE notes ADD COLUMN IF NOT EXISTS status TEXT NOT NULL DEFAULT 'active'
  CHECK (status IN ('active', 'completed'));
ALTER TABLE notes ADD COLUMN IF NOT EXISTS priority TEXT NOT NULL DEFAULT 'none'
  CHECK (priority IN ('none', 'low', 'medium', 'high'));
ALTER TABLE notes ADD COLUMN IF NOT EXISTS due_date DATE;
ALTER TABLE notes ADD COLUMN IF NOT EXISTS due_time TIME;
ALTER TABLE notes ADD COLUMN IF NOT EXISTS updated_at TIMESTAMPTZ NOT NULL DEFAULT now();
ALTER TABLE notes ADD COLUMN IF NOT EXISTS completed_at TIMESTAMPTZ;
ALTER TABLE notes ADD COLUMN IF NOT EXISTS is_archived BOOLEAN NOT NULL DEFAULT false;
ALTER TABLE notes ADD COLUMN IF NOT EXISTS is_deleted BOOLEAN NOT NULL DEFAULT false;
ALTER TABLE notes ADD COLUMN IF NOT EXISTS version INTEGER NOT NULL DEFAULT 1;
ALTER TABLE notes ADD COLUMN IF NOT EXISTS client_id TEXT;

-- Checklist items belonging to a note.
CREATE TABLE IF NOT EXISTS checklist_items (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  note_id UUID NOT NULL REFERENCES notes(id) ON DELETE CASCADE,
  client_id TEXT,
  text TEXT NOT NULL,
  is_completed BOOLEAN NOT NULL DEFAULT false,
  position INTEGER NOT NULL DEFAULT 0,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- Image attachment metadata. Binaries live on disk/object storage, not here.
CREATE TABLE IF NOT EXISTS attachments (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  note_id UUID NOT NULL REFERENCES notes(id) ON DELETE CASCADE,
  client_id TEXT,
  storage_path TEXT NOT NULL,
  thumbnail_path TEXT,
  file_name TEXT,
  mime_type TEXT,
  file_size BIGINT,
  position INTEGER NOT NULL DEFAULT 0,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- Indexes: user scoping, task filters, search, sync ordering.
CREATE UNIQUE INDEX IF NOT EXISTS idx_notes_client_id
  ON notes(client_id) WHERE client_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_notes_user_visible
  ON notes(user_id) WHERE NOT is_deleted;
CREATE INDEX IF NOT EXISTS idx_notes_task_due
  ON notes(due_date) WHERE is_task AND NOT is_deleted;
CREATE INDEX IF NOT EXISTS idx_notes_status_priority
  ON notes(status, priority) WHERE NOT is_deleted;
CREATE INDEX IF NOT EXISTS idx_notes_updated_at ON notes(updated_at);
CREATE INDEX IF NOT EXISTS idx_notes_title_trgm
  ON notes USING gin (title gin_trgm_ops);
CREATE INDEX IF NOT EXISTS idx_notes_content_trgm
  ON notes USING gin (content gin_trgm_ops);
CREATE UNIQUE INDEX IF NOT EXISTS idx_items_client_id
  ON checklist_items(client_id) WHERE client_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_items_note ON checklist_items(note_id, position);
CREATE INDEX IF NOT EXISTS idx_items_text_trgm
  ON checklist_items USING gin (text gin_trgm_ops);
CREATE UNIQUE INDEX IF NOT EXISTS idx_attachments_client_id
  ON attachments(client_id) WHERE client_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_attachments_note ON attachments(note_id, position);
