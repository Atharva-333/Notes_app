import 'dotenv/config';
import express from 'express';
import cors from 'cors';
import pg from 'pg';
import { WebSocketServer } from 'ws';
import multer from 'multer';
import { mkdir, writeFile, unlink } from 'node:fs/promises';
import path from 'node:path';
import { randomUUID } from 'node:crypto';
import { fileURLToPath } from 'node:url';
import { Jimp } from 'jimp';

const { Pool } = pg;
const __dirname = path.dirname(fileURLToPath(import.meta.url));
const UPLOAD_DIR = path.join(__dirname, 'uploads');
const THUMB_DIR = path.join(UPLOAD_DIR, 'thumbs');
const APP_TOKEN = process.env.APP_TOKEN;
const USER_ID = 'local';

if (!APP_TOKEN) {
  console.error('APP_TOKEN is not set in backend/.env');
  process.exit(1);
}

const pool = new Pool({
  connectionString: process.env.DATABASE_URL,
  ssl: { rejectUnauthorized: false },
});

const app = express();
app.use(cors());
app.use(express.json({ limit: '5mb' }));

// ---------- Auth ----------
function requireAuth(req, res, next) {
  const header = req.headers.authorization ?? '';
  const token = header.startsWith('Bearer ') ? header.slice(7) : '';
  if (token !== APP_TOKEN) {
    return res.status(401).json({ error: 'unauthorized' });
  }
  next();
}
app.use('/api', requireAuth);

// ---------- Realtime ----------
const wss = new WebSocketServer({ noServer: true });
const sockets = new Set();

function broadcast(event) {
  const payload = JSON.stringify(event);
  for (const ws of sockets) {
    if (ws.readyState === ws.OPEN) ws.send(payload);
  }
}

function noteChanged(noteId) {
  broadcast({ type: 'note.upsert', noteId });
}
function noteDeleted(noteId) {
  broadcast({ type: 'note.delete', noteId });
}

// ---------- Helpers ----------
const NOTE_FIELDS = [
  'title',
  'content',
  'is_task',
  'status',
  'priority',
  'due_date',
  'due_time',
  'is_archived',
];

async function getNoteWithChildren(id) {
  const noteRes = await pool.query(
    `SELECT id, user_id, title, content, is_task, status, priority,
            due_date::text AS due_date, due_time::text AS due_time,
            created_at, updated_at, completed_at,
            is_archived, is_deleted, version, client_id
     FROM notes WHERE id = $1 AND user_id = $2 AND NOT is_deleted`,
    [id, USER_ID]
  );
  const note = noteRes.rows[0];
  if (!note) return null;
  const items = await pool.query(
    `SELECT id, note_id, text, is_completed, position, created_at, updated_at, client_id
     FROM checklist_items WHERE note_id = $1 ORDER BY position, created_at`,
    [id]
  );
  const attachments = await pool.query(
    `SELECT id, note_id, storage_path, thumbnail_path, file_name, mime_type,
            file_size, position, created_at
     FROM attachments WHERE note_id = $1 ORDER BY position, created_at`,
    [id]
  );
  return { ...note, checklist_items: items.rows, attachments: attachments.rows };
}

// ---------- Notes ----------
app.get('/api/notes', async (req, res, next) => {
  try {
    const { filter = 'all', q = '' } = req.query;
    const params = [USER_ID];
    const where = ['user_id = $1', 'NOT is_deleted'];

    switch (filter) {
      case 'archived':
        where.push('is_archived');
        break;
      case 'tasks':
        where.push('is_task', 'NOT is_archived');
        break;
      case 'active_tasks':
        where.push("is_task AND status = 'active'", 'NOT is_archived');
        break;
      case 'completed':
        where.push("status = 'completed'", 'NOT is_archived');
        break;
      case 'today':
        where.push('is_task', "status = 'active'", 'due_date = CURRENT_DATE', 'NOT is_archived');
        break;
      case 'upcoming':
        where.push('is_task', "status = 'active'", 'due_date > CURRENT_DATE', 'NOT is_archived');
        break;
      case 'overdue':
        where.push('is_task', "status = 'active'", 'due_date < CURRENT_DATE', 'NOT is_archived');
        break;
      case 'all':
      default:
        where.push('NOT is_archived');
    }

    if (q.trim()) {
      params.push(`%${q.trim()}%`);
      where.push(
        `(title ILIKE $${params.length} OR content ILIKE $${params.length}
          OR EXISTS (SELECT 1 FROM checklist_items ci
                     WHERE ci.note_id = n.id AND ci.text ILIKE $${params.length}))`
      );
    }

    const { rows } = await pool.query(
      `SELECT n.id, n.title, n.content, n.is_task, n.status, n.priority,
              n.due_date::text AS due_date, n.due_time::text AS due_time,
              n.created_at, n.updated_at, n.completed_at,
              n.is_archived, n.version,
              (SELECT COUNT(*)::int FROM checklist_items ci WHERE ci.note_id = n.id) AS item_count,
              (SELECT COUNT(*)::int FROM checklist_items ci
                WHERE ci.note_id = n.id AND ci.is_completed) AS items_done,
              (SELECT COUNT(*)::int FROM attachments a WHERE a.note_id = n.id) AS attachment_count,
              (SELECT a.thumbnail_path FROM attachments a
                WHERE a.note_id = n.id ORDER BY a.position, a.created_at LIMIT 1) AS thumb
       FROM notes n
       WHERE ${where.join(' AND ')}
       ORDER BY n.is_task DESC, n.due_date ASC NULLS LAST, n.updated_at DESC
       LIMIT 500`,
      params
    );
    res.json(rows);
  } catch (err) {
    next(err);
  }
});

app.post('/api/notes', async (req, res, next) => {
  try {
    const b = req.body ?? {};
    if (b.client_id) {
      const existing = await pool.query(
        'SELECT id FROM notes WHERE client_id = $1 AND user_id = $2',
        [b.client_id, USER_ID]
      );
      if (existing.rows[0]) {
        return res.status(200).json(await getNoteWithChildren(existing.rows[0].id));
      }
    }
    // Allow client-generated UUIDs so offline-created entities keep stable ids.
    const UUID_RE =
      /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
    const clientId = UUID_RE.test(b.id ?? '') ? b.id : null;
    const { rows } = await pool.query(
      `INSERT INTO notes (id, user_id, client_id, title, content, is_task, status,
                          priority, due_date, due_time, is_archived)
       VALUES (COALESCE($11::uuid, gen_random_uuid()), $1,$2,$3,$4,$5,$6,$7,$8,$9,$10)
       RETURNING id`,
      [
        USER_ID,
        b.client_id ?? null,
        b.title ?? null,
        b.content ?? '',
        !!b.is_task,
        b.status === 'completed' ? 'completed' : 'active',
        ['none', 'low', 'medium', 'high'].includes(b.priority) ? b.priority : 'none',
        b.due_date || null,
        b.due_time || null,
        !!b.is_archived,
        clientId,
      ]
    );
    const note = await getNoteWithChildren(rows[0].id);
    noteChanged(note.id);
    res.status(201).json(note);
  } catch (err) {
    next(err);
  }
});

app.get('/api/notes/:id', async (req, res, next) => {
  try {
    const note = await getNoteWithChildren(req.params.id);
    if (!note) return res.status(404).json({ error: 'not found' });
    res.json(note);
  } catch (err) {
    next(err);
  }
});

app.put('/api/notes/:id', async (req, res, next) => {
  try {
    const b = req.body ?? {};
    const sets = [];
    const params = [req.params.id, USER_ID];
    for (const f of NOTE_FIELDS) {
      if (b[f] !== undefined) {
        params.push(b[f]);
        sets.push(`${f} = $${params.length}`);
      }
    }
    if (sets.length === 0) {
      return res.status(400).json({ error: 'nothing to update' });
    }
    sets.push('updated_at = now()');
    sets.push('version = version + 1');
    if (b.status === 'completed') sets.push('completed_at = COALESCE(completed_at, now())');
    if (b.status === 'active') sets.push('completed_at = NULL');

    const { rowCount } = await pool.query(
      `UPDATE notes SET ${sets.join(', ')}
       WHERE id = $1 AND user_id = $2 AND NOT is_deleted`,
      params
    );
    if (rowCount === 0) return res.status(404).json({ error: 'not found' });
    const note = await getNoteWithChildren(req.params.id);
    noteChanged(note.id);
    res.json(note);
  } catch (err) {
    next(err);
  }
});

// Soft delete (recoverable) — permanent removal via /permanent
app.delete('/api/notes/:id', async (req, res, next) => {
  try {
    const { rowCount } = await pool.query(
      `UPDATE notes SET is_deleted = true, updated_at = now(), version = version + 1
       WHERE id = $1 AND user_id = $2 AND NOT is_deleted`,
      [req.params.id, USER_ID]
    );
    if (rowCount === 0) return res.status(404).json({ error: 'not found' });
    noteDeleted(req.params.id);
    res.status(204).end();
  } catch (err) {
    next(err);
  }
});

app.post('/api/notes/:id/restore', async (req, res, next) => {
  try {
    const { rowCount } = await pool.query(
      `UPDATE notes SET is_deleted = false, updated_at = now(), version = version + 1
       WHERE id = $1 AND user_id = $2 AND is_deleted`,
      [req.params.id, USER_ID]
    );
    if (rowCount === 0) return res.status(404).json({ error: 'not found' });
    noteChanged(req.params.id);
    res.json(await getNoteWithChildren(req.params.id));
  } catch (err) {
    next(err);
  }
});

app.delete('/api/notes/:id/permanent', async (req, res, next) => {
  try {
    const { rowCount } = await pool.query(
      'DELETE FROM notes WHERE id = $1 AND user_id = $2',
      [req.params.id, USER_ID]
    );
    if (rowCount === 0) return res.status(404).json({ error: 'not found' });
    noteDeleted(req.params.id);
    res.status(204).end();
  } catch (err) {
    next(err);
  }
});

// ---------- Checklist items ----------
app.post('/api/notes/:id/items', async (req, res, next) => {
  try {
    const noteId = req.params.id;
    const note = await pool.query(
      'SELECT id FROM notes WHERE id = $1 AND user_id = $2 AND NOT is_deleted',
      [noteId, USER_ID]
    );
    if (!note.rows[0]) return res.status(404).json({ error: 'note not found' });

    const b = req.body ?? {};
    if (b.client_id) {
      const existing = await pool.query(
        'SELECT id FROM checklist_items WHERE client_id = $1',
        [b.client_id]
      );
      if (existing.rows[0]) {
        return res.status(200).json({ id: existing.rows[0].id });
      }
    }
    const pos = await pool.query(
      'SELECT COALESCE(MAX(position), -1) + 1 AS next FROM checklist_items WHERE note_id = $1',
      [noteId]
    );
    const UUID_RE =
      /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
    const itemId = UUID_RE.test(b.id ?? '') ? b.id : null;
    const { rows } = await pool.query(
      `INSERT INTO checklist_items (id, note_id, client_id, text, position)
       VALUES (COALESCE($5::uuid, gen_random_uuid()), $1,$2,$3,$4) RETURNING id`,
      [noteId, b.client_id ?? null, String(b.text ?? '').trim(), b.position ?? pos.rows[0].next, itemId]
    );
    await pool.query(
      'UPDATE notes SET updated_at = now(), version = version + 1 WHERE id = $1',
      [noteId]
    );
    noteChanged(noteId);
    res.status(201).json({ id: rows[0].id });
  } catch (err) {
    next(err);
  }
});

app.put('/api/items/:id', async (req, res, next) => {
  try {
    const b = req.body ?? {};
    const sets = [];
    const params = [req.params.id];
    for (const [col, val] of [
      ['text', b.text],
      ['is_completed', b.is_completed],
      ['position', b.position],
    ]) {
      if (val !== undefined) {
        params.push(val);
        sets.push(`${col} = $${params.length}`);
      }
    }
    if (sets.length === 0) return res.status(400).json({ error: 'nothing to update' });
    sets.push('updated_at = now()');
    const { rows } = await pool.query(
      `UPDATE checklist_items SET ${sets.join(', ')} WHERE id = $1 RETURNING note_id`,
      params
    );
    if (!rows[0]) return res.status(404).json({ error: 'not found' });
    await pool.query(
      'UPDATE notes SET updated_at = now(), version = version + 1 WHERE id = $1',
      [rows[0].note_id]
    );
    noteChanged(rows[0].note_id);
    res.json({ id: req.params.id });
  } catch (err) {
    next(err);
  }
});

app.delete('/api/items/:id', async (req, res, next) => {
  try {
    const { rows } = await pool.query(
      'DELETE FROM checklist_items WHERE id = $1 RETURNING note_id',
      [req.params.id]
    );
    if (!rows[0]) return res.status(404).json({ error: 'not found' });
    await pool.query(
      'UPDATE notes SET updated_at = now(), version = version + 1 WHERE id = $1',
      [rows[0].note_id]
    );
    noteChanged(rows[0].note_id);
    res.status(204).end();
  } catch (err) {
    next(err);
  }
});

app.post('/api/notes/:id/items/reorder', async (req, res, next) => {
  try {
    const ids = req.body?.ids;
    if (!Array.isArray(ids)) return res.status(400).json({ error: 'ids required' });
    const client = await pool.connect();
    try {
      await client.query('BEGIN');
      for (let i = 0; i < ids.length; i++) {
        await client.query(
          'UPDATE checklist_items SET position = $1, updated_at = now() WHERE id = $2 AND note_id = $3',
          [i, ids[i], req.params.id]
        );
      }
      await client.query('COMMIT');
    } catch (e) {
      await client.query('ROLLBACK');
      throw e;
    } finally {
      client.release();
    }
    noteChanged(req.params.id);
    res.status(204).end();
  } catch (err) {
    next(err);
  }
});

// ---------- Attachments ----------
await mkdir(UPLOAD_DIR, { recursive: true });
await mkdir(THUMB_DIR, { recursive: true });

const upload = multer({
  storage: multer.memoryStorage(),
  limits: { fileSize: 15 * 1024 * 1024 },
});

const IMAGE_MIMES = new Set(['image/jpeg', 'image/png', 'image/webp', 'image/gif', 'image/heic']);

app.post('/api/notes/:id/attachments', upload.single('file'), async (req, res, next) => {
  try {
    const noteId = req.params.id;
    const note = await pool.query(
      'SELECT id FROM notes WHERE id = $1 AND user_id = $2 AND NOT is_deleted',
      [noteId, USER_ID]
    );
    if (!note.rows[0]) return res.status(404).json({ error: 'note not found' });
    if (!req.file) return res.status(400).json({ error: 'file required' });
    const mime = req.file.mimetype;
    if (!IMAGE_MIMES.has(mime)) {
      return res.status(415).json({ error: 'unsupported image type' });
    }

    const UUID_RE =
      /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
    const attId = UUID_RE.test(req.body?.id ?? '') ? req.body.id : randomUUID();
    const id = attId;
    const ext = mime === 'image/jpeg' ? 'jpg' : mime.split('/')[1];
    const storagePath = `${id}.${ext}`;
    const thumbPath = `thumbs/${id}.jpg`;

    await writeFile(path.join(UPLOAD_DIR, storagePath), req.file.buffer);

    // Best-effort thumbnail; keep original if it fails.
    try {
      const img = await Jimp.read(req.file.buffer);
      img.scale({ w: 320 });
      const thumbBuf = await img.getBuffer('image/jpeg', { quality: 80 });
      await writeFile(path.join(UPLOAD_DIR, thumbPath), thumbBuf);
    } catch {
      /* thumbnail optional */
    }

    const pos = await pool.query(
      'SELECT COALESCE(MAX(position), -1) + 1 AS next FROM attachments WHERE note_id = $1',
      [noteId]
    );
    const b = req.body ?? {};
    if (b.client_id) {
      const dup = await pool.query(
        'SELECT id FROM attachments WHERE client_id = $1',
        [b.client_id]
      );
      if (dup.rows[0]) {
        await unlink(path.join(UPLOAD_DIR, storagePath)).catch(() => {});
        return res.status(200).json({ id: dup.rows[0].id });
      }
    }
    const { rows } = await pool.query(
      `INSERT INTO attachments (id, note_id, client_id, storage_path, thumbnail_path,
                                file_name, mime_type, file_size, position)
       VALUES ($9,$1,$2,$3,$4,$5,$6,$7,$8) RETURNING id`,
      [
        noteId,
        b.client_id ?? null,
        storagePath,
        thumbPath,
        req.file.originalname ?? null,
        mime,
        req.file.size,
        b.position !== undefined ? Number(b.position) : pos.rows[0].next,
        id,
      ]
    );
    await pool.query(
      'UPDATE notes SET updated_at = now(), version = version + 1 WHERE id = $1',
      [noteId]
    );
    noteChanged(noteId);
    res.status(201).json({ id: rows[0].id, storage_path: storagePath });
  } catch (err) {
    next(err);
  }
});

app.delete('/api/attachments/:id', async (req, res, next) => {
  try {
    const { rows } = await pool.query(
      `DELETE FROM attachments WHERE id = $1
       RETURNING note_id, storage_path, thumbnail_path`,
      [req.params.id]
    );
    if (!rows[0]) return res.status(404).json({ error: 'not found' });
    const { note_id, storage_path, thumbnail_path } = rows[0];
    await unlink(path.join(UPLOAD_DIR, storage_path)).catch(() => {});
    if (thumbnail_path) {
      await unlink(path.join(UPLOAD_DIR, thumbnail_path)).catch(() => {});
    }
    await pool.query(
      'UPDATE notes SET updated_at = now(), version = version + 1 WHERE id = $1',
      [note_id]
    );
    noteChanged(note_id);
    res.status(204).end();
  } catch (err) {
    next(err);
  }
});

// Authenticated file access (original or thumbnail via ?thumb=1)
app.get('/api/files/:name', async (req, res, next) => {
  try {
    const name = req.params.name;
    const rel = req.query.thumb === '1' ? `thumbs/${name}` : name;
    const filePath = path.join(UPLOAD_DIR, rel);
    if (!filePath.startsWith(UPLOAD_DIR)) {
      return res.status(400).json({ error: 'bad path' });
    }
    res.sendFile(filePath, (err) => {
      if (err) res.status(404).json({ error: 'not found' });
    });
  } catch (err) {
    next(err);
  }
});

app.use((err, _req, res, _next) => {
  console.error(err);
  res.status(500).json({ error: 'internal server error' });
});

// ---------- HTTP + WebSocket server ----------
const port = Number(process.env.PORT ?? 3000);
const server = app.listen(port, () => {
  console.log(`Notes backend listening on http://localhost:${port}`);
});

server.on('upgrade', (req, socket, head) => {
  const url = new URL(req.url, 'http://localhost');
  if (url.pathname !== '/ws') return socket.destroy();
  if (url.searchParams.get('token') !== APP_TOKEN) return socket.destroy();
  wss.handleUpgrade(req, socket, head, (ws) => {
    sockets.add(ws);
    ws.on('close', () => sockets.delete(ws));
    ws.on('error', () => sockets.delete(ws));
  });
});
