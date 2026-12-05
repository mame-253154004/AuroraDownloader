use std::collections::HashMap;
use std::path::Path;
use std::sync::{Arc, Mutex};

use rusqlite::{OptionalExtension, Transaction};

use crate::models::{DownloadId, DownloadRecord};

pub trait DownloadRepository: Send + Sync {
    fn insert(&self, record: DownloadRecord) -> Result<(), String>;
    fn update(&self, record: DownloadRecord) -> Result<(), String>;
    fn get(&self, id: &DownloadId) -> Result<Option<DownloadRecord>, String>;
    fn list(&self) -> Result<Vec<DownloadRecord>, String>;
}

#[derive(Default, Clone)]
pub struct InMemoryDownloadRepository {
    state: Arc<Mutex<HashMap<DownloadId, DownloadRecord>>>,
}

impl DownloadRepository for InMemoryDownloadRepository {
    fn insert(&self, record: DownloadRecord) -> Result<(), String> {
        let mut guard = self
            .state
            .lock()
            .map_err(|_| "mutex poisoned".to_string())?;
        if guard.contains_key(&record.id) {
            return Err("download id already exists".to_string());
        }
        guard.insert(record.id.clone(), record);
        Ok(())
    }

    fn update(&self, record: DownloadRecord) -> Result<(), String> {
        let mut guard = self
            .state
            .lock()
            .map_err(|_| "mutex poisoned".to_string())?;
        guard.insert(record.id.clone(), record);
        Ok(())
    }

    fn get(&self, id: &DownloadId) -> Result<Option<DownloadRecord>, String> {
        let guard = self
            .state
            .lock()
            .map_err(|_| "mutex poisoned".to_string())?;
        Ok(guard.get(id).cloned())
    }

    fn list(&self) -> Result<Vec<DownloadRecord>, String> {
        let mut records: Vec<_> = self
            .state
            .lock()
            .map_err(|_| "mutex poisoned".to_string())?
            .values()
            .cloned()
            .collect();
        records.sort_by(|left, right| {
            left.created_at
                .cmp(&right.created_at)
                .then_with(|| left.id.0.cmp(&right.id.0))
        });
        Ok(records)
    }
}

#[derive(Clone)]
pub struct SqliteDownloadRepository {
    connection: Arc<Mutex<rusqlite::Connection>>,
}

impl SqliteDownloadRepository {
    pub fn open(path: impl AsRef<Path>) -> Result<Self, String> {
        let mut connection = rusqlite::Connection::open(path).map_err(|error| error.to_string())?;
        connection
            .busy_timeout(std::time::Duration::from_secs(5))
            .map_err(|error| error.to_string())?;
        migrate(&mut connection)?;

        Ok(Self {
            connection: Arc::new(Mutex::new(connection)),
        })
    }

    fn lock(&self) -> Result<std::sync::MutexGuard<'_, rusqlite::Connection>, String> {
        self.connection
            .lock()
            .map_err(|_| "SQLite connection lock poisoned".to_string())
    }
}

impl DownloadRepository for SqliteDownloadRepository {
    fn insert(&self, record: DownloadRecord) -> Result<(), String> {
        let json = serde_json::to_string(&record).map_err(|error| error.to_string())?;
        self.lock()?
            .execute(
                "INSERT INTO downloads (id, created_at, record_json) VALUES (?1, ?2, ?3)",
                rusqlite::params![record.id.0, record.created_at.to_rfc3339(), json],
            )
            .map_err(|error| error.to_string())?;
        Ok(())
    }

    fn update(&self, record: DownloadRecord) -> Result<(), String> {
        let json = serde_json::to_string(&record).map_err(|error| error.to_string())?;
        self.lock()?
            .execute(
                "INSERT INTO downloads (id, created_at, record_json) VALUES (?1, ?2, ?3)
                 ON CONFLICT(id) DO UPDATE SET
                    created_at = excluded.created_at,
                    record_json = excluded.record_json",
                rusqlite::params![record.id.0, record.created_at.to_rfc3339(), json],
            )
            .map_err(|error| error.to_string())?;
        Ok(())
    }

    fn get(&self, id: &DownloadId) -> Result<Option<DownloadRecord>, String> {
        let connection = self.lock()?;
        let json: Option<String> = connection
            .query_row(
                "SELECT record_json FROM downloads WHERE id = ?1",
                [&id.0],
                |row| row.get(0),
            )
            .optional()
            .map_err(|error| error.to_string())?;

        json.map(|value| serde_json::from_str(&value).map_err(|error| error.to_string()))
            .transpose()
    }

    fn list(&self) -> Result<Vec<DownloadRecord>, String> {
        let connection = self.lock()?;
        let mut statement = connection
            .prepare("SELECT record_json FROM downloads ORDER BY created_at, id")
            .map_err(|error| error.to_string())?;
        let rows = statement
            .query_map([], |row| row.get::<_, String>(0))
            .map_err(|error| error.to_string())?;

        rows.map(|row| {
            let json = row.map_err(|error| error.to_string())?;
            serde_json::from_str(&json).map_err(|error| error.to_string())
        })
        .collect()
    }
}

fn migrate(connection: &mut rusqlite::Connection) -> Result<(), String> {
    let version: u32 = connection
        .pragma_query_value(None, "user_version", |row| row.get(0))
        .map_err(|error| error.to_string())?;
    if version > 1 {
        return Err(format!(
            "database schema version {version} is newer than supported version 1"
        ));
    }
    if version == 1 {
        return Ok(());
    }

    let transaction: Transaction<'_> = connection
        .transaction()
        .map_err(|error| error.to_string())?;
    transaction
        .execute_batch(
            "CREATE TABLE downloads (
            id TEXT PRIMARY KEY NOT NULL,
            created_at TEXT NOT NULL,
            record_json TEXT NOT NULL
        );",
        )
        .map_err(|error| error.to_string())?;
    transaction
        .pragma_update(None, "user_version", 1)
        .map_err(|error| error.to_string())?;
    transaction.commit().map_err(|error| error.to_string())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::models::DownloadStatus;
    use chrono::Utc;

    fn sample_record(id: &str) -> DownloadRecord {
        DownloadRecord {
            id: DownloadId(id.to_string()),
            url: "https://example.com/file.bin".to_string(),
            destination_path: "/downloads/file.bin".to_string(),
            status: DownloadStatus::Queued,
            downloaded_bytes: 0,
            total_bytes: None,
            error: None,
            created_at: Utc::now(),
            started_at: None,
            completed_at: None,
        }
    }

    #[test]
    fn sqlite_repository_persists_records_and_updates_them() {
        let directory = tempfile::tempdir().expect("tempdir");
        let path = directory.path().join("downloads.sqlite");
        let id = DownloadId("persisted".to_string());

        {
            let repository = SqliteDownloadRepository::open(&path).expect("open database");
            let mut record = sample_record(&id.0);
            repository.insert(record.clone()).expect("insert record");
            record.status = DownloadStatus::Completed;
            repository.update(record).expect("update record");
        }

        let repository = SqliteDownloadRepository::open(path).expect("reopen database");
        assert_eq!(
            repository
                .get(&id)
                .expect("get record")
                .expect("record")
                .status,
            DownloadStatus::Completed
        );
        assert_eq!(repository.list().expect("list records").len(), 1);
    }

    #[test]
    fn sqlite_repository_rejects_duplicate_inserts() {
        let directory = tempfile::tempdir().expect("tempdir");
        let repository = SqliteDownloadRepository::open(directory.path().join("downloads.sqlite"))
            .expect("open database");
        let record = sample_record("duplicate");

        repository.insert(record.clone()).expect("first insert");
        assert!(repository.insert(record).is_err());
    }

    #[test]
    fn sqlite_repository_reports_corrupt_records() {
        let directory = tempfile::tempdir().expect("tempdir");
        let repository = SqliteDownloadRepository::open(directory.path().join("downloads.sqlite"))
            .expect("open database");
        repository
            .lock()
            .expect("connection lock")
            .execute(
                "INSERT INTO downloads (id, created_at, record_json) VALUES ('broken', 'now', '{')",
                [],
            )
            .expect("insert corrupt row");

        assert!(repository.get(&DownloadId("broken".to_string())).is_err());
        assert!(repository.list().is_err());
    }

    #[test]
    fn sqlite_repository_rejects_newer_schema_versions() {
        let directory = tempfile::tempdir().expect("tempdir");
        let path = directory.path().join("downloads.sqlite");
        let connection = rusqlite::Connection::open(&path).expect("open database");
        connection
            .pragma_update(None, "user_version", 2)
            .expect("set future schema version");
        drop(connection);

        assert!(SqliteDownloadRepository::open(path).is_err());
    }
}
