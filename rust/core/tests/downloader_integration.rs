use std::time::Duration;

use aurora_core::download::{download_http, DownloaderConfig};
use aurora_core::models::{DownloadError, DownloadId, DownloadRequest, DownloadStatus};
use aurora_core::security::url_policy::{UrlPolicy, UrlPolicyConfig};
use chrono::Utc;
use tempfile::tempdir;
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::TcpListener;
use tokio_util::sync::CancellationToken;

#[tokio::test]
async fn downloads_file_from_local_test_server() {
    let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind");
    let addr = listener.local_addr().expect("addr");

    tokio::spawn(async move {
        let (mut socket, _) = listener.accept().await.expect("accept");
        let mut buf = [0u8; 1024];
        let _ = socket.read(&mut buf).await;

        let body = b"hello-world";
        let response = format!(
            "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
            body.len()
        );

        socket
            .write_all(response.as_bytes())
            .await
            .expect("write headers");
        socket.write_all(body).await.expect("write body");
    });

    let request = DownloadRequest {
        id: DownloadId::new(),
        url: format!("http://{addr}/test.bin"),
        destination_dir: ".".to_string(),
        requested_file_name: "test.bin".to_string(),
        max_bytes: Some(1024),
        created_at: Utc::now(),
    };

    let policy = UrlPolicy::new(UrlPolicyConfig {
        allow_http: true,
        allow_https: true,
        allow_local_network_for_testing: true,
        max_redirects: 2,
        max_download_size_bytes: 1024,
    });
    let config = DownloaderConfig {
        timeout: Duration::from_secs(10),
        max_retries: 0,
        retry_delay: Duration::from_millis(10),
        max_download_size_bytes: 1024,
    };

    let dir = tempdir().expect("tempdir");
    let record = download_http(
        &request,
        dir.path(),
        &policy,
        &config,
        None,
        CancellationToken::new(),
    )
    .await
    .expect("download should succeed");

    assert_eq!(record.status, DownloadStatus::Completed);
    let payload = tokio::fs::read(record.destination_path)
        .await
        .expect("read file");
    assert_eq!(payload, b"hello-world");
}

#[tokio::test]
async fn rejects_redirects_to_blocked_targets() {
    let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind");
    let addr = listener.local_addr().expect("addr");

    tokio::spawn(async move {
        let (mut socket, _) = listener.accept().await.expect("accept");
        let mut buf = [0u8; 1024];
        let _ = socket.read(&mut buf).await;
        socket
            .write_all(
                b"HTTP/1.1 302 Found\r\nLocation: http://localhost/blocked.bin\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
            )
            .await
            .expect("write redirect");
    });

    let request = DownloadRequest {
        id: DownloadId::new(),
        url: format!("http://{addr}/redirect.bin"),
        destination_dir: ".".to_string(),
        requested_file_name: "redirect.bin".to_string(),
        max_bytes: Some(1024),
        created_at: Utc::now(),
    };
    let policy = UrlPolicy::new(UrlPolicyConfig {
        allow_http: true,
        allow_https: true,
        allow_local_network_for_testing: true,
        max_redirects: 2,
        max_download_size_bytes: 1024,
    });
    let config = DownloaderConfig {
        timeout: Duration::from_secs(10),
        max_retries: 0,
        retry_delay: Duration::from_millis(10),
        max_download_size_bytes: 1024,
    };

    let error = download_http(
        &request,
        tempdir().expect("tempdir").path(),
        &policy,
        &config,
        None,
        CancellationToken::new(),
    )
    .await
    .expect_err("blocked redirect must not be followed");

    assert!(matches!(error, DownloadError::PolicyViolation { .. }));
}

#[tokio::test]
async fn request_size_limit_cannot_exceed_core_limits() {
    let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind");
    let addr = listener.local_addr().expect("addr");

    tokio::spawn(async move {
        let (mut socket, _) = listener.accept().await.expect("accept");
        let mut buf = [0u8; 1024];
        let _ = socket.read(&mut buf).await;
        socket
            .write_all(b"HTTP/1.1 200 OK\r\nContent-Length: 4\r\nConnection: close\r\n\r\ndata")
            .await
            .expect("write response");
    });

    let request = DownloadRequest {
        id: DownloadId::new(),
        url: format!("http://{addr}/large.bin"),
        destination_dir: ".".to_string(),
        requested_file_name: "large.bin".to_string(),
        max_bytes: Some(100),
        created_at: Utc::now(),
    };
    let policy = UrlPolicy::new(UrlPolicyConfig {
        allow_http: true,
        allow_https: true,
        allow_local_network_for_testing: true,
        max_redirects: 2,
        max_download_size_bytes: 5,
    });
    let config = DownloaderConfig {
        timeout: Duration::from_secs(10),
        max_retries: 0,
        retry_delay: Duration::from_millis(10),
        max_download_size_bytes: 3,
    };
    let dir = tempdir().expect("tempdir");

    let error = download_http(
        &request,
        dir.path(),
        &policy,
        &config,
        None,
        CancellationToken::new(),
    )
    .await
    .expect_err("global size limit must apply");

    assert_eq!(error, DownloadError::SizeLimitExceeded { max_bytes: 3 });
    assert!(std::fs::read_dir(dir.path())
        .expect("read tempdir")
        .next()
        .is_none());
}

#[tokio::test]
async fn cancellation_interrupts_a_stalled_body_and_removes_partial_file() {
    let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind");
    let addr = listener.local_addr().expect("addr");

    tokio::spawn(async move {
        let (mut socket, _) = listener.accept().await.expect("accept");
        let mut buf = [0u8; 1024];
        let _ = socket.read(&mut buf).await;
        socket
            .write_all(b"HTTP/1.1 200 OK\r\nContent-Length: 100\r\nConnection: keep-alive\r\n\r\n")
            .await
            .expect("write headers");
        tokio::time::sleep(Duration::from_secs(5)).await;
    });

    let request = DownloadRequest {
        id: DownloadId::new(),
        url: format!("http://{addr}/stalled.bin"),
        destination_dir: ".".to_string(),
        requested_file_name: "stalled.bin".to_string(),
        max_bytes: Some(1024),
        created_at: Utc::now(),
    };
    let policy = UrlPolicy::new(UrlPolicyConfig {
        allow_http: true,
        allow_https: true,
        allow_local_network_for_testing: true,
        max_redirects: 2,
        max_download_size_bytes: 1024,
    });
    let config = DownloaderConfig {
        timeout: Duration::from_secs(10),
        max_retries: 0,
        retry_delay: Duration::from_millis(10),
        max_download_size_bytes: 1024,
    };
    let dir = tempdir().expect("tempdir");
    let destination_dir = dir.path().to_path_buf();
    let cancellation = CancellationToken::new();
    let task_cancellation = cancellation.clone();
    let task = tokio::spawn(async move {
        download_http(
            &request,
            &destination_dir,
            &policy,
            &config,
            None,
            task_cancellation,
        )
        .await
    });

    let has_partial_file = || {
        std::fs::read_dir(dir.path())
            .expect("read tempdir")
            .filter_map(Result::ok)
            .any(|entry| entry.path().extension().is_some_and(|ext| ext == "part"))
    };
    for _ in 0..50 {
        if has_partial_file() {
            break;
        }
        tokio::time::sleep(Duration::from_millis(20)).await;
    }
    assert!(has_partial_file(), "partial download should be open");
    cancellation.cancel();
    let error = tokio::time::timeout(Duration::from_secs(2), task)
        .await
        .expect("cancellation should be prompt")
        .expect("download task should not panic")
        .expect_err("download should cancel");

    assert_eq!(error, DownloadError::Cancelled);
    assert!(std::fs::read_dir(dir.path())
        .expect("read tempdir")
        .next()
        .is_none());
}

#[tokio::test]
async fn existing_destination_is_preserved_and_new_file_gets_suffix() {
    let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind");
    let addr = listener.local_addr().expect("addr");
    tokio::spawn(async move {
        let (mut socket, _) = listener.accept().await.expect("accept");
        let mut buf = [0u8; 1024];
        let _ = socket.read(&mut buf).await;
        socket
            .write_all(b"HTTP/1.1 200 OK\r\nContent-Length: 3\r\nConnection: close\r\n\r\nnew")
            .await
            .expect("write response");
    });

    let request = DownloadRequest {
        id: DownloadId::new(),
        url: format!("http://{addr}/duplicate.bin"),
        destination_dir: ".".to_string(),
        requested_file_name: "duplicate.bin".to_string(),
        max_bytes: Some(1024),
        created_at: Utc::now(),
    };
    let policy = UrlPolicy::new(UrlPolicyConfig {
        allow_http: true,
        allow_https: true,
        allow_local_network_for_testing: true,
        max_redirects: 2,
        max_download_size_bytes: 1024,
    });
    let config = DownloaderConfig {
        timeout: Duration::from_secs(10),
        max_retries: 0,
        retry_delay: Duration::from_millis(10),
        max_download_size_bytes: 1024,
    };
    let dir = tempdir().expect("tempdir");
    let original = dir.path().join("duplicate.bin");
    tokio::fs::write(&original, b"keep")
        .await
        .expect("create original");

    let record = download_http(
        &request,
        dir.path(),
        &policy,
        &config,
        None,
        CancellationToken::new(),
    )
    .await
    .expect("download should use an unused target");

    assert_eq!(
        std::path::Path::new(&record.destination_path)
            .file_name()
            .unwrap(),
        "duplicate (1).bin"
    );
    assert_eq!(
        tokio::fs::read(original).await.expect("read original"),
        b"keep"
    );
    assert_eq!(
        tokio::fs::read(record.destination_path)
            .await
            .expect("read downloaded"),
        b"new"
    );
}

#[tokio::test]
async fn failed_stream_removes_partial_file() {
    let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind");
    let addr = listener.local_addr().expect("addr");

    tokio::spawn(async move {
        let (mut socket, _) = listener.accept().await.expect("accept");
        let mut buf = [0u8; 1024];
        let _ = socket.read(&mut buf).await;
        socket
            .write_all(b"HTTP/1.1 200 OK\r\nContent-Length: 10\r\nConnection: close\r\n\r\nabc")
            .await
            .expect("write partial response");
    });

    let request = DownloadRequest {
        id: DownloadId::new(),
        url: format!("http://{addr}/truncated.bin"),
        destination_dir: ".".to_string(),
        requested_file_name: "truncated.bin".to_string(),
        max_bytes: Some(1024),
        created_at: Utc::now(),
    };
    let policy = UrlPolicy::new(UrlPolicyConfig {
        allow_http: true,
        allow_https: true,
        allow_local_network_for_testing: true,
        max_redirects: 2,
        max_download_size_bytes: 1024,
    });
    let config = DownloaderConfig {
        timeout: Duration::from_secs(10),
        max_retries: 0,
        retry_delay: Duration::from_millis(10),
        max_download_size_bytes: 1024,
    };
    let dir = tempdir().expect("tempdir");

    let error = download_http(
        &request,
        dir.path(),
        &policy,
        &config,
        None,
        CancellationToken::new(),
    )
    .await
    .expect_err("truncated response should fail");

    assert!(matches!(error, DownloadError::Network { .. }));
    assert!(std::fs::read_dir(dir.path())
        .expect("read tempdir")
        .next()
        .is_none());
}
