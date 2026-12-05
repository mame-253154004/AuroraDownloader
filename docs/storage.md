# Download storage

The Rust core provides both `InMemoryDownloadRepository` for tests and
`SqliteDownloadRepository` for persistent download records. Open a database and
pass it to the manager through the existing repository interface:

```rust
use std::sync::Arc;

use aurora_core::download::{DownloadManager, DownloaderConfig};
use aurora_core::security::url_policy::{UrlPolicy, UrlPolicyConfig};
use aurora_core::storage::SqliteDownloadRepository;

fn create_manager() -> Result<DownloadManager, String> {
    let repository = Arc::new(SqliteDownloadRepository::open("downloads.sqlite")?);
    Ok(DownloadManager::new(
        repository,
        UrlPolicy::new(UrlPolicyConfig::default()),
        DownloaderConfig::default(),
    ))
}
```

The database creates its schema on first open and tracks the schema version with
SQLite's `user_version` pragma. Records are stored as JSON with an indexed primary
key and creation timestamp. Repository read and write failures are returned to the
caller instead of being silently converted into missing or empty results.

The database contains download URLs and destination paths in plaintext. It does
not store cookies or authentication tokens. Encryption at rest and selecting
platform-specific application-data directories remain application-level work.
